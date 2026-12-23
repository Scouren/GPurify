//! Spatial index and candidate pairs. In: one layer's bounding boxes from a
//! `GeometryStore`. Out: the `(a, b)` row pairs whose boxes are within a
//! distance, ascending and deduplicated: a superset of the true pairs that
//! never misses one, so a check prunes with it and measures each pair
//! exactly. Ported from crates/geom/src/index.rs.
//!
//! Contents:
//! - `pub const Pair = extern struct { a: PolyId, b: PolyId }`
//! - `pub const SpatialIndex = struct`, `SpatialIndex.empty`, `deinit`,
//!   `build(ix: *SpatialIndex, gpa: Allocator, store: *const GeometryStore, layer: LayerId) Allocator.Error!void`,
//!   `isEmpty(ix: *const SpatialIndex) bool`
//! - `pub fn candidatePairsInto(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void`
//! - `pub fn crossLayerPairsInto(gpa: Allocator, store: *const GeometryStore, a_layer: LayerId, b_index: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void`
//! - `pub fn pairsOfAppend(gpa: Allocator, store: *const GeometryStore, a: PolyId, b_index: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void`
//! - `pub fn rowsInAppend(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, box: Bbox, out: *std.ArrayList(u32)) Allocator.Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dbu = @import("dbu.zig").Dbu;
const Bbox = @import("bbox.zig").Bbox;
const ids = @import("ids.zig");
const LayerId = ids.LayerId;
const PolyId = ids.PolyId;
const GeometryStore = @import("store.zig").GeometryStore;

/// Two store rows; on one layer `a < b`.
pub const Pair = extern struct {
    a: PolyId,
    b: PolyId,

    fn key(p: Pair) u64 {
        return @as(u64, @backingInt(p.a)) << 32 | @backingInt(p.b);
    }
};

/// Uniform grids over one layer's boxes, one per size class a box falls in:
/// its width and its height, each rounded up to a power of eight. A class's
/// cell is as wide and as high as its largest box may be, so a box is filed
/// under at most 2 x 2 cells (`<= 4n` filings) and neither one box as wide as
/// the die nor a layer of long thin wires puts other boxes in larger cells.
/// Answers for the store it was built from only.
pub const SpatialIndex = struct {
    /// The layer built, or null for an index never built: an empty pair
    /// list must always mean "no pairs", never "never asked".
    layer: ?LayerId = null,
    /// The union of the layer's boxes, the grids' common origin.
    extent: Bbox = Bbox.empty,
    /// The classes the layer has boxes of, in class order.
    levels: std.ArrayList(Level) = .empty,
    /// CSR over every level's buckets: bucket `k` of a level holds
    /// `rows[bucket_start[first + k]..bucket_start[first + k + 1]]`, store
    /// rows ascending.
    bucket_start: std.ArrayList(u32) = .empty,
    rows: std.ArrayList(u32) = .empty,

    pub const empty: SpatialIndex = .{};

    pub fn deinit(ix: *SpatialIndex, gpa: Allocator) void {
        ix.levels.deinit(gpa);
        ix.bucket_start.deinit(gpa);
        ix.rows.deinit(gpa);
    }

    /// Rebuilds over one layer of `store`, in `O(n)` space and time for `n`
    /// polygons, reusing the allocations.
    pub fn build(ix: *SpatialIndex, gpa: Allocator, store: *const GeometryStore, layer: LayerId) Allocator.Error!void {
        const bboxes = store.layerBboxes(layer);
        const first_row = store.polysOnLayer(layer).start;
        ix.layer = layer;
        ix.levels.clearRetainingCapacity();
        ix.bucket_start.clearRetainingCapacity();
        ix.rows.clearRetainingCapacity();
        if (bboxes.len == 0) return;

        ix.extent = Bbox.empty;
        var members: [class_count]u32 = @splat(0);
        for (bboxes) |b| {
            ix.extent = ix.extent.merge(b);
            members[classOf(b)] += 1;
        }
        var level_of: [class_count]u16 = undefined;
        var buckets: usize = 0;
        for (members, 0..) |n, class| if (n > 0) {
            level_of[class] = @intCast(ix.levels.items.len);
            const level: Level = .of(@intCast(class), ix.extent, n, buckets);
            buckets += @as(usize, level.nx) * level.ny;
            try ix.levels.append(gpa, level);
        };
        // At most four buckets a member, and 64 more a level.
        assert(buckets < std.math.maxInt(u32));

        try ix.bucket_start.appendNTimes(gpa, 0, buckets + 1);
        const starts = ix.bucket_start.items;
        for (bboxes) |b| {
            const l = &ix.levels.items[level_of[classOf(b)]];
            const f = l.cells(ix.extent, b, 0);
            for (f[2]..f[3] + 1) |r| for (f[0]..f[1] + 1) |c| {
                starts[l.bucket(r, c) + 1] += 1;
            };
        }
        for (1..buckets + 1) |k| starts[k] += starts[k - 1];
        try ix.rows.resize(gpa, starts[buckets]);
        // `starts[k]` doubles as bucket `k`'s write cursor. Rows are filed
        // ascending, which the `b > a` binary search relies on.
        for (bboxes, first_row..) |b, row| {
            const l = &ix.levels.items[level_of[classOf(b)]];
            const f = l.cells(ix.extent, b, 0);
            for (f[2]..f[3] + 1) |r| for (f[0]..f[1] + 1) |c| {
                const k = l.bucket(r, c);
                ix.rows.items[starts[k]] = @intCast(row);
                starts[k] += 1;
            };
        }
        // Each cursor holds its bucket's end: shift right to restore offsets.
        std.mem.copyBackwards(u32, starts[1..], starts[0..buckets]);
        starts[0] = 0;
        assert(starts[buckets] == ix.rows.items.len);
        assert(ix.rows.items.len <= 4 * bboxes.len);
    }

    /// No rows: the layer has no polygons, or the index was never built.
    pub fn isEmpty(ix: *const SpatialIndex) bool {
        return ix.rows.items.len == 0;
    }
};

/// Size classes along one axis: `8^k` for `k < 15`; an extent is at most
/// 2^41.
const axis_classes = 15;
const class_count = axis_classes * axis_classes;

/// One size class's grid.
const Level = struct {
    cell_x: i64,
    cell_y: i64,
    nx: u32,
    ny: u32,
    /// Its bucket 0 in the index's table.
    first: u32,

    /// The grid of class `class` over `extent` for `members` boxes: cells
    /// doubled past the class's size until the table is in proportion to them.
    fn of(class: u16, extent: Bbox, members: u32, first: usize) Level {
        var l: Level = .{
            .cell_x = @as(i64, 1) << @intCast(3 * (class / axis_classes)),
            .cell_y = @as(i64, 1) << @intCast(3 * (class % axis_classes)),
            .nx = 0,
            .ny = 0,
            .first = @intCast(first),
        };
        const span_x = extent.xhi - extent.xlo + 1;
        const span_y = extent.yhi - extent.ylo + 1;
        const most: u64 = 4 * @as(u64, members) + 64;
        while (true) {
            const nx: u64 = @intCast(divCeil(span_x, l.cell_x));
            const ny: u64 = @intCast(divCeil(span_y, l.cell_y));
            if (@as(u128, nx) * ny <= most) {
                l.nx = @intCast(nx);
                l.ny = @intCast(ny);
                assert(l.nx > 0 and l.ny > 0);
                return l;
            }
            // The axis with more cells: at most 82 doublings in all.
            if (nx >= ny) l.cell_x *= 2 else l.cell_y *= 2;
        }
    }

    /// The inclusive cells `{ x from, to, y from, to }` that `b` grown by
    /// `distance` touches.
    fn cells(l: *const Level, extent: Bbox, b: Bbox, distance: Dbu) [4]u32 {
        const x = cellSpan(b.xlo - distance, b.xhi + distance, extent.xlo, l.cell_x, l.nx);
        const y = cellSpan(b.ylo - distance, b.yhi + distance, extent.ylo, l.cell_y, l.ny);
        return .{ x[0], x[1], y[0], y[1] };
    }

    fn bucket(l: *const Level, row: usize, col: usize) usize {
        assert(row < l.ny and col < l.nx);
        return l.first + row * l.nx + col;
    }
};

const Same = enum { same, cross };

/// Every pair of polygons on the index's layer whose boxes are within
/// `distance` on both axes (touching at 0), into `out` (cleared and
/// refilled), `a < b`, ascending and deduplicated. `store` must be the one
/// `ix` was built from. Asserts `ix` was built.
pub fn candidatePairsInto(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void {
    _ = try prunePairs(gpa, store, ix, ix.layer.?, distance, .same, out);
}

/// Every pair between two different layers whose boxes are within
/// `distance`, `a` from `a_layer` and `b` from `b_index`'s layer, into `out`
/// (cleared and refilled), ascending and deduplicated: the same superset
/// contract. Only the `b` side needs an index. Asserts `b_index` was built.
pub fn crossLayerPairsInto(gpa: Allocator, store: *const GeometryStore, a_layer: LayerId, b_index: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void {
    assert(b_index.layer != null);
    _ = try prunePairs(gpa, store, b_index, a_layer, distance, .cross, out);
}

/// Every polygon on the index's layer whose box is within `distance` of row
/// `a`'s, `a` itself among them when it is on that layer, as pairs appended
/// to `out`, ascending and without repeats: `crossLayerPairsInto` one row
/// at a time, for a caller that keeps no list of a whole layer's pairs.
/// Asserts `b_index` was built.
pub fn pairsOfAppend(gpa: Allocator, store: *const GeometryStore, a: PolyId, b_index: *const SpatialIndex, distance: Dbu, out: *std.ArrayList(Pair)) Allocator.Error!void {
    assert(b_index.layer != null and distance >= 0);
    _ = try gatherRow(gpa, store, b_index, distance, a, .cross, out);
}

/// Every row of the index's layer whose box shares a point with `box`,
/// appended to `out`, ascending and without repeats. Asserts `ix` was built.
pub fn rowsInAppend(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, box: Bbox, out: *std.ArrayList(u32)) Allocator.Error!void {
    assert(ix.layer != null and box.xlo <= box.xhi and box.ylo <= box.yhi);
    const from = out.items.len;
    for (ix.levels.items) |*level| {
        const f = level.cells(ix.extent, box, 0);
        for (f[2]..f[3] + 1) |row| for (f[0]..f[1] + 1) |col| {
            const k = level.bucket(row, col);
            for (ix.rows.items[ix.bucket_start.items[k]..ix.bucket_start.items[k + 1]]) |r| {
                if (box.within(store.polyBbox(@fromBackingInt(r)), 0)) try out.append(gpa, r);
            }
        };
    }
    const found = out.items[from..];
    std.mem.sortUnstable(u32, found, {}, std.sort.asc(u32));
    var kept: usize = 0;
    for (found) |r| {
        if (kept > 0 and found[kept - 1] == r) continue;
        found[kept] = r;
        kept += 1;
    }
    out.shrinkRetainingCapacity(from + kept);
}

// ---- private ----

/// The size class of a box: the least powers of eight no less than its
/// width and its height.
fn classOf(b: Bbox) u16 {
    return axisClass(b.xhi - b.xlo) * axis_classes + axisClass(b.yhi - b.ylo);
}

fn axisClass(extent: i64) u16 {
    assert(extent >= 0);
    if (extent <= 1) return 0;
    const bits: u16 = 64 - @as(u16, @clz(@as(u64, @intCast(extent - 1))));
    const class = (bits + 2) / 3;
    assert(class < axis_classes);
    return class;
}

fn divCeil(a: i64, b: i64) i64 {
    return @divFloor(a + b - 1, b);
}

/// The cells a coordinate range touches, clamped to the grid (cells past the
/// edge hold nothing, so folding them onto the border loses no row).
fn cellSpan(lo: i64, hi: i64, origin: i64, cell: i64, cells: u32) [2]u32 {
    const last: i64 = cells - 1;
    const a = @min(@divFloor(@max(lo - origin, 0), cell), last);
    const b = @min(@divFloor(@max(hi - origin, 0), cell), last);
    return .{ @intCast(a), @intCast(b) };
}

fn pairLess(_: void, p: Pair, q: Pair) bool {
    return p.key() < q.key();
}

/// The rows `ix` holds within `distance` of each row of `layer`, as pairs
/// ascending without repeats, into `out`. With `.same`, `ix` holds `layer`
/// itself and only `a < b` is emitted. Returns how many filed rows it
/// compared.
fn prunePairs(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, layer: LayerId, distance: Dbu, comptime mode: Same, out: *std.ArrayList(Pair)) Allocator.Error!u64 {
    assert(distance >= 0);
    out.clearRetainingCapacity();
    const rows = store.polysOnLayer(layer);
    var compared: u64 = 0;
    for (rows.start..rows.end) |row| {
        const a: PolyId = @fromBackingInt(@intCast(row));
        compared += try gatherRow(gpa, store, ix, distance, a, mode, out);
    }
    if (builtin.mode == .debug) assertComplete(store, ix.layer.?, layer, distance, mode, out.items);
    return compared;
}

/// Appends row `a`'s pairs, ascending and without repeats; returns how many
/// filed rows it compared.
fn gatherRow(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, distance: Dbu, a: PolyId, comptime mode: Same, out: *std.ArrayList(Pair)) Allocator.Error!u64 {
    const from = out.items.len;
    var compared: u64 = 0;
    for (ix.levels.items) |*l| compared += try gatherLevel(gpa, store, ix, l, distance, a, mode, out);
    // A box filed under several cells is gathered from each.
    const found = out.items[from..];
    std.mem.sortUnstable(Pair, found, {}, pairLess);
    var kept: usize = 0;
    for (found) |p| {
        if (kept > 0 and found[kept - 1].key() == p.key()) continue;
        found[kept] = p;
        kept += 1;
    }
    out.shrinkRetainingCapacity(from + kept);
    return compared;
}

/// On up to 4096 row pairs, the brute-force scan the index exists to avoid:
/// no pair of boxes within `distance` may be missing.
fn assertComplete(store: *const GeometryStore, b_layer: LayerId, a_layer: LayerId, distance: Dbu, comptime mode: Same, pairs: []const Pair) void {
    const ar = store.polysOnLayer(a_layer);
    const br = store.polysOnLayer(b_layer);
    if (@as(u64, ar.len()) * br.len() > 1 << 12) return;
    for (ar.start..ar.end) |a| for (br.start..br.end) |b| {
        if (mode == .same and a >= b) continue;
        const p: Pair = .{ .a = @fromBackingInt(@intCast(a)), .b = @fromBackingInt(@intCast(b)) };
        if (!store.polyBbox(p.a).within(store.polyBbox(p.b), distance)) continue;
        assert(std.sort.binarySearch(Pair, pairs, p, struct {
            fn order(want: Pair, item: Pair) std.math.Order {
                return std.math.order(want.key(), item.key());
            }
        }.order) != null);
    };
}

/// Appends every row of one level within `distance` of `a`, paired with
/// `a`; returns how many it compared.
fn gatherLevel(gpa: Allocator, store: *const GeometryStore, ix: *const SpatialIndex, level: *const Level, distance: Dbu, a: PolyId, comptime mode: Same, out: *std.ArrayList(Pair)) Allocator.Error!u64 {
    const a_box = store.polyBbox(a);
    // Two boxes within the distance share a grid point once one is grown by
    // it, so they share a cell; past the extent there is no box.
    const f = level.cells(ix.extent, a_box, distance);
    var compared: u64 = 0;
    for (f[2]..f[3] + 1) |row| for (f[0]..f[1] + 1) |col| {
        const k = level.bucket(row, col);
        const seg = ix.rows.items[ix.bucket_start.items[k]..ix.bucket_start.items[k + 1]];
        // Ascending rows: `b > a` is a suffix, which also drops the self-pair.
        const from = switch (mode) {
            .same => std.sort.partitionPoint(u32, seg, @backingInt(a), struct {
                fn atOrBefore(ra: u32, item: u32) bool {
                    return item <= ra;
                }
            }.atOrBefore),
            .cross => 0,
        };
        compared += seg.len - from;
        for (seg[from..]) |r| {
            const b: PolyId = @fromBackingInt(r);
            if (a_box.within(store.polyBbox(b), distance)) try out.append(gpa, .{ .a = a, .b = b });
        }
    };
    return compared;
}

// ---- tests ----

fn mix(v0: u64) u64 {
    var v = v0 +% 0x9E37_79B9_7F4A_7C15;
    v = (v ^ (v >> 30)) *% 0xBF58_476D_1CE4_E5B9;
    v = (v ^ (v >> 27)) *% 0x94D0_49BB_1331_11EB;
    return v ^ (v >> 31);
}

/// Two sizes of square jittered over a lattice of 400-unit cells, two
/// interleaved layers.
fn corpus(gpa: Allocator, seed: u64, cells: u64, store: *GeometryStore) Allocator.Error!void {
    var builder: @import("store.zig").GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    const origins = [2][2]i64{ .{ 0, 0 }, .{ 170, 90 } };
    for (origins, 0..) |o, layer| {
        for (0..cells) |row| for (0..cells) |col| {
            const draw = mix(seed ^ (row << 20) ^ col);
            if (draw & 1 == 0) continue;
            const side: u64 = if (draw & 2 == 0) 80 else 200;
            const room = 400 - side;
            const x: i64 = o[0] + @as(i64, @intCast(col * 400 + (draw >> 8) % room));
            const y: i64 = o[1] + @as(i64, @intCast(row * 400 + (draw >> 30) % room));
            const s: i64 = @intCast(side);
            _ = try builder.push(gpa, @fromBackingInt(@intCast(layer)), &.{ x, x + s, x + s, x }, &.{ y, y, y + s, y + s });
        };
    }
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try builder.finish(gpa, 2, store, &perm);
}

fn allPairs(gpa: Allocator, store: *const GeometryStore, a_layer: LayerId, b_layer: LayerId, distance: Dbu, comptime mode: Same) Allocator.Error!std.ArrayList(Pair) {
    var want: std.ArrayList(Pair) = .empty;
    const ar = store.polysOnLayer(a_layer);
    const br = store.polysOnLayer(b_layer);
    for (ar.start..ar.end) |a| for (br.start..br.end) |b| {
        if (mode == .same and a >= b) continue;
        const p: Pair = .{ .a = @fromBackingInt(@intCast(a)), .b = @fromBackingInt(@intCast(b)) };
        if (store.polyBbox(p.a).within(store.polyBbox(p.b), distance)) try want.append(gpa, p);
    };
    return want;
}

test "same layer pairs equal the all pairs scan" {
    // Oracle: the O(n^2) scan of the exact box predicate, same layer.
    const gpa = std.testing.allocator;
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    try corpus(gpa, 92, 12, &store);
    var ix: SpatialIndex = .empty;
    defer ix.deinit(gpa);
    try ix.build(gpa, &store, @fromBackingInt(0));
    var out: std.ArrayList(Pair) = .empty;
    defer out.deinit(gpa);
    for ([_]Dbu{ 0, 25, 250, 2_000 }) |d| {
        try candidatePairsInto(gpa, &store, &ix, d, &out);
        var want = try allPairs(gpa, &store, @fromBackingInt(0), @fromBackingInt(0), d, .same);
        defer want.deinit(gpa);
        try std.testing.expectEqualSlices(Pair, want.items, out.items);
    }
}

test "cross layer pairs equal the all pairs scan" {
    // Oracle: the O(n^2) scan of the exact box predicate, cross layer.
    const gpa = std.testing.allocator;
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    try corpus(gpa, 93, 10, &store);
    var ix: SpatialIndex = .empty;
    defer ix.deinit(gpa);
    try ix.build(gpa, &store, @fromBackingInt(1));
    var out: std.ArrayList(Pair) = .empty;
    defer out.deinit(gpa);
    for ([_]Dbu{ 0, 30, 400 }) |d| {
        try crossLayerPairsInto(gpa, &store, @fromBackingInt(0), &ix, d, &out);
        var want = try allPairs(gpa, &store, @fromBackingInt(0), @fromBackingInt(1), d, .cross);
        defer want.deinit(gpa);
        try std.testing.expect(want.items.len > 0);
        try std.testing.expectEqualSlices(Pair, want.items, out.items);
    }
}

test "wide and long boxes leave the other pairs' cost alone" {
    // Oracle: a count, and the O(n^2) scan of the exact box predicate for the
    // pairs. `side x side` cells of a pad and a wire four cells long, with a
    // rail across the die in every row, 16 to 64 cells a side: the rows
    // compared per box stay under one bound as the layout grows. Filed by
    // the widest box of the layer, half the boxes share a few cells.
    const gpa = std.testing.allocator;
    var out: std.ArrayList(Pair) = .empty;
    defer out.deinit(gpa);
    for ([_]usize{ 16, 64 }) |side| {
        var builder: @import("store.zig").GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        const layer: LayerId = @fromBackingInt(0);
        for (0..side) |r| {
            const y: i64 = @intCast(r * 1000);
            const end: i64 = @intCast(side * 500);
            _ = try builder.push(gpa, layer, &.{ 0, end, end, 0 }, &.{ y, y, y + 200, y + 200 });
            for (0..side) |c| {
                const x: i64 = @intCast(c * 500);
                _ = try builder.push(gpa, layer, &.{ x, x + 100, x + 100, x }, &.{ y + 300, y + 300, y + 400, y + 400 });
                _ = try builder.push(gpa, layer, &.{ x + 200, x + 250, x + 250, x + 200 }, &.{ y, y, y + 4000, y + 4000 });
            }
        }
        var store: GeometryStore = .empty;
        defer store.deinit(gpa);
        var perm: std.ArrayList(u32) = .empty;
        defer perm.deinit(gpa);
        try builder.finish(gpa, 1, &store, &perm);
        var ix: SpatialIndex = .empty;
        defer ix.deinit(gpa);
        try ix.build(gpa, &store, layer);
        const compared = try prunePairs(gpa, &store, &ix, layer, 100, .same, &out);
        try std.testing.expect(compared <= 100 * store.layerBboxes(layer).len);
        if (side > 16) continue;
        var want = try allPairs(gpa, &store, layer, layer, 100, .same);
        defer want.deinit(gpa);
        try std.testing.expectEqualSlices(Pair, want.items, out.items);
    }
}
