//! The single fixes of a short: the shapes (articulation shapes) and the
//! joins (bridges) each of which alone lies on every route from one name's
//! shapes to the other's. In: a `Graph` and each node's `Role`. Out:
//! `Separators`. Cites: the s-t form of Tarjan's articulation points and
//! bridges (Hopcroft and Tarjan, CACM 16(6), 1973), computed by covering
//! one route instead of by depth-first search.
//!
//! One shortest route `P` from any source to any sink is found by breadth
//! first search. Every source sits at position 0 of `P`, every sink at its
//! last position. A part of the graph off `P` that touches positions `lo`
//! and `hi`, or a link between positions more than one apart, is a detour:
//! it covers the shapes strictly between `lo` and `hi` and the joins from
//! `lo` to `hi`. A shape of `P` no detour covers is on every route, and so
//! is a join of `P` no detour covers that is the only link between its two
//! positions. Linear in nodes plus links; no recursion.
//!
//! Contents:
//! - `pub const Separators = struct { route, shapes, joins }`, `deinit`
//! - `pub fn separatorsInto(gpa: Allocator, g: Graph, role: []const Role, out: *Separators) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const Role = graph.Role;
const none = graph.none;

/// The single fixes of one pair.
pub const Separators = struct {
    /// The breadth-first route the fixes were found along, source first.
    route: std.ArrayList(u32) = .empty,
    /// Cuttable nodes on every route, in route order.
    shapes: std.ArrayList(u32) = .empty,
    /// Links on every route, in route order, each `(nearer the source,
    /// nearer the sink)`; only links with a cuttable end, or the one link
    /// joining a source to a sink.
    joins: std.ArrayList([2]u32) = .empty,

    pub fn deinit(s: *Separators, gpa: Allocator) void {
        s.route.deinit(gpa);
        s.shapes.deinit(gpa);
        s.joins.deinit(gpa);
    }
};

/// Fills `out` with the pair's single fixes; false when no route joins a
/// source to a sink (`out` then empty). Asserts `role` has a row per node
/// and some node is a source and some a sink.
pub fn separatorsInto(gpa: Allocator, g: Graph, role: []const Role, out: *Separators) Allocator.Error!bool {
    const n = role.len;
    assert(g.adj_start.len == n + 1);
    assert(std.mem.indexOfScalar(Role, role, .source) != null);
    assert(std.mem.indexOfScalar(Role, role, .sink) != null);
    out.route.clearRetainingCapacity();
    out.shapes.clearRetainingCapacity();
    out.joins.clearRetainingCapacity();
    if (!try shortestRouteInto(gpa, g, role, &out.route)) return false;
    const route = out.route.items;
    const last: u32 = @intCast(route.len - 1);
    assert(role[route[0]] == .source);
    assert(role[route[last]] == .sink);

    // Each node's place on the route: sources at 0, sinks at `last`.
    const pos = try gpa.alloc(u32, n);
    defer gpa.free(pos);
    @memset(pos, none);
    for (role, 0..) |r, v| switch (r) {
        .source => pos[v] = 0,
        .sink => pos[v] = last,
        .cuttable, .fixed => {},
    };
    for (route[1..last], 1..) |v, i| pos[v] = @intCast(i);
    // Difference arrays: `shape_cover[i]` counts detours around position i,
    // `join_cover[i]` around the join from i to i + 1; `parallel[i]` the
    // links between positions i and i + 1.
    const shape_cover = try gpa.alloc(i32, route.len + 1);
    defer gpa.free(shape_cover);
    const join_cover = try gpa.alloc(i32, route.len + 1);
    defer gpa.free(join_cover);
    const parallel = try gpa.alloc(u32, route.len);
    defer gpa.free(parallel);
    @memset(shape_cover, 0);
    @memset(join_cover, 0);
    @memset(parallel, 0);
    for (0..n) |v| {
        if (pos[v] == none) continue;
        for (g.neighbours(@intCast(v))) |u| {
            if (pos[u] == none or pos[u] <= pos[v]) continue;
            if (pos[u] == pos[v] + 1) parallel[pos[v]] += 1 else cover(shape_cover, join_cover, pos[v], pos[u]);
        }
    }
    try detoursInto(gpa, g, pos, shape_cover, join_cover);

    var shapes_open: i32 = 0;
    var joins_open: i32 = 0;
    for (0..last) |i| {
        shapes_open += shape_cover[i];
        joins_open += join_cover[i];
        assert(shapes_open >= 0);
        const a = route[i];
        const b = route[i + 1];
        if (i > 0 and shapes_open == 0 and role[a] == .cuttable) try out.shapes.append(gpa, a);
        const edited = role[a] == .cuttable or role[b] == .cuttable or last == 1;
        if (joins_open == 0 and parallel[i] == 1 and edited) try out.joins.append(gpa, .{ a, b });
    }
    assert(out.shapes.items.len < route.len);
    assert(out.joins.items.len <= last);
    return true;
}

// ---- private ----

/// The fewest links from any source to the first sink reached, source
/// first, into `out` (cleared); false when no sink is reached.
fn shortestRouteInto(gpa: Allocator, g: Graph, role: []const Role, out: *std.ArrayList(u32)) Allocator.Error!bool {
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
        for (g.neighbours(v)) |u| if (parent[u] == none) {
            parent[u] = v;
            queue[tail] = u;
            tail += 1;
        };
    } else return false;
    assert(tail <= n);
    var at = reached;
    // Each step moves one breadth-first level nearer a source.
    for (0..n) |_| {
        try out.append(gpa, at);
        if (parent[at] == at) break;
        at = parent[at];
    } else unreachable;
    std.mem.reverse(u32, out.items);
    assert(role[out.items[0]] == .source);
    return true;
}

/// A detour from position `lo` to `hi`, `lo < hi`: covers the shapes
/// strictly between them and the joins from `lo` to `hi`.
fn cover(shape_cover: []i32, join_cover: []i32, lo: u32, hi: u32) void {
    assert(lo < hi);
    assert(hi < shape_cover.len);
    shape_cover[lo + 1] += 1;
    shape_cover[hi] -= 1;
    join_cover[lo] += 1;
    join_cover[hi] -= 1;
}

/// Covers each connected part of the nodes off the route from the least to
/// the greatest position it touches.
fn detoursInto(gpa: Allocator, g: Graph, pos: []const u32, shape_cover: []i32, join_cover: []i32) Allocator.Error!void {
    const n = pos.len;
    const seen = try gpa.alloc(bool, n);
    defer gpa.free(seen);
    @memset(seen, false);
    const queue = try gpa.alloc(u32, n);
    defer gpa.free(queue);
    for (0..n) |start| {
        if (pos[start] != none or seen[start]) continue;
        seen[start] = true;
        queue[0] = @intCast(start);
        var tail: usize = 1;
        var lo: u32 = none;
        var hi: u32 = 0;
        var head: usize = 0;
        while (head < tail) : (head += 1) {
            for (g.neighbours(queue[head])) |u| {
                if (pos[u] != none) {
                    lo = @min(lo, pos[u]);
                    hi = @max(hi, pos[u]);
                } else if (!seen[u]) {
                    seen[u] = true;
                    queue[tail] = u;
                    tail += 1;
                }
            }
        }
        assert(tail <= n);
        if (lo != none and hi > lo) cover(shape_cover, join_cover, lo, hi);
    }
}
