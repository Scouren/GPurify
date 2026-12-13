//! Every route of a short and the fewest shapes that break them all. In: a
//! `Graph`, each node's `Role`, where the cut nodes start, and a cap on
//! the routes. Out: up to that many routes sharing no cuttable shape, of
//! least total length, and, when the count is within the cap, a minimum
//! set of cuttable shapes whose removal separates every source from every
//! sink, cuts (vias) preferred over conductors among the smallest. Cites:
//! Menger's theorem (the most such routes equals the fewest such shapes);
//! the successive-shortest-path min-cost flow with Johnson potentials
//! (Ahuja, Magnanti and Orlin, Network Flows, 1993, sections 9.7 and 9.9);
//! the vertex split (each shape an arc of capacity one).
//!
//! The network: each node `v` is two states, `in(v)` then `out(v)`, joined
//! by an arc of capacity one for a cuttable shape and unbounded otherwise;
//! each link `u v` is two unbounded arcs `out(u) -> in(v)` and back, each
//! costing one step. Every augmentation adds one route at least cost, so
//! after `k` the flow is `k` routes of least total length. A route through
//! uncuttable shapes alone is found first, by breadth-first search, since
//! no cut breaks it and the flow would be unbounded.
//!
//! The cut: with the `k` routes found, each cuttable cut weighs `W` and
//! each cuttable conductor `W + 1`, `W` above the cap; the minimum cut of
//! that network has `k` shapes and the fewest conductors among such cuts.
//! It starts from the unit flow scaled by `W` and gains at most `k` units,
//! so at most `k` more breadth-first augmentations. The cut is the source
//! side's frontier, so the same every run. Work: `O(k (V + E) log V)` for
//! the routes, `O(k (V + E))` for the cut, `k` at most the cap plus one.
//!
//! Contents:
//! - `pub const Found = union(enum) { exact: u32, capped, uncuttable }`
//! - `pub const Routes = struct { start, nodes, cut }`, `deinit`, `count(r: *const Routes) u32`, `route(r: *const Routes, i: u32) []const u32`
//! - `pub fn routesInto(gpa: Allocator, g: Graph, role: []const Role, vias_from: u32, routes_max: u32, out: *Routes) Allocator.Error!Found`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Role = graph.Role;
const none = graph.none;

/// What the route search found.
pub const Found = union(enum) {
    /// Exactly this many routes share no cuttable shape; the cut has as
    /// many shapes (none when zero: nothing joins the two names here).
    exact: u32,
    /// The cap was reached and another route remains: at least the cap
    /// plus one routes; `Routes` holds the cap's worth and no cut.
    capped,
    /// One route crosses no cuttable shape, so no cut separates the pair;
    /// `Routes` holds that route alone.
    uncuttable,
};

/// The routes found, and the cut.
pub const Routes = struct {
    /// Route `r` is `nodes[start[r]..start[r + 1]]`, a source first and a
    /// sink last.
    start: std.ArrayList(u32) = .empty,
    nodes: std.ArrayList(u32) = .empty,
    /// The cut's nodes, ascending; filled only for `Found.exact`.
    cut: std.ArrayList(u32) = .empty,

    pub fn deinit(r: *Routes, gpa: Allocator) void {
        r.start.deinit(gpa);
        r.nodes.deinit(gpa);
        r.cut.deinit(gpa);
    }

    pub fn count(r: *const Routes) u32 {
        return @intCast(r.start.items.len -| 1);
    }

    /// Route `i`'s nodes. Asserts `i < count()`.
    pub fn route(r: *const Routes, i: u32) []const u32 {
        assert(i < r.count());
        return r.nodes.items[r.start.items[i]..r.start.items[i + 1]];
    }
};

const unbounded: u32 = std.math.maxInt(u32);

const far: i64 = std.math.maxInt(i64);

/// The residual network over `2n + 2` states: `in(v) = 2v`, `out(v) =
/// 2v + 1`, then the super source and the super sink. Flow is kept per
/// direction of each link (`flow[e]` along slot `e`, `twin[e]` the slot
/// back), and per node through its own arc.
const Network = struct {
    g: Graph,
    role: []const Role,
    through: []u32,
    flow: []u32,
    twin: []u32,
    /// Per state: the Johnson potential, the search's distance, the state
    /// reached from, and the slot of the link used (`none` for a node's
    /// own arc or the super source).
    pot: []i64,
    dist: []i64,
    parent: []u32,
    slot: []u32,
    /// Per node, the capacity of its own arc.
    cap: []u32,

    const Use = enum { augment, probe };
    const Entry = struct { d: i64, state: u32 };

    fn init(gpa: Allocator, g: Graph, role: []const Role) Allocator.Error!Network {
        const n = role.len;
        const states = 2 * n + 2;
        var net: Network = .{ .g = g, .role = role, .through = &.{}, .flow = &.{}, .twin = &.{}, .pot = &.{}, .dist = &.{}, .parent = &.{}, .slot = &.{}, .cap = &.{} };
        errdefer net.deinit(gpa);
        net.through = try gpa.alloc(u32, n);
        net.cap = try gpa.alloc(u32, n);
        net.flow = try gpa.alloc(u32, g.adj.len);
        net.twin = try gpa.alloc(u32, g.adj.len);
        net.pot = try gpa.alloc(i64, states);
        net.dist = try gpa.alloc(i64, states);
        net.parent = try gpa.alloc(u32, states);
        net.slot = try gpa.alloc(u32, states);
        @memset(net.through, 0);
        @memset(net.flow, 0);
        @memset(net.pot, 0);
        for (net.cap, role) |*c, r| c.* = if (r == .cuttable) 1 else unbounded;
        for (0..n) |v| for (g.adj_start[v]..g.adj_start[v + 1]) |e| {
            const back = g.neighbours(g.adj[e]);
            const at = std.sort.binarySearch(u32, back, @as(u32, @intCast(v)), orderU32).?;
            net.twin[e] = g.adj_start[g.adj[e]] + @as(u32, @intCast(at));
        };
        return net;
    }

    fn deinit(net: *Network, gpa: Allocator) void {
        inline for (.{ "through", "flow", "twin", "pot", "dist", "parent", "slot", "cap" }) |f| gpa.free(@field(net, f));
    }

    fn source(net: *const Network) u32 {
        return @intCast(2 * net.role.len);
    }

    fn sink(net: *const Network) u32 {
        return @intCast(2 * net.role.len + 1);
    }

    /// Dijkstra on reduced costs from the super source; on reaching the
    /// super sink, `.augment` pushes one unit along the path and updates
    /// the potentials. False when the sink is unreachable.
    fn cheapestRoute(net: *Network, gpa: Allocator, use: Use) Allocator.Error!bool {
        const s = net.source();
        const t = net.sink();
        @memset(net.dist, far);
        @memset(net.parent, none);
        var heap: std.PriorityQueue(Entry, void, lessEntry) = .empty;
        defer heap.deinit(gpa);
        net.dist[s] = 0;
        try heap.push(gpa, .{ .d = 0, .state = s });
        var pops: usize = 0;
        while (heap.pop()) |top| {
            pops += 1;
            assert(pops <= net.dist.len * (net.g.adj.len + 4) + 1);
            if (top.d != net.dist[top.state]) continue;
            if (top.state == t) break;
            try net.relaxFrom(gpa, top.state, &heap);
        }
        if (net.dist[t] == far) return false;
        if (use == .probe) return true;
        const reach = net.dist[t];
        for (net.pot, net.dist) |*p, d| p.* += @min(d, reach);
        net.push(1);
        return true;
    }

    /// Relaxes every residual arc leaving `x`.
    fn relaxFrom(net: *Network, gpa: Allocator, x: u32, heap: anytype) Allocator.Error!void {
        const s = net.source();
        if (x == s) {
            for (net.role, 0..) |r, v| if (r == .source) try net.relax(gpa, heap, x, @intCast(2 * v), 0, none);
            return;
        }
        const v = x >> 1;
        const g = net.g;
        if (x & 1 == 0) {
            if (net.role[v] == .sink) try net.relax(gpa, heap, x, net.sink(), 0, none);
            if (net.through[v] < net.cap[v]) try net.relax(gpa, heap, x, x + 1, 0, none);
            // Back along a link carrying flow into `v`: cancels a step.
            for (g.adj_start[v]..g.adj_start[v + 1]) |e| {
                if (net.flow[net.twin[e]] > 0) try net.relax(gpa, heap, x, 2 * g.adj[e] + 1, -1, @intCast(e));
            }
        } else {
            if (net.through[v] > 0) try net.relax(gpa, heap, x, x - 1, 0, none);
            for (g.adj_start[v]..g.adj_start[v + 1]) |e| try net.relax(gpa, heap, x, 2 * g.adj[e], 1, @intCast(e));
        }
    }

    fn relax(net: *Network, gpa: Allocator, heap: anytype, x: u32, y: u32, cost: i64, slot: u32) Allocator.Error!void {
        const reduced = cost + net.pot[x] - net.pot[y];
        assert(reduced >= 0);
        const d = net.dist[x] + reduced;
        if (d >= net.dist[y]) return;
        net.dist[y] = d;
        net.parent[y] = x;
        net.slot[y] = slot;
        try heap.push(gpa, .{ .d = d, .state = y });
    }

    /// Pushes `amount` along the parent chain from the super sink.
    fn push(net: *Network, amount: u32) void {
        const s = net.source();
        var y = net.sink();
        var steps: usize = 0;
        while (y != s) : (steps += 1) {
            assert(steps < net.dist.len);
            const x = net.parent[y];
            assert(x != none);
            if (x != s and y != net.sink()) {
                if (x >> 1 == y >> 1) {
                    if (x & 1 == 0) net.through[x >> 1] += amount else net.through[x >> 1] -= amount;
                } else if (x & 1 == 1) {
                    net.flow[net.slot[y]] += amount;
                } else {
                    net.flow[net.twin[net.slot[y]]] -= amount;
                }
            }
            y = x;
        }
    }
};

/// Finds the pair's routes and, within the cap, its cut, into `out`
/// (cleared and refilled). `vias_from` is the first cut node: nodes from it
/// on are vias, preferred in the cut. Asserts `routes_max` is positive,
/// `role` has a row per node, and some node is a source and some a sink.
pub fn routesInto(gpa: Allocator, g: Graph, role: []const Role, vias_from: u32, routes_max: u32, out: *Routes) Allocator.Error!Found {
    assert(routes_max > 0 and routes_max < std.math.maxInt(u32) / 4);
    assert(g.adj_start.len == role.len + 1);
    assert(vias_from <= role.len);
    out.start.clearRetainingCapacity();
    out.nodes.clearRetainingCapacity();
    out.cut.clearRetainingCapacity();
    try out.start.append(gpa, 0);
    if (try uncuttableRouteInto(gpa, g, role, &out.nodes)) {
        try out.start.append(gpa, @intCast(out.nodes.items.len));
        return .uncuttable;
    }
    var net = try Network.init(gpa, g, role);
    defer net.deinit(gpa);
    var k: u32 = 0;
    while (k < routes_max) : (k += 1) {
        if (!try net.cheapestRoute(gpa, .augment)) break;
    }
    const capped = k == routes_max and try net.cheapestRoute(gpa, .probe);
    if (!capped) try cutInto(gpa, &net, k, vias_from, &out.cut);
    try decomposeInto(gpa, &net, k, out);
    assert(out.count() == k);
    if (!capped) assert(out.cut.items.len == k);
    return if (capped) .capped else .{ .exact = k };
}

// ---- private ----

/// A route from a source to a sink through no cuttable node, by breadth
/// first search, into `out` (appended, source first); false when none.
fn uncuttableRouteInto(gpa: Allocator, g: Graph, role: []const Role, out: *std.ArrayList(u32)) Allocator.Error!bool {
    const n = role.len;
    const parent = try gpa.alloc(u32, n);
    defer gpa.free(parent);
    @memset(parent, none);
    const queue = try gpa.alloc(u32, n);
    defer gpa.free(queue);
    var tail: usize = 0;
    for (role, 0..) |r, v| if (r == .source) {
        parent[v] = @intCast(v);
        queue[tail] = @intCast(v);
        tail += 1;
    };
    var head: usize = 0;
    const reached = while (head < tail) : (head += 1) {
        const v = queue[head];
        if (role[v] == .sink) break v;
        for (g.neighbours(v)) |u| if (parent[u] == none and role[u] != .cuttable) {
            parent[u] = v;
            queue[tail] = u;
            tail += 1;
        };
    } else return false;
    const first = out.items.len;
    var at = reached;
    for (0..n) |_| {
        try out.append(gpa, at);
        if (parent[at] == at) break;
        at = parent[at];
    } else unreachable;
    std.mem.reverse(u32, out.items[first..]);
    assert(role[out.items[first]] == .source);
    return true;
}

/// The minimum cut of `k` shapes with the fewest conductors, ascending,
/// into `out`. Reuses the network's arrays: the unit flow is scaled by
/// `W`, each cuttable node's arc set to `W` (a via) or `W + 1`, and the
/// remaining units found by breadth-first augmentation.
fn cutInto(gpa: Allocator, net: *Network, k: u32, vias_from: u32, out: *std.ArrayList(u32)) Allocator.Error!void {
    if (k == 0) return;
    const w: u32 = k + 1;
    const saved_flow = try gpa.dupe(u32, net.flow);
    defer gpa.free(saved_flow);
    const saved_through = try gpa.dupe(u32, net.through);
    defer gpa.free(saved_through);
    for (net.flow) |*f| f.* *= w;
    for (net.through, net.cap, 0..) |*t, *c, v| {
        if (c.* != unbounded) c.* = w + @intFromBool(v < vias_from);
        if (t.* != 0 and c.* != unbounded) t.* *= w;
    }
    // Uncuttable nodes carry the scaled flow too: conservation holds.
    for (net.through, net.cap) |*t, c| if (c == unbounded) {
        t.* *= w;
    };
    var gained: u32 = 0;
    while (try widestPathPush(gpa, net)) |amount| {
        gained += amount;
        assert(gained <= k);
    }
    // The source side: states the last search reached.
    for (0..net.role.len) |v| {
        if (net.cap[v] == unbounded) continue;
        if (net.dist[2 * v] != far and net.dist[2 * v + 1] == far) try out.append(gpa, @intCast(v));
    }
    @memcpy(net.flow, saved_flow);
    @memcpy(net.through, saved_through);
    for (net.cap, net.role) |*c, r| c.* = if (r == .cuttable) 1 else unbounded;
}

/// One breadth-first augmenting path in the capacitated network, pushed at
/// its bottleneck; null when none remains (`dist` then marks the states
/// reached, `far` the rest).
fn widestPathPush(gpa: Allocator, net: *Network) Allocator.Error!?u32 {
    const s = net.source();
    const t = net.sink();
    @memset(net.dist, far);
    @memset(net.parent, none);
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(gpa);
    net.dist[s] = 0;
    try queue.append(gpa, s);
    var head: usize = 0;
    const g = net.g;
    while (head < queue.items.len) : (head += 1) {
        const x = queue.items[head];
        if (x == t) break;
        if (x == s) {
            for (net.role, 0..) |r, v| if (r == .source) try visit(gpa, net, &queue, x, @intCast(2 * v), none);
            continue;
        }
        const v = x >> 1;
        if (x & 1 == 0) {
            if (net.role[v] == .sink) try visit(gpa, net, &queue, x, t, none);
            if (net.through[v] < net.cap[v]) try visit(gpa, net, &queue, x, x + 1, none);
            for (g.adj_start[v]..g.adj_start[v + 1]) |e| {
                if (net.flow[net.twin[e]] > 0) try visit(gpa, net, &queue, x, 2 * g.adj[e] + 1, @intCast(e));
            }
        } else {
            if (net.through[v] > 0) try visit(gpa, net, &queue, x, x - 1, none);
            for (g.adj_start[v]..g.adj_start[v + 1]) |e| try visit(gpa, net, &queue, x, 2 * g.adj[e], @intCast(e));
        }
    }
    if (net.dist[t] == far) return null;
    // The bottleneck: only a node's own arc or a link cancelled is finite.
    var amount: u32 = unbounded;
    var y = t;
    while (y != s) {
        const x = net.parent[y];
        if (x != s and y != t) {
            if (x >> 1 == y >> 1) {
                amount = @min(amount, if (x & 1 == 0) net.cap[x >> 1] - net.through[x >> 1] else net.through[x >> 1]);
            } else if (x & 1 == 0) {
                amount = @min(amount, net.flow[net.twin[net.slot[y]]]);
            }
        }
        y = x;
    }
    assert(amount != unbounded);
    assert(amount > 0);
    net.push(amount);
    return amount;
}

fn visit(gpa: Allocator, net: *Network, queue: *std.ArrayList(u32), x: u32, y: u32, slot: u32) Allocator.Error!void {
    if (net.dist[y] != far) return;
    net.dist[y] = net.dist[x] + 1;
    net.parent[y] = x;
    net.slot[y] = slot;
    try queue.append(gpa, y);
}

/// The unit flow as `k` routes, sources and links taken lowest first, into
/// `out.start` and `out.nodes`. Consumes the flow.
fn decomposeInto(gpa: Allocator, net: *Network, k: u32, out: *Routes) Allocator.Error!void {
    const g = net.g;
    const n = net.role.len;
    var found: u32 = 0;
    for (0..n) |v| {
        if (net.role[v] != .source) continue;
        for (g.adj_start[v]..g.adj_start[v + 1]) |first| {
            while (net.flow[first] > 0) {
                try out.nodes.append(gpa, @intCast(v));
                var e = first;
                var steps: usize = 0;
                while (true) : (steps += 1) {
                    assert(steps < n);
                    net.flow[e] -= 1;
                    const at = g.adj[e];
                    try out.nodes.append(gpa, at);
                    if (net.role[at] == .sink) break;
                    e = for (g.adj_start[at]..g.adj_start[at + 1]) |next| {
                        if (net.flow[next] > 0) break next;
                    } else unreachable;
                }
                try out.start.append(gpa, @intCast(out.nodes.items.len));
                found += 1;
            }
        }
    }
    assert(found == k);
    for (net.flow) |f| assert(f == 0);
}

fn lessEntry(_: void, a: Network.Entry, b: Network.Entry) std.math.Order {
    if (a.d != b.d) return std.math.order(a.d, b.d);
    return std.math.order(a.state, b.state);
}

fn orderU32(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}
