//! The Cadence-style ICT text, plain → `Technology`, and back. In: the
//! file's text. Out: its rows (root.zig). The vendor's manual is not
//! public; the subset is the block structure open write-ups show, its key
//! spelling this reader's, listed here and in the deck reference.
//!
//! The subset: `process "<name>" { [temperature <°C>] }`;
//! `dielectric "<name>" { height <µm> thickness <µm> dielectric_constant
//! <k> }`; `conductor "<name>" { height <µm> thickness <µm> [min_width
//! <µm>] [min_spacing <µm>] sheet_resistance <Ω/sq> | resistivity <Ω·µm>
//! }`; `via "<name>" { bottom_layer "<conductor>" top_layer "<conductor>"
//! resistance <Ω> [area <µm²>] }`. Comments run from `#` to the line's
//! end. Every layer states its own bottom (`height`); dielectrics may not
//! overlap. Any other block or key is refused by name.
//!
//! Contents:
//! - `pub fn read(arena: Allocator, text: []const u8, t: *Technology, diag: *Diagnostic) Error!void`
//! - `pub fn write(t: *const Technology, w: *std.Io.Writer) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const root = @import("root.zig");
const Technology = root.Technology;
const Error = root.Error;
const Diagnostic = root.Diagnostic;
const lex = @import("lex.zig");
const Cursor = lex.Cursor;
const Token = lex.Token;
const rows = @import("rows.zig");

/// Reads an ICT text into `t` (empty), layers bottom-up. Errors as ITF's
/// (itf.zig `read`), and `Malformed` for two overlapping dielectrics.
pub fn read(arena: Allocator, text: []const u8, t: *Technology, diag: *Diagnostic) Error!void {
    assert(t.layerCount() == 0 and t.viaCount() == 0);
    if (lex.binaryAt(text)) |at| {
        diag.set(0, "byte 0x{x:0>2} at offset {d}: a compiled or encrypted ICT, which this reader does not take", .{ text[at], at });
        return error.Binary;
    }
    var c: Cursor = .{ .src = text, .comment = '#' };
    var ends: std.ArrayList([2][]const u8) = .empty;
    var steps: usize = 0;
    while (c.peek().tag != .end) : (steps += 1) {
        assert(steps <= text.len);
        const word = try expect(&c, .word, "a block", diag);
        const name = try expect(&c, .string, "a quoted name", diag);
        _ = try expect(&c, .open, "`{`", diag);
        const Block = enum { process, dielectric, conductor, via };
        const block = std.meta.stringToEnum(Block, word.text) orelse return unsupported(diag, word, "block");
        switch (block) {
            .process => {
                t.name = name.text;
                var keys: usize = 0;
                while (c.peek().tag != .close) : (keys += 1) {
                    assert(keys <= text.len);
                    const key = try expect(&c, .word, "a key", diag);
                    if (!eql(key.text, "temperature")) return unsupported(diag, key, "process key");
                    t.temperature_c = try number(&c, key.text, diag);
                }
            },
            .dielectric, .conductor => try layer(arena, &c, t, name, block == .dielectric, diag),
            .via => try ends.append(arena, try via(arena, &c, t, name, diag)),
        }
        _ = c.next();
    }
    try rows.sortBottomUp(arena, t);
    var top: f64 = 0.0;
    for (t.layer_kind.items, 0..) |kind, row| {
        if (kind != .dielectric) continue;
        if (t.bottom_um.items[row] < top) {
            diag.set(0, "dielectric {s} starts at {d} um, inside the dielectric below it", .{ t.layer_name.items[row], t.bottom_um.items[row] });
            return error.Malformed;
        }
        top = t.top(@intCast(row));
    }
    for (ends.items, 0..) |pair, v| {
        for (pair, [2]*u32{ &t.via_from.items[v], &t.via_to.items[v] }) |end, slot| {
            const row = t.find(end) orelse std.math.maxInt(u32);
            if (row == std.math.maxInt(u32) or t.layer_kind.items[row] != .conductor) {
                diag.set(0, "via {s} joins {s}, which no conductor block states", .{ t.via_name.items[v], end });
                return error.Malformed;
            }
            slot.* = row;
        }
        if (t.bottom_um.items[t.via_to.items[v]] < t.top(t.via_from.items[v])) {
            diag.set(0, "via {s}: top_layer {s} does not sit above bottom_layer {s}", .{ t.via_name.items[v], pair[1], pair[0] });
            return error.Malformed;
        }
    }
}

/// Writes `t` as ICT text `read` reads back to the same rows, layers
/// bottom-up, then the vias. Tables have no ICT form here and are left out.
pub fn write(t: *const Technology, w: *std.Io.Writer) std.Io.Writer.Error!void {
    if (t.name.len != 0 or !std.math.isNan(t.temperature_c)) {
        try w.print("process \"{s}\" {{", .{t.name});
        if (!std.math.isNan(t.temperature_c)) try w.print(" temperature {d}", .{t.temperature_c});
        try w.writeAll(" }\n");
    }
    for (0..t.layerCount()) |row| {
        const name = t.layer_name.items[row];
        if (t.layer_kind.items[row] == .dielectric) {
            try w.print("dielectric \"{s}\" {{ height {d} thickness {d} dielectric_constant {d} }}\n", .{ name, t.bottom_um.items[row], t.thickness_um.items[row], t.er.items[row] });
            continue;
        }
        try w.print("conductor \"{s}\" {{ height {d} thickness {d}", .{ name, t.bottom_um.items[row], t.thickness_um.items[row] });
        for ([_]f64{ t.wmin_um.items[row], t.smin_um.items[row], t.rpsq_ohm.items[row], t.rho_ohm_um.items[row] }, [_][]const u8{ "min_width", "min_spacing", "sheet_resistance", "resistivity" }) |v, key| {
            if (!std.math.isNan(v)) try w.print(" {s} {d}", .{ key, v });
        }
        try w.writeAll(" }\n");
    }
    for (0..t.viaCount()) |v| {
        try w.print("via \"{s}\" {{ bottom_layer \"{s}\" top_layer \"{s}\" resistance {d}", .{ t.via_name.items[v], t.layer_name.items[t.via_from.items[v]], t.layer_name.items[t.via_to.items[v]], t.via_rpv_ohm.items[v] });
        if (!std.math.isNan(t.via_area_um2.items[v])) try w.print(" area {d}", .{t.via_area_um2.items[v]});
        try w.writeAll(" }\n");
    }
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn expect(c: *Cursor, tag: lex.Tag, what: []const u8, diag: *Diagnostic) Error!Token {
    const tok = c.next();
    if (tok.tag == tag) return tok;
    diag.set(tok.line, "expected {s}, found `{s}`", .{ what, if (tok.tag == .end) "end of file" else tok.text });
    return error.Malformed;
}

fn unsupported(diag: *Diagnostic, tok: Token, what: []const u8) Error {
    diag.set(tok.line, "ICT {s} `{s}` is not in the subset this reader takes", .{ what, tok.text });
    return error.Unsupported;
}

fn number(c: *Cursor, key: []const u8, diag: *Diagnostic) Error!f64 {
    const tok = try expect(c, .word, "a number", diag);
    return rows.number(tok.text) orelse {
        diag.set(tok.line, "{s} {s}: not a finite number", .{ key, tok.text });
        return error.Malformed;
    };
}

/// A `dielectric` or `conductor` block's keys, up to its `}`.
fn layer(arena: Allocator, c: *Cursor, t: *Technology, name: Token, dielectric: bool, diag: *Diagnostic) Error!void {
    if (t.find(name.text) != null) {
        diag.set(name.line, "layer {s} is stated twice", .{name.text});
        return error.Malformed;
    }
    const row = try rows.pushLayer(arena, t, name.text, if (dielectric) .dielectric else .conductor);
    const Key = struct { name: []const u8, col: *std.ArrayList(f64), zero: bool = false };
    const dielectric_keys = [_]Key{ .{ .name = "height", .col = &t.bottom_um, .zero = true }, .{ .name = "thickness", .col = &t.thickness_um }, .{ .name = "dielectric_constant", .col = &t.er } };
    const conductor_keys = [_]Key{
        .{ .name = "height", .col = &t.bottom_um, .zero = true },  .{ .name = "thickness", .col = &t.thickness_um },
        .{ .name = "min_width", .col = &t.wmin_um, .zero = true }, .{ .name = "min_spacing", .col = &t.smin_um, .zero = true },
        .{ .name = "sheet_resistance", .col = &t.rpsq_ohm },       .{ .name = "resistivity", .col = &t.rho_ohm_um },
    };
    const keys: []const Key = if (dielectric) &dielectric_keys else &conductor_keys;
    var steps: usize = 0;
    while (c.peek().tag != .close) : (steps += 1) {
        assert(steps <= keys.len);
        const key = try expect(c, .word, "a key", diag);
        const k = for (keys) |k| {
            if (eql(k.name, key.text)) break k;
        } else return unsupported(diag, key, if (dielectric) "dielectric key" else "conductor key");
        const slot = &k.col.items[row];
        if (!std.math.isNan(slot.*)) {
            diag.set(key.line, "{s} is stated twice in {s}", .{ key.text, name.text });
            return error.Malformed;
        }
        const v = try number(c, key.text, diag);
        if (!(v > 0.0 or (k.zero and v == 0.0))) {
            diag.set(key.line, "{s} {d}: must be {s}", .{ key.text, v, if (k.zero) "zero or more" else "positive" });
            return error.Malformed;
        }
        slot.* = v;
    }
    const required: []const Key = if (dielectric) &dielectric_keys else conductor_keys[0..2];
    for (required) |k| if (std.math.isNan(k.col.items[row])) {
        diag.set(name.line, "{s} {s} has no {s}", .{ if (dielectric) "dielectric" else "conductor", name.text, k.name });
        return error.Malformed;
    };
    if (!dielectric and std.math.isNan(t.rpsq_ohm.items[row]) == std.math.isNan(t.rho_ohm_um.items[row])) {
        diag.set(name.line, "conductor {s} states one of sheet_resistance and resistivity, not both or neither", .{name.text});
        return error.Malformed;
    }
}

/// A `via` block's keys, up to its `}`; returns its bottom and top layer
/// names.
fn via(arena: Allocator, c: *Cursor, t: *Technology, name: Token, diag: *Diagnostic) Error![2][]const u8 {
    for (t.via_name.items) |n| if (eql(n, name.text)) {
        diag.set(name.line, "via {s} is stated twice", .{name.text});
        return error.Malformed;
    };
    const row = try rows.pushVia(arena, t, name.text);
    var ends: [2]?[]const u8 = .{ null, null };
    var steps: usize = 0;
    while (c.peek().tag != .close) : (steps += 1) {
        assert(steps <= 4);
        const key = try expect(c, .word, "a key", diag);
        const end: ?usize = if (eql(key.text, "bottom_layer")) 0 else if (eql(key.text, "top_layer")) 1 else null;
        const twice = if (end) |e| ends[e] != null else if (eql(key.text, "resistance")) !std.math.isNan(t.via_rpv_ohm.items[row]) else if (eql(key.text, "area")) !std.math.isNan(t.via_area_um2.items[row]) else return unsupported(diag, key, "via key");
        if (twice) {
            diag.set(key.line, "{s} is stated twice in {s}", .{ key.text, name.text });
            return error.Malformed;
        }
        if (end) |e| {
            ends[e] = (try expect(c, .string, "a quoted conductor name", diag)).text;
            continue;
        }
        const v = try number(c, key.text, diag);
        if (!(v > 0.0)) {
            diag.set(key.line, "{s} {d}: must be positive", .{ key.text, v });
            return error.Malformed;
        }
        (if (eql(key.text, "resistance")) &t.via_rpv_ohm.items[row] else &t.via_area_um2.items[row]).* = v;
    }
    if (ends[0] == null or ends[1] == null or std.math.isNan(t.via_rpv_ohm.items[row])) {
        diag.set(name.line, "via {s} states bottom_layer, top_layer and resistance", .{name.text});
        return error.Malformed;
    }
    return .{ ends[0].?, ends[1].? };
}

// ---- tests ----

test "an ICT stack reads to its own numbers and survives a round trip" {
    // Oracle: the file's numbers, then round trip: `write` then `read`
    // gives the same rows and writing again the same text.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\# values made up for the test
        \\process "demo" { temperature 25 }
        \\conductor "M1" { height 0.3 thickness 0.2 min_width 0.09 sheet_resistance 0.08 }
        \\dielectric "IMD" { height 0.3 thickness 0.6 dielectric_constant 4.2 }
        \\dielectric "FOX" { height 0 thickness 0.3 dielectric_constant 3.9 }
        \\conductor "M2" { height 0.9 thickness 0.35 resistivity 0.021 }
        \\via "V1" { bottom_layer "M1" top_layer "M2" resistance 2.5 area 0.01 }
        \\
    ;
    var a: Technology = .{};
    var diag: Diagnostic = .{};
    try read(arena, text, &a, &diag);
    try std.testing.expectEqualStrings("demo", a.name);
    const want = [_]struct { []const u8, f64 }{ .{ "M1", 0.3 }, .{ "IMD", 0.3 }, .{ "FOX", 0 }, .{ "M2", 0.9 } };
    // Bottom-up, a tie in file order: FOX, M1, IMD, M2.
    for ([_]u32{ 1, 2, 0, 3 }, want) |row, w| {
        try std.testing.expectEqualStrings(w[0], a.layer_name.items[row]);
        try std.testing.expectEqual(w[1], a.bottom_um.items[row]);
    }
    try std.testing.expectEqual(0.08, a.rpsq_ohm.items[1]);
    try std.testing.expectEqual(@as(u32, 1), a.via_from.items[0]);
    try std.testing.expectEqual(@as(u32, 3), a.via_to.items[0]);
    var out: std.Io.Writer.Allocating = .init(arena);
    try write(&a, &out.writer);
    var b: Technology = .{};
    try read(arena, out.written(), &b, &diag);
    inline for (.{ "bottom_um", "thickness_um", "er", "rpsq_ohm", "rho_ohm_um", "wmin_um", "via_rpv_ohm", "via_area_um2" }) |field| {
        for (@field(a, field).items, @field(b, field).items) |x, y| try std.testing.expect(x == y or (std.math.isNan(x) and std.math.isNan(y)));
    }
    var again: std.Io.Writer.Allocating = .init(arena);
    try write(&b, &again.writer);
    try std.testing.expectEqualStrings(out.written(), again.written());
}

test "ICT outside the subset or overlapping is refused by name" {
    // Oracle: spec example: each planted fault is refused, the construct named.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const cases = [_]struct { []const u8, Error, []const u8 }{
        .{ "conductor \"M\" { height 0 thickness 1 sheet_resistance 1 width_spacing_table 1 }", error.Unsupported, "width_spacing_table" },
        .{ "layer \"M\" { }", error.Unsupported, "layer" },
        .{ "dielectric \"A\" { height 0 thickness 1 dielectric_constant 4 } dielectric \"B\" { height 0.5 thickness 1 dielectric_constant 4 }", error.Malformed, "inside the dielectric" },
        .{ "conductor \"M\" { height 0 thickness 1 }", error.Malformed, "sheet_resistance and resistivity" },
        .{ "\x80", error.Binary, "compiled or encrypted" },
    };
    for (cases) |case| {
        var t: Technology = .{};
        var diag: Diagnostic = .{};
        try std.testing.expectError(case[1], read(arena_state.allocator(), case[0], &t, &diag));
        if (std.mem.find(u8, diag.text(), case[2]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], diag.text() });
            return error.TestUnexpectedResult;
        }
    }
}
