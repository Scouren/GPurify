//! The short analysis's graph algorithms (gap report L02, catalog LVS-005)
//! against exhaustive enumeration on random graphs of at most 12 nodes:
//! every subset of shapes tried for the cut, every simple route listed for
//! the routes, so the oracle never runs a flow or a covering pass. Menger's
//! theorem is checked as a law between two enumerations (the most routes
//! sharing no cuttable shape equals the fewest shapes separating), not by
//! the flow that relies on it.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const shorts = check.lvs.shorts;
const Graph = shorts.graph.Graph;
const Role = shorts.graph.Role;
const Rng = @import("testgen").Rng;
const gpa = testing.allocator;

/// The largest graph enumerated; masks are `u16`.
const nodes_max = 12;
const Mask = u16;

/// A random graph small enough to enumerate: adjacency as bitmasks, each
/// node's role, and the same links as the CSR the code reads.
const Small = struct {
    n: u8,
    adj: [nodes_max]Mask = @splat(0),
    role: [nodes_max]Role = @splat(.cuttable),
    vias_from: u32,
    start: [nodes_max + 1]u32 = @splat(0),
    list: [nodes_max * nodes_max]u32 = @splat(0),

    fn view(s: *const Small) Graph {
        return .{ .adj_start = s.start[0 .. s.n + 1], .adj = s.list[0..s.start[s.n]] };
    }

    fn roles(s: *const Small) []const Role {
        return s.role[0..s.n];
    }

    fn maskOf(s: *const Small, want: Role) Mask {
        var m: Mask = 0;
        for (0..s.n) |v| if (s.role[v] == want) {
            m |= bit(v);
        };
        return m;
    }
};

/// The most routes pairwise sharing no cuttable shape, and the least total
/// length of `want` such routes (`maxInt` when fewer exist), by dynamic
/// programming over the set of shapes still free.
const Packing = struct { most: u32, least_length: u32 };

/// The smallest separating sets of cuttable shapes: their size, the fewest
/// conductors (nodes below `vias_from`) among them, and whether any set
/// separates at all.
const Cut = struct { size: u32, conductors: u32, exists: bool };

// ---- private ----

fn bit(v: usize) Mask {
    return @as(Mask, 1) << @intCast(v);
}

/// `n` nodes, each link present with probability `percent`/100 (a source
/// to a sink a quarter of that), one or two sources and sinks, about one
/// other node in five fixed, the last third of the nodes vias.
fn generate(rng: *Rng, n: u8, percent: u64) Small {
    var s: Small = .{ .n = n, .vias_from = n - n / 3 };
    for (0..n) |a| for (a + 1..n) |b| if (rng.below(100) < percent) {
        s.adj[a] |= bit(b);
        s.adj[b] |= bit(a);
    };
    var order: [nodes_max]u8 = undefined;
    for (0..n) |i| order[i] = @intCast(i);
    rng.shuffle(u8, order[0..n]);
    const sources = 1 + rng.below(2);
    const sinks = 1 + rng.below(2);
    for (order[0..n], 0..) |v, i| s.role[v] = if (i < sources) .source else if (i < sources + sinks) .sink else if (rng.below(5) == 0) .fixed else .cuttable;
    // A source linked straight to a sink is uncuttable whatever else is
    // drawn: keep one such link in four, so dense graphs have cuts too.
    const ends = s.maskOf(.sink);
    for (0..n) |a| if (s.role[a] == .source) for (0..n) |b| if (ends & bit(b) != 0 and s.adj[a] & bit(b) != 0 and rng.below(4) != 0) {
        s.adj[a] &= ~bit(b);
        s.adj[b] &= ~bit(a);
    };
    var at: u32 = 0;
    for (0..n) |v| {
        s.start[v] = at;
        for (0..n) |u| if (s.adj[v] & bit(u) != 0) {
            s.list[at] = @intCast(u);
            at += 1;
        };
    }
    s.start[n] = at;
    return s;
}

/// Whether a source still reaches a sink with the nodes of `removed` and
/// the link `cut_link` (if any) taken out: a flood fill to a fixed point.
fn joined(s: *const Small, removed: Mask, cut_link: ?[2]u8) bool {
    const sinks = s.maskOf(.sink);
    var reach = s.maskOf(.source);
    for (0..s.n) |_| {
        var next = reach;
        for (0..s.n) |v| if (reach & bit(v) != 0) {
            var out = s.adj[v] & ~removed;
            if (cut_link) |l| {
                if (v == l[0]) out &= ~bit(l[1]);
                if (v == l[1]) out &= ~bit(l[0]);
            }
            next |= out;
        };
        if (next == reach) break;
        reach = next;
    }
    return reach & sinks != 0;
}

/// Every simple route from a source to the first sink it meets, never
/// through another source: per set of cuttable shapes it crosses, the
/// fewest links of a route crossing exactly that set (`maxInt` for none).
fn routesByMask(s: *const Small, shortest: []u32) void {
    @memset(shortest, std.math.maxInt(u32));
    const sources = s.maskOf(.source);
    for (0..s.n) |v| if (sources & bit(v) != 0) walk(s, @intCast(v), bit(v), 0, 0, shortest);
}

fn walk(s: *const Small, at: u8, visited: Mask, cuts: Mask, len: u32, shortest: []u32) void {
    var next = s.adj[at] & ~visited & ~s.maskOf(.source);
    while (next != 0) {
        const u: u8 = @intCast(@ctz(next));
        next &= next - 1;
        if (s.role[u] == .sink) {
            shortest[cuts] = @min(shortest[cuts], len + 1);
            continue;
        }
        const more = if (s.role[u] == .cuttable) cuts | bit(u) else cuts;
        walk(s, u, visited | bit(u), more, len + 1, shortest);
    }
}

fn pack(s: *const Small, shortest: []const u32, want: u32) Packing {
    const free_all = s.maskOf(.cuttable);
    var most: [1 << nodes_max]u32 = @splat(0);
    // most[free]: the most disjoint routes inside `free`, over sub-masks.
    var m: u32 = 0;
    while (m <= free_all) : (m += 1) {
        const free: Mask = @intCast(m);
        if (free & ~free_all != 0) continue;
        if (free == 0) {
            most[0] = 0;
            continue;
        }
        // The lowest free shape is either unused or on one route.
        const low = bit(@ctz(free));
        var best: u32 = most[free & ~low];
        for (shortest, 0..) |len, r| {
            const route: Mask = @intCast(r);
            if (len == std.math.maxInt(u32) or route & low == 0 or route & ~free != 0) continue;
            best = @max(best, 1 + most[free & ~route]);
        }
        most[free] = best;
    }
    // least[j][free] for j routes; rows reused as j grows.
    var least: [2][1 << nodes_max]u32 = undefined;
    @memset(&least[0], 0);
    var row: usize = 0;
    for (0..want) |_| {
        const next = 1 - row;
        var f: u32 = 0;
        while (f <= free_all) : (f += 1) {
            const free: Mask = @intCast(f);
            var best: u32 = std.math.maxInt(u32);
            if (free & ~free_all == 0) for (shortest, 0..) |len, r| {
                const route: Mask = @intCast(r);
                if (len == std.math.maxInt(u32) or route == 0 or route & ~free != 0) continue;
                const rest = least[row][free & ~route];
                if (rest != std.math.maxInt(u32)) best = @min(best, rest + len);
            };
            least[next][free] = best;
        }
        row = next;
    }
    return .{ .most = most[free_all], .least_length = least[row][free_all] };
}

fn smallestCut(s: *const Small) Cut {
    const free_all = s.maskOf(.cuttable);
    const conductors: Mask = @intCast((@as(u32, 1) << @intCast(s.vias_from)) - 1);
    var best: Cut = .{ .size = std.math.maxInt(u32), .conductors = 0, .exists = false };
    var m: u32 = 0;
    while (m <= free_all) : (m += 1) {
        const set: Mask = @intCast(m);
        if (set & ~free_all != 0 or joined(s, set, null)) continue;
        const size: u32 = @popCount(set);
        const cond: u32 = @popCount(set & conductors);
        if (!best.exists or size < best.size or (size == best.size and cond < best.conductors)) best = .{ .size = size, .conductors = cond, .exists = true };
    }
    return best;
}

/// Checks `route` is a route of `s`: a source, links, a sink, simple, and
/// no source or sink inside; returns its cuttable shapes.
fn expectRoute(s: *const Small, route: []const u32) !Mask {
    try testing.expect(route.len >= 2);
    try testing.expectEqual(Role.source, s.role[route[0]]);
    try testing.expectEqual(Role.sink, s.role[route[route.len - 1]]);
    var seen: Mask = 0;
    var cuts: Mask = 0;
    for (route, 0..) |v, i| {
        try testing.expect(seen & bit(v) == 0);
        seen |= bit(v);
        if (i > 0) try testing.expect(s.adj[route[i - 1]] & bit(v) != 0);
        if (i > 0 and i + 1 < route.len) {
            try testing.expect(s.role[v] == .cuttable or s.role[v] == .fixed);
            if (s.role[v] == .cuttable) cuts |= bit(v);
        }
    }
    return cuts;
}

test "single fixes are exactly the shapes and joins whose removal alone separates" {
    // Oracle: exhaustive enumeration. For each random graph, every
    // cuttable shape removed alone and every link removed alone, the flood
    // fill says whether a source still reaches a sink; the reported shapes
    // are exactly those that separate, and the reported joins exactly the
    // separating links with a cuttable end or joining a source to a sink.
    // Menger's law ties them to the routes: a single fix exists exactly
    // when the smallest cut has one shape.
    var rng = Rng.init(0x5107_0001);
    var sep: shorts.separate.Separators = .{};
    defer sep.deinit(gpa);
    var single = [2]u32{ 0, 0 };
    for (0..600) |trial| {
        const n: u8 = @intCast(3 + trial % (nodes_max - 2));
        const s = generate(&rng, n, 20 + rng.below(40));
        const connected = try shorts.separate.separatorsInto(gpa, s.view(), s.roles(), &sep);
        try testing.expectEqual(joined(&s, 0, null), connected);
        if (!connected) continue;
        var want_shapes: Mask = 0;
        for (0..n) |v| if (s.role[v] == .cuttable and !joined(&s, bit(v), null)) {
            want_shapes |= bit(v);
        };
        var got_shapes: Mask = 0;
        for (sep.shapes.items) |v| got_shapes |= bit(v);
        try testing.expectEqual(want_shapes, got_shapes);
        var want_joins: u32 = 0;
        for (0..n) |a| for (a + 1..n) |b| {
            if (s.adj[a] & bit(b) == 0) continue;
            const ra = s.role[a];
            const rb = s.role[b];
            const ends_cut = ra == .cuttable or rb == .cuttable;
            const seeds = (ra == .source and rb == .sink) or (ra == .sink and rb == .source);
            if (!(ends_cut or seeds) or joined(&s, 0, .{ @intCast(a), @intCast(b) })) continue;
            want_joins += 1;
            const found = for (sep.joins.items) |j| {
                if ((j[0] == a and j[1] == b) or (j[0] == b and j[1] == a)) break true;
            } else false;
            try testing.expect(found);
        };
        try testing.expectEqual(want_joins, @as(u32, @intCast(sep.joins.items.len)));
        const cut = smallestCut(&s);
        try testing.expectEqual(cut.exists and cut.size == 1, want_shapes != 0);
        single[@intFromBool(want_shapes != 0)] += 1;
    }
    // Both outcomes were drawn.
    try testing.expect(single[0] > 50 and single[1] > 50);
}

test "routes and cut agree with enumeration: count, length, separation, vias first" {
    // Oracle: exhaustive enumeration and Menger's law between two of them.
    // Every simple route is listed by depth-first search; the most routes
    // pairwise sharing no cuttable shape, and the least total length of
    // that many, come from a dynamic program over shape subsets; the
    // smallest separating set, and its fewest conductors, from trying every
    // subset. Menger: the two counts are equal (checked on the oracle's own
    // numbers). Then the code's count equals both, its routes are real
    // routes sharing no cuttable shape whose total length is the least,
    // removing its cut separates (a separate flood fill), the cut has the
    // smallest size and the fewest conductors, and no subset separating
    // means `uncuttable` with a route through no cuttable shape. A cap
    // one below the count gives `capped` with that many routes.
    var rng = Rng.init(0x5107_0002);
    var routes: shorts.flow.Routes = .{};
    defer routes.deinit(gpa);
    var shortest: [1 << nodes_max]u32 = undefined;
    var seen = [4]u32{ 0, 0, 0, 0 };
    for (0..800) |trial| {
        const n: u8 = @intCast(3 + trial % 8);
        const s = generate(&rng, n, 25 + rng.below(70));
        routesByMask(&s, shortest[0 .. @as(usize, 1) << @intCast(n)]);
        const table = shortest[0 .. @as(usize, 1) << @intCast(n)];
        const cut = smallestCut(&s);
        // Every other trial with two or more routes caps the search one short.
        const cap: u32 = if (trial % 2 == 0 and cut.exists and cut.size >= 2) cut.size - 1 else 12;
        const found = try shorts.flow.routesInto(gpa, s.view(), s.roles(), s.vias_from, cap, &routes);
        if (!cut.exists) {
            try testing.expect(found == .uncuttable);
            try testing.expectEqual(@as(u32, 1), routes.count());
            try testing.expectEqual(@as(Mask, 0), try expectRoute(&s, routes.route(0)));
            seen[0] += 1;
            continue;
        }
        const packing = pack(&s, table, @min(cut.size, cap));
        try testing.expectEqual(cut.size, packing.most);
        if (cut.size > cap) {
            try testing.expect(found == .capped);
            seen[1] += 1;
        } else {
            try testing.expectEqual(cut.size, found.exact);
            seen[if (cut.size == 0) 2 else 3] += 1;
        }
        const k = @min(cut.size, cap);
        try testing.expectEqual(k, routes.count());
        var used: Mask = 0;
        var total: u32 = 0;
        for (0..k) |r| {
            const crossed = try expectRoute(&s, routes.route(@intCast(r)));
            try testing.expect(crossed & used == 0);
            used |= crossed;
            total += @intCast(routes.route(@intCast(r)).len - 1);
        }
        if (k > 0) try testing.expectEqual(packing.least_length, total);
        if (found == .capped) continue;
        var removed: Mask = 0;
        for (routes.cut.items) |v| {
            try testing.expectEqual(Role.cuttable, s.role[v]);
            removed |= bit(v);
        }
        try testing.expectEqual(cut.size, @as(u32, @popCount(removed)));
        try testing.expect(!joined(&s, removed, null));
        const conductors: Mask = @intCast((@as(u32, 1) << @intCast(s.vias_from)) - 1);
        try testing.expectEqual(cut.conductors, @as(u32, @popCount(removed & conductors)));
    }
    // Every outcome was drawn: uncuttable, capped, no route, exact.
    for (seen) |count| if (count <= 10) {
        std.debug.print("outcomes drawn: {any}\n", .{seen});
        return error.TestOutcomeNotDrawn;
    };
}

test "the cut is the same set whatever order the links are listed in" {
    // Oracle: determinism as a metamorphic relation. Relabelling the nodes
    // by a random permutation (keeping vias after conductors) and mapping
    // the reported cut back gives the same size and conductor count as the
    // unpermuted run, and both separate (flood fill).
    var rng = Rng.init(0x5107_0003);
    var routes: shorts.flow.Routes = .{};
    defer routes.deinit(gpa);
    for (0..200) |_| {
        const s = generate(&rng, 9, 45);
        const a = try shorts.flow.routesInto(gpa, s.view(), s.roles(), s.vias_from, 12, &routes);
        if (a != .exact) continue;
        const size_a = routes.cut.items.len;
        var conductors_a: usize = 0;
        for (routes.cut.items) |v| conductors_a += @intFromBool(v < s.vias_from);
        var perm: [nodes_max]u8 = undefined;
        for (0..s.n) |i| perm[i] = @intCast(i);
        rng.shuffle(u8, perm[0..s.vias_from]);
        rng.shuffle(u8, perm[s.vias_from..s.n]);
        var t: Small = .{ .n = s.n, .vias_from = s.vias_from };
        for (0..s.n) |v| {
            t.role[perm[v]] = s.role[v];
            for (0..s.n) |u| if (s.adj[v] & bit(u) != 0) {
                t.adj[perm[v]] |= bit(perm[u]);
            };
        }
        var at: u32 = 0;
        for (0..t.n) |v| {
            t.start[v] = at;
            for (0..t.n) |u| if (t.adj[v] & bit(u) != 0) {
                t.list[at] = @intCast(u);
                at += 1;
            };
        }
        t.start[t.n] = at;
        const b = try shorts.flow.routesInto(gpa, t.view(), t.roles(), t.vias_from, 12, &routes);
        try testing.expect(b == .exact);
        try testing.expectEqual(a.exact, b.exact);
        try testing.expectEqual(size_a, routes.cut.items.len);
        var removed: Mask = 0;
        var conductors_b: usize = 0;
        for (routes.cut.items) |v| {
            removed |= bit(v);
            conductors_b += @intFromBool(v < t.vias_from);
        }
        try testing.expectEqual(conductors_a, conductors_b);
        try testing.expect(!joined(&t, removed, null));
    }
}
