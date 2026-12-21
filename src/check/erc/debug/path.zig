//! Why a point-to-point resistance is what it is (report E40): over one
//! resistor network and two of its nodes, the least resistive path between
//! them, each step's share of their resistance, and each layer's share;
//! and, over a network with a grid of points tapped, the resistance from
//! one node to each point. In: a `Network` view (a per-net network row or
//! a stress grid) and node indices. Out: one `Debug` entry.
//!
//! The laws it rests on. A unit current from `a` to `b`, `b` grounded,
//! sets each node's voltage `v`; `v(a)` is their resistance. The path is
//! the one whose series resistance is least (Dijkstra on the resistances,
//! the lower node first on a tie); a step from `p` to `q` shares
//! `v(p) − v(q)`, so a path's shares telescope to `v(a) − v(b)` whatever
//! the path (Kirchhoff's voltage law), while its own resistances sum to at
//! least `v(a)` (Rayleigh: one path is the network with every other
//! resistor cut). A layer's share is the power its resistors dissipate,
//! `Σ i² r`, which over every layer is `v(a)` (Tellegen's theorem, unit
//! current). The heat map's value at a point `p` is `v(p)` with `p` fed
//! and the origin grounded, the same effective resistance a probe gives.
//!
//! The solve is power/ldl.zig's exact elimination of the endpoints'
//! component, the rest of the network left out (it carries no current).
//!
//! Contents:
//! - `pub const Network = struct`, `nodeCount(n) u32`, `ofRow(nets: *const NetNetworks, row: u32) Network`
//! - `pub const Error = error{ Disconnected, Singular }`
//! - `pub const Work = struct`, `deinit`
//! - `pub fn pairInto(gpa: Allocator, net: Network, ends: [2]u32, head: Head, work: *Work, out: *Debug) (Error || Allocator.Error)!void`
//! - `pub const Head = struct { rule: StrId, reported: Ohms, pitch: Dbu }`
//! - `pub fn heatInto(gpa: Allocator, net: Network, origin: u32, points: []const u32, work: *Work, out: *Debug) (Error || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const Ohms = @import("../../report.zig").Ohms;
const power = @import("../power/root.zig");
const ElimGraph = power.elim.ElimGraph;
const Factor = power.ldl.Factor;
const table = @import("table.zig");
const Debug = table.Debug;
const NetNetworks = power.grid.NetNetworks;

/// A resistor network as the debug reads it; every slice is borrowed.
/// Node `i` sits at `at[i]` on shape `poly[i]`; edge `e` joins `from[e]`
/// and `to[e]` through `ohms[e]` on `layer[e]`.
pub const Network = struct {
    at: []const Point,
    poly: []const PolyId,
    from: []const u32,
    to: []const u32,
    ohms: []const Ohms,
    layer: []const LayerId,

    pub fn nodeCount(n: Network) u32 {
        return @intCast(n.at.len);
    }

    /// Row `row` of `nets`, which must have been built with its edge layers
    /// (`power.nets.extractNetsInto` or `extractPointsInto`).
    pub fn ofRow(nets: *const NetNetworks, row: u32) Network {
        const e = nets.edgesOf(row);
        return .{ .at = nets.atOf(row), .poly = nets.nodesOf(row), .from = e.from, .to = e.to, .ohms = e.resistance, .layer = nets.edgeLayersOf(row) };
    }
};

/// `Disconnected`: the two nodes share no component. `Singular`: the
/// component's elimination met a pivot that is not positive and finite.
pub const Error = error{ Disconnected, Singular };

/// The finding an entry explains.
pub const Head = struct { rule: StrId, reported: Ohms, pitch: Dbu };

/// The workspace, reused finding after finding.
pub const Work = struct {
    pairs: std.ArrayList([2]u32) = .empty,
    labels: std.ArrayList(u32) = .empty,
    /// Each node's index in the component, or `none`; and back.
    local: std.ArrayList(u32) = .empty,
    node: std.ArrayList(u32) = .empty,
    /// The component's edges, as network edge indices and local ends.
    edge: std.ArrayList(u32) = .empty,
    efrom: std.ArrayList(u32) = .empty,
    eto: std.ArrayList(u32) = .empty,
    conductance: std.ArrayList(f64) = .empty,
    elim: ElimGraph = .{},
    factor: Factor = .{},
    x: std.ArrayList(f64) = .empty,
    /// Dijkstra: distance, the edge each node was reached by, done.
    dist: std.ArrayList(f64) = .empty,
    via: std.ArrayList(u32) = .empty,
    done: std.ArrayList(bool) = .empty,
    queue: std.PriorityQueue(Reach, void, reachOrder) = .empty,
    steps: std.ArrayList(u32) = .empty,
    /// Per-layer dissipation, one row per layer met.
    layer_sum: std.ArrayList(LayerSum) = .empty,

    pub fn deinit(w: *Work, gpa: Allocator) void {
        inline for (@typeInfo(Work).@"struct".field_names) |f| @field(w, f).deinit(gpa);
    }
};

const none = std.math.maxInt(u32);

/// A Dijkstra queue entry: a node and its tentative distance.
const Reach = struct { dist: f64, v: u32 };

/// One layer's dissipation, as the breakdown sums it.
const LayerSum = struct { layer: LayerId, ohms: f64 };

/// Opens one `out` entry for the finding `head` between `ends[0]` and
/// `ends[1]`, and fills its path and layer rows. Asserts the network's
/// columns are parallel, its resistances positive and finite, and the ends
/// distinct nodes of it.
pub fn pairInto(gpa: Allocator, net: Network, ends: [2]u32, head: Head, work: *Work, out: *Debug) (Error || Allocator.Error)!void {
    checkNetwork(net);
    assert(ends[0] != ends[1]);
    assert(ends[0] < net.nodeCount() and ends[1] < net.nodeCount());
    try componentInto(gpa, net, ends[0], work);
    const a = work.local.items[ends[0]];
    const b = work.local.items[ends[1]];
    if (b == none) return error.Disconnected;
    try factorAt(gpa, b, work);
    const x = work.x.items;
    @memset(x, 0.0);
    x[a] = 1.0;
    power.ldl.solveInPlace(&work.factor, x);
    const solved: Ohms = .{ .raw = x[a] };
    try out.begin(gpa, .{ .rule = head.rule, .from = net.at[ends[0]], .to = net.at[ends[1]], .from_poly = net.poly[ends[0]], .to_poly = net.poly[ends[1]], .reported = head.reported, .solved = solved, .pitch = head.pitch });
    try layersInto(gpa, net, work, out);
    try pathInto(gpa, net, a, b, work, out);
}

/// Appends to `out`'s open entry the resistance from `origin` to each of
/// `points` (nodes of `net`), in order; a point outside the origin's
/// component has no resistance to it and is left out. Asserts the open
/// entry exists and every point is a node.
pub fn heatInto(gpa: Allocator, net: Network, origin: u32, points: []const u32, work: *Work, out: *Debug) (Error || Allocator.Error)!void {
    checkNetwork(net);
    assert(out.len() > 0);
    assert(origin < net.nodeCount());
    try componentInto(gpa, net, origin, work);
    const o = work.local.items[origin];
    if (work.node.items.len < 2) {
        // The origin alone: a point on it reads zero, none other is reached.
        for (points) |p| if (p == origin) try out.pushHeat(gpa, net.at[p], .{ .raw = 0.0 });
        return;
    }
    try factorAt(gpa, o, work);
    const x = work.x.items;
    for (points) |p| {
        assert(p < net.nodeCount());
        const l = work.local.items[p];
        if (l == none) continue;
        @memset(x, 0.0);
        x[l] = 1.0;
        power.ldl.solveInPlace(&work.factor, x);
        try out.pushHeat(gpa, net.at[p], .{ .raw = x[l] });
    }
}

// ---- private ----

fn reachOrder(_: void, x: Reach, y: Reach) std.math.Order {
    if (x.dist != y.dist) return std.math.order(x.dist, y.dist);
    return std.math.order(x.v, y.v);
}

fn checkNetwork(net: Network) void {
    assert(net.at.len == net.poly.len);
    assert(net.from.len == net.to.len and net.from.len == net.ohms.len and net.from.len == net.layer.len);
    for (net.ohms) |r| assert(r.raw > 0.0 and std.math.isFinite(r.raw));
}

/// `work.local`, `node` and the edge columns: `root`'s component, nodes in
/// network order, edges in network order with local ends.
fn componentInto(gpa: Allocator, net: Network, root: u32, work: *Work) Allocator.Error!void {
    const n = net.nodeCount();
    work.pairs.clearRetainingCapacity();
    for (net.from, net.to) |p, q| try work.pairs.append(gpa, .{ p, q });
    try geom.connectivity.componentsInto(gpa, n, work.pairs.items, &work.labels);
    const label = work.labels.items[root];
    work.local.clearRetainingCapacity();
    try work.local.appendNTimes(gpa, none, n);
    work.node.clearRetainingCapacity();
    for (work.labels.items, 0..) |l, v| if (l == label) {
        work.local.items[v] = @intCast(work.node.items.len);
        try work.node.append(gpa, @intCast(v));
    };
    work.edge.clearRetainingCapacity();
    work.efrom.clearRetainingCapacity();
    work.eto.clearRetainingCapacity();
    work.conductance.clearRetainingCapacity();
    for (net.from, net.to, net.ohms, 0..) |p, q, r, e| {
        if (work.local.items[p] == none) continue;
        assert(work.local.items[q] != none);
        try work.edge.append(gpa, @intCast(e));
        try work.efrom.append(gpa, work.local.items[p]);
        try work.eto.append(gpa, work.local.items[q]);
        try work.conductance.append(gpa, 1.0 / r.raw);
    }
    assert(work.local.items[root] != none);
}

/// The component factorised grounded at local node `ground`; `work.x`
/// sized to it.
fn factorAt(gpa: Allocator, ground: u32, work: *Work) (Error || Allocator.Error)!void {
    const count: u32 = @intCast(work.node.items.len);
    assert(ground < count);
    if (!try power.ldl.factorInto(gpa, count, ground, work.efrom.items, work.eto.items, work.conductance.items, &work.elim, &work.factor)) return error.Singular;
    work.x.clearRetainingCapacity();
    try work.x.appendNTimes(gpa, 0.0, count);
}

/// The open entry's layer rows from the unit-current voltages in `work.x`:
/// each edge's `i² r`, summed per layer, ascending by layer.
fn layersInto(gpa: Allocator, net: Network, work: *Work, out: *Debug) Allocator.Error!void {
    const x = work.x.items;
    work.layer_sum.clearRetainingCapacity();
    for (work.edge.items, work.efrom.items, work.eto.items, work.conductance.items) |e, p, q, g| {
        const i = (x[p] - x[q]) * g;
        const at = for (work.layer_sum.items, 0..) |row, k| {
            if (row.layer == net.layer[e]) break k;
        } else blk: {
            try work.layer_sum.append(gpa, .{ .layer = net.layer[e], .ohms = 0.0 });
            break :blk work.layer_sum.items.len - 1;
        };
        work.layer_sum.items[at].ohms += i * i * net.ohms[e].raw;
    }
    std.mem.sortUnstable(LayerSum, work.layer_sum.items, {}, lessLayer);
    for (work.layer_sum.items) |row| try out.pushLayer(gpa, row.layer, .{ .raw = row.ohms });
}

fn lessLayer(_: void, x: LayerSum, y: LayerSum) bool {
    return @backingInt(x.layer) < @backingInt(y.layer);
}

/// The open entry's segments: Dijkstra from local `a` to local `b` on the
/// resistances, then the steps from `a` in order, each sharing its drop
/// under the unit current in `work.x`.
fn pathInto(gpa: Allocator, net: Network, a: u32, b: u32, work: *Work, out: *Debug) Allocator.Error!void {
    const count = work.node.items.len;
    work.dist.clearRetainingCapacity();
    try work.dist.appendNTimes(gpa, std.math.inf(f64), count);
    work.via.clearRetainingCapacity();
    try work.via.appendNTimes(gpa, none, count);
    work.done.clearRetainingCapacity();
    try work.done.appendNTimes(gpa, false, count);
    work.queue.clearRetainingCapacity();
    // Each node's incident component edges, by scanning: the component is
    // what one finding's network holds.
    // ponytail: O(edges) per settled node; a CSR adjacency once a network
    // of many thousands of nodes is debugged.
    work.dist.items[a] = 0.0;
    try work.queue.push(gpa, .{ .dist = 0.0, .v = a });
    var settled: usize = 0;
    while (work.queue.pop()) |top| {
        if (work.done.items[top.v]) continue;
        work.done.items[top.v] = true;
        settled += 1;
        assert(settled <= count);
        if (top.v == b) break;
        for (work.efrom.items, work.eto.items, work.edge.items, 0..) |p, q, e, k| {
            const other = if (p == top.v) q else if (q == top.v) p else continue;
            const d = top.dist + net.ohms[e].raw;
            if (d < work.dist.items[other] or (d == work.dist.items[other] and work.via.items[other] != none and k < work.via.items[other])) {
                work.dist.items[other] = d;
                work.via.items[other] = @intCast(k);
                try work.queue.push(gpa, .{ .dist = d, .v = other });
            }
        }
    }
    assert(work.done.items[b]);
    // Walk back from b, then emit from a.
    work.steps.clearRetainingCapacity();
    var v = b;
    while (v != a) {
        const k = work.via.items[v];
        assert(k != none);
        try work.steps.append(gpa, k);
        v = if (work.efrom.items[k] == v) work.eto.items[k] else work.efrom.items[k];
        assert(work.steps.items.len <= count);
    }
    const x = work.x.items;
    v = a;
    var i = work.steps.items.len;
    while (i > 0) {
        i -= 1;
        const k = work.steps.items[i];
        const next = if (work.efrom.items[k] == v) work.eto.items[k] else work.efrom.items[k];
        const e = work.edge.items[k];
        const p = work.node.items[v];
        const q = work.node.items[next];
        try out.pushSegment(gpa, .{ .from = net.at[p], .to = net.at[q], .layer = net.layer[e], .poly = net.poly[p], .ohms = net.ohms[e], .share = .{ .raw = x[v] - x[next] } });
        v = next;
    }
    assert(v == b);
}
