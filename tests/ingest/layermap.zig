//! GDS layer-map files (catalog F03): KLayout `.lyp` and `.lyt` files as
//! KLayout 0.30.12 writes them (`LayoutView.save_layer_props`,
//! `Technology.save`, styling elements trimmed), a plain text map, and the
//! check of a deck's declarations against a map.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const lm = ingest.layermap;

/// Written by KLayout 0.30.12: two named layers, one named by its source,
/// a group whose member is a layer of its own.
pub const lyp =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<layer-properties>
    \\ <properties>
    \\  <visible>true</visible>
    \\  <name>met1.drawing</name>
    \\  <source>68/20@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name>met1.pin</name>
    \\  <source>68/16@1</source>
    \\ </properties>
    \\ <properties>
    \\  <name/>
    \\  <source>poly 66/20@1</source>
    \\ </properties>
    \\ <!-- a group: its own source is a wildcard -->
    \\ <properties>
    \\  <name>grp</name>
    \\  <source>*/*@*</source>
    \\  <group-members>
    \\   <name>via</name>
    \\   <source>70/0@1</source>
    \\  </group-members>
    \\ </properties>
    \\ <name/>
    \\</layer-properties>
    \\
;

/// Written by KLayout 0.30.12 (`Technology.save`), the LEF/DEF and other
/// readers' options trimmed.
pub const lyt =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<technology>
    \\ <name>demo</name>
    \\ <layer-properties_file>out.lyp</layer-properties_file>
    \\ <reader-options>
    \\  <common>
    \\   <create-other-layers>false</create-other-layers>
    \\   <layer-map>layer_map('68/20 : met1.drawing (68/20)';'66/20 : poly')</layer-map>
    \\  </common>
    \\  <lefdef>
    \\   <layer-map>layer_map('1/0 : other')</layer-map>
    \\  </lefdef>
    \\ </reader-options>
    \\</technology>
    \\
;

// ---- private ----

/// The rows as `name layer/datatype` lines.
fn rows(a: std.mem.Allocator, map: *const lm.Map) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (map.name.items, map.layer.items, map.datatype.items) |n, l, d| try out.print(a, "{s} {d}/{d}\n", .{ n, l, d });
    return out.items;
}

test "a .lyp names each leaf by its name, else its source's name" {
    // Oracle: KLayout 0.30.12 reading this file (`load_layer_props`, each
    // leaf node's `name`, `source_name`, `source_layer`, `source_datatype`)
    // gave met1.drawing 68/20, met1.pin 68/16, poly (source name) 66/20 and
    // via 70/0, the group's wildcard being no layer. A row's line is its
    // element's opening tag (line 3).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var map: lm.Map = .{};
    var diag: lm.Diagnostic = .{};
    try lm.readInto(a, lyp, .lyp, &map, &diag);
    try testing.expectEqualStrings("met1.drawing 68/20\nmet1.pin 68/16\npoly 66/20\nvia 70/0\n", try rows(a, &map));
    try testing.expectEqual(3, map.line.items[0]);
    try testing.expectEqual(null, map.properties_file);
}

test "a .lyt's GDS layer map and its properties file read as one map" {
    // Oracle: KLayout 0.30.12 loading this technology maps 68/20 to
    // met1.drawing and 66/20 to poly (`LayerMap.mapping`), and names
    // out.lyp; the LEF/DEF reader's map is not the GDS reader's. Read with
    // the .lyp, the entry both give (met1.drawing 68/20) is one row.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var map: lm.Map = .{};
    var diag: lm.Diagnostic = .{};
    try lm.readInto(a, lyt, .lyt, &map, &diag);
    try testing.expectEqualStrings("met1.drawing 68/20\npoly 66/20\n", try rows(a, &map));
    try testing.expectEqualStrings("out.lyp", map.properties_file.?);
    try lm.readInto(a, lyp, .lyp, &map, &diag);
    try testing.expectEqualStrings("met1.drawing 68/20\npoly 66/20\nmet1.pin 68/16\nvia 70/0\n", try rows(a, &map));
    try testing.expectEqual(.lyt, lm.formatOf("tech/sky130.LYT"));
    try testing.expectEqual(.text, lm.formatOf("sky130.layermap"));
}

test "what a layer map cannot say for one GDS pair is refused" {
    // Oracle: each refusal stated by construction, with its code and line: a
    // wildcard leaf, a datatype range, a second layout (`@2`), a
    // transformation, a name-only source, an unnamed layer, a layer_map
    // entry mapping to another pair, a pair named twice, an unclosed element
    // and an undefined entity.
    const cases = [_]struct { lm.Format, []const u8, lm.Error, u32 }{
        .{ .lyp, "<layer-properties>\n<properties><name>a</name><source>*/0@1</source></properties>\n</layer-properties>", error.Unsupported, 2 },
        .{ .lyp, "<layer-properties><properties><name>a</name><source>1/0-5</source></properties></layer-properties>", error.Unsupported, 1 },
        .{ .lyp, "<layer-properties><properties><name>a</name><source>1/0@2</source></properties></layer-properties>", error.Unsupported, 1 },
        .{ .lyp, "<layer-properties><properties><name>a</name><source>1/0@1 (r90)</source></properties></layer-properties>", error.Unsupported, 1 },
        .{ .lyp, "<layer-properties><properties><name>a</name><source>METAL1</source></properties></layer-properties>", error.Unsupported, 1 },
        .{ .lyp, "<layer-properties>\n\n<properties><name/><source>1/0</source></properties></layer-properties>", error.Unexpected, 3 },
        .{ .lyt, "<technology><reader-options><common><layer-map>layer_map('1/0 : a (2/0)')</layer-map></common></reader-options></technology>", error.Unsupported, 1 },
        .{ .lyp, "<layer-properties><properties><name>a</name><source>1/0</source></properties>\n<properties><name>b</name><source>1/0</source></properties></layer-properties>", error.Redefined, 2 },
        .{ .lyp, "<layer-properties>\n<properties>", error.Unexpected, 2 },
        .{ .lyp, "<layer-properties><properties><name>a&nbsp;</name><source>1/0</source></properties></layer-properties>", error.Unsupported, 1 },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (cases) |c| {
        var map: lm.Map = .{};
        var diag: lm.Diagnostic = .{};
        const got = lm.readInto(arena.allocator(), c[1], c[0], &map, &diag);
        if (got) |_| {
            std.debug.print("read: {s}\n", .{c[1]});
            return error.TestUnexpectedResult;
        } else |err| if (err != c[2] or diag.line != c[3]) {
            std.debug.print("{s}: {} line {d} ({s})\n", .{ c[1], err, diag.line, diag.text() });
            return error.TestUnexpectedResult;
        }
    }
}

test "an entity in a name is decoded" {
    // Oracle: XML 1.0 §4.6, the predefined entities: `a&amp;b` is `a&b`.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var map: lm.Map = .{};
    var diag: lm.Diagnostic = .{};
    try lm.readInto(arena.allocator(), "<layer-properties><properties><name>a&amp;b&lt;</name><source>1/0</source></properties></layer-properties>", .lyp, &map, &diag);
    try testing.expectEqualStrings("a&b<", map.name.items[0]);
}

test "a deck that names a map's pair otherwise conflicts" {
    // Oracle: by construction against the text map `met1 drawing 68 20`,
    // `met1 pin 68 16`: the deck agreeing on both passes, a deck layer of
    // the map's name on another pair conflicts, and a deck layer on the
    // map's pair under another name conflicts, each naming the map's line.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var map: lm.Map = .{};
    var diag: lm.Diagnostic = .{};
    try lm.readInto(arena.allocator(), "met1 drawing 68 20\nmet1 pin 68 16\n", .text, &map, &diag);
    try lm.checkDeck(&map, &.{ "met1", "met1_pin", "poly" }, &.{ .{ 68, 20 }, .{ 68, 16 }, .{ 66, 20 } }, &diag);
    try testing.expectError(error.Conflict, lm.checkDeck(&map, &.{"met1_pin"}, &.{.{ 68, 5 }}, &diag));
    try testing.expectEqual(2, diag.line);
    try testing.expectError(error.Conflict, lm.checkDeck(&map, &.{"metal1"}, &.{.{ 68, 20 }}, &diag));
    try testing.expectEqual(1, diag.line);
    try testing.expectEqualStrings("deck metal1 = gds(68, 20), map met1 = 68/20", diag.text());
}
