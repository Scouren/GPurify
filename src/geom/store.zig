//! The one place a polygon lives. In: rings as `(layer, xs, ys)` in arrival
//! order (`GeometryStoreBuilder.push`), and derived layers appended whole.
//! Out: `GeometryStore`, one column per field, rows grouped by layer, and
//! the arrival permutation. Ported from crates/geom/src/store.rs;
//! `firstVertex` moved down from check/erc.
//!
//! Contents:
//! - `pub const Rows = struct { start: u32, end: u32 }`, `Rows.len(r: Rows) u32`
//! - `pub const GeometryStore = struct`, `GeometryStore.empty`, `deinit`,
//!   `polyCount(s: *const GeometryStore) u32`, `layerCount(s: *const GeometryStore) u32`,
//!   `polysOnLayer(s: *const GeometryStore, layer: LayerId) Rows`,
//!   `polyVerts(s: *const GeometryStore, poly: PolyId) Ring`,
//!   `polyBbox(s: *const GeometryStore, poly: PolyId) Bbox`,
//!   `polyLayer(s: *const GeometryStore, poly: PolyId) LayerId`,
//!   `layerBboxes(s: *const GeometryStore, layer: LayerId) []const Bbox`,
//!   `polyContainsPoint(s: *const GeometryStore, poly: PolyId, p: Point) bool`,
//!   `firstVertex(s: *const GeometryStore, poly: PolyId) Point`,
//!   `markUncomputed(s: *GeometryStore, gpa: Allocator, layer: LayerId) Allocator.Error!void`,
//!   `clearUncomputed(s: *GeometryStore, layer: LayerId) void`,
//!   `isUncomputed(s: *const GeometryStore, layer: LayerId) bool`,
//!   `skip(s: *GeometryStore, gpa: Allocator, layer: LayerId, name: []const u8) Allocator.Error!void`, `isSkipped(s: *const GeometryStore, layer: LayerId) bool`,
//!   `edgesOnLayer(s: *const GeometryStore, layer: LayerId) []const Seg`,
//!   `appendEdges(s: *GeometryStore, gpa: Allocator, layer: LayerId, edges: []const Seg) Allocator.Error!void`,
//!   `appendLayer(s: *GeometryStore, gpa: Allocator, layer: LayerId, xs: []const Dbu, ys: []const Dbu, vert_start: []const u32, vert_len: []const u32) Allocator.Error!void`,
//!   `cutBack(s: *GeometryStore, gpa: Allocator, first: LayerId) void`,
//!   `moveExact(s: *GeometryStore, from: Allocator, to: Allocator) Allocator.Error!GeometryStore`
//! - `pub const GeometryStoreBuilder = struct`, `GeometryStoreBuilder.empty`, `deinit`,
//!   `ensureUnusedCapacity(b: *GeometryStoreBuilder, gpa: Allocator, polys: usize, verts: usize) Allocator.Error!void`,
//!   `push(b: *GeometryStoreBuilder, gpa: Allocator, layer: LayerId, xs: []const Dbu, ys: []const Dbu) Allocator.Error!u32`,
//!   `finish(b: *const GeometryStoreBuilder, gpa: Allocator, layer_count: u16, store: *GeometryStore, permutation: *std.ArrayList(u32)) Allocator.Error!void`,
//!   `finishAs(b: *const GeometryStoreBuilder, gpa: Allocator, from: *const GeometryStore, store: *GeometryStore, permutation: *std.ArrayList(u32)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dbu = @import("dbu.zig").Dbu;
const Bbox = @import("bbox.zig").Bbox;
const ids = @import("ids.zig");
const LayerId = ids.LayerId;
const PolyId = ids.PolyId;
const ops = @import("ops.zig");
const Point = ops.Point;
const Ring = ops.Ring;
const Seg = ops.Seg;

/// A run of store rows, `start..end`.
pub const Rows = struct {
    start: u32,
    end: u32,

    pub fn len(r: Rows) u32 {
        return r.end - r.start;
    }
};

/// Flat layout geometry: one row per ring, a column per field, rows grouped
/// by layer so a layer is one range (`polysOnLayer`). A row is one stored
/// ring, not yet a polygon: a hole is its own clockwise row, bound to its
/// outer only by validation. Rows are immutable once stored and layers only
/// appended, so a `PolyId` stays valid for the store's life.
///
/// Invariants: `layer_start` and `edge_layer_start` are CSR offsets,
/// `layer_count + 1` long (empty only in `empty`); row `i`'s vertices are
/// `verts_*[poly_vert_start[i]..][0..poly_vert_len[i]]` and its box their
/// box; `uncomputed` ascends.
pub const GeometryStore = struct {
    verts_x: std.ArrayList(Dbu) = .empty,
    verts_y: std.ArrayList(Dbu) = .empty,
    poly_layer: std.ArrayList(LayerId) = .empty,
    poly_vert_start: std.ArrayList(u32) = .empty,
    poly_vert_len: std.ArrayList(u32) = .empty,
    poly_bbox: std.ArrayList(Bbox) = .empty,
    layer_start: std.ArrayList(u32) = .empty,
    /// Edge layers' segments, material left of travel, grouped by layer.
    edges: std.ArrayList(Seg) = .empty,
    edge_layer_start: std.ArrayList(u32) = .empty,
    /// Derived layers that could not be computed; each stays empty.
    uncomputed: std.ArrayList(LayerId) = .empty,
    /// Per layer, 0, or one past where its name starts in `skipped_names` if
    /// it was left out because nothing will read it (`skip`); empty when
    /// none was.
    skipped: std.ArrayList(u32) = .empty,
    /// The names of the layers left out, each ended by a zero byte: what a
    /// reader of one stops with.
    skipped_names: std.ArrayList(u8) = .empty,

    pub const empty: GeometryStore = .{};

    pub fn deinit(s: *GeometryStore, gpa: Allocator) void {
        inline for (@typeInfo(GeometryStore).@"struct".field_names) |name| @field(s, name).deinit(gpa);
    }

    /// Polygon rows over every layer.
    pub fn polyCount(s: *const GeometryStore) u32 {
        return @intCast(s.poly_layer.items.len);
    }

    /// The `layer_count` given to `finish`, empty layers included.
    pub fn layerCount(s: *const GeometryStore) u32 {
        return @intCast(@max(s.layer_start.items.len, 1) - 1);
    }

    /// One layer's rows. Asserts the layer is in the table, so "no such
    /// layer" never reads as "empty layer", and stops on one left out.
    pub fn polysOnLayer(s: *const GeometryStore, layer: LayerId) Rows {
        const l = @backingInt(layer);
        assert(l < s.layerCount());
        if (s.isSkipped(layer)) stopOnSkipped(s, layer);
        return .{ .start = s.layer_start.items[l], .end = s.layer_start.items[l + 1] };
    }

    /// One row's ring, open.
    pub fn polyVerts(s: *const GeometryStore, poly: PolyId) Ring {
        const i = @backingInt(poly);
        const start = s.poly_vert_start.items[i];
        const len = s.poly_vert_len.items[i];
        return .{ .xs = s.verts_x.items[start..][0..len], .ys = s.verts_y.items[start..][0..len] };
    }

    pub fn polyBbox(s: *const GeometryStore, poly: PolyId) Bbox {
        return s.poly_bbox.items[@backingInt(poly)];
    }

    pub fn polyLayer(s: *const GeometryStore, poly: PolyId) LayerId {
        return s.poly_layer.items[@backingInt(poly)];
    }

    /// One layer's boxes in row order: element `i` is row `start + i`.
    pub fn layerBboxes(s: *const GeometryStore, layer: LayerId) []const Bbox {
        const rows = s.polysOnLayer(layer);
        return s.poly_bbox.items[rows.start..rows.end];
    }

    /// Whether `p` lies inside one row's ring, boundary inclusive (labels sit
    /// on corners and edges). Reads that ring only: a point in a hole is
    /// inside its outer row.
    pub fn polyContainsPoint(s: *const GeometryStore, poly: PolyId, p: Point) bool {
        const r = s.polyVerts(poly);
        return ops.pointInRing(r.xs, r.ys, p);
    }

    /// A point on a row for a violation: vertex zero, which lies on the
    /// shape (a box corner of an L sits in the notch).
    pub fn firstVertex(s: *const GeometryStore, poly: PolyId) Point {
        const r = s.polyVerts(poly);
        return .{ .x = r.xs[0], .y = r.ys[0] };
    }

    /// Marks a derived layer that could not be computed. It stays empty, and
    /// validating it is the `uncomputed` defect, so every rule that reads it
    /// refuses and nothing else is touched.
    pub fn markUncomputed(s: *GeometryStore, gpa: Allocator, layer: LayerId) Allocator.Error!void {
        const at = std.sort.lowerBound(LayerId, s.uncomputed.items, layer, orderLayer);
        if (at < s.uncomputed.items.len and s.uncomputed.items[at] == layer) return;
        try s.uncomputed.insert(gpa, at, layer);
    }

    /// Lifts `markUncomputed` from `layer` before a later pass computes it
    /// (a layer derived from the nets, after extraction). Asserts it was marked.
    pub fn clearUncomputed(s: *GeometryStore, layer: LayerId) void {
        const at = std.sort.binarySearch(LayerId, s.uncomputed.items, layer, orderLayer).?;
        _ = s.uncomputed.orderedRemove(at);
        assert(!s.isUncomputed(layer));
    }

    pub fn isUncomputed(s: *const GeometryStore, layer: LayerId) bool {
        return std.sort.binarySearch(LayerId, s.uncomputed.items, layer, orderLayer) != null;
    }

    /// Leaves out a derived layer the run said nothing reads, or nothing but
    /// the layers already made from it: it holds nothing, and a reader stops
    /// the run by the layer's `name`, in every build mode, rather than find
    /// it empty. Asserts the layer holds nothing yet.
    pub fn skip(s: *GeometryStore, gpa: Allocator, layer: LayerId, name: []const u8) Allocator.Error!void {
        assert(s.polysOnLayer(layer).len() == 0 and s.edgesOnLayer(layer).len == 0);
        assert(std.mem.findScalar(u8, name, 0) == null);
        try s.skipped_names.ensureUnusedCapacity(gpa, name.len + 1);
        if (s.skipped.items.len == 0) try s.skipped.appendNTimes(gpa, 0, s.layerCount());
        s.skipped.items[@backingInt(layer)] = @intCast(s.skipped_names.items.len + 1);
        s.skipped_names.appendSliceAssumeCapacity(name);
        s.skipped_names.appendAssumeCapacity(0);
    }

    pub fn isSkipped(s: *const GeometryStore, layer: LayerId) bool {
        const l = @backingInt(layer);
        return l < s.skipped.items.len and s.skipped.items[l] != 0;
    }

    /// The name `skip` was given for `layer`. Asserts it was left out.
    fn skippedName(s: *const GeometryStore, layer: LayerId) []const u8 {
        assert(s.isSkipped(layer));
        return std.mem.sliceTo(s.skipped_names.items[s.skipped.items[@backingInt(layer)] - 1 ..], 0);
    }

    /// One edge layer's segments; empty on a polygon layer. Stops on one
    /// left out.
    pub fn edgesOnLayer(s: *const GeometryStore, layer: LayerId) []const Seg {
        const l = @backingInt(layer);
        assert(l < s.layerCount());
        if (s.isSkipped(layer)) stopOnSkipped(s, layer);
        return s.edges.items[s.edge_layer_start.items[l]..s.edge_layer_start.items[l + 1]];
    }

    /// Appends one whole edge layer's segments. Asserts no later layer holds
    /// segments yet.
    pub fn appendEdges(s: *GeometryStore, gpa: Allocator, layer: LayerId, edges: []const Seg) Allocator.Error!void {
        const l = @backingInt(layer);
        assert(l < s.layerCount());
        assert(s.edge_layer_start.items[l] == s.edges.items.len);
        assert(s.edges.items.len + edges.len <= std.math.maxInt(u32));
        try s.edges.appendSlice(gpa, edges);
        for (s.edge_layer_start.items[l + 1 ..]) |*offset| offset.* += @intCast(edges.len);
    }

    /// Appends one whole layer's rings after every stored row: ring `i` is
    /// `xs[vert_start[i]..][0..vert_len[i]]` and the same of `ys`. How
    /// derived layers are added, in ascending id order, after `finish`; the
    /// rings are stored as given, not validated. Asserts parallel columns,
    /// every run inside `xs`, and that no later layer holds rows yet (they
    /// would land in another layer's range). On error the store is unchanged.
    pub fn appendLayer(s: *GeometryStore, gpa: Allocator, layer: LayerId, xs: []const Dbu, ys: []const Dbu, vert_start: []const u32, vert_len: []const u32) Allocator.Error!void {
        const l = @backingInt(layer);
        assert(xs.len == ys.len and vert_start.len == vert_len.len);
        assert(l < s.layerCount());
        assert(s.layer_start.items[l] == s.polyCount());
        // A wrapped cursor would hand `polyVerts` another polygon's coordinates.
        assert(s.verts_x.items.len + xs.len <= std.math.maxInt(u32));
        const rings = vert_start.len;
        try s.verts_x.ensureUnusedCapacity(gpa, xs.len);
        try s.verts_y.ensureUnusedCapacity(gpa, ys.len);
        try s.poly_layer.ensureUnusedCapacity(gpa, rings);
        try s.poly_vert_start.ensureUnusedCapacity(gpa, rings);
        try s.poly_vert_len.ensureUnusedCapacity(gpa, rings);
        try s.poly_bbox.ensureUnusedCapacity(gpa, rings);

        const base: u32 = @intCast(s.verts_x.items.len);
        s.verts_x.appendSliceAssumeCapacity(xs);
        s.verts_y.appendSliceAssumeCapacity(ys);
        for (vert_start, vert_len) |start, len| {
            assert(start + len <= xs.len);
            s.poly_layer.appendAssumeCapacity(layer);
            s.poly_vert_start.appendAssumeCapacity(base + start);
            s.poly_vert_len.appendAssumeCapacity(len);
            s.poly_bbox.appendAssumeCapacity(.ofPoints(xs[start..][0..len], ys[start..][0..len]));
        }
        // Every later layer was empty, so its offset moves by the same amount.
        for (s.layer_start.items[l + 1 ..]) |*offset| offset.* += @intCast(rings);
    }

    /// Empties every layer from `first` on, and forgets which of them were
    /// left out or could not be computed: the store as it was before the
    /// first of them was appended. Gives their memory back.
    pub fn cutBack(s: *GeometryStore, gpa: Allocator, first: LayerId) void {
        const l = @backingInt(first);
        assert(l <= s.layerCount());
        const polys = s.layer_start.items[l];
        const verts = if (polys == s.polyCount()) s.verts_x.items.len else s.poly_vert_start.items[polys];
        s.verts_x.shrinkAndFree(gpa, verts);
        s.verts_y.shrinkAndFree(gpa, verts);
        s.poly_layer.shrinkAndFree(gpa, polys);
        s.poly_vert_start.shrinkAndFree(gpa, polys);
        s.poly_vert_len.shrinkAndFree(gpa, polys);
        s.poly_bbox.shrinkAndFree(gpa, polys);
        @memset(s.layer_start.items[l..], polys);
        const edges = s.edge_layer_start.items[l];
        s.edges.shrinkAndFree(gpa, edges);
        @memset(s.edge_layer_start.items[l..], edges);
        s.uncomputed.shrinkRetainingCapacity(std.sort.lowerBound(LayerId, s.uncomputed.items, first, orderLayer));
        // Drawn layers are never left out, and `first` is the first derived.
        if (s.skipped.items.len > 0) assert(std.mem.allEqual(u32, s.skipped.items[0..l], 0));
        s.skipped.clearRetainingCapacity();
        s.skipped_names.clearRetainingCapacity();
        assert(s.polyCount() == polys and s.verts_x.items.len == s.verts_y.items.len);
    }

    /// The store moved from `from`, which holds it, to `to`, every column
    /// holding exactly its rows: for a store built and derived on a freeing
    /// allocator and kept in an arena, which cannot take back what a column
    /// grew past. Each column is freed once copied, so one column is held
    /// twice at a time and never the store. `s` is left empty, on failure too.
    pub fn moveExact(s: *GeometryStore, from: Allocator, to: Allocator) Allocator.Error!GeometryStore {
        const polys = s.polyCount();
        const layers = s.layerCount();
        var out: GeometryStore = .empty;
        errdefer out.deinit(to);
        defer {
            s.deinit(from);
            s.* = .empty;
        }
        inline for (@typeInfo(GeometryStore).@"struct".field_names) |name| {
            const column = &@field(s, name);
            @field(out, name) = .fromOwnedSlice(try to.dupe(@TypeOf(column.items[0]), column.items));
            assert(@field(out, name).capacity == column.items.len);
            column.clearAndFree(from);
        }
        assert(out.polyCount() == polys and out.layerCount() == layers);
        return out;
    }
};

/// Accumulates rings in arrival order; `finish` sorts them by layer into a
/// `GeometryStore`. Row `i` is `verts_*[poly_vert_start[i]..][0..poly_vert_len[i]]`.
pub const GeometryStoreBuilder = struct {
    verts_x: std.ArrayList(Dbu) = .empty,
    verts_y: std.ArrayList(Dbu) = .empty,
    poly_layer: std.ArrayList(LayerId) = .empty,
    poly_vert_start: std.ArrayList(u32) = .empty,
    poly_vert_len: std.ArrayList(u32) = .empty,

    pub const empty: GeometryStoreBuilder = .{};

    pub fn deinit(b: *GeometryStoreBuilder, gpa: Allocator) void {
        inline for (@typeInfo(GeometryStoreBuilder).@"struct".field_names) |name| @field(b, name).deinit(gpa);
    }

    /// Room for `polys` more rings of `verts` vertices in total, so a reader
    /// that knows its counts allocates once.
    pub fn ensureUnusedCapacity(b: *GeometryStoreBuilder, gpa: Allocator, polys: usize, verts: usize) Allocator.Error!void {
        try b.verts_x.ensureUnusedCapacity(gpa, verts);
        try b.verts_y.ensureUnusedCapacity(gpa, verts);
        try b.poly_layer.ensureUnusedCapacity(gpa, polys);
        try b.poly_vert_start.ensureUnusedCapacity(gpa, polys);
        try b.poly_vert_len.ensureUnusedCapacity(gpa, polys);
    }

    /// Appends one open ring (no repeated closing vertex) and returns its
    /// arrival row, the value `finish`'s permutation maps back to.
    /// Counter-clockwise is an outer and clockwise a hole; nothing is checked
    /// until validation. Asserts parallel columns and that the totals fit
    /// `u32` (unequal columns would pair one polygon's x with the next's y).
    pub fn push(b: *GeometryStoreBuilder, gpa: Allocator, layer: LayerId, xs: []const Dbu, ys: []const Dbu) Allocator.Error!u32 {
        assert(xs.len == ys.len);
        // The run's end must fit too, or `finish`'s u32 cursor wraps.
        assert(b.verts_x.items.len + xs.len <= std.math.maxInt(u32));
        assert(b.poly_layer.items.len < std.math.maxInt(u32));
        try b.ensureUnusedCapacity(gpa, 1, xs.len);
        const row: u32 = @intCast(b.poly_layer.items.len);
        b.poly_vert_start.appendAssumeCapacity(@intCast(b.verts_x.items.len));
        b.poly_vert_len.appendAssumeCapacity(@intCast(xs.len));
        b.verts_x.appendSliceAssumeCapacity(xs);
        b.verts_y.appendSliceAssumeCapacity(ys);
        b.poly_layer.appendAssumeCapacity(layer);
        return row;
    }

    /// Sorts the rings by layer, stably, into `store` and computes their
    /// boxes; `permutation[new_row] == old_row` (both cleared and refilled),
    /// so a reader permutes its own per-ring columns by it. `layer_count`
    /// comes from the deck: a layer with no shapes still gets an empty
    /// range, and derived layers can be appended later. `O(rings + vertices
    /// + layer_count)`. Asserts every ring's layer is below `layer_count`.
    pub fn finish(b: *const GeometryStoreBuilder, gpa: Allocator, layer_count: u16, store: *GeometryStore, permutation: *std.ArrayList(u32)) Allocator.Error!void {
        const rows = b.poly_layer.items.len;
        store.deinit(gpa);
        store.* = .empty;
        // Left empty, not freed and stale: the caller still deinits it.
        errdefer {
            store.deinit(gpa);
            store.* = .empty;
        }
        try store.layer_start.appendNTimes(gpa, 0, @as(usize, layer_count) + 1);
        try store.edge_layer_start.appendNTimes(gpa, 0, @as(usize, layer_count) + 1);
        const starts = store.layer_start.items;
        // A histogram offset by one, prefix-summed in place into CSR offsets.
        for (b.poly_layer.items) |layer| {
            assert(@backingInt(layer) < layer_count);
            starts[@as(usize, @backingInt(layer)) + 1] += 1;
        }
        for (0..layer_count) |l| starts[l + 1] += starts[l];

        // Arrivals in ascending order to per-layer cursors: stable.
        const cursor = try gpa.dupe(u32, starts[0..layer_count]);
        defer gpa.free(cursor);
        try permutation.resize(gpa, rows);
        for (b.poly_layer.items, 0..) |layer, old| {
            const slot = &cursor[@backingInt(layer)];
            permutation.items[slot.*] = @intCast(old);
            slot.* += 1;
        }

        try store.verts_x.ensureTotalCapacity(gpa, b.verts_x.items.len);
        try store.verts_y.ensureTotalCapacity(gpa, b.verts_y.items.len);
        try store.poly_layer.ensureTotalCapacity(gpa, rows);
        try store.poly_vert_start.ensureTotalCapacity(gpa, rows);
        try store.poly_vert_len.ensureTotalCapacity(gpa, rows);
        try store.poly_bbox.ensureTotalCapacity(gpa, rows);
        // Coordinates are permuted too, so one layer's runs stay contiguous.
        for (permutation.items) |old| {
            const from = b.poly_vert_start.items[old];
            const len = b.poly_vert_len.items[old];
            const xs = b.verts_x.items[from..][0..len];
            const ys = b.verts_y.items[from..][0..len];
            store.poly_layer.appendAssumeCapacity(b.poly_layer.items[old]);
            store.poly_vert_start.appendAssumeCapacity(@intCast(store.verts_x.items.len));
            store.poly_vert_len.appendAssumeCapacity(len);
            store.poly_bbox.appendAssumeCapacity(.ofPoints(xs, ys));
            store.verts_x.appendSliceAssumeCapacity(xs);
            store.verts_y.appendSliceAssumeCapacity(ys);
        }
        assert(starts[layer_count] == rows);
    }

    /// `finish` for a store made out of `from`'s shapes: with its layers,
    /// and without those the load left out of it, so a reader of one stops
    /// on the copy as it would on `from`.
    pub fn finishAs(b: *const GeometryStoreBuilder, gpa: Allocator, from: *const GeometryStore, store: *GeometryStore, permutation: *std.ArrayList(u32)) Allocator.Error!void {
        try b.finish(gpa, @intCast(from.layerCount()), store, permutation);
        for (0..from.layerCount()) |l| {
            const layer: LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            if (from.isSkipped(layer)) try store.skip(gpa, layer, from.skippedName(layer));
        }
    }
};

// ---- private ----

/// The run said nothing reads `layer`, so what it would hold is not known.
fn stopOnSkipped(s: *const GeometryStore, layer: LayerId) noreturn {
    @branchHint(.cold);
    std.debug.panic("derived layer `{s}` is read, and this run left it out as one nothing would read", .{s.skippedName(layer)});
}

fn orderLayer(a: LayerId, b: LayerId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}
