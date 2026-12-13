//! A GDS layer-map file → named `(layer, datatype)` rows a deck's drawn
//! `layer` declarations can be taken from, and the check that a deck's own
//! declarations agree with them (catalog F03). Three formats, by extension:
//!
//! - plain text (any other extension), one `name purpose layer datatype`
//!   per line, `#` to the end of a line a comment. The row's name is `name`
//!   when the purpose is `drawing`, else `name_purpose` (`met1 pin 68 16`
//!   names `met1_pin`).
//! - KLayout layer properties (`.lyp`): each leaf `<properties>` or
//!   `<group-members>` element's `<source>`, `[name] layer/datatype[@1]`,
//!   named by its `<name>`, else by the source's name. A group's own
//!   wildcard source names no layer and is passed over.
//! - KLayout technology (`.lyt`): the GDS reader's layer map,
//!   `<reader-options><common><layer-map>layer_map('l/d : name';...)`, and
//!   the `<layer-properties_file>` it names, which the caller reads next
//!   (`Map.properties_file`).
//!
//! A map names each pair once and each name once (as a deck must); an
//! entry repeated exactly, as a `.lyt` map and its `.lyp` may, is one row.
//! Wildcards, ranges, layer-name-only sources, a source on a layout other
//! than the first, transformations and other entities are refused, never
//! guessed.
//!
//! Contents:
//! - `pub const Error`, `pub const Diagnostic`, `pub const Format`, `pub const max_xml_depth`
//! - `pub const Map`, `Map.find(map: *const Map, name: []const u8) ?usize`,
//!   `Map.findPair(map: *const Map, layer: u16, datatype: u16) ?usize`
//! - `pub fn formatOf(path: []const u8) Format`
//! - `pub fn readInto(arena: Allocator, text: []const u8, format: Format, map: *Map, diag: *Diagnostic) Error!void`
//! - `pub fn checkDeck(map: *const Map, names: []const []const u8, pairs: []const [2]u16, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// Why a layer map was refused; `Diagnostic` says where and what.
pub const Error = error{
    /// Text that is not the format's syntax.
    Unexpected,
    /// A construct of the format this reader does not take (a wildcard, a
    /// range, a transformation, a second layout).
    Unsupported,
    /// One map gives a name two pairs, or a pair two names.
    Redefined,
    /// The deck declares a name or pair the map gives otherwise.
    Conflict,
    OutOfMemory,
};

/// Where a refusal is, and the text at fault.
pub const Diagnostic = struct {
    line: u32 = 0,
    len: u8 = 0,
    buf: [160]u8 = undefined,

    /// The detail, `name 68/20` style.
    pub fn text(d: *const Diagnostic) []const u8 {
        return d.buf[0..d.len];
    }

    fn set(d: *Diagnostic, line: u32, comptime fmt: []const u8, args: anytype) void {
        d.line = line;
        // A detail too long for the buffer keeps the part that fits.
        const written: []const u8 = std.fmt.bufPrint(&d.buf, fmt, args) catch &d.buf;
        d.len = @intCast(written.len);
    }
};

/// A map file's format, by its extension.
pub const Format = enum { text, lyp, lyt };

/// The rows read, one per name, in file order; every slice in the arena.
pub const Map = struct {
    name: std.ArrayList([]const u8) = .empty,
    layer: std.ArrayList(u16) = .empty,
    datatype: std.ArrayList(u16) = .empty,
    /// The 1-based line each row was read from.
    line: std.ArrayList(u32) = .empty,
    /// A `.lyt`'s layer properties file, as written (relative to the
    /// `.lyt`'s directory); null when none.
    properties_file: ?[]const u8 = null,

    /// The row of `name`, or null.
    pub fn find(map: *const Map, name: []const u8) ?usize {
        for (map.name.items, 0..) |n, row| if (std.mem.eql(u8, n, name)) return row;
        return null;
    }

    /// The row of the pair, or null.
    pub fn findPair(map: *const Map, layer: u16, datatype: u16) ?usize {
        for (map.layer.items, map.datatype.items, 0..) |l, d, row| if (l == layer and d == datatype) return row;
        return null;
    }
};

/// The deepest XML element nesting a `.lyp` or `.lyt` may have.
pub const max_xml_depth: u32 = 64;

/// One open XML element: its name, its text so far, and for an entry
/// element its `<name>`, its `<source>` and whether it holds members.
const Frame = struct {
    tag: []const u8,
    text_start: usize,
    name: []const u8 = "",
    source: ?[]const u8 = null,
    group: bool = false,
    line: u32,
};

/// `.lyp` and `.lyt` by extension (any case); anything else plain text.
pub fn formatOf(path: []const u8) Format {
    const ext = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(ext, ".lyp")) return .lyp;
    if (std.ascii.eqlIgnoreCase(ext, ".lyt")) return .lyt;
    return .text;
}

/// Appends the rows of `text`, a file of `format`, to `map`, all in
/// `arena`. On error `map` may hold the rows before the one at fault.
pub fn readInto(arena: Allocator, text: []const u8, format: Format, map: *Map, diag: *Diagnostic) Error!void {
    const before = map.name.items.len;
    switch (format) {
        .text => try readText(arena, text, map, diag),
        .lyp, .lyt => try readXml(arena, text, format, map, diag),
    }
    assert(map.name.items.len >= before);
    assert(map.layer.items.len == map.name.items.len and map.datatype.items.len == map.name.items.len);
}

/// Checks a deck's drawn layers, `names[k]` on `pairs[k]`, against `map`:
/// a name the map gives another pair, or a pair the map gives another
/// name, is `Conflict`, the diagnostic naming both and the map's line.
pub fn checkDeck(map: *const Map, names: []const []const u8, pairs: []const [2]u16, diag: *Diagnostic) Error!void {
    assert(names.len == pairs.len);
    for (names, pairs) |name, pair| {
        if (map.find(name)) |row| if (map.layer.items[row] != pair[0] or map.datatype.items[row] != pair[1]) {
            diag.set(map.line.items[row], "deck {s} = gds({d}, {d}), map {s} = {d}/{d}", .{ name, pair[0], pair[1], name, map.layer.items[row], map.datatype.items[row] });
            return error.Conflict;
        };
        if (map.findPair(pair[0], pair[1])) |row| if (!std.mem.eql(u8, map.name.items[row], name)) {
            diag.set(map.line.items[row], "deck {s} = gds({d}, {d}), map {s} = {d}/{d}", .{ name, pair[0], pair[1], map.name.items[row], pair[0], pair[1] });
            return error.Conflict;
        };
    }
}

// ---- private ----

/// Appends one row, or nothing when the map already has it exactly.
fn add(arena: Allocator, map: *Map, name: []const u8, layer: u16, datatype: u16, line: u32, diag: *Diagnostic) Error!void {
    assert(name.len > 0);
    const by_name = map.find(name);
    const by_pair = map.findPair(layer, datatype);
    if (by_name != null and by_name == by_pair) return;
    if (by_name orelse by_pair) |row| {
        diag.set(line, "{s} {d}/{d} after {s} {d}/{d} on line {d}", .{ name, layer, datatype, map.name.items[row], map.layer.items[row], map.datatype.items[row], map.line.items[row] });
        return error.Redefined;
    }
    try map.name.append(arena, name);
    try map.layer.append(arena, layer);
    try map.datatype.append(arena, datatype);
    try map.line.append(arena, line);
}

fn readText(arena: Allocator, text: []const u8, map: *Map, diag: *Diagnostic) Error!void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var line: u32 = 0;
    while (lines.next()) |raw| {
        line += 1;
        const body = raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len];
        var words = std.mem.tokenizeAny(u8, body, " \t\r");
        var field: [4][]const u8 = undefined;
        var n: usize = 0;
        while (words.next()) |w| : (n += 1) {
            if (n == field.len) {
                diag.set(line, "{s}: a fifth field", .{w});
                return error.Unsupported;
            }
            field[n] = w;
        }
        if (n == 0) continue;
        if (n != 4) {
            diag.set(line, "{s}: want name purpose layer datatype", .{std.mem.trim(u8, body, " \t\r")});
            return error.Unexpected;
        }
        const layer = number(field[2]) orelse return badNumber(diag, line, field[2]);
        const datatype = number(field[3]) orelse return badNumber(diag, line, field[3]);
        const name = if (std.mem.eql(u8, field[1], "drawing")) field[0] else try std.fmt.allocPrint(arena, "{s}_{s}", .{ field[0], field[1] });
        try add(arena, map, name, layer, datatype, line, diag);
    }
}

fn number(text: []const u8) ?u16 {
    if (text.len == 0 or !std.ascii.isDigit(text[0])) return null;
    return std.fmt.parseInt(u16, text, 10) catch null;
}

fn badNumber(diag: *Diagnostic, line: u32, text: []const u8) Error {
    diag.set(line, "{s}: a layer or datatype is 0 to 65535", .{text});
    return if (std.mem.indexOfAny(u8, text, "*-") != null) error.Unsupported else error.Unexpected;
}

/// Walks the elements of a `.lyp` or `.lyt`, taking each entry element's
/// `<name>` and `<source>`, and a `.lyt`'s common layer map and
/// properties file.
fn readXml(arena: Allocator, text: []const u8, format: Format, map: *Map, diag: *Diagnostic) Error!void {
    var stack: std.ArrayList(Frame) = .empty;
    var at: usize = 0;
    var line: u32 = 1;
    while (std.mem.indexOfScalarPos(u8, text, at, '<')) |open| {
        line += @intCast(std.mem.count(u8, text[at..open], "\n"));
        const close = std.mem.indexOfScalarPos(u8, text, open, '>') orelse {
            diag.set(line, "an unclosed tag", .{});
            return error.Unexpected;
        };
        const tag = text[open + 1 .. close];
        const tag_line = line;
        line += @intCast(std.mem.count(u8, tag, "\n"));
        at = close + 1;
        if (tag.len > 0 and (tag[0] == '?' or tag[0] == '!')) {
            // A declaration or a comment, whose text may hold `>`.
            if (std.mem.startsWith(u8, tag, "!--")) {
                const end = std.mem.indexOfPos(u8, text, open, "-->") orelse {
                    diag.set(tag_line, "an unclosed comment", .{});
                    return error.Unexpected;
                };
                line = tag_line + @as(u32, @intCast(std.mem.count(u8, text[open..end], "\n")));
                at = end + 3;
            }
            continue;
        }
        if (tag.len > 0 and tag[0] == '/') {
            const top = if (stack.items.len > 0) stack.pop().? else {
                diag.set(tag_line, "</{s}> closes nothing", .{tag[1..]});
                return error.Unexpected;
            };
            if (!std.mem.eql(u8, top.tag, std.mem.trim(u8, tag[1..], " \t\r\n"))) {
                diag.set(tag_line, "</{s}> closes <{s}>", .{ tag[1..], top.tag });
                return error.Unexpected;
            }
            try closeElement(arena, top, try decode(arena, text[top.text_start..open], tag_line, diag), stack.items, format, map, diag);
            continue;
        }
        const empty = tag.len > 0 and tag[tag.len - 1] == '/';
        const name_end = std.mem.indexOfAny(u8, tag, " \t\r\n/") orelse tag.len;
        const frame: Frame = .{ .tag = tag[0..name_end], .text_start = at, .line = tag_line };
        if (isEntry(frame.tag) and stack.items.len > 0 and isEntry(stack.items[stack.items.len - 1].tag)) stack.items[stack.items.len - 1].group = true;
        if (empty) {
            try closeElement(arena, frame, "", stack.items, format, map, diag);
            continue;
        }
        if (stack.items.len == max_xml_depth) {
            diag.set(tag_line, "<{s}> nested past {d}", .{ frame.tag, max_xml_depth });
            return error.Unsupported;
        }
        try stack.append(arena, frame);
    }
    if (stack.items.len > 0) {
        diag.set(stack.items[stack.items.len - 1].line, "<{s}> is never closed", .{stack.items[stack.items.len - 1].tag});
        return error.Unexpected;
    }
}

fn isEntry(tag: []const u8) bool {
    return std.mem.eql(u8, tag, "properties") or std.mem.eql(u8, tag, "group-members");
}

/// What closing `frame`, whose text is `content`, under `parents` means.
fn closeElement(arena: Allocator, frame: Frame, content: []const u8, parents: []Frame, format: Format, map: *Map, diag: *Diagnostic) Error!void {
    const parent: ?*Frame = if (parents.len > 0) &parents[parents.len - 1] else null;
    const value = std.mem.trim(u8, content, " \t\r\n");
    const in_entry = parent != null and isEntry(parent.?.tag);
    if (in_entry and std.mem.eql(u8, frame.tag, "name")) parent.?.name = value;
    if (in_entry and std.mem.eql(u8, frame.tag, "source")) parent.?.source = value;
    if (isEntry(frame.tag) and !frame.group) {
        if (frame.source) |source| try entry(arena, frame.name, source, frame.line, map, diag);
    }
    if (format != .lyt) return;
    if (std.mem.eql(u8, frame.tag, "layer-properties_file") and parents.len == 1 and value.len > 0) map.properties_file = value;
    if (std.mem.eql(u8, frame.tag, "layer-map") and parent != null and std.mem.eql(u8, parent.?.tag, "common"))
        try layerMap(arena, value, frame.line, map, diag);
}

/// One `.lyp` leaf: `source` is `[name] layer/datatype[@1]`.
fn entry(arena: Allocator, display: []const u8, source: []const u8, line: u32, map: *Map, diag: *Diagnostic) Error!void {
    var words = std.mem.tokenizeAny(u8, source, " \t");
    var first = words.next() orelse {
        diag.set(line, "an empty <source>", .{});
        return error.Unexpected;
    };
    var source_name: []const u8 = "";
    if (std.mem.indexOfScalar(u8, first, '/') == null and !std.ascii.isDigit(first[0]) and first[0] != '*') {
        source_name = first;
        first = words.next() orelse {
            diag.set(line, "{s}: a layer named without its number", .{source});
            return error.Unsupported;
        };
    }
    if (words.next()) |rest| {
        diag.set(line, "{s}: {s}", .{ source, rest });
        return error.Unsupported;
    }
    const cv = std.mem.indexOfScalar(u8, first, '@') orelse first.len;
    if (cv < first.len and !std.mem.eql(u8, first[cv..], "@1")) {
        diag.set(line, "{s}: a layer of a layout other than the first", .{source});
        return error.Unsupported;
    }
    const pair = try parsePair(first[0..cv], line, diag);
    const name = if (display.len > 0) display else source_name;
    if (name.len == 0) {
        diag.set(line, "{d}/{d} has no name", .{ pair[0], pair[1] });
        return error.Unexpected;
    }
    try add(arena, map, name, pair[0], pair[1], line, diag);
}

fn parsePair(text: []const u8, line: u32, diag: *Diagnostic) Error![2]u16 {
    const slash = std.mem.indexOfScalar(u8, text, '/') orelse {
        diag.set(line, "{s}: a layer without its datatype", .{text});
        return if (std.mem.indexOfAny(u8, text, "*-") != null) error.Unsupported else error.Unexpected;
    };
    const layer = number(text[0..slash]) orelse return badNumber(diag, line, text);
    const datatype = number(text[slash + 1 ..]) orelse return badNumber(diag, line, text);
    return .{ layer, datatype };
}

/// `layer_map('l/d : name [(l/d)]';...)`: each input pair named; a target
/// pair, if written, must be the input's.
fn layerMap(arena: Allocator, value: []const u8, line: u32, map: *Map, diag: *Diagnostic) Error!void {
    const prefix = "layer_map(";
    if (!std.mem.startsWith(u8, value, prefix) or !std.mem.endsWith(u8, value, ")")) {
        diag.set(line, "{s}: want layer_map(...)", .{value});
        return error.Unexpected;
    }
    var items = std.mem.tokenizeScalar(u8, value[prefix.len .. value.len - 1], ';');
    while (items.next()) |raw| {
        const item = std.mem.trim(u8, raw, " \t\r\n");
        if (item.len < 2 or item[0] != '\'' or item[item.len - 1] != '\'') {
            diag.set(line, "{s}: want 'layer/datatype : name'", .{item});
            return error.Unexpected;
        }
        const body = item[1 .. item.len - 1];
        const colon = std.mem.indexOfScalar(u8, body, ':') orelse {
            diag.set(line, "{s}: a layer with no name", .{body});
            return error.Unexpected;
        };
        const pair = try parsePair(std.mem.trim(u8, body[0..colon], " "), line, diag);
        var target = std.mem.tokenizeAny(u8, body[colon + 1 ..], " ()");
        const name = target.next() orelse {
            diag.set(line, "{s}: a layer with no name", .{body});
            return error.Unexpected;
        };
        if (target.next()) |to| if (!std.meta.eql(try parsePair(to, line, diag), pair) or target.next() != null) {
            diag.set(line, "{s}: maps a layer to another", .{body});
            return error.Unsupported;
        };
        try add(arena, map, name, pair[0], pair[1], line, diag);
    }
}

/// `text` with the five predefined XML entities replaced; any other is
/// refused.
fn decode(arena: Allocator, text: []const u8, line: u32, diag: *Diagnostic) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '&') == null) return text;
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, at, '&')) |amp| {
        try out.appendSlice(arena, text[at..amp]);
        const semi = std.mem.indexOfScalarPos(u8, text, amp, ';') orelse amp;
        const names = [_][]const u8{ "amp", "lt", "gt", "quot", "apos" };
        const chars = "&<>\"'";
        const k = for (names, 0..) |n, i| {
            if (std.mem.eql(u8, text[amp + 1 .. @max(semi, amp + 1)], n)) break i;
        } else {
            diag.set(line, "{s}: an entity", .{text[amp..@min(text.len, amp + 8)]});
            return error.Unsupported;
        };
        try out.append(arena, chars[k]);
        at = semi + 1;
    }
    try out.appendSlice(arena, text[at..]);
    return out.items;
}

// ---- tests ----

test "a text map names each pair, drawing by its name and others by name_purpose" {
    // Oracle: hand-written map worked by hand: `met1 drawing 68 20` names
    // met1, `met1 pin 68 16` names met1_pin; a comment and a blank line add
    // nothing; a repeated pair under a second name is refused.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var map: Map = .{};
    var diag: Diagnostic = .{};
    try readInto(a, "# sky130-like\nmet1 drawing 68 20\n\nmet1 pin 68 16 # pins\n", .text, &map, &diag);
    try std.testing.expectEqual(2, map.name.items.len);
    try std.testing.expectEqualStrings("met1", map.name.items[0]);
    try std.testing.expectEqualStrings("met1_pin", map.name.items[1]);
    try std.testing.expectEqual(16, map.datatype.items[1]);
    try std.testing.expectEqual(4, map.line.items[1]);
    try std.testing.expectError(error.Redefined, readInto(a, "via drawing 68 20\n", .text, &map, &diag));
    try std.testing.expectError(error.Unexpected, readInto(a, "poly drawing 66\n", .text, &map, &diag));
    try std.testing.expectError(error.Unexpected, readInto(a, "poly drawing 66 99999\n", .text, &map, &diag));
}
