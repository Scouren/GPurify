//! A layout that places cells magnified, end to end through the command
//! line (catalog DRC-124): the run reads each placement at the whole
//! scaling it states and says on stderr which cells it read that way.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

test "drc names the cells a layout places magnified, once each, and nothing when none is" {
    // Oracle: the GDSII written by testgen.gds, whose MAG records are the
    // placements' own: B placed at 3 (twice) and A at 2, C at 1. The note
    // names A and B once each in name order, and a layout with every MAG
    // at 1 has no note; the 20 nm wide shape is a 60 nm one under B.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = "grid 1nm\nlayer a = gds(1, 0)\nrule a.width width(a) >= 40nm\n" });
    const leaf: []const struct { u16, u16, [4]i32 } = &.{.{ 1, 0, .{ 0, 0, 20, 100 } }};
    const Case = struct { mags: [4]u32, note: []const u8, findings: []const u8 };
    const cases = [_]Case{
        .{ .mags = .{ 3, 2, 1, 3 }, .note = "note: layout: cells placed magnified, read at the scaling each placement states: A B\n", .findings = "violations: 1\n" },
        .{ .mags = .{ 1, 1, 1, 1 }, .note = "", .findings = "violations: 4\n" },
    };
    for (cases) |case| {
        const cells = [_]gds.Structure{
            .{ .name = "C", .rects = leaf },
            .{ .name = "B", .rects = leaf },
            .{ .name = "A", .rects = leaf },
            .{ .name = "TOP", .refs = &.{
                .{ .cell = "B", .at = .{ 0, 0 }, .mag = case.mags[0] },
                .{ .cell = "A", .at = .{ 1000, 0 }, .mag = case.mags[1] },
                .{ .cell = "C", .at = .{ 2000, 0 }, .mag = case.mags[2] },
                .{ .cell = "B", .at = .{ 3000, 0 }, .mag = case.mags[3] },
            } },
        };
        var bytes: std.ArrayList(u8) = .empty;
        try gds.writeLibrary(arena, &cells, &bytes);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
        const got = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
        try testing.expect(std.mem.startsWith(u8, got[2], case.note));
        try testing.expect(std.mem.indexOf(u8, got[2][case.note.len..], "magnified") == null);
        try testing.expect(std.mem.indexOf(u8, got[1], case.findings) != null);
    }
}
