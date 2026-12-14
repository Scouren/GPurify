//! Sized layers per cell (`hier_drc.cells.Eval.reach`), worked by hand:
//! two placements a fixed gap apart, sized to just short of, exactly and
//! just past half the gap, so their sized forms stand apart, touch and
//! overlap; and a shrink of two abutting placements, which merge first.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const gpa = testing.allocator;

/// Per rule of `sizedCounts`'s deck, in its order: the flat findings.
const Counts = [2]u32;

// ---- private ----

/// `cells` under `a` sized by `by` nm, with `forbidden` and a 5 nm
/// `space` on the sized layer: checks both runs give the same rows, that
/// both rules ran per cell, and returns their flat finding counts.
fn sizedCounts(a: Allocator, cells: []const gds.Structure, by: i32) !Counts {
    const deck = try std.fmt.allocPrint(a,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer s = a.sized({d}nm)
        \\rule s.forbidden forbidden(s)
        \\rule s.space space(s) >= 5nm
        \\
    , .{by});
    const loaded = try common.loadCells(a, cells, deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    var counts: Counts = undefined;
    for (both.paths, both.flat_runs, &counts) |path, run, *c| {
        try testing.expectEqual(hier_drc.Path.hierarchical, path);
        c.* = run.violations;
    }
    return counts;
}

// ---- tests ----

test "sized forms of two placements merge exactly where the flat run merges them" {
    // Oracle: spec, worked by hand, and the differential. Cell P draws `a`
    // (0, 0)..(100, 40); TOP places it at (0, 0) and (140, 0), 40 apart.
    // Sized by 17 the two stand 6 apart: two figures, no space finding.
    // By 19, 2 apart: two figures and one 5 nm space finding. By 20 they
    // touch at x = 120 and by 21 overlap: one figure, no space finding.
    // Each placement's box alone is 40 from the other, past both halos,
    // so only boxes grown by the sizing keep the pair in one frame.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "P", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "P", .at = .{ 0, 0 } }, .{ .cell = "P", .at = .{ 140, 0 } } } },
    };
    const sizes = [_]i32{ 17, 19, 20, 21 };
    const expected = [_]Counts{ .{ 2, 0 }, .{ 2, 1 }, .{ 1, 0 }, .{ 1, 0 } };
    for (sizes, expected) |by, want| try testing.expectEqual(want, try sizedCounts(a, &cells, by));
}

test "a shrink of two abutting placements shrinks their merged figure" {
    // Oracle: spec, worked by hand, and the differential. P at (0, 0) and
    // (100, 0) abut into (0, 0)..(200, 40); sized by -10 that is one
    // figure (10, 10)..(190, 30), where each placement shrunk alone would
    // leave two, 20 apart.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "P", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "P", .at = .{ 0, 0 } }, .{ .cell = "P", .at = .{ 100, 0 } } } },
    };
    try testing.expectEqual(Counts{ 1, 0 }, try sizedCounts(a, &cells, -10));
}
