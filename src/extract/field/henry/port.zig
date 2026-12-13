//! Where a net's port goes: its two electrical ends. In: the net's nodes and
//! filaments, and its candidate ends (every rectangle end), each a set of
//! seed nodes with the distance from the end to each. Out: the two ends
//! farthest apart along the conductor, not through the air: on a spiral the
//! wire's start and its inner end, where the straight-line pair would take
//! the start and the far outer corner.
//!
//! Distances are shortest paths over the filament graph (Dijkstra, 1959),
//! each filament as long as its centre line. The pair is the double sweep:
//! the end farthest from the first end, then the end farthest from that one.
//! On a conductor without loops (a wire, a spiral, a tree) the graph's
//! diameter is the double sweep's answer (Handler, 1973); on one with loops
//! it is a far pair, chosen the same way every run.
//!
//! Contents:
//! - `pub const Ends = struct { start: []const u32, node: []const u32, metres: []const f64 }`
//! - `pub fn farthestEnds(gpa: Allocator, nodes: []const Vec3, n1: []const u32, n2: []const u32, ends: Ends) Allocator.Error![2]u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const filament = @import("../filament.zig");
const Vec3 = filament.Vec3;

/// Candidate ends in compressed rows: end `e`'s seeds are
/// `node[start[e]..start[e + 1]]`, each `metres[k]` from the end itself.
/// Every end has at least one seed.
pub const Ends = struct {
    start: []const u32,
    node: []const u32,
    metres: []const f64,
};

const Graph = struct { start: []const u32, next: []const u32, length: []const f64 };

const Item = struct {
    dist: f64,
    node: u32,

    fn order(_: void, a: Item, b: Item) std.math.Order {
        const by_dist = std.math.order(a.dist, b.dist);
        return if (by_dist != .eq) by_dist else std.math.order(a.node, b.node);
    }
};

const Queue = std.PriorityQueue(Item, void, Item.order);

/// The indices of the two ends farthest apart along the filaments
/// `n1[b]–n2[b]`, lower index first; `.{0, 0}` for a single end. An end no
/// path reaches is never chosen. Asserts that every seed and filament node
/// indexes `nodes`, and that `ends` has at least one end. O(E (B + N) log N)
/// for E ends at most twice, B filaments and N nodes.
pub fn farthestEnds(gpa: Allocator, nodes: []const Vec3, n1: []const u32, n2: []const u32, ends: Ends) Allocator.Error![2]u32 {
    const count = ends.start.len - 1;
    assert(count >= 1);
    assert(n1.len == n2.len);
    assert(ends.node.len == ends.metres.len);
    assert(ends.start[count] == ends.node.len);
    if (count == 1) return .{ 0, 0 };

    // Adjacency in compressed rows, both directions per filament.
    const degree = try gpa.alloc(u32, nodes.len + 1);
    defer gpa.free(degree);
    @memset(degree, 0);
    for (n1, n2) |a, b| {
        degree[a + 1] += 1;
        degree[b + 1] += 1;
    }
    for (1..degree.len) |i| degree[i] += degree[i - 1];
    const next = try gpa.alloc(u32, 2 * n1.len);
    defer gpa.free(next);
    const length = try gpa.alloc(f64, 2 * n1.len);
    defer gpa.free(length);
    const fill = try gpa.dupe(u32, degree[0..nodes.len]);
    defer gpa.free(fill);
    for (n1, n2) |a, b| {
        const d = filament.norm(nodes[b] - nodes[a]);
        next[fill[a]] = b;
        length[fill[a]] = d;
        fill[a] += 1;
        next[fill[b]] = a;
        length[fill[b]] = d;
        fill[b] += 1;
    }
    const graph: Graph = .{ .start = degree, .next = next, .length = length };

    const dist = try gpa.alloc(f64, nodes.len);
    defer gpa.free(dist);
    var queue: Queue = .empty;
    defer queue.deinit(gpa);
    const first = try farthestFrom(gpa, graph, ends, 0, dist, &queue);
    const second = try farthestFrom(gpa, graph, ends, first, dist, &queue);
    const pair: [2]u32 = .{ @min(first, second), @max(first, second) };
    assert(pair[0] <= pair[1]);
    assert(pair[1] < count);
    return pair;
}

// ---- private ----

/// The end farthest from end `from` along the graph (the lowest index on a
/// tie); `from` itself when no other end is reached.
fn farthestFrom(gpa: Allocator, graph: Graph, ends: Ends, from: u32, dist: []f64, queue: *Queue) Allocator.Error!u32 {
    const count = ends.start.len - 1;
    assert(from < count);
    @memset(dist, std.math.inf(f64));
    queue.clearRetainingCapacity();
    for (ends.start[from]..ends.start[from + 1]) |k| {
        const node = ends.node[k];
        if (ends.metres[k] < dist[node]) dist[node] = ends.metres[k];
        try queue.push(gpa, .{ .dist = dist[node], .node = node });
    }
    // Each push follows a strict decrease of one node's distance, at most
    // once per edge direction, plus the seeds.
    const pushes_max = graph.next.len + ends.node.len;
    var pops: usize = 0;
    while (queue.pop()) |item| {
        pops += 1;
        assert(pops <= pushes_max);
        if (item.dist > dist[item.node]) continue;
        for (graph.start[item.node]..graph.start[item.node + 1]) |e| {
            const to = graph.next[e];
            const d = item.dist + graph.length[e];
            if (d < dist[to]) {
                dist[to] = d;
                try queue.push(gpa, .{ .dist = d, .node = to });
            }
        }
    }
    var best = from;
    var best_dist: f64 = -1.0;
    for (0..count) |e| {
        if (e == from) continue;
        var reach = std.math.inf(f64);
        for (ends.start[e]..ends.start[e + 1]) |k| reach = @min(reach, dist[ends.node[k]] + ends.metres[k]);
        if (std.math.isFinite(reach) and reach > best_dist) {
            best_dist = reach;
            best = @intCast(e);
        }
    }
    assert(best < count);
    return best;
}

// ---- tests ----

test "a path's farthest ends are its two ends, not its far corner" {
    // Oracle: hand-worked: a U of three legs, nodes (0,0)-(10,0)-(10,10)-
    // (1,10) with ends at the first and last node. The straight-line
    // farthest pair is (0,0)-(10,10), 14.1 apart; along the wire the two
    // ends are 29 apart, the far corner only 20.
    const nodes = [_]Vec3{ .{ 0, 0, 0 }, .{ 10, 0, 0 }, .{ 10, 10, 0 }, .{ 1, 10, 0 } };
    const n1 = [_]u32{ 0, 1, 2 };
    const n2 = [_]u32{ 1, 2, 3 };
    // Ends: node 0, the corner node 2, node 3.
    const ends: Ends = .{ .start = &.{ 0, 1, 2, 3 }, .node = &.{ 0, 2, 3 }, .metres = &.{ 0, 0, 0 } };
    try std.testing.expectEqual([2]u32{ 0, 2 }, try farthestEnds(std.testing.allocator, &nodes, &n1, &n2, ends));
}

test "a seed's offset counts toward its end's distance" {
    // Oracle: hand-worked: a bar 0-1-2 of unit legs, ends at node 0 and at
    // node 2 seeded 5 away (a terminal across a wide edge); from node 1's
    // end the far end is node 2's at 1 + 5, not node 0's at 1.
    const nodes = [_]Vec3{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0, 0 } };
    const ends: Ends = .{ .start = &.{ 0, 1, 2, 3 }, .node = &.{ 1, 0, 2 }, .metres = &.{ 0, 0, 5 } };
    try std.testing.expectEqual([2]u32{ 1, 2 }, try farthestEnds(std.testing.allocator, &nodes, &.{ 0, 1 }, &.{ 1, 2 }, ends));
}
