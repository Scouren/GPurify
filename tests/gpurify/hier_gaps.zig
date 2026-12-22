//! Gaps per cell (`hier_drc.cells.Eval.reach`), worked by hand: two
//! placements whose shapes stand just under, at and just over the distance
//! apart, on one layer, on two, and grown before the gap is taken, whose
//! reach is the sum; and random hierarchies on one thread against eight.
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

const deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer c = gds(3, 0)
    \\rule one forbidden(a.gaps(< 50nm))
    \\rule two forbidden(a.gaps(b, < 50nm))
    \\rule grown forbidden(a.sized(10nm).gaps(< 50nm))
    \\
;

// ---- private ----

/// Cell P (one `a` shape) placed twice, `gap` apart, and Q (one `b` shape)
/// `gap` below the first.
fn cellsAt(a: Allocator, gap: i32) ![]const gds.Structure {
    const refs = try a.dupe(gds.Placement, &.{
        .{ .cell = "P", .at = .{ 900, 0 } },
        .{ .cell = "P", .at = .{ 1000 + gap, 0 } },
        .{ .cell = "Q", .at = .{ 900, -40 - gap } },
    });
    return a.dupe(gds.Structure, &.{
        .{ .name = "P", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} },
        .{ .name = "Q", .rects = &.{.{ 2, 0, .{ 0, 0, 100, 40 } }} },
        .{ .name = "TOP", .refs = refs },
    });
}

// ---- tests ----

test "a gap between two placements is found under the distance and not at it" {
    // Oracle: spec, worked by hand, and the differential. The `a` shapes of
    // the two placements face each other `gap` apart, and Q's `b` faces the
    // first `a` at the same distance: a gap on one layer and one between
    // two under 50, none at 50 or 51. Grown by 10 the `a` shapes are 20
    // closer: a gap at 69, none at 70. The second `a` is nearer Q than 50
    // corner to corner only when `gap` is under 36.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]i32{ 49, 50, 51, 69, 70 }, [_][3]u32{ .{ 1, 1, 1 }, .{ 0, 0, 1 }, .{ 0, 0, 1 }, .{ 0, 0, 1 }, .{ 0, 0, 0 } }) |gap, want| {
        const loaded = try common.loadCells(a, try cellsAt(a, gap), deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        try common.expectSame(&loaded.strings, &both);
        for (both.paths, both.flat_runs, want) |path, run, n| {
            try testing.expectEqual(hier_drc.Path.hierarchical, path);
            try testing.expectEqual(n, run.violations);
        }
    }
}

test "gaps over random hierarchies are the same on one thread and on eight" {
    // Oracle: determinism, one worker against eight, row for row, and the
    // flat run against the per-cell one, on 12 random hierarchies, every
    // other one with slanted cuts.
    var found: u32 = 0;
    for (0..12) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = 12, .slanted = seed % 2 == 1 });
        const loaded = try common.loadCells(a, cells, deck);
        const one = try common.runBoth(a, &loaded, common.cpu(1));
        const eight = try common.runBoth(a, &loaded, common.cpu(8));
        try common.expectSame(&loaded.strings, &one);
        var mixed = eight;
        mixed.flat = one.hier;
        mixed.flat_runs = one.hier_runs;
        try common.expectSame(&loaded.strings, &mixed);
        for (one.flat_runs) |r| found += r.violations;
    }
    try testing.expect(found >= 40);
}
