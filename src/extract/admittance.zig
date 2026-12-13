//! A parasitic network as a graph of admittances, each a power series in
//! `s` truncated past `s^(K-1)`, and node elimination on it: Gaussian
//! elimination of one node, the Schur complement. In: edges the caller
//! loads (a resistance is the `s^0` term, its conductance; a capacitance
//! the `s^1` term). Out: the graph after eliminations, read back edge by
//! edge. Shared by the reduction policies (elimination.zig, K = 2) and the
//! pi models (pi_model.zig, K = 4). New (P32, P33); the method is
//! Sheehan's TICER (ICCAD 1999) and the exact Schur complement behind it.
//!
//! Eliminating node `n`, whose summed admittance to each distinct
//! neighbour `u` (ground included) is `y_u` and whose own is
//! `y_nn = Σ y_u`, adds `y_u·y_v / y_nn` between every two distinct
//! neighbours. The products and the quotient are truncated past
//! `s^(K-1)`, and the quotient needs `y_nn`'s `s^0` term, `n`'s
//! conductance, positive. Every other node then sees the admittance it saw
//! before in its first K terms: the elimination is exact to the
//! truncation. With `drop_intra_net`, a new edge between two nodes of one
//! net keeps only its `s^0` term (TICER's rule): with no conductance to
//! ground, both ends of such an edge sit at one voltage at DC, so the
//! dropped terms move no node's first moment, and every net keeps its
//! total capacitance (each `y_u·y_0 / y_nn` to ground sums, over `u`, to
//! `n`'s capacitance to ground, since the conductances `g_u / G` sum to 1).
//!
//! An edge loaded from a network element keeps its element's index in
//! `source` until an elimination changes it, so a reader can write an
//! untouched element back bit for bit. Every fold runs in a fixed order:
//! the same graph and the same eliminations give the same bits.
//!
//! Contents:
//! - `pub const ground: u32`, `pub const no_source: u32`
//! - `pub fn Graph(comptime K: usize) type`: `Coef`, `Neighbour`, `initNodes`, `deinit`,
//!   `load(g, gpa, a, b, coef, source) Allocator.Error!void`,
//!   `neighboursInto(g, gpa, n, out: *std.ArrayList(Neighbour)) Allocator.Error!void`,
//!   `eliminate(g, gpa, n, scratch: *std.ArrayList(Neighbour)) Allocator.Error!void`
//! - `pub fn mul(comptime K: usize, a: [K]f64, b: [K]f64) [K]f64`, `pub fn reciprocal(comptime K: usize, d: [K]f64) [K]f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// The far end of an edge to ground.
pub const ground: u32 = std.math.maxInt(u32);

/// An edge no network element gave, or one an elimination changed.
pub const no_source: u32 = std.math.maxInt(u32);

/// The admittance graph over `node_net.len` nodes, truncated past
/// `s^(K-1)`. Invariant: every live edge `e` sits in `incident[a[e]]` and,
/// unless `b[e]` is `ground`, in `incident[b[e]]`; `a[e]` is never ground
/// and is below `b[e]` for an edge an elimination made. A dead edge sits in
/// no list (the lists are the existence table).
pub fn Graph(comptime K: usize) type {
    comptime assert(K >= 1 and K <= 8);
    return struct {
        const Self = @This();

        /// One admittance: `Σ coef[k]·s^k`.
        pub const Coef = [K]f64;

        /// A distinct neighbour of a node and the summed admittance to it.
        pub const Neighbour = struct { node: u32, y: Coef };

        /// Each edge's ends; `b` may be `ground`.
        a: std.ArrayList(u32) = .empty,
        b: std.ArrayList(u32) = .empty,
        coef: std.ArrayList(Coef) = .empty,
        /// The element an edge was loaded from; `no_source` once changed.
        source: std.ArrayList(u32) = .empty,
        /// Each node's live edges, in the order they were added.
        incident: []std.ArrayList(u32) = &.{},
        /// The first live edge on each pair, keyed `a << 32 | b`.
        pair: std.AutoHashMapUnmanaged(u64, u32) = .empty,
        /// Each node's net; caller-owned, read only.
        node_net: []const u32 = &.{},
        /// TICER's rule (module doc).
        drop_intra_net: bool = false,

        /// A graph of `node_net.len` nodes and no edge; `node_net` must
        /// outlive it.
        pub fn initNodes(gpa: Allocator, node_net: []const u32, drop_intra_net: bool) Allocator.Error!Self {
            const incident = try gpa.alloc(std.ArrayList(u32), node_net.len);
            @memset(incident, .empty);
            return .{ .incident = incident, .node_net = node_net, .drop_intra_net = drop_intra_net };
        }

        pub fn deinit(g: *Self, gpa: Allocator) void {
            for (g.incident) |*list| list.deinit(gpa);
            gpa.free(g.incident);
            g.a.deinit(gpa);
            g.b.deinit(gpa);
            g.coef.deinit(gpa);
            g.source.deinit(gpa);
            g.pair.deinit(gpa);
        }

        /// Adds an edge from element `source` (or `no_source`) between `a`
        /// and `b` (`ground` allowed, never `a`); a parallel edge stays its
        /// own, and the pair map keeps the first.
        pub fn load(g: *Self, gpa: Allocator, a: u32, b: u32, coef: Coef, source: u32) Allocator.Error!void {
            assert(a != ground and a != b);
            assert(a < g.incident.len and (b == ground or b < g.incident.len));
            const e: u32 = @intCast(g.a.items.len);
            try g.a.append(gpa, a);
            try g.b.append(gpa, b);
            try g.coef.append(gpa, coef);
            try g.source.append(gpa, source);
            try g.incident[a].append(gpa, e);
            if (b != ground) try g.incident[b].append(gpa, e);
            const got = try g.pair.getOrPut(gpa, key(a, b));
            if (!got.found_existing) got.value_ptr.* = e;
        }

        /// `n`'s distinct neighbours into `out` (cleared), in the order
        /// their first edge was added to `n`, each with its summed
        /// admittance (a strict fold in that order); ground among them.
        pub fn neighboursInto(g: *const Self, gpa: Allocator, n: u32, out: *std.ArrayList(Neighbour)) Allocator.Error!void {
            out.clearRetainingCapacity();
            for (g.incident[n].items) |e| {
                const other = if (g.a.items[e] == n) g.b.items[e] else g.a.items[e];
                const at = for (out.items, 0..) |nb, i| {
                    if (nb.node == other) break i;
                } else blk: {
                    try out.append(gpa, .{ .node = other, .y = @splat(0.0) });
                    break :blk out.items.len - 1;
                };
                for (&out.items[at].y, g.coef.items[e]) |*sum, c| sum.* += c;
            }
        }

        /// Eliminates `n` (module doc); `scratch` holds its neighbours.
        /// Asserts `n` has a positive conductance.
        pub fn eliminate(g: *Self, gpa: Allocator, n: u32, scratch: *std.ArrayList(Neighbour)) Allocator.Error!void {
            try g.neighboursInto(gpa, n, scratch);
            var own: Coef = @splat(0.0);
            for (scratch.items) |nb| {
                for (&own, nb.y) |*sum, c| sum.* += c;
            }
            assert(own[0] > 0.0 and std.math.isFinite(own[0]));
            const inv = reciprocal(K, own);
            // Unhook `n` before the fill, so a fill edge never lands on it.
            for (g.incident[n].items) |e| {
                const other = if (g.a.items[e] == n) g.b.items[e] else g.a.items[e];
                if (other != ground) {
                    const list = &g.incident[other];
                    const at = std.mem.findScalar(u32, list.items, e).?;
                    _ = list.orderedRemove(at);
                }
                const k = key(g.a.items[e], g.b.items[e]);
                if (g.pair.get(k)) |first| if (first == e) {
                    _ = g.pair.remove(k);
                };
            }
            g.incident[n].clearRetainingCapacity();
            const nbs = scratch.items;
            for (nbs, 0..) |u, i| {
                for (nbs[i + 1 ..]) |v| {
                    var y = mul(K, mul(K, u.y, v.y), inv);
                    if (g.drop_intra_net and u.node != ground and v.node != ground and g.node_net[u.node] == g.node_net[v.node]) {
                        for (y[1..]) |*c| c.* = 0.0;
                    }
                    try g.add(gpa, u.node, v.node, y);
                }
            }
        }

        // ---- private ----

        /// Adds `y` onto the pair's first live edge, or a new edge.
        fn add(g: *Self, gpa: Allocator, u: u32, v: u32, y: Coef) Allocator.Error!void {
            const zero = for (y) |c| {
                if (c != 0.0) break false;
            } else true;
            if (zero) return;
            assert(u != v);
            const lo = @min(u, v);
            const hi = @max(u, v);
            if (g.pair.get(key(lo, hi))) |e| {
                for (&g.coef.items[e], y) |*sum, c| sum.* += c;
                g.source.items[e] = no_source;
                return;
            }
            try g.load(gpa, lo, hi, y, no_source);
        }

        fn key(a: u32, b: u32) u64 {
            return @as(u64, @min(a, b)) << 32 | @max(a, b);
        }
    };
}

/// The product of two truncated series.
pub fn mul(comptime K: usize, a: [K]f64, b: [K]f64) [K]f64 {
    var out: [K]f64 = @splat(0.0);
    for (0..K) |k| {
        for (0..k + 1) |i| out[k] += a[i] * b[k - i];
    }
    return out;
}

/// `1 / d` truncated; `d[0]` must be nonzero.
pub fn reciprocal(comptime K: usize, d: [K]f64) [K]f64 {
    assert(d[0] != 0.0);
    var r: [K]f64 = @splat(0.0);
    r[0] = 1.0 / d[0];
    for (1..K) |k| {
        var sum: f64 = 0.0;
        for (1..k + 1) |j| sum += d[j] * r[k - j];
        r[k] = -sum / d[0];
    }
    return r;
}

// ---- tests ----

test "a reciprocal times its series is one, to the truncation" {
    // Oracle: the defining law d·(1/d) = 1 + O(s^K), and the geometric
    // series 1/(1 - s) = 1 + s + s² + s³ worked by hand.
    const d = [4]f64{ 2.0, -1.0, 0.5, 3.0 };
    const one = mul(4, d, reciprocal(4, d));
    try std.testing.expectApproxEqAbs(1.0, one[0], 1e-15);
    for (one[1..]) |c| try std.testing.expectApproxEqAbs(0.0, c, 1e-14);
    try std.testing.expectEqual([4]f64{ 1, 1, 1, 1 }, reciprocal(4, .{ 1, -1, 0, 0 }));
}

test "eliminating the middle of two series resistors leaves their sum, its capacitance split by conductance" {
    // Oracle: hand-worked series law. 10 Ω and 30 Ω through node 1, which
    // holds 4 fF to ground: one resistor of 40 Ω, and 4 fF split as
    // 30/40 to node 0 (the far conductance's share) and 10/40 to node 2.
    const gpa = std.testing.allocator;
    const nets = [_]u32{ 0, 0, 0 };
    var g: Graph(2) = try .initNodes(gpa, &nets, true);
    defer g.deinit(gpa);
    try g.load(gpa, 0, 1, .{ 0.1, 0 }, 0);
    try g.load(gpa, 1, 2, .{ 1.0 / 30.0, 0 }, 1);
    try g.load(gpa, 1, ground, .{ 0, 4.0 }, 2);
    var scratch: std.ArrayList(Graph(2).Neighbour) = .empty;
    defer scratch.deinit(gpa);
    try g.eliminate(gpa, 1, &scratch);
    try std.testing.expectEqual(0, g.incident[1].items.len);
    try g.neighboursInto(gpa, 0, &scratch);
    try std.testing.expectEqual(2, scratch.items.len);
    try std.testing.expectApproxEqRel(1.0 / 40.0, scratch.items[0].y[0], 1e-15);
    try std.testing.expectEqual(0.0, scratch.items[0].y[1]);
    try std.testing.expectApproxEqRel(3.0, scratch.items[1].y[1], 1e-15);
    try g.neighboursInto(gpa, 2, &scratch);
    try std.testing.expectApproxEqRel(1.0, scratch.items[1].y[1], 1e-15);
}
