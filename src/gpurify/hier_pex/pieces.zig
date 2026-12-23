//! The read layers' polygons as rectangles, for asking what lies near
//! what. In: the flat store, the read layers. Out: `Pieces`.
//!
//! A derived layer merges what touches, so one polygon can be a comb over
//! a whole row of cells, and its box covers wires it comes nowhere near.
//! The engines read a net's rectangles, not its drawn polygons
//! (conductor.zig), so nearness is asked of rectangles too: the same
//! vertical slabs they cut, holes left out. A layer with a slanted edge
//! keeps its polygons' own boxes, which only ever say "near" too often;
//! so does a layer that does not validate, which the extraction refuses.
//!
//! Contents:
//! - `pub const Pieces = struct { store, row }`, `rowOf(p: *const Pieces, piece: PolyId) u32`
//! - `pub fn piecesInto(arena: Allocator, store: *const GeometryStore, layers: []const LayerId, out: *Pieces) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;

/// The pieces, a store of their own, each on its polygon's layer.
pub const Pieces = struct {
    store: *const GeometryStore,
    /// Per piece the flat row it is cut from; null when the pieces are the
    /// flat store's polygons themselves.
    row: ?[]const u32 = null,

    /// The flat store's row `piece` is cut from.
    pub fn rowOf(p: *const Pieces, piece: PolyId) u32 {
        return if (p.row) |rows| rows[@backingInt(piece)] else @backingInt(piece);
    }
};

/// The pieces of `layers` into `out`, in `arena`: `store` itself when each
/// of their polygons has four vertices at most.
pub fn piecesInto(arena: Allocator, store: *const GeometryStore, layers: []const LayerId, out: *Pieces) Allocator.Error!void {
    out.* = .{ .store = store };
    const plain = for (layers) |layer| {
        const rows = store.polysOnLayer(layer);
        const most = for (store.poly_vert_len.items[rows.start..rows.end]) |n| {
            if (n > 4) break n;
        } else 0;
        if (most > 4) break false;
    } else true;
    if (plain) return;
    var builder: geom.GeometryStoreBuilder = .empty;
    var from: std.ArrayList(u32) = .empty;
    var valid: geom.ValidatedLayer = .empty;
    var rects: std.ArrayList(geom.Bbox) = .empty;
    var start: std.ArrayList(u32) = .empty;
    for (layers) |layer| {
        if (try geom.view.validateLayer(arena, store, layer, .rectilinear, &valid) != null) {
            const rows = store.polysOnLayer(layer);
            for (rows.start..rows.end) |p| {
                const ring = store.polyVerts(@fromBackingInt(@intCast(p)));
                _ = try builder.push(arena, layer, ring.xs, ring.ys);
                try from.append(arena, @intCast(p));
            }
            continue;
        }
        try geom.rects.decomposeInto(arena, &valid, &rects, &start);
        for (0..valid.len()) |k| for (rects.items[start.items[k]..start.items[k + 1]]) |r| {
            _ = try builder.push(arena, layer, &.{ r.xlo, r.xhi, r.xhi, r.xlo }, &.{ r.ylo, r.ylo, r.yhi, r.yhi });
            try from.append(arena, @backingInt(valid.get(@intCast(k)).row(0)));
        };
    }
    const cut = try arena.create(GeometryStore);
    cut.* = .empty;
    var permutation: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(store.layerCount()), cut, &permutation);
    try cut.skipAs(arena, store);
    assert(permutation.items.len == from.items.len);
    for (permutation.items) |*p| p.* = from.items[p.*];
    out.* = .{ .store = cut, .row = permutation.items };
}

// ---- tests ----

test "a comb is near what its rectangles are near, not what its box covers" {
    // Oracle: the slabs of a hand-drawn L, 0..10 x 0..100 and
    // 10..100 x 90..100: two rectangles, both of row 0; the square at its
    // box's middle keeps its own row. A layer of squares alone is itself.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b: geom.GeometryStoreBuilder = .empty;
    const l0: LayerId = @fromBackingInt(0);
    const l1: LayerId = @fromBackingInt(1);
    _ = try b.push(arena, l0, &.{ 0, 10, 10, 100, 100, 0 }, &.{ 0, 0, 90, 90, 100, 100 });
    _ = try b.push(arena, l0, &.{ 50, 55, 55, 50 }, &.{ 50, 50, 55, 55 });
    _ = try b.push(arena, l1, &.{ 50, 55, 55, 50 }, &.{ 50, 50, 55, 55 });
    var store: GeometryStore = .empty;
    var perm: std.ArrayList(u32) = .empty;
    try b.finish(arena, 2, &store, &perm);
    var p: Pieces = undefined;
    try piecesInto(arena, &store, &.{ l0, l1 }, &p);
    try std.testing.expectEqual(4, p.store.polyCount());
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 1, 2 }, p.row.?);
    var area: geom.DbuArea = 0;
    for (0..2) |k| area += p.store.polyBbox(@fromBackingInt(@intCast(k))).area();
    try std.testing.expectEqual(10 * 100 + 90 * 10, area);
    try piecesInto(arena, &store, &.{l1}, &p);
    try std.testing.expect(p.row == null and p.store == &store);
}
