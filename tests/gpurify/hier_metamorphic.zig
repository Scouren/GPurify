//! The metamorphic relation between array sizes: an `n` x `n` array of an
//! interacting tile (hier_tiles.zig) and the `2n` x `2n` array of the same
//! tile, both checked cell by cell without the flat store. The smaller
//! array is the larger one's lower-left block, so each of its findings is
//! one of the larger's, and the larger reports exactly the findings of the
//! tiles and neighbour pairs it adds, counted by construction. Where the
//! flat run fits it gives the same bytes.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const tiles = @import("hier_tiles.zig");
const common = @import("hier_common.zig");
const gpa = testing.allocator;

// ---- private ----

/// Fails unless every name of `small` is in `large` (both sorted).
fn expectSubset(small: []const []const u8, large: []const []const u8) !void {
    var at: usize = 0;
    for (small) |name| {
        while (at < large.len and std.mem.order(u8, large[at], name) == .lt) at += 1;
        if (at == large.len or !std.mem.eql(u8, large[at], name)) {
            std.debug.print("missing from the larger array: {s}\n", .{name});
            return error.TestExpectedEqual;
        }
        at += 1;
    }
}

// ---- tests ----

test "an interacting n x n array reports what flat DRC reports, counted by construction" {
    // Oracle: the flat run (it reads the flattened store, never the
    // hierarchy) for the findings, and construction (`tiles.counted`) for
    // their number per rule: every element interacts with its x neighbours.
    for ([_]u16{ 1, 2, 3, 5 }) |n| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const flat = try tiles.runTiles(a, n, .flat);
        const hier = try tiles.runTiles(a, n, .hierarchical);
        try testing.expect(!flat.flatless);
        try testing.expect(hier.flatless);
        try testing.expectEqual(tiles.counted(n), flat.counts);
        try testing.expectEqual(flat.counts, hier.counts);
        try testing.expectEqual(flat.names.len, hier.names.len);
        for (flat.names, hier.names) |f, h| try testing.expectEqualStrings(f, h);
    }
}

test "the 2n x 2n array adds exactly the findings of the tiles and pairs it adds" {
    // Oracle: metamorphic. The n x n array is the 2n x 2n array's
    // lower-left block: its findings are a subset of the larger's (same
    // rule, same point), and the counts differ by construction, by
    // `counted(2n) - counted(n)` per rule (3n² tiles more, 4n² - 2n
    // neighbour pairs against n² - n). No flat store in either run.
    for ([_]u16{ 4, 16, 64 }) |n| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const small = try tiles.runTiles(a, n, .hierarchical);
        const large = try tiles.runTiles(a, 2 * n, .hierarchical);
        try testing.expect(small.flatless and large.flatless);
        try expectSubset(small.names, large.names);
        const want_small = tiles.counted(n);
        const want_large = tiles.counted(2 * n);
        try testing.expectEqual(want_small, small.counts);
        try testing.expectEqual(want_large.width - want_small.width, large.counts.width - small.counts.width);
        try testing.expectEqual(want_large.space - want_small.space, large.counts.space - small.counts.space);
        try testing.expectEqual(@as(u64, 3) * n * n, large.counts.width - small.counts.width);
    }
}

test "the counted tile's array is evaluated by pitch: every element reused, none expanded" {
    // Oracle: the flat run for the rows, and construction for the path:
    // the tile's elements interact through the spacing halo and never
    // touch, and nothing else is in the frame, so the spacing rule reuses
    // its templates for all n² elements and expands none; the width rule
    // (halo 0) reuses the cell for each element.
    for ([_]u16{ 2, 7, 40 }) |n| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const loaded = try common.loadCells(a, try tiles.cellsOf(a, n), tiles.tile_deck);
        const both = try common.runBoth(a, &loaded, common.cpu(1));
        try common.expectSame(&loaded.strings, &both);
        try testing.expectEqual(@as(u32, 2), both.hierarchical());
        try testing.expectEqual(@as(u64, n) * n, both.stencilled);
        try testing.expectEqual(@as(u64, 0), both.expanded);
    }
}
