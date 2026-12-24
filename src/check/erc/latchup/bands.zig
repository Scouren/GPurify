//! The band of each region of a `conditional_tie` row (ERC-D1a, GF180MCU's
//! LU.1 to LU.4): how far its latch-up neighbours sit from a well chooses
//! the tap distance it is held to. In: the store and one row's region,
//! neighbour and well layers. Out: one limit a region polygon. Split from
//! root.zig, which measures the regions against the limits.
//!
//! A neighbour's own band does not depend on the region it is near, so it
//! is measured once, and only as far as the largest threshold: a well past
//! that leaves the last band, as no well does. A region then takes the least
//! band of the neighbours near it.
//!
//! Contents:
//! - `pub const Row = struct { region, other, well, within, spacing, max_distance }`
//! - `pub fn limitsInto(gpa: Allocator, store: *const GeometryStore, row: Row, out: *std.ArrayList(?Dbu)) Allocator.Error!void`

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Pair = geom.index.Pair;
const SpatialIndex = geom.index.SpatialIndex;
const rings = @import("../rings.zig");

/// One rule's layers and bands: band `k` starts at `spacing[k - 1]` and is
/// held to `max_distance[k]`.
pub const Row = struct {
    region: LayerId,
    other: LayerId,
    well: LayerId,
    within: Dbu,
    spacing: []const Dbu,
    max_distance: []const Dbu,
};

/// The band of a neighbour not measured yet.
const unread = std.math.maxInt(u32);

/// The tap distance each `region` polygon is held to, into `out` (cleared
/// and refilled), null for a hole: the limit of the least band among the
/// `other` polygons at most `within` from it, the last band's with none. A
/// neighbour is in the band of the last threshold at most its distance from
/// the nearest well.
pub fn limitsInto(gpa: Allocator, store: *const GeometryStore, row: Row, out: *std.ArrayList(?Dbu)) Allocator.Error!void {
    assert(row.max_distance.len == row.spacing.len + 1 and row.within >= 0);
    out.clearRetainingCapacity();
    var others: SpatialIndex = .empty;
    defer others.deinit(gpa);
    try others.build(gpa, store, row.other);
    var wells: SpatialIndex = .empty;
    defer wells.deinit(gpa);
    try wells.build(gpa, store, row.well);
    const first_other = store.polysOnLayer(row.other).start;
    const band_of = try gpa.alloc(u32, store.polysOnLayer(row.other).len());
    defer gpa.free(band_of);
    @memset(band_of, unread);
    var near: std.ArrayList(Pair) = .empty;
    defer near.deinit(gpa);
    var beside: std.ArrayList(Pair) = .empty;
    defer beside.deinit(gpa);

    const within2 = geom.mulWide(row.within, row.within);
    const regions = store.polysOnLayer(row.region);
    try out.ensureTotalCapacity(gpa, regions.len());
    for (regions.start..regions.end) |p| {
        const region: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
        if (!isOuter(store, region)) {
            out.appendAssumeCapacity(null);
            continue;
        }
        near.clearRetainingCapacity();
        try geom.index.pairsOfAppend(gpa, store, region, &others, row.within, &near);
        var band: u32 = @intCast(row.spacing.len);
        for (near.items) |pair| {
            if (band == 0) break;
            const own = &band_of[@backingInt(pair.b) - first_other];
            if (own.* == unread) own.* = try bandOf(gpa, store, row, &wells, pair.b, &beside);
            if (own.* < band and rings.regionDist2(store, region, pair.b) <= within2) band = own.*;
        }
        out.appendAssumeCapacity(row.max_distance[band]);
    }
}

// ---- private ----

/// The band of `other`'s distance to the nearest well; the last for a hole,
/// which is no neighbour.
fn bandOf(gpa: Allocator, store: *const GeometryStore, row: Row, wells: *const SpatialIndex, other: PolyId, beside: *std.ArrayList(Pair)) Allocator.Error!u32 {
    const last: u32 = @intCast(row.spacing.len);
    if (!isOuter(store, other)) return last;
    var reach: Dbu = 0;
    for (row.spacing) |s| reach = @max(reach, s);
    beside.clearRetainingCapacity();
    try geom.index.pairsOfAppend(gpa, store, other, wells, reach, beside);
    var nearest: ?DbuArea = null;
    for (beside.items) |pair| if (isOuter(store, pair.b)) {
        const d = rings.regionDist2(store, other, pair.b);
        nearest = @min(nearest orelse d, d);
    };
    const distance = nearest orelse return last;
    var band: u32 = 0;
    for (row.spacing) |s| band += @intFromBool(geom.mulWide(s, s) <= distance);
    return band;
}

fn isOuter(store: *const GeometryStore, poly: PolyId) bool {
    const v = store.polyVerts(poly);
    return geom.ops.windingOf(v.xs, v.ys) != .cw;
}

// ---- tests ----

const Shape = struct { layer: u16, xs: []const Dbu, ys: []const Dbu };

/// The bands as they were found before: every neighbour near a region
/// against every well there is. The oracle of the tests.
fn everyWellInto(gpa: Allocator, store: *const GeometryStore, row: Row, out: *std.ArrayList(?Dbu)) Allocator.Error!void {
    const regions = store.polysOnLayer(row.region);
    const others = store.polysOnLayer(row.other);
    const wells = store.polysOnLayer(row.well);
    for (regions.start..regions.end) |p| {
        const region: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
        if (!isOuter(store, region)) {
            try out.append(gpa, null);
            continue;
        }
        var nearest: ?DbuArea = null;
        for (others.start..others.end) |o| {
            const other: PolyId = @fromBackingInt(@as(u32, @intCast(o)));
            if (!isOuter(store, other) or rings.regionDist2(store, region, other) > geom.mulWide(row.within, row.within)) continue;
            for (wells.start..wells.end) |w| {
                const well: PolyId = @fromBackingInt(@as(u32, @intCast(w)));
                if (!isOuter(store, well)) continue;
                const d = rings.regionDist2(store, other, well);
                nearest = @min(nearest orelse d, d);
            }
        }
        const band = if (nearest) |x| blk: {
            var n: usize = 0;
            for (row.spacing) |s| n += @intFromBool(geom.mulWide(s, s) <= x);
            break :blk n;
        } else row.spacing.len;
        try out.append(gpa, row.max_distance[band]);
    }
}

/// `shapes` on layers 0 (regions), 1 (neighbours) and 2 (wells).
fn layoutOf(shapes: []const Shape) !GeometryStore {
    var store: GeometryStore = .empty;
    errdefer store.deinit(testing.allocator);
    var b: geom.GeometryStoreBuilder = .{};
    defer b.deinit(testing.allocator);
    for (shapes) |s| _ = try b.push(testing.allocator, @fromBackingInt(s.layer), s.xs, s.ys);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(testing.allocator);
    try b.finish(testing.allocator, 3, &store, &perm);
    return store;
}

fn rowOf(within: Dbu) Row {
    return .{ .region = @fromBackingInt(0), .other = @fromBackingInt(1), .well = @fromBackingInt(2), .within = within, .spacing = &.{ 10, 20 }, .max_distance = &.{ 1, 2, 3 } };
}

test "a neighbour at the reach counts, and a well at a threshold is in the band it starts" {
    // Oracle: the rule's text, by hand. The region is 10 wide at 0; the
    // neighbour is `gap` to its right, the well `off` above the neighbour.
    // Limits 1, 2 and 3 for a well under 10, under 20 and further.
    const Case = struct { gap: Dbu, off: Dbu, limit: Dbu };
    for ([_]Case{
        .{ .gap = 50, .off = 9, .limit = 1 },
        .{ .gap = 50, .off = 10, .limit = 2 },
        .{ .gap = 50, .off = 19, .limit = 2 },
        .{ .gap = 50, .off = 20, .limit = 3 },
        .{ .gap = 50, .off = 21, .limit = 3 },
        .{ .gap = 51, .off = 9, .limit = 3 },
        // Touching, and one inside the other: no distance at all.
        .{ .gap = 0, .off = 0, .limit = 1 },
        .{ .gap = -8, .off = -3, .limit = 1 },
    }) |c| {
        errdefer std.debug.print("{any}\n", .{c});
        const x = 10 + c.gap;
        const y = 5 + c.off;
        var store = try layoutOf(&.{
            .{ .layer = 0, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 100, 100 } },
            .{ .layer = 1, .xs = &.{ x, x + 5, x + 5, x }, .ys = &.{ 0, 0, 5, 5 } },
            .{ .layer = 2, .xs = &.{ x, x + 5, x + 5, x }, .ys = &.{ y, y, y + 5, y + 5 } },
        });
        defer store.deinit(testing.allocator);
        var got: std.ArrayList(?Dbu) = .empty;
        defer got.deinit(testing.allocator);
        try limitsInto(testing.allocator, &store, rowOf(50), &got);
        try testing.expectEqualSlices(?Dbu, &.{c.limit}, got.items);
    }
    // A diagonal 30, 40 away is 50 away; 31, 40 is not.
    for ([_]Dbu{ 30, 31 }, [_]Dbu{ 1, 3 }) |dx, limit| {
        var store = try layoutOf(&.{
            .{ .layer = 0, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 10, 10 } },
            .{ .layer = 1, .xs = &.{ 10 + dx, 20 + dx, 20 + dx, 10 + dx }, .ys = &.{ 50, 50, 60, 60 } },
            .{ .layer = 2, .xs = &.{ 10 + dx, 20 + dx, 20 + dx, 10 + dx }, .ys = &.{ 60, 60, 70, 70 } },
        });
        defer store.deinit(testing.allocator);
        var got: std.ArrayList(?Dbu) = .empty;
        defer got.deinit(testing.allocator);
        try limitsInto(testing.allocator, &store, rowOf(50), &got);
        try testing.expectEqualSlices(?Dbu, &.{limit}, got.items);
    }
}

test "the bands are those of every neighbour against every well" {
    // Oracle: `everyWellInto`, over seeded boxes, L shapes and holes on a
    // coarse grid, so that shapes touch, overlap, lie in one another and
    // sit at the thresholds exactly.
    var seen: [4]u32 = @splat(0);
    for (0..400) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var prng: std.Random.DefaultPrng = .init(seed);
        const rng = prng.random();
        var shapes: std.ArrayList(Shape) = .empty;
        for ([_]u16{ 0, 1, 2 }, [_]usize{ 12, 10, 5 }) |layer, most| for (0..rng.uintAtMost(usize, most)) |_| {
            const x = 5 * rng.intRangeAtMost(Dbu, 0, 60);
            const y = 5 * rng.intRangeAtMost(Dbu, 0, 60);
            const w = 5 * rng.intRangeAtMost(Dbu, 2, 8);
            const h = 5 * rng.intRangeAtMost(Dbu, 2, 8);
            try shapes.append(a, switch (rng.uintLessThan(u8, 5)) {
                0 => .{ .layer = layer, .xs = try a.dupe(Dbu, &.{ x, x + w, x + w, x + 5, x + 5, x }), .ys = try a.dupe(Dbu, &.{ y, y, y + 5, y + 5, y + h, y + h }) },
                // Clockwise: a hole.
                1 => .{ .layer = layer, .xs = try a.dupe(Dbu, &.{ x, x, x + w, x + w }), .ys = try a.dupe(Dbu, &.{ y, y + h, y + h, y }) },
                else => .{ .layer = layer, .xs = try a.dupe(Dbu, &.{ x, x + w, x + w, x }), .ys = try a.dupe(Dbu, &.{ y, y, y + h, y + h }) },
            });
        };
        var store = try layoutOf(shapes.items);
        defer store.deinit(testing.allocator);
        var row = rowOf(5 * rng.intRangeAtMost(Dbu, 0, 12));
        row.spacing = &.{ 20, 60 };
        var want: std.ArrayList(?Dbu) = .empty;
        try everyWellInto(a, &store, row, &want);
        var got: std.ArrayList(?Dbu) = .empty;
        try limitsInto(a, &store, row, &got);
        try testing.expectEqualSlices(?Dbu, want.items, got.items);
        for (want.items) |l| seen[@intCast(l orelse 0)] += 1;
    }
    // Holes and every band came up.
    errdefer std.debug.print("holes and bands seen: {any}\n", .{seen});
    for (seen) |n| try testing.expect(n > 50);
}
