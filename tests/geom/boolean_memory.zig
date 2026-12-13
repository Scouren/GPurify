//! The memory a boolean holds at once. A merge copies its result from the
//! sweep's rings into a store and validates the store into the caller's
//! layer; what it was built from is freed before the next copy is made, so
//! its peak is a small multiple of its result, not the sum of every copy.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ValidatedLayer = geom.ValidatedLayer;
const Counting = @import("testgen").Counting;
const shapes = @import("testgen").shapes;
const fixture = @import("fixture.zig");

test "a merge holds at most five of its results at once" {
    // Oracle: a count of live bytes through the merge's allocator, against
    // the bytes of the layer it returns (sized exactly). The input is 64 x
    // 64 cells of two overlapping rectangles, merged into one L per cell:
    // 4,096 figures of six vertices from 8,192 rectangles. With the
    // operand's rings, the result's rings, a builder's and a store's copy
    // of them and the returned layer alive together, the peak is 5.9
    // results. Each freed once copied, the peak is the sweep's, over the
    // operand's rings and its own tables: 4.65 results.
    var rings: std.ArrayList([]const [2]i64) = .empty;
    defer {
        for (rings.items) |r| testing.allocator.free(r);
        rings.deinit(testing.allocator);
    }
    for (0..64) |i| for (0..64) |j| {
        const x: i64 = @intCast(i * 100);
        const y: i64 = @intCast(j * 100);
        for ([2][4]i64{ .{ x, y, x + 40, y + 10 }, .{ x, y, x + 10, y + 40 } }) |r| {
            const ring = shapes.rect(r[0], r[1], r[2], r[3]);
            const pts = try testing.allocator.alloc([2]i64, ring[0].len);
            for (pts, ring[0], ring[1]) |*p, px, py| p.* = .{ px, py };
            try rings.append(testing.allocator, pts);
        }
    };
    var drawn = try fixture.layerOf(rings.items, .rectilinear, false);
    defer drawn.deinit(testing.allocator);

    var counting: Counting = .{ .child = testing.allocator };
    const gpa = counting.allocator();
    var merged: ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try geom.derive.mergeInto(gpa, &drawn, &merged);
    try testing.expectEqual(@as(u32, 64 * 64), merged.len());
    const result = counting.live;
    try testing.expect(counting.peak <= 5 * result);
}
