//! Finishing a hierarchical store: the reader's cell, ring and placement
//! columns → each cell's rings sorted by layer, the topological order, the
//! roots, the per (cell, layer) flat counts and boxes, the instance counts,
//! the flat id each layer starts at and the slanted layers. Counted without
//! expanding a placement: an array multiplies its child's counts and spans
//! its corner elements' boxes.
//!
//! Contents:
//! - `pub const Error = error{ CyclicHierarchy, TooManyPolygons, CoordinateOutOfRange, OutOfMemory }`
//! - `pub const max_ids: u64`
//! - `pub fn finish(gpa: Allocator, hs: *HierStore, diag: *CellId) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Bbox = @import("../bbox.zig").Bbox;
const LayerId = @import("../ids.zig").LayerId;
const store = @import("store.zig");
const HierStore = store.HierStore;
const CellId = store.CellId;
const Place = store.Place;
const Rows = store.Rows;

/// Why a store cannot be finished; `diag` names the cell.
pub const Error = error{
    /// A cell reaches itself through its placements.
    CyclicHierarchy,
    /// The roots flatten to more than `max_ids` rings over every layer.
    TooManyPolygons,
    /// A placed box leaves ±`max_abs_dbu` in some cell's frame.
    CoordinateOutOfRange,
    OutOfMemory,
};

/// The most rings the whole layout may flatten to, every layer summed: the
/// flat ids `0 .. max_ids - 1` are `PolyId`'s `u32` rows, `maxInt(u32)`
/// staying the report's `no_shape`. A hierarchical run names a finding's
/// shapes by these ids without building the flat store, so this, not the
/// flattener's 2^28, is its cap; the ids stay `u32`, and no flat column
/// widens for it.
pub const max_ids: u64 = std.math.maxInt(u32);

/// Layer rows as `layerRowsInto` computes them, before the layout by cell.
const Table = struct {
    id: std.ArrayList(LayerId) = .empty,
    own: std.ArrayList(Rows) = .empty,
    flat: std.ArrayList(u32) = .empty,
    box: std.ArrayList(Bbox) = .empty,

    fn deinit(t: *Table, gpa: Allocator) void {
        t.id.deinit(gpa);
        t.own.deinit(gpa);
        t.flat.deinit(gpa);
        t.box.deinit(gpa);
    }

    fn append(t: *Table, gpa: Allocator, id: LayerId, own: Rows, flat: u32, box: Bbox) Allocator.Error!void {
        try t.id.append(gpa, id);
        try t.own.append(gpa, own);
        try t.flat.append(gpa, flat);
        try t.box.append(gpa, box);
    }
};

/// Fills the derived tables of `hs` (module doc), replacing any earlier
/// ones. Asserts the reader's columns are consistent: CSR offsets as long
/// as the cell count plus one, every placement's child a cell, every count
/// at least one.
pub fn finish(gpa: Allocator, hs: *HierStore, diag: *CellId) Error!void {
    const n = hs.cellCount();
    assert(hs.cell_ref_start.items.len == n + 1);
    assert(hs.ring_layer.items.len == hs.cell_ring_start.items[n]);
    try sortRings(gpa, hs);
    try topoInto(gpa, hs, diag);
    try layerRowsInto(gpa, hs, diag);
    try layerStartsInto(gpa, hs, diag);
    try instancesInto(gpa, hs);
    try slantedInto(gpa, hs);
    assert(hs.topo.items.len == n and hs.instances.items.len == n);
    assert(hs.cell_layer_start.items.len == n + 1);
    assert(hs.layer_start.items.len == @as(usize, hs.layer_count) + 1);
}

// ---- private ----

/// Each cell's rings stably by layer, so one layer's own rings are one
/// range in file order (the order the flattener emits them in).
fn sortRings(gpa: Allocator, hs: *HierStore) Allocator.Error!void {
    const total = hs.ring_layer.items.len;
    const perm = try gpa.alloc(u32, total);
    defer gpa.free(perm);
    for (perm, 0..) |*p, i| p.* = @intCast(i);
    for (0..hs.cellCount()) |c| {
        const run = perm[hs.cell_ring_start.items[c]..hs.cell_ring_start.items[c + 1]];
        std.mem.sort(u32, run, hs.ring_layer.items, byLayer);
    }
    inline for (.{ "ring_layer", "ring_vert_start", "ring_vert_len", "ring_bbox" }) |name| {
        const col = @field(hs, name).items;
        const copy = try gpa.dupe(@TypeOf(col[0]), col);
        defer gpa.free(copy);
        for (col, perm) |*dst, src| dst.* = copy[src];
    }
}

fn byLayer(layers: []const LayerId, a: u32, b: u32) bool {
    return @backingInt(layers[a]) < @backingInt(layers[b]);
}

/// `hs.topo`: children before parents (Kahn's order over the number of
/// placements still unplaced below each cell); `hs.roots`: cells no
/// placement names, in cell order. A cycle leaves cells unordered.
fn topoInto(gpa: Allocator, hs: *HierStore, diag: *CellId) Error!void {
    const n = hs.cellCount();
    hs.topo.clearRetainingCapacity();
    hs.roots.clearRetainingCapacity();
    try hs.topo.ensureTotalCapacity(gpa, n);
    // Parents per child, CSR: a child's placements, by the parent placing them.
    const parent_start = try gpa.alloc(u32, n + 1);
    defer gpa.free(parent_start);
    @memset(parent_start, 0);
    for (hs.ref_child.items) |child| parent_start[@backingInt(child) + 1] += 1;
    for (0..n) |c| parent_start[c + 1] += parent_start[c];
    const parents = try gpa.alloc(u32, hs.ref_child.items.len);
    defer gpa.free(parents);
    const cursor = try gpa.dupe(u32, parent_start[0..n]);
    defer gpa.free(cursor);
    const pending = try gpa.alloc(u32, n);
    defer gpa.free(pending);
    for (0..n) |c| {
        const r = hs.refs(@fromBackingInt(@intCast(c)));
        pending[c] = r.end - r.start;
        for (hs.ref_child.items[r.start..r.end]) |child| {
            parents[cursor[@backingInt(child)]] = @intCast(c);
            cursor[@backingInt(child)] += 1;
        }
        if (parent_start[c] == parent_start[c + 1]) try hs.roots.append(gpa, @fromBackingInt(@intCast(c)));
    }
    for (0..n) |c| if (pending[c] == 0) hs.topo.appendAssumeCapacity(@fromBackingInt(@intCast(c)));
    var next: usize = 0;
    while (next < hs.topo.items.len) : (next += 1) {
        const c = @backingInt(hs.topo.items[next]);
        for (parents[parent_start[c]..parent_start[c + 1]]) |p| {
            pending[p] -= 1;
            if (pending[p] == 0) hs.topo.appendAssumeCapacity(@fromBackingInt(p));
        }
    }
    if (hs.topo.items.len != n) {
        for (pending, 0..) |left, c| if (left != 0) {
            diag.* = @fromBackingInt(@intCast(c));
            break;
        };
        return error.CyclicHierarchy;
    }
}

/// Per cell in topological order: its own layers' counts and boxes merged
/// with each placement's child rows (an array: the child's count times its
/// elements, the box its corner elements span); then laid out by cell, then
/// layer. A dense per-layer scratch is reset through the layers touched.
fn layerRowsInto(gpa: Allocator, hs: *HierStore, diag: *CellId) Error!void {
    const n = hs.cellCount();
    const layers: usize = hs.layer_count;
    const count = try gpa.alloc(u64, layers);
    defer gpa.free(count);
    const box = try gpa.alloc(Bbox, layers);
    defer gpa.free(box);
    const own = try gpa.alloc(Rows, layers);
    defer gpa.free(own);
    @memset(count, 0);
    var touched: std.ArrayList(LayerId) = .empty;
    defer touched.deinit(gpa);
    // Rows in the order cells are computed; `first`/`len` find a cell's.
    const first = try gpa.alloc(u32, n);
    defer gpa.free(first);
    const len = try gpa.alloc(u32, n);
    defer gpa.free(len);
    var rows: Table = .{};
    defer rows.deinit(gpa);
    for (hs.topo.items) |cell| {
        const c = @backingInt(cell);
        touched.clearRetainingCapacity();
        const rr = hs.rings(cell);
        for (rr.start..rr.end) |ring| {
            const l = @backingInt(hs.ring_layer.items[ring]);
            if (count[l] == 0) {
                try touched.append(gpa, hs.ring_layer.items[ring]);
                box[l] = Bbox.empty;
                own[l] = .{ .start = @intCast(ring), .end = @intCast(ring) };
            }
            count[l] += 1;
            own[l].end = @intCast(ring + 1);
            box[l] = box[l].merge(hs.ring_bbox.items[ring]);
        }
        const refs = hs.refs(cell);
        for (refs.start..refs.end) |ref| {
            const child = @backingInt(hs.ref_child.items[ref]);
            const copies = @as(u64, hs.ref_rows.items[ref]) * hs.ref_cols.items[ref];
            assert(copies >= 1);
            for (first[child]..first[child] + len[child]) |k| {
                const l = @backingInt(rows.id.items[k]);
                if (count[l] == 0) {
                    try touched.append(gpa, rows.id.items[k]);
                    box[l] = Bbox.empty;
                    own[l] = .{ .start = rr.end, .end = rr.end };
                }
                count[l] +|= copies *| rows.flat.items[k];
                if (count[l] > max_ids) {
                    diag.* = cell;
                    return error.TooManyPolygons;
                }
                box[l] = box[l].merge(arrayBox(hs, @intCast(ref), rows.box.items[k]) orelse {
                    diag.* = cell;
                    return error.CoordinateOutOfRange;
                });
            }
        }
        std.mem.sortUnstable(LayerId, touched.items, {}, lessLayer);
        first[c] = @intCast(rows.id.items.len);
        len[c] = @intCast(touched.items.len);
        for (touched.items) |layer| {
            const l = @backingInt(layer);
            try rows.append(gpa, layer, own[l], @intCast(count[l]), box[l]);
            count[l] = 0;
        }
    }
    // Laid out by cell: CSR offsets, then each cell's run copied.
    try hs.cell_layer_start.resize(gpa, n + 1);
    hs.cell_layer_start.items[0] = 0;
    for (0..n) |c| hs.cell_layer_start.items[c + 1] = hs.cell_layer_start.items[c] + len[c];
    const total = rows.id.items.len;
    try hs.layer_id.resize(gpa, total);
    try hs.layer_own.resize(gpa, total);
    try hs.layer_flat.resize(gpa, total);
    try hs.layer_box.resize(gpa, total);
    for (0..n) |c| {
        const to = hs.cell_layer_start.items[c];
        const from = first[c];
        @memcpy(hs.layer_id.items[to..][0..len[c]], rows.id.items[from..][0..len[c]]);
        @memcpy(hs.layer_own.items[to..][0..len[c]], rows.own.items[from..][0..len[c]]);
        @memcpy(hs.layer_flat.items[to..][0..len[c]], rows.flat.items[from..][0..len[c]]);
        @memcpy(hs.layer_box.items[to..][0..len[c]], rows.box.items[from..][0..len[c]]);
    }
    assert(hs.cell_layer_start.items[n] == total);
}

/// The box of every element of placement `ref`, given its child's box for
/// one layer: the four corner elements bound the lattice. Null when one
/// leaves the domain.
fn arrayBox(hs: *const HierStore, ref: u32, child_box: Bbox) ?Bbox {
    const rows = hs.ref_rows.items[ref];
    const cols = hs.ref_cols.items[ref];
    var out = Bbox.empty;
    for ([_]u32{ 0, rows - 1 }) |r| for ([_]u32{ 0, cols - 1 }) |c| {
        out = out.merge(hs.elementPlace(ref, r, c).applyBox(child_box) orelse return null);
    };
    return out;
}

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

/// `hs.layer_start`: the flat id of each layer's first ring, the flat
/// store's order (layer, then the roots in cell order, then the walk), so
/// layer `l` starts after every ring of every layer below it: the sum of
/// the roots' flat counts on those layers. The last entry is the total,
/// at most `max_ids`.
fn layerStartsInto(gpa: Allocator, hs: *HierStore, diag: *CellId) Error!void {
    const layers: usize = hs.layer_count;
    try hs.layer_start.resize(gpa, layers + 1);
    const per = hs.layer_start.items[1..];
    @memset(per, 0);
    var total: u64 = 0;
    for (hs.roots.items) |root| {
        const r = hs.layerRows(root);
        for (hs.layer_id.items[r.start..r.end], hs.layer_flat.items[r.start..r.end]) |id, flat| {
            per[@backingInt(id)] += flat;
            total += flat;
            if (total > max_ids) {
                diag.* = root;
                return error.TooManyPolygons;
            }
        }
    }
    hs.layer_start.items[0] = 0;
    for (1..layers + 1) |l| hs.layer_start.items[l] += hs.layer_start.items[l - 1];
    assert(hs.layer_start.items[layers] == total);
}

/// Each cell's flat placements: a root once, a child its parents' counts
/// times the elements placing it, parents first (reverse topological).
fn instancesInto(gpa: Allocator, hs: *HierStore) Allocator.Error!void {
    try hs.instances.resize(gpa, hs.cellCount());
    @memset(hs.instances.items, 0);
    for (hs.roots.items) |r| hs.instances.items[@backingInt(r)] = 1;
    var i = hs.topo.items.len;
    while (i > 0) {
        i -= 1;
        const cell = hs.topo.items[i];
        const mine = hs.instances.items[@backingInt(cell)];
        assert(mine > 0);
        const refs = hs.refs(cell);
        for (refs.start..refs.end) |ref| {
            const copies = @as(u64, hs.ref_rows.items[ref]) * hs.ref_cols.items[ref];
            const slot = &hs.instances.items[@backingInt(hs.ref_child.items[ref])];
            slot.* +|= mine *| copies;
        }
    }
}

/// The layers holding a ring with an edge neither horizontal nor vertical.
fn slantedInto(gpa: Allocator, hs: *HierStore) Allocator.Error!void {
    hs.slanted.clearRetainingCapacity();
    const seen = try gpa.alloc(bool, hs.layer_count);
    defer gpa.free(seen);
    @memset(seen, false);
    for (0..hs.ring_layer.items.len) |ring| {
        const l = @backingInt(hs.ring_layer.items[ring]);
        if (seen[l]) continue;
        const v = hs.ringVerts(@intCast(ring));
        for (v[0], v[1], 0..) |x, y, k| {
            const next = (k + 1) % v[0].len;
            if (x != v[0][next] and y != v[1][next]) seen[l] = true;
        }
    }
    for (seen, 0..) |s, l| if (s) try hs.slanted.append(gpa, @fromBackingInt(@intCast(l)));
}
