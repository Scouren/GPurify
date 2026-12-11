//! `layermap "file"` (F03): a deck taking its drawn layers from a layer
//! map reads as the deck with those layers written inline, whichever of
//! the three file kinds holds them, and every refusal carries its code,
//! file, line, column and span.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const DeckFile = deck.DeckFile;
const Code = deck.Code;
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// The rules every variant checks, after its layers.
const rules =
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1, met1_pin) >= 140nm
    \\rule p.w width(poly) >= 150nm
    \\rule v.w width(via) >= 150nm
    \\
;

/// The layers written inline, in the order each map gives them.
const inline_layers =
    \\grid 5nm
    \\layer met1 = gds(68, 20)
    \\layer met1_pin = gds(68, 16)
    \\layer poly = gds(66, 20)
    \\layer via = gds(70, 0)
    \\
;

/// A plain table: `pin` is not `drawing`, so its row is `met1_pin`.
const table =
    \\# name purpose layer datatype
    \\met1 drawing 68 20
    \\met1 pin     68 16
    \\poly drawing 66 20
    \\via  drawing 70 0
    \\
;

/// A KLayout layer properties file: `poly` named by its source.
const lyp =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<layer-properties>
    \\ <properties>
    \\  <name>met1</name>
    \\  <source>68/20@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name>met1_pin</name>
    \\  <source>68/16@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name/>
    \\  <source>poly 66/20@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name>via</name>
    \\  <source>70/0@1</source>
    \\ </properties>
    \\</layer-properties>
    \\
;

/// A KLayout technology: two rows in its GDS map, the rest (and one
/// repeat) in the properties file it names, beside it.
const lyt =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<technology>
    \\ <name>demo</name>
    \\ <layer-properties_file>props.lyp</layer-properties_file>
    \\ <reader-options>
    \\  <common>
    \\   <layer-map>layer_map('68/20 : met1';'68/16 : met1_pin')</layer-map>
    \\  </common>
    \\ </reader-options>
    \\</technology>
    \\
;

const props_lyp =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<layer-properties>
    \\ <properties>
    \\  <name>met1</name>
    \\  <source>68/20@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name>poly</name>
    \\  <source>66/20@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name>via</name>
    \\  <source>70/0@1</source>
    \\ </properties>
    \\</layer-properties>
    \\
;

/// Every map file, as a run's directory holds them.
const maps = [_]DeckFile{
    .{ .name = "maps/tech.map", .text = table },
    .{ .name = "maps/tech.lyp", .text = lyp },
    .{ .name = "maps/tech.lyt", .text = lyt },
    .{ .name = "maps/props.lyp", .text = props_lyp },
};

/// What a parse over files gave: the deck or the diagnostics.
const Read = struct { deck: ?deck.Deck, diag: deck.Diag };

// ---- private ----

/// The files `top` reads, gathered with the request loop a caller runs
/// (`Files`), each looked up in `disk` then `maps`; a name in neither
/// cannot be read.
fn gather(a: std.mem.Allocator, top: DeckFile, disk: []const DeckFile) ![]const DeckFile {
    var files = try deck.Files.init(a, top.name, top.text.?);
    var steps: usize = 0;
    while (try files.next(a)) |path| : (steps += 1) {
        try testing.expect(steps < deck.include.max_files);
        const text = for (disk) |f| {
            if (std.mem.eql(u8, f.name, path)) break f.text;
        } else for (maps) |f| {
            if (std.mem.eql(u8, f.name, path)) break f.text;
        } else null;
        try files.provide(a, path, text);
    }
    return files.list.items;
}

fn readFiles(a: std.mem.Allocator, strings: *geom.StrTable, top: DeckFile, disk: []const DeckFile) !Read {
    var diag: deck.Diag = .{};
    const d = deck.parseDeckFiles(a, gpa, try gather(a, top, disk), try .init(1000), strings, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{ .deck = null, .diag = diag };
    };
    return .{ .deck = d, .diag = diag };
}

/// `top` (with `disk` beside it) is refused with `code` in `file` ("" the
/// deck file) at line `line`, column `col`, spanning `len` bytes from
/// byte `start`, the message holding `says`; each number worked by hand.
fn coded(top: DeckFile, disk: []const DeckFile, code: Code, file: []const u8, line: u32, col: u32, start: u32, len: u32, says: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const r = try readFiles(arena.allocator(), &strings, top, disk);
    for (r.diag.diagnostics) |d| if (d.code == code) {
        if (std.mem.eql(u8, d.file, file) and d.line == line and d.col == col and d.start == start and d.end == start + len and std.mem.indexOf(u8, d.message, says) != null) return;
        std.debug.print("{t} in `{s}` {d}:{d} at {d}..{d}: {s}\n", .{ code, d.file, d.line, d.col, d.start, d.end, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t}, got:\n", .{code});
    for (r.diag.diagnostics) |d| std.debug.print("  {t} {s}:{d}:{d}: {s}\n", .{ d.code, d.file, d.line, d.col, d.message });
    return error.TestUnexpectedResult;
}

test "layers from each kind of map compile to the inline deck's tables" {
    // Oracle: metamorphic relation, as the include test: the deck with its
    // layers written inline is the reference; the same deck taking them
    // from a table, a .lyp, or a .lyt and the .lyp it names (each from a
    // deck in another directory, the path relative to it) compiles to
    // equal tables, table by table, in equal string tables.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    var diag: deck.Diag = .{};
    const reference = try deck.parseDeck(a, gpa, inline_layers ++ rules, try .init(1000), &s1, &diag);
    const kinds = [_]struct { []const u8, []const []const u8 }{
        .{ "../maps/tech.map", &.{"maps/tech.map"} },
        .{ "../maps/tech.lyp", &.{"maps/tech.lyp"} },
        .{ "../maps/./tech.lyt", &.{ "maps/tech.lyt", "maps/props.lyp" } },
    };
    for (kinds) |kind| {
        var s2: geom.StrTable = .empty;
        defer s2.deinit(gpa);
        const top: DeckFile = .{ .name = "decks/top.deck", .text = try std.fmt.allocPrint(a, "grid 5nm\nlayermap \"{s}\"\n{s}", .{ kind[0], rules }) };
        const r = try readFiles(a, &s2, top, &.{});
        if (r.deck == null) for (r.diag.diagnostics) |d| std.debug.print("{s}: {s}:{d}:{d}: {s}\n", .{ kind[0], d.file, d.line, d.col, d.message });
        var mapped = r.deck orelse return error.TestUnexpectedResult;
        try @import("fixture.zig").expectStrings(kind[1], mapped.layermaps);
        try testing.expectEqual(0, reference.layermaps.len);
        mapped.layermaps = &.{};
        try testing.expect(same(reference, mapped));
        try testing.expectEqualStrings(s1.bytes.items, s2.bytes.items);
        try testing.expectEqualSlices(u32, s1.ends.items, s2.ends.items);
    }
}

test "a layer line that agrees with a map adds nothing" {
    // Oracle: spec example (docs/src/reference/deck/layermap.md): `met1`
    // declared inline on the pair the map gives it, before and after the
    // map line, leaves the four layers of the map alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const top: DeckFile = .{ .name = "top.deck", .text = "grid 5nm\nlayer met1 = gds(68, 20)\nlayermap \"maps/tech.lyp\"\nlayer via = gds(70, 0)\n" ++ rules };
    const r = try readFiles(a, &strings, top, &.{});
    const d = r.deck orelse return error.TestUnexpectedResult;
    try testing.expectEqual(4, d.layers.derived_start);
}

test "each layermap diagnostic carries its code, file, line, column and span" {
    // Oracle: offsets, lines and columns counted by hand in each text; the
    // codes from the catalogue (diagnostic.zig `Code`) and the spans
    // docs/src/reference/deck/layermap.md names.
    const head = "grid 5nm\n"; // 9 bytes: line 2 starts at byte 9
    // The file is missing: the quoted name, line 2 column 10.
    try coded(.{ .name = "top.deck", .text = head ++ "layermap \"nope.lyp\"\n" }, &.{}, .E3501, "", 2, 10, 18, 10, "cannot read the layer map nope.lyp");
    // Not a map this reader takes: a wildcard leaf on the bad file's line 3.
    const bad: DeckFile = .{ .name = "bad.lyp", .text = "<layer-properties>\n <properties>\n  <source>*/0@1</source>\n </properties>\n</layer-properties>\n" };
    try coded(.{ .name = "top.deck", .text = head ++ "layermap \"bad.lyp\"\n" }, &.{bad}, .E3501, "", 2, 10, 18, 9, "bad.lyp line 2");
    // A layer line after the map gives met1 another pair: its name, line 3.
    try coded(.{ .name = "top.deck", .text = head ++ "layermap \"maps/tech.lyp\"\nlayer met1 = gds(68, 21)\n" }, &.{}, .E3502, "", 3, 7, 40, 4, "the layer map gives met1 = 68/20 (line 3)");
    // A layer line before the map gives poly's pair to another name.
    try coded(.{ .name = "top.deck", .text = head ++ "layer p1 = gds(66, 20)\nlayermap \"maps/tech.lyp\"\n" }, &.{}, .E3502, "", 3, 10, 41, 15, "maps/tech.lyp line 11 gives poly = 66/20, but the deck declares p1 = gds(66, 20)");
    // Two maps give met1 two pairs, in an included file: its line 1.
    const other: DeckFile = .{ .name = "maps/other.map", .text = "met1 drawing 68 21\n" };
    const part: DeckFile = .{ .name = "part.deck", .text = "layermap \"maps/other.map\"\n" };
    try coded(.{ .name = "top.deck", .text = head ++ "layermap \"maps/tech.lyp\"\ninclude \"part.deck\"\n" }, &.{ other, part }, .E3502, "part.deck", 1, 10, 9, 16, "maps/other.map line 1");
    // A rule names a layer no map or line declares.
    try coded(.{ .name = "top.deck", .text = head ++ "layermap \"maps/tech.map\"\nrule m9.w width(met9) >= 1um\n" }, &.{}, .E3503, "", 3, 17, 50, 4, "`met9` is neither declared nor in the layer map maps/tech.map");
    // No quotes.
    try coded(.{ .name = "top.deck", .text = head ++ "layermap tech.lyp\n" }, &.{}, .E3504, "", 2, 1, 9, 17, "one file name in quotes");
}

test "a deck with a pattern, a recipe and a layermap prints and reads back to the same tables" {
    // Oracle: law (round trip): the deck read from its files (the map
    // beside it) prints to a text that compiles to the same tables, the
    // list of map files aside (the printed deck writes the map's layers
    // inline), and that text prints to itself. The deck is on the layout's
    // 1 nm grid, the grid the printer writes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const statements =
        \\recipe metal { m1.* }
        \\pattern ggnmos(pad, ground) [mos "*nfet*" (ground, ground, pad) w >= 20um]
        \\recipe rest { p.w v.? }
        \\
    ;
    const top: DeckFile = .{ .name = "top.deck", .text = "grid 1nm\nlayermap \"maps/tech.lyp\"\n" ++ rules ++ statements };
    const files = try gather(a, top, &.{});
    var diag: deck.Diag = .{};
    var why: []const u8 = "";
    const src = try deck.parseSourceFiles(a, gpa, files, try .init(1000), &diag);
    const printed = try deck.print(a, &src, try .init(1000), &why);
    for ([_][]const u8{ "recipe metal { m1.* }\n", "pattern ggnmos(pad, ground) [", "layer via = gds(70, 0)\n" }) |line| {
        if (std.mem.indexOf(u8, printed, line) == null) {
            std.debug.print("`{s}` not in:\n{s}\n", .{ line, printed });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqualStrings(printed, try deck.print(a, &try deck.parseSource(a, gpa, printed, try .init(1000), &diag), try .init(1000), &why));
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    var s2: geom.StrTable = .empty;
    defer s2.deinit(gpa);
    var read = try deck.parseDeckFiles(a, gpa, files, try .init(1000), &s1, &diag);
    const again = try deck.parseDeck(a, gpa, printed, try .init(1000), &s2, &diag);
    // Not vacuous: both recipes, the pattern and the map's layers are there.
    try testing.expectEqual(2, read.recipes.len());
    try testing.expectEqual(1, read.patterns.count());
    try @import("fixture.zig").expectStrings(&.{"maps/tech.lyp"}, read.layermaps);
    try testing.expectEqual(0, again.layermaps.len);
    read.layermaps = &.{};
    inline for (@typeInfo(deck.Deck).@"struct".field_names) |name| if (!same(@field(read, name), @field(again, name))) {
        std.debug.print("the table `{s}` differs after the round trip:\n{s}\n", .{ name, printed });
        return error.TestUnexpectedResult;
    };
    try testing.expectEqualStrings(s1.bytes.items, s2.bytes.items);
    try testing.expectEqualSlices(u32, s1.ends.items, s2.ends.items);
}
