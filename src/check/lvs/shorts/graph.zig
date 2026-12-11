//! The short analysis's own connectivity: one net's shapes as a graph whose
//! nodes are its conductor shapes and the via cuts landing on them, and
//! whose links are the extraction's joins. In: the store, the extraction's
//! `NetTable` (its joins), every via landing, one net and the selection
//! (a window, layers left out). Out: a `ShapeGraph`, CSR, each neighbour
//! list ascending. Cites: none (the graph form of catalog LVS-005).
//!
//! The extraction joins the two layers a via connects directly, so a cut
//! is no polygon of the net there; here each cut is a node between the two
//! shapes it lands on, so a via can be cut. A hole row is part of its
//! outer polygon: it is the outer's node. Only shapes whose box meets the
//! window and whose layer is not left out are nodes, and only joins between
//! two nodes are links: a route leaving the window, or running through a
//! layer left out, is not in the graph.
//!
//! Contents:
//! - `pub const none: u32`: no node.
//! - `pub const Graph = struct { adj_start, adj }`: a CSR view of undirected links.
//! - `Graph.neighbours(g: Graph, v: u32) []const u32`: a node's neighbours, ascending.
//! - `pub const Role = enum(u8) { cuttable, fixed, source, sink }`: what a node is to one pair.
//! - `pub const Scope = struct { window, ignore }`: which shapes take part.
//! - `pub const ShapeGraph = struct`, `deinit`, `view(sg: *const ShapeGraph) Graph`, `nodeCount(sg: *const ShapeGraph) u32`
//! - `pub fn landingsInto(gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, out: *std.ArrayList([3]u32)) Allocator.Error!void`
//! - `pub fn buildInto(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, landings: []const [3]u32, net: NetId, scope: Scope, out: *ShapeGraph) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Connectivity = @import("ingest").deck.Connectivity;
const net_mod = @import("../../topology/net.zig");
const NetId = net_mod.NetId;
const NetTable = net_mod.NetTable;

/// No node: a store row off the graph, or no parent.
pub const none: u32 = std.math.maxInt(u32);

/// Undirected links as CSR: node `v`'s neighbours are
/// `adj[adj_start[v]..adj_start[v + 1]]`, ascending, without `v` itself
/// and without repeats; every link is listed from both ends.
pub const Graph = struct {
    adj_start: []const u32,
    adj: []const u32,

    /// Node `v`'s neighbours, ascending. Asserts `v` is a node.
    pub fn neighbours(g: Graph, v: u32) []const u32 {
        assert(v + 1 < g.adj_start.len);
        assert(g.adj_start[v] <= g.adj_start[v + 1]);
        return g.adj[g.adj_start[v]..g.adj_start[v + 1]];
    }
};

/// What a node is to the pair of names being separated.
pub const Role = enum(u8) {
    /// A shape the analysis may remove.
    cuttable,
    /// A shape it may not: off the cut layers, or on a global layer.
    fixed,
    /// Carries the first name of the pair.
    source,
    /// Carries the second name.
    sink,
};

/// Which shapes take part; the default takes every shape of the net.
pub const Scope = struct {
    /// Only shapes whose box meets this window (edges inclusive).
    window: ?Bbox = null,
    /// Shapes on these layers are left out.
    ignore: []const LayerId = &.{},
};

/// One net's analysis graph. Invariant: conductor nodes come first, each
/// group ascending by store row, cuts from `vias_from` on; `node_of` maps
/// every store row of the last net built to its node (`none` elsewhere).
pub const ShapeGraph = struct {
    /// Node to store row.
    poly: std.ArrayList(PolyId) = .empty,
    /// The first cut node; `nodeCount()` when the net has none.
    vias_from: u32 = 0,
    adj_start: std.ArrayList(u32) = .empty,
    adj: std.ArrayList(u32) = .empty,
    /// Store row to node; one row per store row once built.
    node_of: std.ArrayList(u32) = .empty,
    /// Every link as two nodes, `a < b`, before the CSR is made.
    links: std.ArrayList([2]u32) = .empty,

    pub fn deinit(sg: *ShapeGraph, gpa: Allocator) void {
        sg.poly.deinit(gpa);
        sg.adj_start.deinit(gpa);
        sg.adj.deinit(gpa);
        sg.node_of.deinit(gpa);
        sg.links.deinit(gpa);
    }

    /// The CSR view; valid until the next `buildInto` on this graph.
    pub fn view(sg: *const ShapeGraph) Graph {
        assert(sg.adj_start.items.len == sg.poly.items.len + 1);
        assert(sg.adj.items.len == sg.adj_start.items[sg.poly.items.len]);
        return .{ .adj_start = sg.adj_start.items, .adj = sg.adj.items };
    }

    pub fn nodeCount(sg: *const ShapeGraph) u32 {
        return @intCast(sg.poly.items.len);
    }
};

/// Every `(cut, lower, upper)` a via cut lands on, over every `via`
/// statement whose two layers differ, ascending by cut within a statement,
/// into `out` (cleared and refilled). A via joining a layer to itself stays
/// a plain join (its cut is no node). `O(cuts log cuts)` per statement.
pub fn landingsInto(gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, out: *std.ArrayList([3]u32)) Allocator.Error!void {
    assert(connectivity.via_cut.len == connectivity.via_connects.len);
    out.clearRetainingCapacity();
    var rows: std.ArrayList([3]u32) = .empty;
    defer rows.deinit(gpa);
    for (connectivity.via_cut, connectivity.via_connects) |cut, connects| {
        if (connects[0] == connects[1]) continue;
        try net_mod.viaCutsInto(gpa, store, cut, connects, &rows);
        try out.appendSlice(gpa, rows.items);
    }
    for (out.items) |l| assert(l[1] != l[2]);
}

/// Builds `net`'s graph within `scope` into `out` (cleared and refilled).
/// `landings` is `landingsInto` over the same store. A link is a join of
/// the extraction between two shapes on one layer (a touch, a global
/// layer's chain), or a cut and a shape it lands on. Asserts `net` is a
/// net of `nets` and `nets` was extracted from `store`. `O(joins +
/// landings)`: every join of the layout is read once.
pub fn buildInto(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, landings: []const [3]u32, net: NetId, scope: Scope, out: *ShapeGraph) Allocator.Error!void {
    assert(net != .none and @backingInt(net) < nets.netCount());
    assert(nets.poly_net.items.len == store.polyCount());
    const rows = store.polyCount();
    if (out.node_of.items.len != rows) {
        try out.node_of.resize(gpa, rows);
        @memset(out.node_of.items, none);
    }
    // Forget the last net's nodes: only its rows were set.
    for (out.poly.items) |p| out.node_of.items[@backingInt(p)] = none;
    for (nets.holes.holes()) |h| out.node_of.items[@backingInt(h)] = none;
    out.poly.clearRetainingCapacity();
    out.links.clearRetainingCapacity();

    for (nets.polysOf(net)) |p| {
        if (nets.holes.isHole(p) or !inScope(store, scope, p)) continue;
        out.node_of.items[@backingInt(p)] = @intCast(out.poly.items.len);
        try out.poly.append(gpa, p);
    }
    out.vias_from = @intCast(out.poly.items.len);
    // A stack of rows for one cut: the cut is one node however many pairs.
    for (landings) |l| {
        const cut: PolyId = @fromBackingInt(l[0]);
        if (nets.netOf(@fromBackingInt(l[1])) != net or !inScope(store, scope, cut)) continue;
        if (out.node_of.items[l[0]] != none) continue;
        out.node_of.items[l[0]] = @intCast(out.poly.items.len);
        try out.poly.append(gpa, cut);
    }
    // A hole row is its outer's node.
    for (nets.holes.outers(), nets.holes.holes()) |o, h| {
        if (nets.netOf(h) == net) out.node_of.items[@backingInt(h)] = out.node_of.items[@backingInt(o)];
    }
    for (nets.edges.items) |e| {
        if (e[0] >= rows or e[1] >= rows) continue;
        if (nets.poly_net.items[e[0]] != net) continue;
        if (store.polyLayer(@fromBackingInt(e[0])) != store.polyLayer(@fromBackingInt(e[1]))) continue;
        try addLink(gpa, out, out.node_of.items[e[0]], out.node_of.items[e[1]]);
    }
    for (landings) |l| {
        const cut = out.node_of.items[l[0]];
        if (cut == none or cut < out.vias_from) continue;
        try addLink(gpa, out, cut, out.node_of.items[l[1]]);
        try addLink(gpa, out, cut, out.node_of.items[l[2]]);
    }
    try toCsr(gpa, out);
    assert(out.vias_from <= out.poly.items.len);
    assert(out.adj_start.items.len == out.poly.items.len + 1);
}

// ---- private ----

fn inScope(store: *const GeometryStore, scope: Scope, p: PolyId) bool {
    const layer = store.polyLayer(p);
    if (std.mem.indexOfScalar(LayerId, scope.ignore, layer) != null) return false;
    const w = scope.window orelse return true;
    return w.overlaps(store.polyBbox(p));
}

/// Records a link between two nodes; one end off the graph, or a node with
/// itself (a hole and its outer), is no link.
fn addLink(gpa: Allocator, sg: *ShapeGraph, a: u32, b: u32) Allocator.Error!void {
    if (a == none or b == none or a == b) return;
    assert(a < sg.poly.items.len);
    assert(b < sg.poly.items.len);
    try sg.links.append(gpa, .{ @min(a, b), @max(a, b) });
}

/// The links as CSR, both directions, each list ascending, repeats dropped.
fn toCsr(gpa: Allocator, sg: *ShapeGraph) Allocator.Error!void {
    const n = sg.poly.items.len;
    std.mem.sortUnstable([2]u32, sg.links.items, {}, lessLink);
    var kept: usize = 0;
    for (sg.links.items) |l| {
        if (kept > 0 and sg.links.items[kept - 1][0] == l[0] and sg.links.items[kept - 1][1] == l[1]) continue;
        sg.links.items[kept] = l;
        kept += 1;
    }
    sg.links.shrinkRetainingCapacity(kept);
    try sg.adj_start.resize(gpa, n + 1);
    @memset(sg.adj_start.items, 0);
    for (sg.links.items) |l| {
        sg.adj_start.items[l[0] + 1] += 1;
        sg.adj_start.items[l[1] + 1] += 1;
    }
    for (1..n + 1) |i| sg.adj_start.items[i] += sg.adj_start.items[i - 1];
    try sg.adj.resize(gpa, 2 * kept);
    const cursor = try gpa.dupe(u32, sg.adj_start.items[0..n]);
    defer gpa.free(cursor);
    // Links ascend by `(a, b)`: each list fills ascending without a sort,
    // the lower ends first (every `a` below `v` precedes every `b` above).
    for (sg.links.items) |l| {
        sg.adj.items[cursor[l[1]]] = l[0];
        cursor[l[1]] += 1;
    }
    for (sg.links.items) |l| {
        sg.adj.items[cursor[l[0]]] = l[1];
        cursor[l[0]] += 1;
    }
    for (cursor, sg.adj_start.items[1..]) |c, end| assert(c == end);
}

fn lessLink(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
