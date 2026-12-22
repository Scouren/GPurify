//! A net's reduced model as SPEF's `*R_NET` holds it (P32): the pi model
//! seen from its port and the Elmore delay to each load. In: a canonical
//! `ParasiticNetwork` and each net's port node. Out: per net the
//! driving-point admittance's first three moments and the pi model that
//! matches them; per load node its Elmore delay. New; the pi model is
//! O'Brien and Savarino's (ICCAD 1989).
//!
//! The net alone, every coupling grounded at its end on the net (as a
//! timing tool reading a reduced net sees it), is reduced onto its port by
//! exact node elimination (admittance.zig, K = 4), fewest neighbours
//! first: the port's admittance to ground is then
//! `Y(s) = y1·s + y2·s² + y3·s³ + …` exactly in those terms. The pi model,
//! `C2` at the port, `R1`, then `C1`, has
//! `Y(s) = (C1 + C2)·s − R1·C1²·s² + R1²·C1³·s³ − …`, so
//! `C1 = y2² / y3`, `R1 = −y3² / y2³` and `C2 = y1 − C1`; a net with no
//! resistance (`y2 = 0`) is `C2 = y1` alone. Units: fF, Ω, and Ω·fF = fs.
//!
//! A load's Elmore delay: the net reduced onto its port and the load by
//! exact elimination at K = 2 leaves a conductance `g` between them and a
//! capacitance `c` from the load to ground; driven at the port, the load's
//! voltage is `(g + …)/(g + c·s + …)`, whose first moment is `−c/g`.
//!
//! Refused for a net: an inductance or mutual inductance on it (no
//! admittance series of this form holds a series inductor), a substrate
//! resistance (a DC path to ground), a node with no resistive path to the
//! port, and moments no pi model of non-negative values matches.
//!
//! Contents:
//! - `pub const Error = error{ Inductive, DcPath, Floating, Unrealizable } || Allocator.Error`
//! - `pub const Pi = struct { total_ff, near_ff, res_ohm, far_ff }`
//! - `pub fn piOf(gpa: Allocator, network: *const ParasiticNetwork, port: NodeId) Error!Pi`
//! - `pub fn elmoreFs(gpa: Allocator, network: *const ParasiticNetwork, port: NodeId, load: NodeId) Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const admittance = @import("admittance.zig");
const ground = admittance.ground;

/// Why a net has no reduced model (module doc).
pub const Error = error{
    /// An inductance or mutual inductance sits on the net.
    Inductive,
    /// A substrate resistance gives the net a path to ground at DC, or a
    /// junction capacitance ties it to the substrate network.
    DcPath,
    /// A node of the net has no resistive path to the port.
    Floating,
    /// The moments give a negative capacitance or resistance.
    Unrealizable,
} || Allocator.Error;

/// One net's pi model: `C2` (`near_ff`) at the port, `R1`, `C1`
/// (`far_ff`) beyond it; `total_ff` is `C1 + C2`, the net's capacitance.
pub const Pi = struct { total_ff: f64, near_ff: f64, res_ohm: f64, far_ff: f64 };

/// The pi model of `port`'s net, seen from `port`.
pub fn piOf(gpa: Allocator, network: *const ParasiticNetwork, port: NodeId) Error!Pi {
    const y = try reducedOnto(4, gpa, network, port, &.{});
    assert(y[0][0] == 0.0); // no conductance to ground (DcPath refused)
    const y1 = y[0][1];
    const y2 = y[0][2];
    const y3 = y[0][3];
    if (y2 == 0.0 and y3 == 0.0) return .{ .total_ff = y1, .near_ff = y1, .res_ohm = 0.0, .far_ff = 0.0 };
    if (!(y2 < 0.0 and y3 > 0.0)) return error.Unrealizable;
    const far = y2 * y2 / y3;
    const res = -(y3 * y3) / (y2 * y2 * y2);
    var near = y1 - far;
    // The difference of two sums of one magnitude: round-off may cross 0.
    if (near < 0.0 and near > -1e-12 * y1) near = 0.0;
    if (!(near >= 0.0 and far >= 0.0 and res >= 0.0) or !std.math.isFinite(res)) return error.Unrealizable;
    return .{ .total_ff = y1, .near_ff = near, .res_ohm = res, .far_ff = far };
}

/// The Elmore delay in fs from `port` to `load`, two nodes of one net.
pub fn elmoreFs(gpa: Allocator, network: *const ParasiticNetwork, port: NodeId, load: NodeId) Error!f64 {
    if (load == port) return 0.0;
    const y = try reducedOnto(2, gpa, network, port, &.{load});
    // y[0]: the port's edges; y[1]: the load's to ground and to the port.
    const to_ground = y[1][1];
    const between = y[2][0];
    if (!(between > 0.0)) return error.Floating;
    return to_ground / between;
}

// ---- private ----

/// `port`'s net reduced onto `port` and `also` by exact elimination at K:
/// `[0]` the port's admittance to ground; with one node in `also`, `[1]`
/// that node's admittance to ground and `[2]` the admittance between it
/// and the port.
fn reducedOnto(comptime K: usize, gpa: Allocator, network: *const ParasiticNetwork, port: NodeId, also: []const NodeId) Error![3][K]f64 {
    assert(also.len <= 1);
    const Graph = admittance.Graph(K);
    const nets = network.node_net.items;
    const net = nets[@backingInt(port)];
    const first = @backingInt(network.firstNode(net).?);
    var last = first;
    while (last < nets.len and nets[last] == net) last += 1;
    const local = try gpa.alloc(u32, last - first);
    defer gpa.free(local);
    @memset(local, 0);
    var graph: Graph = try .initNodes(gpa, local, false);
    defer graph.deinit(gpa);
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, value| {
        const a = @backingInt(from);
        const b: ?u32 = if (to == .ground) null else @backingInt(to);
        const a_in = a >= first and a < last;
        const b_in = if (b) |i| i >= first and i < last else false;
        if (!a_in and !b_in) continue;
        switch (kind) {
            .inductance, .mutual_inductance => return error.Inductive,
            .substrate_resistance, .junction_cap => return error.DcPath,
            .resistance => {
                assert(a_in and b_in); // a resistance joins two nodes of one net
                try graph.load(gpa, a - first, b.? - first, coef(K, 1.0 / value, 0.0), admittance.no_source);
            },
            .ground_cap, .coupling_cap => {
                const end = if (a_in) a else b.?;
                const other: u32 = if (a_in and b_in) b.? - first else ground;
                try graph.load(gpa, end - first, other, coef(K, 0.0, value), admittance.no_source);
            },
        }
    }
    const keep = try gpa.alloc(bool, local.len);
    defer gpa.free(keep);
    @memset(keep, false);
    keep[@backingInt(port) - first] = true;
    for (also) |n| keep[@backingInt(n) - first] = true;
    try eliminateAll(K, gpa, &graph, keep);
    var out: [3][K]f64 = @splat(@splat(0.0));
    var scratch: std.ArrayList(Graph.Neighbour) = .empty;
    defer scratch.deinit(gpa);
    try graph.neighboursInto(gpa, @backingInt(port) - first, &scratch);
    for (scratch.items) |nb| if (nb.node == ground) {
        out[0] = nb.y;
    };
    if (also.len == 1) {
        const k = @backingInt(also[0]) - first;
        try graph.neighboursInto(gpa, k, &scratch);
        for (scratch.items) |nb| {
            if (nb.node == ground) out[1] = nb.y else out[2] = nb.y;
        }
    }
    return out;
}

/// Eliminates every node of `graph` but `keep`'s, fewest neighbours first
/// (ties by index), so a tree is reduced from its leaves with no fill.
/// `Floating` at a node with no conductance left.
fn eliminateAll(comptime K: usize, gpa: Allocator, graph: *admittance.Graph(K), keep: []const bool) Error!void {
    const Graph = admittance.Graph(K);
    const Entry = struct {
        degree: u32,
        node: u32,
        fn order(_: void, a: @This(), b: @This()) std.math.Order {
            const d = std.math.order(a.degree, b.degree);
            return if (d != .eq) d else std.math.order(a.node, b.node);
        }
    };
    var queue: std.PriorityQueue(Entry, void, Entry.order) = .empty;
    defer queue.deinit(gpa);
    var scratch: std.ArrayList(Graph.Neighbour) = .empty;
    defer scratch.deinit(gpa);
    const gone = try gpa.alloc(bool, keep.len);
    defer gpa.free(gone);
    @memcpy(gone, keep);
    for (0..keep.len) |n| if (!keep[n]) try queue.push(gpa, .{ .degree = try degreeOf(K, gpa, graph, @intCast(n), &scratch), .node = @intCast(n) });
    var budget: usize = (keep.len + 1) * (keep.len + 1);
    while (queue.pop()) |entry| {
        assert(budget > 0);
        budget -= 1;
        if (gone[entry.node]) continue;
        const now = try degreeOf(K, gpa, graph, entry.node, &scratch);
        if (now != entry.degree) {
            try queue.push(gpa, .{ .degree = now, .node = entry.node });
            continue;
        }
        var conductance: f64 = 0.0;
        for (scratch.items) |nb| conductance += nb.y[0];
        if (!(conductance > 0.0)) return error.Floating;
        try graph.eliminate(gpa, entry.node, &scratch);
        gone[entry.node] = true;
    }
}

/// `n`'s distinct neighbours, ground aside; `scratch` holds them all after.
fn degreeOf(comptime K: usize, gpa: Allocator, graph: *const admittance.Graph(K), n: u32, scratch: *std.ArrayList(admittance.Graph(K).Neighbour)) Allocator.Error!u32 {
    try graph.neighboursInto(gpa, n, scratch);
    var d: u32 = 0;
    for (scratch.items) |nb| d += @intFromBool(nb.node != ground);
    return d;
}

/// The series `g + c·s`, truncated past K terms.
fn coef(comptime K: usize, g: f64, c: f64) [K]f64 {
    var out: [K]f64 = @splat(0.0);
    out[0] = g;
    out[1] = c;
    return out;
}

// ---- tests ----

test "a lumped resistor and capacitor is its own pi model" {
    // Oracle: Y(s) = sC/(1 + sRC) of one R then one C, by hand: y1 = C,
    // y2 = −RC², y3 = R²C³, so C1 = C, R1 = R, C2 = 0; its Elmore delay is
    // R·C = 50 Ω · 2 fF = 100 fs.
    const gpa = std.testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 0, 0 });
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 2);
    try n.push(gpa, .at(0), .at(1), .resistance, 50.0);
    try n.push(gpa, .at(1), .ground, .ground_cap, 2.0);
    try n.sortCanonical(gpa);
    const pi = try piOf(gpa, &n, .at(0));
    try std.testing.expectApproxEqRel(2.0, pi.far_ff, 1e-12);
    try std.testing.expectApproxEqRel(50.0, pi.res_ohm, 1e-12);
    try std.testing.expectApproxEqAbs(0.0, pi.near_ff, 1e-12);
    try std.testing.expectApproxEqRel(100.0, try elmoreFs(gpa, &n, .at(0), .at(1)), 1e-12);
}
