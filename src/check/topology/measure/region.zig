//! A terminal's region and the boundary it shares with a gate. In: store
//! rows (an outer and its hole rows) on one layer. Out: the groups of rows
//! that touch (`Regions`), a group merged into one figure (`regionInto`),
//! and exact measures of merged figures: area, perimeter, and the length
//! of boundary two figures share (`sharedLength`). No standard: the shared
//! edge is the one KLayout's `DeviceExtractorMOS3Transistor` measures, the
//! gate's edges in common with its diffusions' (`rgate.edges() &
//! rdiff.edges()`).
//!
//! Contents:
//! - `pub const Regions = struct`, `deinit`, `addLayer`, `rootOf(r: *const Regions, row: PolyId) PolyId`,
//!   `membersOf(r: *const Regions, root: PolyId) []const u64`, `rowOf(key: u64) PolyId`
//! - `pub const none: PolyId`: no row
//! - `pub const Scratch = struct`, `deinit`
//! - `pub const Figure = struct { area2: DbuArea, perimeter: Dbu }`
//! - `pub fn regionInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, rows: []const PolyId, s: *Scratch, out: *ValidatedLayer) Allocator.Error!bool`
//! - `pub fn figureOf(v: *const ValidatedLayer) Figure`
//! - `pub fn sharedLength(a: *const ValidatedLayer, b: *const ValidatedLayer) Dbu`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const GeometryStoreBuilder = geom.GeometryStoreBuilder;
const ValidatedLayer = geom.ValidatedLayer;
const SpatialIndex = geom.index.SpatialIndex;
const Pair = geom.index.Pair;
const ops = geom.ops;
const Holes = @import("../../rects.zig").Holes;
const meet = @import("../meet.zig");
const net = @import("../net.zig");

/// The touching groups of the measured layers' rows. A group is named by
/// its lowest row (its root); a row alone is its own group. Invariant:
/// `root` has one slot per store row, `none` off every measured layer and
/// on a hole row; `member` holds each grouped row once, as `root << 32 |
/// row`, ascending.
pub const Regions = struct {
    root: std.ArrayList(PolyId) = .empty,
    member: std.ArrayList(u64) = .empty,
    /// The layers added, each once.
    layers: std.ArrayList(LayerId) = .empty,

    pub fn deinit(r: *Regions, gpa: Allocator) void {
        r.root.deinit(gpa);
        r.member.deinit(gpa);
        r.layers.deinit(gpa);
    }

    /// Groups `layer`'s rows by touch (as `meet.polysIntersect` decides, a
    /// shared point enough), unless already added. `index` must be built on
    /// `layer` of `store`.
    pub fn addLayer(r: *Regions, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, index: *const SpatialIndex, layer: LayerId) Allocator.Error!void {
        assert(index.layer.? == layer);
        if (std.mem.indexOfScalar(LayerId, r.layers.items, layer) != null) return;
        try r.layers.append(gpa, layer);
        if (r.root.items.len == 0) {
            try r.root.resize(gpa, store.polyCount());
            @memset(r.root.items, none);
        }
        assert(r.root.items.len == store.polyCount());
        const rows = store.polysOnLayer(layer);
        const parent = try gpa.alloc(u32, rows.len());
        defer gpa.free(parent);
        for (parent, 0..) |*p, i| p.* = @intCast(i);
        var pairs: std.ArrayList(Pair) = .empty;
        defer pairs.deinit(gpa);
        var touching: std.ArrayList(Pair) = .empty;
        defer touching.deinit(gpa);
        try geom.index.candidatePairsInto(gpa, store, index, 0, &pairs);
        try meet.retainIntersectingInto(gpa, store, holes, pairs.items, &touching);
        for (touching.items) |p| {
            if (holes.isHole(p.a) or holes.isHole(p.b)) continue;
            const a = find(parent, @backingInt(p.a) - rows.start);
            const b = find(parent, @backingInt(p.b) - rows.start);
            // The lower slot is the root, so a group is named by its lowest row.
            parent[@max(a, b)] = @min(a, b);
        }
        for (0..rows.len()) |i| {
            const row: PolyId = @fromBackingInt(@intCast(rows.start + i));
            if (holes.isHole(row)) continue;
            const root = rows.start + find(parent, @intCast(i));
            r.root.items[@backingInt(row)] = @fromBackingInt(root);
            try r.member.append(gpa, @as(u64, root) << 32 | @backingInt(row));
        }
        std.mem.sortUnstable(u64, r.member.items, {}, std.sort.asc(u64));
    }

    /// The group of a row of an added layer; `none` for any other row.
    pub fn rootOf(r: *const Regions, row: PolyId) PolyId {
        const i = @backingInt(row);
        return if (i < r.root.items.len) r.root.items[i] else none;
    }

    /// The rows of the group named `root`, each as `root << 32 | row`.
    pub fn membersOf(r: *const Regions, root: PolyId) []const u64 {
        const key = @as(u64, @backingInt(root)) << 32;
        const from = std.sort.lowerBound(u64, r.member.items, key, orderU64);
        const to = std.sort.upperBound(u64, r.member.items, key | std.math.maxInt(u32), orderU64);
        assert(from <= to);
        return r.member.items[from..to];
    }

    /// The row of a `membersOf` key.
    pub fn rowOf(key: u64) PolyId {
        return @fromBackingInt(@truncate(key));
    }
};

/// No row: a row on no measured layer, or a hole.
pub const none: PolyId = @fromBackingInt(std.math.maxInt(u32));

/// `regionInto`'s working store and layers, reused across calls.
pub const Scratch = struct {
    builder: GeometryStoreBuilder = .empty,
    store: GeometryStore = .empty,
    permutation: std.ArrayList(u32) = .empty,
    pieces: ValidatedLayer = .empty,
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        s.builder.deinit(gpa);
        s.store.deinit(gpa);
        s.permutation.deinit(gpa);
        s.pieces.deinit(gpa);
        s.xs.deinit(gpa);
        s.ys.deinit(gpa);
    }
};

/// A merged figure's twice-area (holes out) and the length of every ring.
pub const Figure = struct { area2: DbuArea, perimeter: Dbu };

/// `rows` (outers of one layer; their holes come with them) merged into
/// one region, into `out` (cleared and refilled): outers counter-clockwise,
/// holes clockwise, abutting and overlapping pieces one figure. False, and
/// `out` empty, when a ring does not validate at any angle (a store that
/// was validated never has one). Asserts at least one row.
pub fn regionInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, rows: []const PolyId, s: *Scratch, out: *ValidatedLayer) Allocator.Error!bool {
    assert(rows.len > 0);
    s.builder.deinit(gpa);
    s.builder = .empty;
    for (rows) |row| {
        assert(!holes.isHole(row));
        try pushOriented(gpa, s, store, row, .ccw);
        for (holes.holesOf(row)) |hole| try pushOriented(gpa, s, store, hole, .cw);
    }
    try s.builder.finish(gpa, 1, &s.store, &s.permutation);
    const layer: LayerId = @fromBackingInt(0);
    const target = if (rows.len == 1) out else &s.pieces;
    if (try geom.view.validateLayer(gpa, &s.store, layer, .any, target) != null) {
        out.clear();
        return false;
    }
    if (rows.len > 1) try geom.boolean.unionInto(gpa, &s.pieces, &ValidatedLayer.empty, out);
    assert(out.len() > 0);
    return true;
}

/// The area and perimeter of every polygon of `v`; a diagonal edge's
/// length rounded down, as the marker's own perimeter is.
pub fn figureOf(v: *const ValidatedLayer) Figure {
    var area2: DbuArea = 0;
    var perimeter: Dbu = 0;
    for (0..v.len()) |i| {
        const p = v.get(@intCast(i));
        for (0..p.ringCount()) |k| {
            const ring = p.ring(@intCast(k));
            area2 += ops.area2(ring.xs, ring.ys);
            for (0..ring.xs.len) |e| perimeter += segLength(ops.ringEdge(ring.xs, ring.ys, e));
        }
    }
    // Outers counter-clockwise, holes clockwise and inside them.
    assert(area2 >= 0);
    assert(perimeter >= 0);
    return .{ .area2 = area2, .perimeter = perimeter };
}

/// The length of boundary `a` and `b` share with material on opposite
/// sides: every pair of their edges on one line running opposite ways
/// (both validated, material on each edge's left), summed over the
/// overlap. Overlapping material shares no such edge. Exact on axis-aligned
/// edges; a diagonal overlap's length is rounded down.
/// ponytail: every edge of `a` against every edge of `b`, a gate and one
/// diffusion, tens of edges each; sort by line if a region has thousands.
pub fn sharedLength(a: *const ValidatedLayer, b: *const ValidatedLayer) Dbu {
    var total: Dbu = 0;
    for (0..a.len()) |i| {
        const pa = a.get(@intCast(i));
        for (0..b.len()) |j| {
            const pb = b.get(@intCast(j));
            if (!pa.bbox().overlaps(pb.bbox())) continue;
            for (0..pa.ringCount()) |ka| for (0..pb.ringCount()) |kb| {
                total += ringsShared(pa.ring(@intCast(ka)), pb.ring(@intCast(kb)));
            };
        }
    }
    assert(total >= 0);
    return total;
}

// ---- private ----

fn orderU64(want: u64, item: u64) std.math.Order {
    return std.math.order(want, item);
}

/// The root of `at` in a parent forest whose roots are the lowest.
fn find(parent: []const u32, at: u32) u32 {
    var i = at;
    var steps: usize = 0;
    while (parent[i] != i) : (steps += 1) {
        assert(steps < parent.len);
        i = parent[i];
    }
    return i;
}

/// Pushes one store row's ring into `s.builder` wound `want`.
fn pushOriented(gpa: Allocator, s: *Scratch, store: *const GeometryStore, row: PolyId, want: ops.Winding) Allocator.Error!void {
    const r = store.polyVerts(row);
    const twice = ops.area2(r.xs, r.ys);
    const ccw = twice > 0;
    if (ccw == (want == .ccw)) {
        _ = try s.builder.push(gpa, @fromBackingInt(0), r.xs, r.ys);
        return;
    }
    s.xs.clearRetainingCapacity();
    s.ys.clearRetainingCapacity();
    try s.xs.appendSlice(gpa, r.xs);
    try s.ys.appendSlice(gpa, r.ys);
    std.mem.reverse(Dbu, s.xs.items);
    std.mem.reverse(Dbu, s.ys.items);
    _ = try s.builder.push(gpa, @fromBackingInt(0), s.xs.items, s.ys.items);
}

fn segLength(e: ops.Seg) Dbu {
    const dx: DbuArea = e.b.x - e.a.x;
    const dy: DbuArea = e.b.y - e.a.y;
    return ops.isqrt(dx * dx + dy * dy);
}

/// The shared length of two rings' edges, as `sharedLength` defines it.
fn ringsShared(a: ops.Ring, b: ops.Ring) Dbu {
    var total: Dbu = 0;
    for (0..a.xs.len) |i| {
        const ea = ops.ringEdge(a.xs, a.ys, i);
        for (0..b.xs.len) |j| total += edgesShared(ea, ops.ringEdge(b.xs, b.ys, j));
    }
    return total;
}

/// The overlap of `b` with `a` where both lie on one line running opposite
/// ways; zero otherwise.
fn edgesShared(a: ops.Seg, b: ops.Seg) Dbu {
    if (ops.cross(a.a, a.b, b.a) != 0 or ops.cross(a.a, a.b, b.b) != 0) return 0;
    const dx: DbuArea = a.b.x - a.a.x;
    const dy: DbuArea = a.b.y - a.a.y;
    const along = struct {
        fn t(o: ops.Point, d: [2]DbuArea, p: ops.Point) DbuArea {
            return (@as(DbuArea, p.x) - o.x) * d[0] + (@as(DbuArea, p.y) - o.y) * d[1];
        }
    }.t;
    const d = [2]DbuArea{ dx, dy };
    const end = dx * dx + dy * dy;
    const tb_a = along(a.a, d, b.a);
    const tb_b = along(a.a, d, b.b);
    // Running the same way is overlapping material, never a shared edge.
    if (tb_b >= tb_a) return 0;
    const lo = @max(0, tb_b);
    const hi = @min(end, tb_a);
    if (hi <= lo) return 0;
    // The overlap's ends are ends of `a` or `b`, so its length is exact.
    const from = if (tb_b > 0) b.b else a.a;
    const to = if (tb_a < end) b.a else a.b;
    return segLength(.{ .a = from, .b = to });
}

// ---- tests ----

test "edges shared: opposite collinear runs overlap, same-way runs and parallel lines do not" {
    // Oracle: hand-worked overlaps on one line.
    const a: ops.Seg = .{ .a = .{ .x = 0, .y = 0 }, .b = .{ .x = 10, .y = 0 } };
    try std.testing.expectEqual(@as(Dbu, 6), edgesShared(a, .{ .a = .{ .x = 8, .y = 0 }, .b = .{ .x = 2, .y = 0 } }));
    try std.testing.expectEqual(@as(Dbu, 10), edgesShared(a, .{ .a = .{ .x = 15, .y = 0 }, .b = .{ .x = -5, .y = 0 } }));
    try std.testing.expectEqual(@as(Dbu, 3), edgesShared(a, .{ .a = .{ .x = 3, .y = 0 }, .b = .{ .x = -5, .y = 0 } }));
    try std.testing.expectEqual(@as(Dbu, 0), edgesShared(a, .{ .a = .{ .x = 2, .y = 0 }, .b = .{ .x = 8, .y = 0 } }));
    try std.testing.expectEqual(@as(Dbu, 0), edgesShared(a, .{ .a = .{ .x = 8, .y = 1 }, .b = .{ .x = 2, .y = 1 } }));
    try std.testing.expectEqual(@as(Dbu, 0), edgesShared(a, .{ .a = .{ .x = 12, .y = 0 }, .b = .{ .x = 10, .y = 0 } }));
}
