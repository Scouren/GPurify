//! P33 and P32: network reduction and the pi model, held to a dense nodal
//! solve that never eliminates a node. The oracle drives one net's port at
//! 1 V with every other port held at 0 and solves `G·m0 = 0`,
//! `G·m(k+1) = −C·m(k)` on the free nodes by dense Cholesky, `m1` being
//! minus each node's Elmore delay; resistances between nodes come from a
//! dense solve with a unit current; a pi model's moments are the dense
//! moments' capacitance-weighted sums. Random networks: one to three nets,
//! each a random tree with an extra loop half the time, ground
//! capacitances and couplings between nets, a random set of nodes kept.
//!
//! Contents: tests only; helpers `Random`, `randomInto`, `Dense`, `momentsInto`,
//! `resistance`, `tauOf`, `expectSameTotals`, `copyOf`.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const extract = @import("extract");
const net_mod = extract.network;
const NodeId = net_mod.NodeId;
const ParasiticNetwork = net_mod.ParasiticNetwork;
const elimination = extract.elimination;
const pi_model = extract.pi_model;
const cholesky = extract.cholesky;
const gpa = testing.allocator;

/// A random network and the nodes kept: each net's first node (its port)
/// and about a third of the rest.
const Random = struct {
    network: ParasiticNetwork = .empty,
    keep: []bool = &.{},
    ports: []u32 = &.{},

    fn deinit(r: *Random) void {
        r.network.deinit(gpa);
        gpa.free(r.keep);
        gpa.free(r.ports);
    }
};

/// The dense conductance and capacitance matrices over every node.
const Dense = struct {
    m: usize,
    g: []f64,
    c: []f64,

    fn of(n: *const ParasiticNetwork) !Dense {
        const m = n.nodeCount();
        const d: Dense = .{ .m = m, .g = try gpa.alloc(f64, m * m), .c = try gpa.alloc(f64, m * m) };
        @memset(d.g, 0);
        @memset(d.c, 0);
        for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
            const mat = if (kind == .resistance) d.g else d.c;
            const val = if (kind == .resistance) 1.0 / v else v;
            const a = @backingInt(from);
            mat[a * m + a] += val;
            if (to == .ground) continue;
            const b = @backingInt(to);
            mat[b * m + b] += val;
            mat[a * m + b] -= val;
            mat[b * m + a] -= val;
        }
        return d;
    }

    fn deinit(d: Dense) void {
        gpa.free(d.g);
        gpa.free(d.c);
    }
};

// ---- private ----

/// One to three nets of 2 to 9 nodes: a random tree of 1–100 Ω, a loop
/// resistor half the time, 0.1–5 fF to ground on most nodes (none with
/// `capacitance` off), up to six couplings of 0.1–3 fF between nets.
fn randomInto(rand: std.Random, capacitance: bool) !Random {
    var out: Random = .{};
    errdefer out.deinit();
    const n = &out.network;
    const nets = 1 + rand.uintLessThan(u32, 3);
    var ports: std.ArrayList(u32) = .empty;
    defer ports.deinit(gpa);
    var base: u32 = 0;
    for (0..nets) |net| {
        const size = 2 + rand.uintLessThan(u32, 8);
        try ports.append(gpa, base);
        try n.node_net.appendNTimes(gpa, @intCast(net), size);
        for (1..size) |i| try n.push(gpa, .at(base + rand.uintLessThan(u32, @intCast(i))), .at(base + i), .resistance, 1.0 + 99.0 * rand.float(f64));
        if (size > 2 and rand.boolean()) {
            const a = rand.uintLessThan(u32, size);
            const b = (a + 1 + rand.uintLessThan(u32, size - 1)) % size;
            try n.push(gpa, .at(base + a), .at(base + b), .resistance, 1.0 + 99.0 * rand.float(f64));
        }
        if (capacitance) for (0..size) |i| if (rand.uintLessThan(u8, 5) != 0) try n.push(gpa, .at(base + i), .ground, .ground_cap, 0.1 + 4.9 * rand.float(f64));
        base += size;
    }
    if (capacitance and nets > 1) for (0..rand.uintLessThan(u32, 7)) |_| {
        const a = rand.uintLessThan(u32, base);
        const b = rand.uintLessThan(u32, base);
        if (n.node_net.items[a] != n.node_net.items[b]) try n.push(gpa, .at(a), .at(b), .coupling_cap, 0.1 + 2.9 * rand.float(f64));
    };
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), base);
    try n.sortCanonical(gpa);
    out.keep = try gpa.alloc(bool, base);
    for (out.keep) |*k| k.* = rand.uintLessThan(u8, 3) == 0;
    for (ports.items) |p| out.keep[p] = true;
    out.ports = try ports.toOwnedSlice(gpa);
    return out;
}

/// Moments 0..2 of every node into `out[k][node]`, driven at `driven` with
/// `ports` held: the free nodes are those with an element, not a port.
fn momentsInto(n: *const ParasiticNetwork, ports: []const u32, driven: u32, out: *[3][]f64) !void {
    const d = try Dense.of(n);
    defer d.deinit();
    const m = d.m;
    var free: std.ArrayList(usize) = .empty;
    defer free.deinit(gpa);
    for (0..m) |i| {
        const used = for (n.from.items, n.to.items) |f, t| {
            if (@backingInt(f) == i or (t != .ground and @backingInt(t) == i)) break true;
        } else false;
        if (used and std.mem.findScalar(u32, ports, @intCast(i)) == null) try free.append(gpa, i);
    }
    const f = free.items.len;
    const l = try gpa.alloc(f64, f * f);
    defer gpa.free(l);
    for (free.items, 0..) |i, r| for (free.items, 0..) |j, s| {
        l[r * f + s] = d.g[i * m + j];
    };
    try testing.expect(cholesky.factorInPlace(l, f));
    const rhs = try gpa.alloc(f64, f);
    defer gpa.free(rhs);
    for (out) |row| @memset(row, 0);
    out[0][driven] = 1.0;
    for (free.items, rhs) |i, *r| r.* = -d.g[i * m + driven];
    cholesky.solveInPlace(l, f, rhs);
    for (free.items, rhs) |i, v| out[0][i] = v;
    for (1..3) |k| {
        for (free.items, rhs) |i, *r| {
            r.* = 0;
            for (0..m) |j| r.* -= d.c[i * m + j] * out[k - 1][j];
        }
        cholesky.solveInPlace(l, f, rhs);
        for (free.items, rhs) |i, v| out[k][i] = v;
    }
}

/// The resistance between nodes `a` and `b` of one net with `a` grounded
/// and 1 A into `b`, over the nodes with an element (dense solve).
fn resistance(n: *const ParasiticNetwork, a: u32, b: u32) !f64 {
    const d = try Dense.of(n);
    defer d.deinit();
    const m = d.m;
    var free: std.ArrayList(usize) = .empty;
    defer free.deinit(gpa);
    for (0..m) |i| if (i != a and n.node_net.items[i] == n.node_net.items[a] and d.g[i * m + i] > 0) try free.append(gpa, i);
    const f = free.items.len;
    const l = try gpa.alloc(f64, f * f);
    defer gpa.free(l);
    for (free.items, 0..) |i, r| for (free.items, 0..) |j, s| {
        l[r * f + s] = d.g[i * m + j];
    };
    try testing.expect(cholesky.factorInPlace(l, f));
    const rhs = try gpa.alloc(f64, f);
    defer gpa.free(rhs);
    for (free.items, rhs) |i, *r| r.* = if (i == b) 1.0 else 0.0;
    cholesky.solveInPlace(l, f, rhs);
    for (free.items, rhs) |i, v| if (i == b) return v;
    unreachable;
}

/// Node `node`'s capacitance over its conductance, read off the elements.
fn tauOf(n: *const ParasiticNetwork, node: u32) f64 {
    var g: f64 = 0;
    var c: f64 = 0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        const on = @backingInt(from) == node or (to != .ground and @backingInt(to) == node);
        if (!on) continue;
        if (kind == .resistance) g += 1.0 / v else c += v;
    }
    return c / g;
}

fn expectSameTotals(a: *const ParasiticNetwork, b: *const ParasiticNetwork) !void {
    var ta: std.ArrayList(f64) = .empty;
    defer ta.deinit(gpa);
    var tb: std.ArrayList(f64) = .empty;
    defer tb.deinit(gpa);
    try a.capacitancePerNetInto(gpa, &ta);
    try b.capacitancePerNetInto(gpa, &tb);
    for (ta.items, tb.items) |x, y| try testing.expectApproxEqRel(x, y, 1e-12);
}

// ---- tests ----

test "ticer and series keep every net's capacitance and every kept node's Elmore delay, and the second moment within its bound" {
    // Oracle: the dense solve (module doc) on the full and the reduced
    // network, each port driven in turn. Elmore delay (−m1) at every kept
    // node equal to 1e-9 of the largest; every net's total C equal; each
    // kept node's m2 within max|m1| · Σ τ, τ read off the network just
    // before each node went (replay of the order's prefix). Planted fault:
    // widening TICER's dropped terms to the edges toward ground loses
    // capacitance (red at the totals).
    var prng: std.Random.DefaultPrng = .init(0x7ce5);
    const rand = prng.random();
    var eliminated: usize = 0;
    for (0..400) |trial| {
        var r = try randomInto(rand, true);
        defer r.deinit();
        const reduction: ingest.deck.Reduction = if (trial % 2 == 0) .{ .ticer_fs = 50.0 + 2000.0 * rand.float(f64) } else .{ .series_max_ohm = 30.0 + 200.0 * rand.float(f64) };
        var reduced = try copyOf(&r.network);
        defer reduced.deinit(gpa);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try elimination.reduce(gpa, &reduced, r.keep, reduction, &order);
        eliminated += order.items.len;
        try expectSameTotals(&r.network, &reduced);
        // Σ τ at elimination time.
        var taus: f64 = 0;
        for (order.items, 0..) |node, i| {
            var before = try copyOf(&r.network);
            defer before.deinit(gpa);
            try elimination.replay(gpa, &before, r.keep, reduction, order.items[0..i]);
            taus += tauOf(&before, node);
        }
        const m = r.network.nodeCount();
        var full: [3][]f64 = undefined;
        var small: [3][]f64 = undefined;
        for (&full, &small) |*a, *b| {
            a.* = try gpa.alloc(f64, m);
            b.* = try gpa.alloc(f64, m);
        }
        defer for (full, small) |a, b| {
            gpa.free(a);
            gpa.free(b);
        };
        for (r.ports) |driven| {
            try momentsInto(&r.network, r.ports, driven, &full);
            try momentsInto(&reduced, r.ports, driven, &small);
            var m1: f64 = 0;
            for (full[1]) |v| m1 = @max(m1, @abs(v));
            for (r.keep, 0..) |k, i| if (k) {
                try testing.expectApproxEqAbs(full[1][i], small[1][i], 1e-9 * m1 + 1e-12);
                try testing.expect(@abs(full[2][i] - small[2][i]) <= m1 * taus * (1 + 1e-9) + 1e-9 * @abs(full[2][i]) + 1e-9);
            };
        }
    }
    // The trials eliminate nodes, or they prove nothing.
    try testing.expect(eliminated > 400);
}

test "r_only keeps every resistance between kept nodes exactly" {
    // Oracle: the dense unit-current solve on the full and the reduced
    // network, every pair of kept nodes on one net, equal to 1e-12;
    // capacitance-free networks, so r_only eliminates every free node of
    // at most `max_degree` neighbours. Planted fault: halving the
    // reciprocal's constant term (`1/(2G)`) gives the wrong resistance.
    var prng: std.Random.DefaultPrng = .init(0x0e1e);
    const rand = prng.random();
    var eliminated: usize = 0;
    for (0..200) |_| {
        var r = try randomInto(rand, false);
        defer r.deinit();
        var reduced = try copyOf(&r.network);
        defer reduced.deinit(gpa);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try elimination.reduce(gpa, &reduced, r.keep, .{ .r_only = true }, &order);
        eliminated += order.items.len;
        for (r.keep, 0..) |ka, a| for (r.keep[a + 1 ..], a + 1..) |kb, b| {
            if (!ka or !kb or r.network.node_net.items[a] != r.network.node_net.items[b]) continue;
            const want = try resistance(&r.network, @intCast(a), @intCast(b));
            try testing.expectApproxEqRel(want, try resistance(&reduced, @intCast(a), @intCast(b)), 1e-12);
        };
        for (reduced.from.items, reduced.to.items) |f, t| {
            try testing.expect(r.keep[@backingInt(f)] and r.keep[@backingInt(t)]);
        }
    }
    try testing.expect(eliminated > 200);
}

test "a corner replays the nominal's order to the same resistor topology" {
    // Oracle: law. Corners share nodes, and the envelope and triplet
    // writers align their elements: replaying the nominal's eliminations
    // on a network whose values are all scaled gives the same resistors
    // (ends and count), with every value scaled by the same factor for a
    // uniform scale (elimination is homogeneous of degree one in R and in C
    // separately when both scale alike). Planted fault: replaying only the
    // first half of the order.
    var prng: std.Random.DefaultPrng = .init(0xc0e);
    const rand = prng.random();
    for (0..100) |_| {
        var r = try randomInto(rand, true);
        defer r.deinit();
        const reduction: ingest.deck.Reduction = .{ .ticer_fs = 500.0 };
        var nominal = try copyOf(&r.network);
        defer nominal.deinit(gpa);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try elimination.reduce(gpa, &nominal, r.keep, reduction, &order);
        var corner = try copyOf(&r.network);
        defer corner.deinit(gpa);
        for (corner.value.items) |*v| v.* *= 2.0;
        try elimination.replay(gpa, &corner, r.keep, reduction, order.items);
        try testing.expectEqualSlices(NodeId, nominal.from.items, corner.from.items);
        try testing.expectEqualSlices(NodeId, nominal.to.items, corner.to.items);
        for (nominal.value.items, corner.value.items) |a, b| try testing.expectApproxEqRel(2.0 * a, b, 1e-12);
    }
}

test "a weak coupling is grounded on both its nets and a strong one stays" {
    // Oracle: hand-worked. Nets 0 and 1 hold 10 and 2 fF to ground and
    // share 0.5 and 0.05 fF couplings: totals 10.55 and 2.55 fF. At a
    // ratio of 0.1, 0.05 is under 1.055 and 0.255 (grounded on both
    // nodes); 0.5 is under 1.055 but not 0.255 (kept: it matters to net 1).
    // Planted fault: grounding a coupling small against either net.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 0, 1 });
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 2);
    try n.push(gpa, .at(0), .ground, .ground_cap, 10.0);
    try n.push(gpa, .at(1), .ground, .ground_cap, 2.0);
    try n.push(gpa, .at(0), .at(1), .coupling_cap, 0.5);
    try n.push(gpa, .at(0), .at(1), .coupling_cap, 0.05);
    try n.sortCanonical(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    try elimination.reduce(gpa, &n, &.{ true, true }, .{ .coupling_ratio = 0.1 }, &order);
    try testing.expectEqual(1, std.mem.count(net_mod.Kind, n.kind.items, &.{.coupling_cap}));
    try testing.expectEqual(4, std.mem.count(net_mod.Kind, n.kind.items, &.{.ground_cap}));
    var totals: std.ArrayList(f64) = .empty;
    defer totals.deinit(gpa);
    try n.capacitancePerNetInto(gpa, &totals);
    try testing.expectApproxEqRel(10.55, totals.items[0], 1e-15);
    try testing.expectApproxEqRel(2.55, totals.items[1], 1e-15);
}

test "no pex_reduce line leaves the network bit for bit, and nothing eliminable leaves it too" {
    // Oracle: law (identity). An empty reduction, and a ticer threshold
    // below every node's time constant, change no element. Planted fault:
    // writing an untouched edge back from its admittance (`1/(1/R)`).
    var prng: std.Random.DefaultPrng = .init(0x1d);
    var r = try randomInto(prng.random(), true);
    defer r.deinit();
    for ([_]ingest.deck.Reduction{ .{}, .{ .ticer_fs = 1e-9 } }) |reduction| {
        var same = try copyOf(&r.network);
        defer same.deinit(gpa);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try elimination.reduce(gpa, &same, r.keep, reduction, &order);
        try testing.expectEqual(0, order.items.len);
        inline for (.{ "from", "to", "kind", "value" }) |f| try testing.expectEqualSlices(@TypeOf(@field(same, f).items[0]), @field(r.network, f).items, @field(same, f).items);
    }
}

test "an inductive net is never reduced, and a replay that meets a kept node refuses" {
    // Oracle: the module doc's pins. A chain carrying a series inductance
    // keeps every node under ticer with any threshold; replaying an order
    // that names a node kept here is NotEliminable. Planted fault: a
    // replay that does not refuse a pinned node.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendNTimes(gpa, 0, 3);
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 3);
    try n.push(gpa, .at(0), .at(1), .resistance, 5.0);
    try n.push(gpa, .at(1), .at(2), .resistance, 5.0);
    try n.push(gpa, .at(1), .ground, .ground_cap, 1.0);
    try n.push(gpa, .at(0), .at(2), .inductance, 7.0);
    try n.sortCanonical(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    try elimination.reduce(gpa, &n, &.{ true, false, true }, .{ .ticer_fs = 1e9 }, &order);
    try testing.expectEqual(0, order.items.len);
    try testing.expectError(error.NotEliminable, elimination.replay(gpa, &n, &.{ true, true, true }, .{ .ticer_fs = 1e9 }, &.{1}));
}

test "a pi model's moments are the dense solve's, and a load's Elmore delay is minus its first moment" {
    // Oracle: the dense solve on each random net alone, couplings grounded:
    // y1 = Σ c·m0, y2 = Σ c·m1, y3 = Σ c·m2 over every capacitance; the pi
    // model C1 = y2²/y3, R1 = −y3²/y2³, C2 = y1 − C1 from them, to 1e-9; a
    // node's Elmore delay −m1. Planted fault: zeroing the reciprocal's
    // terms past s¹ changes the fill edges' s² terms, so y3.
    var prng: std.Random.DefaultPrng = .init(0x9e);
    const rand = prng.random();
    for (0..200) |_| {
        var r = try randomInto(rand, true);
        defer r.deinit();
        // The first net alone, every coupling grounded on it.
        var alone: ParasiticNetwork = .empty;
        defer alone.deinit(gpa);
        var size: u32 = 0;
        while (size < r.network.nodeCount() and r.network.node_net.items[size] == 0) size += 1;
        try alone.node_net.appendNTimes(gpa, 0, size);
        try alone.node_layer.appendNTimes(gpa, @fromBackingInt(0), size);
        for (r.network.from.items, r.network.to.items, r.network.kind.items, r.network.value.items) |f, t, k, v| {
            const a = @backingInt(f);
            const b: ?u32 = if (t == .ground) null else @backingInt(t);
            if (a < size and (b == null or b.? < size)) try alone.push(gpa, f, t, k, v) else if (a < size) try alone.push(gpa, f, .ground, .ground_cap, v) else if (b != null and b.? < size) try alone.push(gpa, t, .ground, .ground_cap, v);
        }
        try alone.sortCanonical(gpa);
        var mo: [3][]f64 = undefined;
        for (&mo) |*row| row.* = try gpa.alloc(f64, size);
        defer for (mo) |row| gpa.free(row);
        try momentsInto(&alone, &.{0}, 0, &mo);
        var y: [3]f64 = @splat(0);
        for (alone.from.items, alone.kind.items, alone.value.items) |f, k, v| {
            if (k != .ground_cap) continue;
            for (&y, 0..) |*yk, i| yk.* += v * mo[i][@backingInt(f)];
        }
        // Every RC network's pi model is realizable (5000 random ones
        // checked in a dense solve while writing this test).
        const pi = try pi_model.piOf(gpa, &r.network, .at(0));
        try testing.expectApproxEqRel(y[0], pi.total_ff, 1e-12);
        if (y[1] == 0) continue;
        const c1 = y[1] * y[1] / y[2];
        try testing.expectApproxEqRel(c1, pi.far_ff, 1e-9);
        try testing.expectApproxEqRel(-(y[2] * y[2]) / (y[1] * y[1] * y[1]), pi.res_ohm, 1e-9);
        try testing.expectApproxEqAbs(y[0] - c1, pi.near_ff, 1e-9 * y[0]);
        for (1..size) |load| try testing.expectApproxEqRel(-mo[1][load], try pi_model.elmoreFs(gpa, &r.network, .at(0), .at(load)), 1e-9);
    }
}

test "a uniform RC ladder's pi model tends to the distributed line's" {
    // Oracle: closed form. A distributed RC line of total R and C, open at
    // its end, has the pi model C2 = C/6, R1 = 12R/25, C1 = 5C/6
    // (O'Brien and Savarino). A ladder of N equal sections, each with its
    // capacitance at its far end, differs from the line by O(1/N): within
    // 3/N here (worked in a dense solve at N = 400: 6.2e-3, 1.3e-3,
    // 1.2e-3), at N = 400 and 1600. Planted fault: zeroing the
    // reciprocal's terms past s¹.
    for ([_]u32{ 400, 1600 }) |sections| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try n.node_net.appendNTimes(gpa, 0, sections + 1);
        try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), sections + 1);
        for (0..sections) |i| {
            try n.push(gpa, .at(i), .at(i + 1), .resistance, 1000.0 / @as(f64, @floatFromInt(sections)));
            try n.push(gpa, .at(i + 1), .ground, .ground_cap, 10.0 / @as(f64, @floatFromInt(sections)));
        }
        try n.sortCanonical(gpa);
        const pi = try pi_model.piOf(gpa, &n, .at(0));
        const tolerance = 3.0 / @as(f64, @floatFromInt(sections));
        try testing.expectApproxEqRel(10.0 / 6.0, pi.near_ff, tolerance);
        try testing.expectApproxEqRel(480.0, pi.res_ohm, tolerance);
        try testing.expectApproxEqRel(50.0 / 6.0, pi.far_ff, tolerance);
        try testing.expectApproxEqRel(10.0, pi.total_ff, 1e-12);
    }
}

/// A deep copy of `n`.
fn copyOf(n: *const ParasiticNetwork) !ParasiticNetwork {
    var out: ParasiticNetwork = .empty;
    errdefer out.deinit(gpa);
    inline for (@typeInfo(ParasiticNetwork).@"struct".field_names) |f| try @field(out, f).appendSlice(gpa, @field(n, f).items);
    return out;
}
