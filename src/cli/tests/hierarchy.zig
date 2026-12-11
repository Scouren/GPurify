//! `--hierarchy hierarchical` end to end through the command line, which
//! loads and checks in steps (main.zig `selectedRun`): the run leaves out
//! the flat layout when nothing in it reads it (hier_drc/need.zig), says
//! why on stderr when something does, and its report is the flat run's.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

test "drc --hierarchy hierarchical names why it builds the flat layout, and reports what flat does" {
    // Oracle: the condition in hier_drc/need.zig, one case per side: a
    // local rule alone needs no flat layout (no note), a density rule
    // does (the note names it), and a heat map does (the note names it);
    // the flat run's stdout, other stderr lines and heat map bytes are the
    // hierarchical run's.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{.{ 1, 0, .{ 0, 0, 20, 100 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 1000, 0 }, .quarter_turns = 1 } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const local = "grid 1nm\nlayer a = gds(1, 0)\nrule a.width width(a) >= 40nm\n";
    const Case = struct { deck: []const u8, extra: []const []const u8 = &.{}, note: []const u8 };
    const cases = [_]Case{
        .{ .deck = local, .note = "" },
        .{ .deck = local ++ "rule a.den density(a; window: 1000nm, step: 1000nm) >= 0.01\n", .note = "note: hierarchy: the flat layout is built: rule a.den: its kind runs on the flat layout\n" },
        .{ .deck = local, .extra = &.{ "--heatmap", "h.json" }, .note = "note: hierarchy: the flat layout is built: a heat map or a derived-layer dump is asked for, and each reads the flat layout\n" },
    };
    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = case.deck });
        var got: [2]struct { u8, []const u8, []const u8 } = undefined;
        var heat: [2][]const u8 = .{ "", "" };
        for ([_][]const u8{ "flat", "hierarchical" }, &got, &heat) |mode, *g, *h| {
            const argv = try std.mem.concat(arena, []const u8, &.{ &.{ "drc", "t.gds", "--deck", "t.deck", "--hierarchy", mode }, case.extra });
            g.* = try runIn(arena, tmp.dir, argv);
            if (case.extra.len != 0) h.* = try tmp.dir.readFileAlloc(testing.io, "h.json", arena, .unlimited);
        }
        try testing.expectEqual(got[0][0], got[1][0]);
        try testing.expectEqualStrings(got[0][1], got[1][1]);
        try testing.expectEqualStrings(heat[0], heat[1]);
        // The flat run's stderr (a written file's line) is the
        // hierarchical run's after its note; the flat run gives none.
        try testing.expect(std.mem.indexOf(u8, got[0][2], "note:") == null);
        try testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ case.note, got[0][2] }), got[1][2]);
    }
}
