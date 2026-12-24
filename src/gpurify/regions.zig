//! Region-level parallelism: one local DRC rule's shapes dealt into
//! regions that share nothing, each region a store of its own that the
//! rule runs over as a separate job, the findings moved back to the flat
//! store's rows. In: the flat store, the rule's layers and its halo (how
//! close two shapes must come before one can change the other's verdict,
//! `hier_drc.kinds.haloOf`). Out: per region its flat rows
//! (`Assignment`), a region's store (`subStore`), and its findings in flat
//! rows (`toFlat`).
//!
//! A region is a union of whole clusters, never a cut through geometry:
//! rows whose boxes come within the halo of each other on both axes
//! (touching at 0), transitively, over every layer the rule reads, are one
//! cluster. A finding of a local kind reads one cluster (the per-cell
//! route's own condition for these kinds), so each finding lies in exactly
//! one region, with the point, measures and rows the flat run gives, and
//! the rule's `examined` sums over regions. Clusters go to regions in the
//! x order of their box centres, cut at equal shares of the rows; `shift`
//! moves every cut, so a test can move the region grid and hold the report
//! fixed. A layer drawn as one connected figure (a power grid) is one
//! cluster, and its rule one region.
//!
//! Contents:
//! - `pub const max_clustered`: the most layers `assign` and `clusterInto` take
//! - `pub const Assignment = struct`, `deinit`, `regionCount`, `of(a: *const Assignment, region: u16) []const PolyId`
//! - `pub fn layersOf(rule: Rule, out: *[7]LayerId) []const LayerId`
//! - `pub fn splittable(rule: Rule, store: *const GeometryStore, min_rows: u32) ?Dbu`
//! - `pub fn assign(gpa: Allocator, store: *const GeometryStore, layers: []const LayerId, halo: Dbu, regions: u16, shift: u32) Allocator.Error!Assignment`
//! - `pub fn clusterInto(gpa: Allocator, store: *const GeometryStore, layers: []const LayerId, halo: Dbu, parent: []u32) Allocator.Error!void`
//! - `pub fn subStore(gpa: Allocator, store: *const GeometryStore, rows: []const PolyId, out: *GeometryStore) Allocator.Error!void`
//! - `pub fn toFlat(v: *Violations, rows: []const PolyId) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const SpatialIndex = geom.index.SpatialIndex;
const Pair = geom.index.Pair;
const check = @import("check");
const Rule = check.drc.Rule;
const Violations = check.report.Violations;
const no_shape = check.report.no_shape;
const route = @import("hier_drc/root.zig").kinds;

/// The most layers `clusterInto` and `assign` take: a rule's own and, for a
/// net rule (incremental/cache.zig), the drawn layers its derived layers take
/// their nets from.
pub const max_clustered = 14;

/// One rule's regions: each region's flat rows, ascending, CSR by region.
/// Invariant: `start` is `regions + 1` offsets into `rows`, and every row
/// of the rule's layers is in exactly one region.
pub const Assignment = struct {
    start: []u32 = &.{},
    rows: []PolyId = &.{},

    pub fn deinit(a: *Assignment, gpa: Allocator) void {
        gpa.free(a.start);
        gpa.free(a.rows);
        a.* = .{};
    }

    pub fn regionCount(a: *const Assignment) u16 {
        assert(a.start.len >= 1);
        return @intCast(a.start.len - 1);
    }

    /// Region `region`'s flat rows, ascending. Asserts the region exists.
    pub fn of(a: *const Assignment, region: u16) []const PolyId {
        assert(region < a.regionCount());
        return a.rows[a.start[region]..a.start[region + 1]];
    }
};

/// The most layers one rule reads (`check.drc.rule_layers.Layers`).
const max_layers = 7;

/// The distinct layers `rule` reads, ascending, in `out`.
pub fn layersOf(rule: Rule, out: *[max_layers]LayerId) []const LayerId {
    const read = check.drc.rule_layers.layersOf(rule);
    var n: usize = 0;
    for (read.main ++ read.more) |maybe| if (maybe) |l| {
        if (std.mem.indexOfScalar(LayerId, out[0..n], l) != null) continue;
        out[n] = l;
        n += 1;
    };
    std.mem.sort(LayerId, out[0..n], {}, lessLayer);
    assert(n <= max_layers);
    return out[0..n];
}

/// The rule's halo when it may run region by region, else null: its kind
/// local (the per-cell route's table, which the hierarchical differential
/// holds), every layer it reads computed, made of polygons and, unless the
/// kind measures any angle alike, rectilinear (a kind that picks its
/// method by the layer's angles must see the whole layer's), and at least
/// `min_rows` rows over those layers, below which the split costs more
/// than it saves.
pub fn splittable(rule: Rule, store: *const GeometryStore, min_rows: u32) ?Dbu {
    const halo = route.haloOf(rule) orelse return null;
    assert(halo >= 0);
    var buf: [max_layers]LayerId = undefined;
    const layers = layersOf(rule, &buf);
    if (layers.len == 0) return null;
    var rows: u64 = 0;
    for (layers) |l| {
        if (@backingInt(l) >= store.layerCount()) return null;
        if (store.isUncomputed(l) or store.edgesOnLayer(l).len != 0) return null;
        rows += store.polysOnLayer(l).len();
    }
    if (rows < min_rows or rows == 0) return null;
    if (!route.anyAngle(std.meta.activeTag(rule))) for (layers) |l| if (!rectilinear(store, l)) return null;
    return halo;
}

/// Clusters `layers`' rows (module doc) and deals the clusters into
/// `regions` regions, by the x of their box centres, `shift` rows past an
/// equal share. Asserts `layers` ascending, distinct and at most
/// `max_clustered`, at least one region and one row.
pub fn assign(gpa: Allocator, store: *const GeometryStore, layers: []const LayerId, halo: Dbu, regions: u16, shift: u32) Allocator.Error!Assignment {
    assert(regions >= 1);
    assert(halo >= 0);
    assert(layers.len >= 1 and layers.len <= max_clustered);
    for (layers[1..], layers[0 .. layers.len - 1]) |b, a| assert(@backingInt(a) < @backingInt(b));
    // Local index: the layers' rows one after another, so ascending local
    // is ascending flat.
    var base: [max_clustered + 1]u32 = undefined;
    base[0] = 0;
    for (layers, 0..) |l, k| base[k + 1] = base[k] + store.polysOnLayer(l).len();
    const n = base[layers.len];
    assert(n >= 1);
    const parent = try gpa.alloc(u32, n);
    defer gpa.free(parent);
    try clusterInto(gpa, store, layers, halo, parent);
    // Per cluster (by its root): its box and row count.
    const box = try gpa.alloc(Bbox, n);
    defer gpa.free(box);
    const count = try gpa.alloc(u32, n);
    defer gpa.free(count);
    @memset(box, Bbox.empty);
    @memset(count, 0);
    for (0..n) |i| {
        const root = parent[i];
        box[root] = box[root].merge(store.polyBbox(flatOf(store, layers, &base, @intCast(i))));
        count[root] += 1;
    }
    // Clusters in x order of their centres, ties by root: deterministic.
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    for (count, 0..) |c, r| if (c > 0) try roots.append(gpa, @intCast(r));
    std.mem.sort(u32, roots.items, box, byCentre);
    // Each cluster's region, kept in `count` (a root's slot, free now).
    var before: u64 = 0;
    for (roots.items) |r| {
        const rows = count[r];
        const at = (before + shift) % n;
        count[r] = @intCast(at * regions / n);
        before += rows;
    }
    assert(before == n);
    var out: Assignment = .{};
    errdefer out.deinit(gpa);
    out.start = try gpa.alloc(u32, @as(usize, regions) + 1);
    out.rows = try gpa.alloc(PolyId, n);
    @memset(out.start, 0);
    for (parent) |root| out.start[count[root] + 1] += 1;
    for (out.start[1..], out.start[0..regions]) |*s, prev| s.* += prev;
    // Filled in ascending local order, so each region ascends.
    const fill = try gpa.dupe(u32, out.start[0..regions]);
    defer gpa.free(fill);
    for (parent, 0..) |root, i| {
        const r = count[root];
        out.rows[fill[r]] = flatOf(store, layers, &base, @intCast(i));
        fill[r] += 1;
    }
    assert(out.start[regions] == n);
    assert(std.mem.eql(u32, fill, out.start[1..]));
    return out;
}

/// Each of `layers`' rows (ascending, distinct; local index: the layers'
/// rows one after another, so ascending local is ascending flat) gets its
/// cluster's root in `parent`: the cluster's least local index. A cluster
/// is the rows whose boxes come within `halo` of each other on both axes
/// (touching at 0), transitively, on a layer and across two. Asserts
/// `parent` has one slot per row.
pub fn clusterInto(gpa: Allocator, store: *const GeometryStore, layers: []const LayerId, halo: Dbu, parent: []u32) Allocator.Error!void {
    assert(halo >= 0);
    var base: [max_clustered + 1]u32 = undefined;
    base[0] = 0;
    for (layers, 0..) |l, k| base[k + 1] = base[k] + store.polysOnLayer(l).len();
    assert(parent.len == base[layers.len]);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    var indexes: [max_clustered]SpatialIndex = @splat(.empty);
    defer for (&indexes) |*ix| ix.deinit(gpa);
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(gpa);
    for (layers, 0..) |l, k| {
        try indexes[k].build(gpa, store, l);
        try geom.index.candidatePairsInto(gpa, store, &indexes[k], halo, &pairs);
        for (pairs.items) |p| join(parent, localOf(store, layers, &base, p.a), localOf(store, layers, &base, p.b));
    }
    for (layers, 0..) |a, k| for (layers[k + 1 ..], k + 1..) |_, m| {
        try geom.index.crossLayerPairsInto(gpa, store, a, &indexes[m], halo, &pairs);
        for (pairs.items) |p| join(parent, localOf(store, layers, &base, p.a), localOf(store, layers, &base, p.b));
    };
    for (parent, 0..) |*p, i| p.* = find(parent, @intCast(i));
    for (parent, 0..) |p, i| assert(p <= i);
}

/// A store holding `rows` of `store` and nothing else, in the same order,
/// on the same layer ids, the same layers uncomputed or left out: row `k` of
/// `out` is `rows[k]`. Empty when memory runs out. Asserts `rows` ascending.
pub fn subStore(gpa: Allocator, store: *const GeometryStore, rows: []const PolyId, out: *GeometryStore) Allocator.Error!void {
    out.* = .empty;
    // Empty again for the caller, whose own `deinit` follows.
    errdefer {
        out.deinit(gpa);
        out.* = .empty;
    }
    const layer_count = store.layerCount();
    var verts: usize = 0;
    for (rows, 0..) |r, k| {
        if (k > 0) assert(@backingInt(rows[k - 1]) < @backingInt(r));
        verts += store.polyVerts(r).xs.len;
    }
    try out.verts_x.ensureTotalCapacityPrecise(gpa, verts);
    try out.verts_y.ensureTotalCapacityPrecise(gpa, verts);
    try out.poly_layer.ensureTotalCapacityPrecise(gpa, rows.len);
    try out.poly_vert_start.ensureTotalCapacityPrecise(gpa, rows.len);
    try out.poly_vert_len.ensureTotalCapacityPrecise(gpa, rows.len);
    try out.poly_bbox.ensureTotalCapacityPrecise(gpa, rows.len);
    try out.layer_start.appendNTimes(gpa, 0, layer_count + 1);
    try out.edge_layer_start.appendNTimes(gpa, 0, layer_count + 1);
    try out.uncomputed.appendSlice(gpa, store.uncomputed.items);
    try out.skipped.appendSlice(gpa, store.skipped.items);
    try out.skipped_names.appendSlice(gpa, store.skipped_names.items);
    for (rows) |r| {
        const ring = store.polyVerts(r);
        out.poly_layer.appendAssumeCapacity(store.polyLayer(r));
        out.poly_vert_start.appendAssumeCapacity(@intCast(out.verts_x.items.len));
        out.poly_vert_len.appendAssumeCapacity(@intCast(ring.xs.len));
        out.poly_bbox.appendAssumeCapacity(store.polyBbox(r));
        out.verts_x.appendSliceAssumeCapacity(ring.xs);
        out.verts_y.appendSliceAssumeCapacity(ring.ys);
        out.layer_start.items[@backingInt(store.polyLayer(r)) + 1] += 1;
    }
    for (1..layer_count + 1) |l| out.layer_start.items[l] += out.layer_start.items[l - 1];
    assert(out.polyCount() == rows.len);
    assert(out.layer_start.items[layer_count] == rows.len);
}

/// Moves `v`'s shape ids from a region store's rows to the flat rows
/// `rows` names (`subStore`'s order). Asserts each id names a row.
pub fn toFlat(v: *Violations, rows: []const PolyId) void {
    for ([_][]PolyId{ v.shape_a.items, v.shape_b.items }) |column| for (column) |*id| {
        if (id.* == no_shape) continue;
        assert(@backingInt(id.*) < rows.len);
        id.* = rows[@backingInt(id.*)];
    };
    assert(v.shape_a.items.len == v.len());
}

// ---- private ----

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

/// Whether every edge of every row on `layer` is horizontal or vertical.
fn rectilinear(store: *const GeometryStore, layer: LayerId) bool {
    const rows = store.polysOnLayer(layer);
    for (rows.start..rows.end) |r| {
        const ring = store.polyVerts(@fromBackingInt(@as(u32, @intCast(r))));
        for (ring.xs, ring.ys, 0..) |x, y, i| {
            const j = if (i + 1 == ring.xs.len) 0 else i + 1;
            if (x != ring.xs[j] and y != ring.ys[j]) return false;
        }
    }
    return true;
}

/// A flat row's local index: its layer's base plus its place on the layer.
fn localOf(store: *const GeometryStore, layers: []const LayerId, base: []const u32, row: PolyId) u32 {
    const layer = store.polyLayer(row);
    const k = std.mem.indexOfScalar(LayerId, layers, layer).?;
    return base[k] + @backingInt(row) - store.polysOnLayer(layer).start;
}

/// A local index's flat row.
fn flatOf(store: *const GeometryStore, layers: []const LayerId, base: []const u32, local: u32) PolyId {
    var k: usize = 0;
    while (local >= base[k + 1]) k += 1;
    assert(k < layers.len);
    return @fromBackingInt(store.polysOnLayer(layers[k]).start + local - base[k]);
}

/// The root of `i`'s set, halving the path on the way.
fn find(parent: []u32, i: u32) u32 {
    var x = i;
    // Each step at least halves the path; a path never exceeds the rows.
    for (0..parent.len) |_| {
        if (parent[x] == x) return x;
        parent[x] = parent[parent[x]];
        x = parent[x];
    }
    unreachable;
}

/// One set from `a`'s and `b`'s: the smaller root under the larger's
/// lowest, so roots are each set's least index whatever the pair order.
fn join(parent: []u32, a: u32, b: u32) void {
    const ra = find(parent, a);
    const rb = find(parent, b);
    if (ra == rb) return;
    if (ra < rb) parent[rb] = ra else parent[ra] = rb;
    assert(find(parent, a) == find(parent, b));
}

/// Cluster order: the x of the box centre (twice it, exact), then the root.
fn byCentre(box: []const Bbox, a: u32, b: u32) bool {
    const ca = @as(i128, box[a].xlo) + box[a].xhi;
    const cb = @as(i128, box[b].xlo) + box[b].xhi;
    if (ca != cb) return ca < cb;
    return a < b;
}
