//! Each flat net's home: the instance whose subtree draws every shape
//! the net's values read, or the top. In: the flat store, its nets, the
//! owners (owners.zig), the reach (routes.zig), the nets kept at the top.
//! Out: one home per net; and, for an engine that prices a piece by its
//! neighbourhood, the nets within the reach of a top net.
//!
//! A net's home is its polygons' common owner when every polygon of
//! another net within the reach of one of them has that owner too:
//! nothing from outside the instance comes near the net, so the master
//! extracts it as the flat layout does (routes.zig, the context rule).
//! Otherwise, and for a net kept at the top (a labelled net, a field
//! solved one, one within the reach of a field-solved one), it is the
//! top. The pairs are rectangles (pieces.zig) within the reach
//! (`geom.index`), a superset of the pairs any engine reads, on every
//! pair of read layers, so a plate over another layer counts as near.
//!
//! Contents:
//! - `pub const Request = struct { store, pieces, owners, poly_net, forced, spreads, reach }`, `reach` a `routes.Reaches`
//! - `pub fn homesInto(scratch: Allocator, req: Request, out: []u32) Allocator.Error!void`
//! - `pub fn contextInto(scratch: Allocator, req: Request, homes: []const u32, neighbours: bool, nets: []bool, polys: []bool) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const index = geom.index;
const owners_ = @import("owners.zig");
const Owners = owners_.Owners;
const top = owners_.top;
const routes = @import("routes.zig");
const Pieces = @import("pieces.zig").Pieces;

/// What a net's home is decided from.
pub const Request = struct {
    store: *const GeometryStore,
    /// The store's read layers as rectangles.
    pieces: *const Pieces,
    owners: *const Owners,
    /// The flat store's per-polygon net, `maxInt(u32)` for none.
    poly_net: []const u32,
    /// Per net: kept at the top whatever its shapes.
    forced: []const bool,
    /// Per net: every net within the reach of it is kept at the top too.
    spreads: []const bool,
    reach: routes.Reaches,
};

/// No polygon of the net seen yet.
const unset: u32 = std.math.maxInt(u32) - 1;
const no_net: u32 = std.math.maxInt(u32);

/// The boxes within the reach on each pair of read layers, a layer with
/// itself first, then with every layer above it.
const Walk = struct {
    gpa: Allocator,
    req: Request,
    indexes: []index.SpatialIndex,
    pairs: std.ArrayList(index.Pair) = .empty,
    /// The read layers of the pairs `next` returned last: `a` on `ka`.
    ka: usize = 0,
    kb: usize = 0,
    started: bool = false,

    fn init(gpa: Allocator, req: Request) Allocator.Error!Walk {
        const layers = req.owners.layers;
        const indexes = try gpa.alloc(index.SpatialIndex, layers.len);
        for (indexes) |*ix| ix.* = .empty;
        errdefer gpa.free(indexes);
        for (indexes, layers) |*ix, layer| try ix.build(gpa, req.pieces.store, layer);
        return .{ .gpa = gpa, .req = req, .indexes = indexes };
    }

    fn deinit(w: *Walk) void {
        for (w.indexes) |*ix| ix.deinit(w.gpa);
        w.gpa.free(w.indexes);
        w.pairs.deinit(w.gpa);
    }

    /// The next layer pair's pairs; null after the last. A pair of layers
    /// no element reads together has none.
    fn next(w: *Walk) Allocator.Error!?[]const index.Pair {
        const n = w.indexes.len;
        if (n == 0) return null;
        if (!w.started) {
            w.started = true;
        } else if (w.kb + 1 < n) {
            w.kb += 1;
        } else if (w.ka + 1 < n) {
            w.ka += 1;
            w.kb = w.ka;
        } else return null;
        assert(w.ka <= w.kb and w.kb < n);
        const reach = w.req.reach.of(w.ka, w.kb) orelse return &.{};
        const store = w.req.pieces.store;
        if (w.ka == w.kb) {
            try index.candidatePairsInto(w.gpa, store, &w.indexes[w.ka], reach, &w.pairs);
        } else {
            try index.crossLayerPairsInto(w.gpa, store, w.req.owners.layers[w.ka], &w.indexes[w.kb], reach, &w.pairs);
        }
        return w.pairs.items;
    }
};

/// Every net's home into `out` (one per net): an instance, or `owners.top`.
/// `O(p + pairs)` for `p` read polygons and the pairs of their pieces.
pub fn homesInto(scratch: Allocator, req: Request, out: []u32) Allocator.Error!void {
    assert(req.forced.len == out.len and req.spreads.len == out.len);
    assert(req.poly_net.len == req.store.polyCount());
    @memset(out, unset);
    const o = req.owners;
    for (o.layers, 0..) |layer, k| {
        const rows = req.store.polysOnLayer(layer);
        for (rows.start..rows.end) |p| {
            const net = req.poly_net[p];
            if (net != no_net) visit(out, net, o.ownerOf(k, @intCast(p)));
        }
    }
    var walk: Walk = try .init(scratch, req);
    defer walk.deinit();
    while (try walk.next()) |pairs| for (pairs) |pair| {
        const p = req.pieces.rowOf(pair.a);
        const q = req.pieces.rowOf(pair.b);
        const np = req.poly_net[p];
        const nq = req.poly_net[q];
        // A polygon on no net (a cut) counts as a shape of its owner.
        if (np == nq) continue;
        if (np != no_net) visit(out, np, if (nq != no_net and req.spreads[nq]) top else o.ownerOf(walk.kb, q));
        if (nq != no_net) visit(out, nq, if (np != no_net and req.spreads[np]) top else o.ownerOf(walk.ka, p));
    };
    for (out, req.forced) |*home, forced| {
        if (forced or home.* == unset) home.* = top;
    }
}

/// What the context reads beyond its own nets' polygons, each within
/// the reach of a polygon of a top net: `nets[n]` for a net not at the
/// top when `neighbours` (the pattern tables read them; their elements
/// are the masters'), and `polys[p]` for a polygon on no net (a cut a top
/// net's resistance passes through) and one within the reach of two top
/// nets, which can stand between them and take their coupling. Both
/// cleared first.
pub fn contextInto(scratch: Allocator, req: Request, homes: []const u32, neighbours: bool, nets: []bool, polys: []bool) Allocator.Error!void {
    assert(homes.len == nets.len);
    assert(polys.len == req.poly_net.len);
    @memset(nets, false);
    @memset(polys, false);
    // Per polygon, the first top net met.
    const met = try scratch.alloc(u32, polys.len);
    defer scratch.free(met);
    @memset(met, no_net);
    var walk: Walk = try .init(scratch, req);
    defer walk.deinit();
    while (try walk.next()) |pairs| for (pairs) |pair| {
        const p = req.pieces.rowOf(pair.a);
        const q = req.pieces.rowOf(pair.b);
        const np = req.poly_net[p];
        const nq = req.poly_net[q];
        if (np == nq) continue;
        const top_p = np != no_net and homes[np] == top;
        const top_q = nq != no_net and homes[nq] == top;
        if (top_p and nq == no_net) polys[q] = true;
        if (top_q and np == no_net) polys[p] = true;
        if (top_p and nq != no_net and !top_q and meet(&met[q], np)) polys[q] = true;
        if (top_q and np != no_net and !top_p and meet(&met[p], nq)) polys[p] = true;
        if (!neighbours) continue;
        if (top_p and nq != no_net and !top_q) nets[nq] = true;
        if (top_q and np != no_net and !top_p) nets[np] = true;
    };
}

// ---- private ----

/// A net's home after seeing one more owner: the first one, or the top
/// once two differ.
fn visit(homes: []u32, net: u32, owner: u32) void {
    const home = &homes[net];
    if (home.* == unset) home.* = owner else if (home.* != owner) home.* = top;
}

/// Whether `net` is a second one after `first`, which it becomes when
/// there was none.
fn meet(first: *u32, net: u32) bool {
    assert(net != no_net);
    if (first.* == no_net) first.* = net;
    return first.* != net;
}

// ---- tests ----

test "a net's home is its owner until a shape of another owner comes within the reach" {
    // Oracle: the module doc's rule on a hand-drawn layer. The top places
    // one cell twice, 100 apart; each draws a 10-wide square at its
    // origin. Net 0 is instance 0's, net 1 instance 1's, net 2 a top
    // wire 15 right of instance 1's square. At reach 10 net 0 and net 1
    // stay home; at reach 20 net 1 meets the wire and goes to the top,
    // net 0 does not.
    const gpa = std.testing.allocator;
    var builder: geom.GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    // The top's own wire first, as the flat store numbers it.
    _ = try builder.push(gpa, @fromBackingInt(0), &.{ 125, 130, 130, 125 }, &.{ 0, 0, 10, 10 });
    _ = try builder.push(gpa, @fromBackingInt(0), &.{ 0, 10, 10, 0 }, &.{ 0, 0, 10, 10 });
    _ = try builder.push(gpa, @fromBackingInt(0), &.{ 100, 110, 110, 100 }, &.{ 0, 0, 10, 10 });
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try builder.finish(gpa, 1, &store, &perm);
    var first = [_]u32{ 0, 0, 2 };
    var master = [_]u32{ 0, 0 };
    var dx = [_]i64{ 0, 100 };
    var dy = [_]i64{ 0, 0 };
    const o: Owners = .{ .layers = &.{@fromBackingInt(0)}, .run_start = @constCast(&[_]u32{ 0, 1 }), .run_each = @constCast(&[_]u32{ 1, 1 }), .run_first = &first, .inst_master = &master, .inst_dx = &dx, .inst_dy = &dy };
    const poly_net = [_]u32{ 2, 0, 1 };
    const none = [_]bool{ false, false, false };
    var homes: [3]u32 = undefined;
    try homesInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &none, .spreads = &none, .reach = .{ .same = &.{10}, .cross = 10 } }, &homes);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, top }, &homes);
    try homesInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &none, .spreads = &none, .reach = .{ .same = &.{20}, .cross = 20 } }, &homes);
    try std.testing.expectEqualSlices(u32, &.{ 0, top, top }, &homes);
    var near: [3]bool = undefined;
    var cut = [_]bool{ true, true, true };
    try contextInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &none, .spreads = &none, .reach = .{ .same = &.{20}, .cross = 20 } }, &homes, true, &near, &cut);
    try std.testing.expectEqualSlices(bool, &.{ false, false, false }, &near);
    try std.testing.expectEqualSlices(bool, &.{ false, false, false }, &cut);
    // Net 0 with nets 1 and 2 at the top and both within reach of it: its
    // square can stand between them. With one top net it cannot.
    for ([_]u32{ top, 1 }, [_]bool{ true, false }) |second, between| {
        try contextInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &none, .spreads = &none, .reach = .{ .same = &.{200}, .cross = 200 } }, &.{ 0, second, top }, false, &near, &cut);
        try std.testing.expectEqualSlices(bool, &.{ false, false, false }, &near);
        try std.testing.expectEqualSlices(bool, &.{ false, between, false }, &cut);
    }
    // Forced and spreading: net 2 spreads to whatever is within its reach.
    const spreads = [_]bool{ false, false, true };
    try homesInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &none, .spreads = &spreads, .reach = .{ .same = &.{30}, .cross = 30 } }, &homes);
    try std.testing.expectEqualSlices(u32, &.{ 0, top, top }, &homes);
    const forced = [_]bool{ true, false, false };
    try homesInto(gpa, .{ .store = &store, .pieces = &.{ .store = &store }, .owners = &o, .poly_net = &poly_net, .forced = &forced, .spreads = &none, .reach = .{ .same = &.{10}, .cross = 10 } }, &homes);
    try std.testing.expectEqualSlices(u32, &.{ top, 1, top }, &homes);
}
