//! A layout the deck does not fully know, end to end (gap F30): a layer the
//! deck neither declares nor ignores refuses it, naming every such layer
//! and the lines that accept them, and an `unwritten` line of the deck
//! refuses a run over the layer it names instead of reading as clean.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer fuse_mk = gds(2, 0)
    \\layer sram_mk = gds(3, 0)
    \\rule m1.w width(met1) >= 40nm
    \\
;
const lines =
    \\unwritten fuse.rules [fuse_mk, sram_mk] rules ["EF.01", "EF.02"]
    \\unwritten fuse.devices fuse_mk devices ["efuse"]
    \\
;
const wire = .{ 1, 0, .{ 0, 0, 100, 100 } };
const fuse = .{ 2, 0, .{ 0, 0, 50, 50 } };

// ---- private ----

/// One library of `cells` as `name` in `dir`.
fn write(arena: Allocator, dir: std.Io.Dir, name: []const u8, cells: []const gds.Structure) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = bytes.items });
}

fn has(text: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, text, part) != null) return;
    std.debug.print("no `{s}` in:\n{s}\n", .{ part, text });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "a layout on unknown layers is refused naming every layer, a cell, and the lines that accept them" {
    // Oracle: the layout written here: 63/63 holds one shape in LEAF, 9/1
    // one in LEAF and two in TOP, so the message names both pairs in order
    // with those counts; with its own `ignore` lines added, the deck runs
    // the layout clean.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, "t.gds", &.{
        .{ .name = "LEAF", .rects = &.{ wire, .{ 63, 63, .{ 0, 0, 10, 10 } }, .{ 9, 1, .{ 0, 0, 10, 10 } } } },
        .{ .name = "TOP", .rects = &.{ .{ 9, 1, .{ 500, 0, 510, 10 } }, .{ 9, 1, .{ 600, 0, 610, 10 } } }, .refs = &.{.{ .cell = "LEAF", .at = .{ 0, 0 } }} },
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck });
    const got = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(1, got[0]);
    try testing.expectEqualStrings("", got[1]);
    try testing.expectEqualStrings(
        \\error: layout t.gds draws on 2 GDS layers the deck neither declares nor ignores
        \\  gds(9, 1): 3 shapes and 0 texts, in cell LEAF and 1 more
        \\  gds(63, 63): 1 shapes and 0 texts, in cell LEAF
        \\No rule of the deck reads them. Declare each layer that carries a rule or a device; to drop one that carries neither, add to the deck:
        \\  ignore gds(9, 1)
        \\  ignore gds(63, 63)
        \\
    , got[2]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck ++ "ignore gds(9, 1)\nignore gds(63, 63)\n" });
    const accepted = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(0, accepted[0]);
}

test "a lower cell's text on an unknown layer is named only where its texts are read" {
    // Oracle: docs/src/reference/deck/layout.md, `layout text_depth`: under
    // `top` a lower cell's text is not placed, so it refuses nothing, and
    // the message leaves its layer out; `all` places it, and names it. The
    // `ignore` lines the `top` message prints are enough for the run.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, "t.gds", &.{
        .{ .name = "LEAF", .rects = &.{ wire, .{ 63, 63, .{ 0, 0, 10, 10 } } }, .texts = &.{.{ 70, 0, 5, 5, "low" }} },
        .{ .name = "TOP", .refs = &.{.{ .cell = "LEAF", .at = .{ 0, 0 } }}, .texts = &.{.{ 64, 0, 5, 5, "high" }} },
    });
    const top = deck ++ "layout text_depth top\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.deck", .data = top });
    const got = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "top.deck" });
    try testing.expectEqual(1, got[0]);
    try testing.expectEqualStrings(
        \\error: layout t.gds draws on 2 GDS layers the deck neither declares nor ignores
        \\  gds(63, 63): 1 shapes and 0 texts, in cell LEAF
        \\  gds(64, 0): 0 shapes and 1 texts, in cell TOP
        \\No rule of the deck reads them. Declare each layer that carries a rule or a device; to drop one that carries neither, add to the deck:
        \\  ignore gds(63, 63)
        \\  ignore gds(64, 0)
        \\
    , got[2]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.deck", .data = top ++ "ignore gds(63, 63)\nignore gds(64, 0)\n" });
    try testing.expectEqual(0, (try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "top.deck" }))[0]);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "all.deck", .data = deck ++ "layout text_depth all\n" });
    const all = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "all.deck" });
    try testing.expectEqual(1, all[0]);
    try has(all[2], "draws on 3 GDS layers");
    try has(all[2], "\n  gds(70, 0): 0 shapes and 1 texts, in cell LEAF\n");
}

test "an unwritten line of devices on a part of a marker refuses the run only for that part" {
    // Oracle: the line's words: the fuses that touch met1 are known, so a
    // layout whose one fuse does so has none the deck leaves out, and one
    // apart from met1 has.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const apart = .{ 2, 0, .{ 500, 0, 550, 50 } };
    try write(arena, tmp.dir, "known.gds", &.{.{ .name = "TOP", .rects = &.{ wire, fuse } }});
    try write(arena, tmp.dir, "other.gds", &.{.{ .name = "TOP", .rects = &.{ wire, fuse, apart } }});
    const part = deck ++ "layer fuse_other = fuse_mk.not_interacting(met1)\nunwritten fuse.devices fuse_other devices [\"efuse\"]\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = part });
    const known = try runIn(arena, tmp.dir, &.{ "erc", "known.gds", "--deck", "t.deck" });
    try testing.expect(std.mem.find(u8, known[1], "fuse.devices") == null);
    const other = try runIn(arena, tmp.dir, &.{ "erc", "other.gds", "--deck", "t.deck" });
    const refused = "  fuse.devices: refused (the layout draws fuse_other, and the deck recognises none of efuse)";
    try has(other[1], refused);
    // Asked cell by cell, the run is flat, says why, and answers the same.
    const cells = try runIn(arena, tmp.dir, &.{ "erc", "known.gds", "--deck", "t.deck", "--hierarchy", "hierarchical" });
    try testing.expect(std.mem.find(u8, cells[1], "fuse.devices") == null);
    try has(cells[2], "names a derived layer, which only the flat layout holds");
    try has((try runIn(arena, tmp.dir, &.{ "erc", "other.gds", "--deck", "t.deck", "--hierarchy", "hierarchical" }))[1], refused);
}

test "a drawn layer of an unwritten line refuses the run by the names it lists, and an empty one adds nothing" {
    // Oracle: docs/src/reference/deck/layers.md. A deck with the lines and
    // one without them report the same bytes on a layout drawing neither
    // marker. With fuse_mk drawn inside a placed cell, DRC reports
    // fuse.rules refused with both rule names and exits 1, flat and
    // hierarchical alike, ERC reports fuse.devices, and `--skip-rule` takes
    // the line out and the run passes again.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, "plain.gds", &.{.{ .name = "TOP", .rects = &.{wire} }});
    try write(arena, tmp.dir, "fuse.gds", &.{ .{ .name = "LEAF", .rects = &.{ wire, fuse } }, .{ .name = "TOP", .refs = &.{.{ .cell = "LEAF", .at = .{ 0, 0 } }} } });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bare.deck", .data = deck });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = deck ++ lines });
    const bare = try runIn(arena, tmp.dir, &.{ "drc", "plain.gds", "--deck", "bare.deck" });
    const plain = try runIn(arena, tmp.dir, &.{ "drc", "plain.gds", "--deck", "t.deck" });
    try testing.expectEqual(0, plain[0]);
    try testing.expectEqualStrings(bare[1], plain[1]);

    const row = "  fuse.rules: refused (the layout draws fuse_mk, and the deck checks none of EF.01, EF.02)";
    const drawn = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "t.deck" });
    try testing.expectEqual(1, drawn[0]);
    try has(drawn[1], row);
    try has(drawn[1], "  1 rules skipped\n");
    try testing.expect(std.mem.indexOf(u8, drawn[1], "fuse.devices") == null);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "hier.deck", .data = deck ++ lines ++ "hierarchy hierarchical\n" });
    const hier = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "hier.deck" });
    try testing.expectEqualStrings(drawn[1], hier[1]);
    const json = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "t.deck", "--format", "json" });
    try has(json[1], "checks none of EF.01, EF.02");

    const erc = try runIn(arena, tmp.dir, &.{ "erc", "fuse.gds", "--deck", "t.deck" });
    try testing.expectEqual(1, erc[0]);
    try has(erc[1], "  fuse.devices: refused (the layout draws fuse_mk, and the deck recognises none of efuse)");
    try testing.expect(std.mem.indexOf(u8, erc[1], "fuse.rules") == null);

    const skipped = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "t.deck", "--skip-rule", "fuse.rules" });
    try testing.expectEqual(0, skipped[0]);
    try has(skipped[1], "  fuse.rules: not selected");
    const other = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "t.deck", "--rule", "m1.w" });
    try testing.expectEqual(0, other[0]);
    const wrong = try runIn(arena, tmp.dir, &.{ "drc", "fuse.gds", "--deck", "t.deck", "--skip-rule", "fuse.devices" });
    try testing.expectEqual(1, wrong[0]);
    try has(wrong[2], "names devices the deck leaves unwritten");
}
