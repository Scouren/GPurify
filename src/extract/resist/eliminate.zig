//! Kron reduction of a resistor network to its terminals: the conductance
//! matrix a network of positive conductances presents at the nodes kept,
//! every other node eliminated by Gaussian elimination in minimum-degree
//! order. In: edges `(a, b, g)` over nodes `0..n`, the first `keep` nodes
//! the terminals. Out: the `keep × keep` Laplacian (row-major, siemens).
//! Cites: G. Kron, *Tensor Analysis of Networks* (1939); the star-mesh
//! transform; A. George and J. Liu, *Computer Solution of Large Sparse
//! Positive Definite Systems* (1981), ch. 5 (minimum degree).
//!
//! Eliminating node `v` with neighbours `N(v)` and `D = Σ g_v·` adds
//! `g_av g_bv / D` between every two neighbours (the star-mesh transform):
//! exact, and on an M-matrix stable without pivoting. A chain gains no
//! entry between nodes it does not already join, so a wire's terminals
//! stay a chain with exact zeros elsewhere. Ties in degree go to the lower
//! node, so the order, and every bit of the result, is fixed.
//!
//! Contents:
//! - `pub const Edges = struct { a, b, g }`: a network as three columns
//! - `pub fn reduceInto(scratch: Allocator, node_count: u32, keep: u32, edges: Edges, out: []f64) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// Edge `i` joins nodes `a[i]` and `b[i]` (distinct) with conductance
/// `g[i] > 0`, siemens. Parallel edges add.
pub const Edges = struct {
    a: []const u32,
    b: []const u32,
    g: []const f64,
};

/// One neighbour and the conductance to it.
const Entry = struct { node: u32, g: f64 };

/// The Laplacian the network presents at nodes `0..keep`, into `out`
/// (`keep * keep`, row-major): `out[i][j] = -G_ij` summed over what joins
/// them once every node at or past `keep` is eliminated, the diagonal the
/// row's sum, so every row sums to zero. A node no edge reaches keeps a
/// zero row. `scratch` holds every list for the call: pass an arena.
pub fn reduceInto(scratch: Allocator, node_count: u32, keep: u32, edges: Edges, out: []f64) Allocator.Error!void {
    assert(keep <= node_count and out.len == @as(usize, keep) * keep);
    assert(edges.a.len == edges.b.len and edges.a.len == edges.g.len);
    const adj = try scratch.alloc(std.ArrayList(Entry), node_count);
    for (adj) |*l| l.* = .empty;
    // Each edge into both ends' lists, then each list sorted and its
    // parallel edges summed.
    for (edges.a, edges.b, edges.g) |a, b, g| {
        assert(a != b and a < node_count and b < node_count);
        assert(g > 0.0 and std.math.isFinite(g));
        try adj[a].append(scratch, .{ .node = b, .g = g });
        try adj[b].append(scratch, .{ .node = a, .g = g });
    }
    for (adj) |*l| combine(l);

    const Queue = std.PriorityQueue(u64, void, orderKey);
    var queue: Queue = .empty;
    for (keep..node_count) |v| try queue.push(scratch, key(adj[v].items.len, @intCast(v)));
    const gone = try scratch.alloc(bool, node_count);
    @memset(gone, false);
    var merged: std.ArrayList(Entry) = .empty;
    var eliminated: usize = 0;
    // Each node is popped live once; a stale key (degree since changed)
    // is skipped, and every push follows a live node's elimination.
    while (queue.pop()) |k| {
        const v: u32 = @truncate(k);
        if (gone[v] or (k >> 32) != adj[v].items.len) continue;
        gone[v] = true;
        eliminated += 1;
        const star = adj[v].items;
        var total: f64 = 0.0;
        for (star) |e| total += e.g;
        if (!(total > 0.0)) continue;
        for (star) |nb| {
            try starMeshInto(scratch, adj[nb.node].items, v, star, nb, total, &merged);
            adj[nb.node].clearRetainingCapacity();
            try adj[nb.node].appendSlice(scratch, merged.items);
            if (nb.node >= keep) try queue.push(scratch, key(adj[nb.node].items.len, nb.node));
        }
    }
    assert(eliminated == node_count - keep);
    @memset(out, 0.0);
    for (0..keep) |a| {
        for (adj[a].items) |e| {
            assert(e.node < keep);
            out[a * keep + e.node] -= e.g;
            out[a * keep + a] += e.g;
        }
    }
}

// ---- private ----

/// Sorts a list by node and sums the entries of one node.
fn combine(list: *std.ArrayList(Entry)) void {
    std.mem.sortUnstable(Entry, list.items, {}, entryLess);
    var kept: usize = 0;
    for (list.items) |e| {
        if (kept > 0 and list.items[kept - 1].node == e.node) {
            list.items[kept - 1].g += e.g;
        } else {
            list.items[kept] = e;
            kept += 1;
        }
    }
    list.shrinkRetainingCapacity(kept);
}

/// Node `nb`'s list after `v` goes: its entries but `v`, plus
/// `g_nb,v · g_b,v / total` to every other `b` of `v`'s star, into `out`.
/// Both inputs are sorted by node, so one merge keeps the result sorted.
fn starMeshInto(scratch: Allocator, own: []const Entry, v: u32, star: []const Entry, nb: Entry, total: f64, out: *std.ArrayList(Entry)) Allocator.Error!void {
    out.clearRetainingCapacity();
    const scale = nb.g / total;
    var i: usize = 0;
    var j: usize = 0;
    while (i < own.len or j < star.len) {
        if (i < own.len and own[i].node == v) {
            i += 1;
            continue;
        }
        if (j < star.len and star[j].node == nb.node) {
            j += 1;
            continue;
        }
        const take_own = j == star.len or (i < own.len and own[i].node <= star[j].node);
        const take_star = i == own.len or (j < star.len and star[j].node <= own[i].node);
        const node = if (take_own) own[i].node else star[j].node;
        var g: f64 = 0.0;
        if (take_own) {
            g += own[i].g;
            i += 1;
        }
        if (take_star) {
            g += scale * star[j].g;
            j += 1;
        }
        try out.append(scratch, .{ .node = node, .g = g });
    }
}

fn key(degree: usize, node: u32) u64 {
    assert(degree < std.math.maxInt(u32));
    return (@as(u64, @intCast(degree)) << 32) | node;
}

fn orderKey(_: void, a: u64, b: u64) std.math.Order {
    return std.math.order(a, b);
}

fn entryLess(_: void, a: Entry, b: Entry) bool {
    return a.node < b.node;
}

// ---- tests ----

test "a chain reduces to its ends as the sum of its resistors" {
    // Oracle: the series law, by hand: 1 Ω + 2 Ω + 3 Ω between nodes 0
    // and 1 through 2 and 3 is 6 Ω, a conductance of 1/6 S.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: [4]f64 = undefined;
    try reduceInto(arena.allocator(), 4, 2, .{ .a = &.{ 0, 2, 3 }, .b = &.{ 2, 3, 1 }, .g = &.{ 1.0, 0.5, 1.0 / 3.0 } }, &g);
    try std.testing.expectApproxEqRel(1.0 / 6.0, -g[1], 1e-15);
    try std.testing.expectApproxEqRel(1.0 / 6.0, g[0], 1e-15);
    try std.testing.expectEqual(g[1], g[2]);
}

test "a star reduces to the mesh of the star-mesh transform" {
    // Oracle: the Y-Δ transform by hand. A star of 1, 2 and 4 S from a
    // centre to three terminals is the triangle g_ab = g_a g_b / Σ:
    // 2/7, 4/7 and 8/7 S.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: [9]f64 = undefined;
    try reduceInto(arena.allocator(), 4, 3, .{ .a = &.{ 3, 3, 3 }, .b = &.{ 0, 1, 2 }, .g = &.{ 1.0, 2.0, 4.0 } }, &g);
    try std.testing.expectApproxEqRel(2.0 / 7.0, -g[0 * 3 + 1], 1e-15);
    try std.testing.expectApproxEqRel(4.0 / 7.0, -g[0 * 3 + 2], 1e-15);
    try std.testing.expectApproxEqRel(8.0 / 7.0, -g[1 * 3 + 2], 1e-15);
    for (0..3) |r| {
        var sum: f64 = 0.0;
        for (0..3) |c| sum += g[r * 3 + c];
        try std.testing.expectApproxEqAbs(0.0, sum, 1e-14);
    }
}
