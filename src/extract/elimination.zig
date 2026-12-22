//! Network reduction past the extraction type (P33): couplings grounded
//! below a fraction of their nets' capacitance, and nodes eliminated by
//! three policies over one node elimination (admittance.zig, K = 2, TICER's
//! rule). In: a canonical `ParasiticNetwork`, the nodes to keep (ports,
//! device terminals), the deck's `pex_reduce` lines. Out: the same network,
//! reduced in place and sorted canonically, and the order nodes went in, so
//! another stack's network with the same nodes (a process corner) is
//! reduced the same way by `replay`. New; the methods are TICER (Sheehan,
//! ICCAD 1999), OpenRCX's series merging (`-max_res`) and Calibre's
//! R-only reduction.
//!
//! In this order, each a pass to a fixed point:
//!
//! | Line | Eliminates | Exact |
//! |---|---|---|
//! | `coupling_ratio f` | (grounds each coupling below `f` of both its nets' totals) | every net's total C |
//! | `r_only` | a node with no capacitance and at most `max_degree` neighbours, fewest first | every admittance between the kept nodes, at every frequency |
//! | `series [max_resistance R]` | a node between exactly two resistors, its capacitance split by conductance, smallest merged resistor first, while it is at most `R` | as `ticer` |
//! | `ticer t` | a node whose time constant `C/G` (Ω·fF, so fs) is at most `t` and that has at most `max_degree` neighbours, quickest first | each net's total C and every node's first moment (Elmore delay); a second moment moves by at most `max |m1| · Σ τ` (below) |
//!
//! The second-moment bound: driven at any port with the others held, a
//! kept node's second moment moves by at most the largest first moment
//! over the full network's nodes times the sum of the time constants the
//! eliminated nodes had when they went. The tests hold it on random
//! coupled networks against a dense solve; it is the bound this file
//! states, not a published theorem.
//!
//! A node is never eliminated when it is kept, carries an inductance, a
//! mutual inductance or a substrate resistance, or sits on a net that does
//! (a substrate resistance gives the net a DC path, and an inductance a
//! series term no admittance series of this order holds), or ends a
//! resistance that is not positive and finite. An eliminated node keeps
//! its row in the node columns with no element on it, so every `NodeId`
//! read before (a port, a device terminal) still names its node. An
//! element no elimination touched is written back as it was, bit for bit.
//!
//! Contents:
//! - `pub const Error = error{NotEliminable} || Allocator.Error`
//! - `pub const max_degree: u32`
//! - `pub fn reduce(gpa: Allocator, network: *ParasiticNetwork, keep: []const bool, reduction: Reduction, order: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn replay(gpa: Allocator, network: *ParasiticNetwork, keep: []const bool, reduction: Reduction, order: []const u32) Error!void`
//! - `pub fn groundCouplings(gpa: Allocator, network: *ParasiticNetwork, ratio: f64) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Reduction = @import("ingest").deck.Reduction;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const Kind = network_mod.Kind;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const admittance = @import("admittance.zig");
const ground = admittance.ground;

/// `NotEliminable`: `replay` met a node this network cannot eliminate
/// (kept, pinned, or with no conductance), so its nodes are not the
/// network `order` came from.
pub const Error = error{NotEliminable} || Allocator.Error;

/// The most distinct neighbours (ground aside) a node may have and still be
/// eliminated by `r_only` or `ticer`: eliminating one adds up to
/// `d·(d-1)/2` edges among them.
pub const max_degree: u32 = 8;

const Graph = admittance.Graph(2);
const Neighbour = admittance.Graph(2).Neighbour;

/// A node's queue entry: its policy's key when it was queued.
const Entry = struct {
    key: f64,
    node: u32,

    fn order(_: void, a: Entry, b: Entry) std.math.Order {
        const by_key = std.math.order(a.key, b.key);
        return if (by_key != .eq) by_key else std.math.order(a.node, b.node);
    }
};

const Queue = std.PriorityQueue(Entry, void, Entry.order);

/// Which pass a candidate is weighed for.
const Pass = enum { r_only, series, ticer };

/// The graph with what every pass reads beside it.
const Work = struct {
    graph: Graph,
    /// A node no pass may eliminate (kept or pinned).
    fixed: []const bool,
    scratch: std.ArrayList(Neighbour) = .empty,
    order: *std.ArrayList(u32),

    /// `n`'s key under `pass`, or null when it is no candidate.
    fn keyOf(w: *Work, gpa: Allocator, pass: Pass, n: u32, reduction: Reduction) Allocator.Error!?f64 {
        if (w.fixed[n] or w.graph.incident[n].items.len == 0) return null;
        try w.graph.neighboursInto(gpa, n, &w.scratch);
        var conductance: f64 = 0.0;
        var capacitance: f64 = 0.0;
        var degree: u32 = 0;
        var resistive: u32 = 0;
        var merged: f64 = 0.0;
        for (w.scratch.items) |nb| {
            conductance += nb.y[0];
            capacitance += nb.y[1];
            if (nb.node != ground) degree += 1;
            if (nb.y[0] != 0.0) {
                resistive += 1;
                merged += 1.0 / nb.y[0];
            }
        }
        if (!(conductance > 0.0)) return null;
        return switch (pass) {
            .r_only => blk: {
                const capacitive = for (w.scratch.items) |nb| {
                    if (nb.y[1] != 0.0) break true;
                } else false;
                break :blk if (capacitive or degree > max_degree) null else @floatFromInt(degree);
            },
            .series => if (resistive == 2 and merged <= reduction.series_max_ohm.?) merged else null,
            .ticer => blk: {
                const tau = capacitance / conductance;
                break :blk if (degree <= max_degree and tau <= reduction.ticer_fs.?) tau else null;
            },
        };
    }

    /// Eliminates every candidate of `pass`, smallest key first, each
    /// neighbour re-weighed after a node goes.
    fn run(w: *Work, gpa: Allocator, pass: Pass, reduction: Reduction) Allocator.Error!void {
        var queue: Queue = .empty;
        defer queue.deinit(gpa);
        const nodes: u32 = @intCast(w.graph.incident.len);
        for (0..nodes) |n| if (try w.keyOf(gpa, pass, @intCast(n), reduction)) |k| try queue.push(gpa, .{ .key = k, .node = @intCast(n) });
        var touched: std.ArrayList(u32) = .empty;
        defer touched.deinit(gpa);
        // Each pop eliminates a node or drops a stale entry, and each of
        // the at most `nodes` eliminations queues at most one entry per
        // other node, so the queue drains.
        var budget: usize = (@as(usize, nodes) + 1) * (@as(usize, nodes) + 1) + queue.items.len;
        while (queue.pop()) |entry| {
            assert(budget > 0);
            budget -= 1;
            const now = try w.keyOf(gpa, pass, entry.node, reduction) orelse continue;
            if (now != entry.key) continue; // a fresher entry is queued
            try w.graph.neighboursInto(gpa, entry.node, &w.scratch);
            touched.clearRetainingCapacity();
            for (w.scratch.items) |nb| if (nb.node != ground) try touched.append(gpa, nb.node);
            try w.graph.eliminate(gpa, entry.node, &w.scratch);
            try w.order.append(gpa, entry.node);
            for (touched.items) |u| if (try w.keyOf(gpa, pass, u, reduction)) |k| try queue.push(gpa, .{ .key = k, .node = u });
        }
    }
};

/// Grounds the deck's weak couplings, then eliminates by each policy the
/// deck states, in the module doc's order, appending each node to `order`
/// as it goes; `keep[n]` is never eliminated. Then writes the network
/// back and sorts it canonically. With no `pex_reduce` line that changes a
/// network, nothing changes.
pub fn reduce(gpa: Allocator, network: *ParasiticNetwork, keep: []const bool, reduction: Reduction, order: *std.ArrayList(u32)) Allocator.Error!void {
    assert(keep.len == network.nodeCount());
    if (reduction.coupling_ratio > 0.0) try groundCouplings(gpa, network, reduction.coupling_ratio);
    if (!reduction.r_only and reduction.series_max_ohm == null and reduction.ticer_fs == null) return;
    var w: Work = .{ .graph = undefined, .fixed = &.{}, .order = order };
    const fixed = try gpa.alloc(bool, keep.len);
    defer gpa.free(fixed);
    w.graph = try loadInto(gpa, network, keep, fixed);
    defer w.graph.deinit(gpa);
    defer w.scratch.deinit(gpa);
    w.fixed = fixed;
    if (reduction.r_only) try w.run(gpa, .r_only, reduction);
    if (reduction.series_max_ohm != null) try w.run(gpa, .series, reduction);
    if (reduction.ticer_fs != null) try w.run(gpa, .ticer, reduction);
    try writeBack(gpa, &w.graph, network);
}

/// Reduces `network`, which has the nodes of the one `order` came from, by
/// the same couplings rule and the same eliminations in the same order.
/// `NotEliminable` when a node of `order` is kept or pinned here, or has no
/// conductance; `network` then has had its couplings grounded and no node
/// eliminated.
pub fn replay(gpa: Allocator, network: *ParasiticNetwork, keep: []const bool, reduction: Reduction, order: []const u32) Error!void {
    assert(keep.len == network.nodeCount());
    if (reduction.coupling_ratio > 0.0) try groundCouplings(gpa, network, reduction.coupling_ratio);
    if (order.len == 0) return;
    const fixed = try gpa.alloc(bool, keep.len);
    defer gpa.free(fixed);
    var graph = try loadInto(gpa, network, keep, fixed);
    defer graph.deinit(gpa);
    var scratch: std.ArrayList(Neighbour) = .empty;
    defer scratch.deinit(gpa);
    for (order) |n| {
        if (n >= fixed.len or fixed[n]) return error.NotEliminable;
        try graph.neighboursInto(gpa, n, &scratch);
        var conductance: f64 = 0.0;
        for (scratch.items) |nb| conductance += nb.y[0];
        if (!(conductance > 0.0 and std.math.isFinite(conductance))) return error.NotEliminable;
        try graph.eliminate(gpa, n, &scratch);
    }
    try writeBack(gpa, &graph, network);
}

/// Grounds every coupling below `ratio` of each of its two nets' total
/// capacitance (fixed before any is grounded; grounding keeps every total),
/// as a capacitance of the same value from each of its nodes to ground.
pub fn groundCouplings(gpa: Allocator, network: *ParasiticNetwork, ratio: f64) Allocator.Error!void {
    assert(ratio > 0.0 and ratio < 1.0);
    var totals: std.ArrayList(f64) = .empty;
    defer totals.deinit(gpa);
    try network.capacitancePerNetInto(gpa, &totals);
    const nets = network.node_net.items;
    const count = network.elementCount();
    for (0..count) |e| {
        if (network.kind.items[e] != .coupling_cap or network.to.items[e] == .ground) continue;
        const a = nets[@backingInt(network.from.items[e])];
        const b = nets[@backingInt(network.to.items[e])];
        const v = network.value.items[e];
        if (!(v < ratio * totals.items[a] and v < ratio * totals.items[b])) continue;
        const far = network.to.items[e];
        network.to.items[e] = .ground;
        network.kind.items[e] = .ground_cap;
        try network.push(gpa, far, .ground, .ground_cap, v);
    }
    try network.sortCanonical(gpa);
}

// ---- private ----

/// The graph of `network`'s resistances and capacitances, and `fixed`:
/// `keep`, and every node the module doc pins.
fn loadInto(gpa: Allocator, network: *const ParasiticNetwork, keep: []const bool, fixed: []bool) Allocator.Error!Graph {
    const nets = network.node_net.items;
    @memcpy(fixed, keep);
    var pinned_net: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer pinned_net.deinit(gpa);
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, value| {
        if (inGraph(kind, value)) continue;
        for ([2]NodeId{ from, to }) |node| if (node != .ground) {
            fixed[@backingInt(node)] = true;
            if (kind != .resistance) try pinned_net.put(gpa, nets[@backingInt(node)], {});
        };
    }
    for (nets, fixed) |net, *f| if (pinned_net.contains(net)) {
        f.* = true;
    };
    var graph: Graph = try .initNodes(gpa, nets, true);
    errdefer graph.deinit(gpa);
    for (network.from.items, network.to.items, network.kind.items, network.value.items, 0..) |from, to, kind, value, e| {
        if (!inGraph(kind, value)) continue;
        const coef: Graph.Coef = if (kind == .resistance) .{ 1.0 / value, 0.0 } else .{ 0.0, value };
        const far: u32 = if (to == .ground) ground else @backingInt(to);
        try graph.load(gpa, @backingInt(from), far, coef, @intCast(e));
    }
    return graph;
}

/// Whether an element is an edge of the graph: a positive, finite
/// resistance or any capacitance but a junction's, whose silicon node
/// the substrate network holds.
fn inGraph(kind: Kind, value: f64) bool {
    return switch (kind) {
        .resistance => value > 0.0 and std.math.isFinite(value),
        .ground_cap, .coupling_cap => true,
        .inductance, .mutual_inductance, .substrate_resistance, .junction_cap => false,
    };
}

/// `network`'s elements replaced by those outside the graph and the
/// graph's live edges (an untouched one as its element was), sorted.
fn writeBack(gpa: Allocator, graph: *const Graph, network: *ParasiticNetwork) Allocator.Error!void {
    var out: ParasiticNetwork = .empty;
    defer out.deinit(gpa);
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, value| {
        if (!inGraph(kind, value)) try out.push(gpa, from, to, kind, value);
    }
    const nets = network.node_net.items;
    for (graph.incident, 0..) |list, n| for (list.items) |e| {
        if (graph.a.items[e] != n) continue;
        const source = graph.source.items[e];
        if (source != admittance.no_source) {
            try out.push(gpa, network.from.items[source], network.to.items[source], network.kind.items[source], network.value.items[source]);
            continue;
        }
        const b = graph.b.items[e];
        const far: NodeId = if (b == ground) .ground else .at(b);
        const y = graph.coef.items[e];
        if (y[0] != 0.0) {
            assert(b != ground and nets[n] == nets[b]); // no conductance leaves a net
            try out.push(gpa, .at(n), far, .resistance, 1.0 / y[0]);
        }
        if (y[1] != 0.0) try out.push(gpa, .at(n), far, if (b == ground) .ground_cap else .coupling_cap, y[1]);
    };
    inline for (.{ "from", "to", "kind", "value" }) |f| {
        @field(network, f).clearRetainingCapacity();
        try @field(network, f).appendSlice(gpa, @field(out, f).items);
    }
    try network.sortCanonical(gpa);
}

// ---- tests ----

test "a resistor chain with no capacitance reduces to its end-to-end resistance" {
    // Oracle: the series law, 3 + 4 + 5 = 12 Ω between the kept ends; r_only.
    const gpa = std.testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendNTimes(gpa, 0, 4);
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 4);
    for ([_]f64{ 3, 4, 5 }, 0..) |r, i| try n.push(gpa, .at(i), .at(i + 1), .resistance, r);
    try n.sortCanonical(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    try reduce(gpa, &n, &.{ true, false, false, true }, .{ .r_only = true }, &order);
    try std.testing.expectEqual(2, order.items.len);
    try std.testing.expectEqual(1, n.elementCount());
    try std.testing.expectApproxEqRel(12.0, n.value.items[0], 1e-15);
    try std.testing.expectEqual(NodeId.at(3), n.to.items[0]);
}
