//! The resistance between points on one net, through its regions solved
//! between their terminals: point-to-point resistance (catalog PEX-016)
//! under the deck's `resistance path` or `resistance mesh`. In: the
//! problem, a net and points on it. Out: every two points' effective
//! resistance, the current spreading through a wide plate counted.
//!
//! Each point is a terminal of the lowest region holding it, a contact
//! square of side `cell` about it; the via arrays join the regions
//! (terminals.zig). The net's network is reduced to the points
//! (eliminate.zig), and per joined group of points, grounded at its first,
//! inverted: `R_ij = Z_ii + Z_jj − 2 Z_ij`, the other points floating.
//!
//! Contents:
//! - `pub fn resistanceInto(gpa: Allocator, problem: Problem, net: u32, points: []const [2]Dbu, out: []f64, refusal: *Refusal) Error!?u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const NodeId = @import("../network.zig").NodeId;
const stack_mod = @import("../stack.zig");
const Regions = @import("../conductor.zig").Regions;
const RectStore = @import("../rects.zig").RectStore;
const analytical = @import("../analytical.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const terminals_mod = @import("terminals.zig");
const spine = @import("spine.zig");
const eliminate = @import("eliminate.zig");

/// Every two of `points` on net `net`: the effective resistance in ohms
/// into `out` (`points.len²`, row-major, symmetric, zero diagonal; NaN for
/// a pair the net does not join). Null, or the first point on none of the
/// net's regions (`out` unset then). `problem.resistance.model` is not
/// `region`. Errors: `Undescribed`, `InvalidGeometry`, `UndescribedVia`,
/// `TooManyTerminals`, `MeshTooLarge`, as `analytical.extractInto` gives
/// them for the net.
pub fn resistanceInto(gpa: Allocator, problem: Problem, net: u32, points: []const [2]Dbu, out: []f64, refusal: *Refusal) Error!?u32 {
    const options = problem.resistance;
    assert(options.model != .region and options.cell > 0);
    assert(out.len == points.len * points.len);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const store = problem.store;

    const keep = try arena.alloc(bool, store.layerCount());
    for (keep, 0..) |*k, l| k.* = !stack_mod.isGlobal(problem.global, @fromBackingInt(@intCast(l)));
    var regions: Regions = .empty;
    if (try regions.pushNet(arena, store, problem.nets.polysOf(net), net, keep, .rectilinear)) |layer| {
        refusal.layer = layer;
        return error.InvalidGeometry;
    }
    for (regions.layer.items) |layer| if (!stack_mod.described(problem.stack, layer)) {
        refusal.layer = layer;
        return error.Undescribed;
    };
    const region_node = try arena.alloc(NodeId, regions.len());
    for (region_node, 0..) |*node, r| node.* = .at(r);
    var rects: RectStore = .empty;
    try rects.build(arena, store, problem.vias.cut, &regions, region_node);
    var terms: terminals_mod.Terminals = .{};
    const at: terminals_mod.Points = .{ .at = points, .layer = &.{}, .side = options.cell };
    try terminals_mod.buildInto(arena, &rects, regions.len(), problem, at, &terms, refusal);
    for (terms.point.items, 0..) |t, k| if (t == terminals_mod.no_terminal) return @intCast(k);
    var graph: spine.Graph = .{};
    try spine.graphInto(arena, &regions, &terms, problem.stack, options, &graph, refusal);

    // Nodes: the points' distinct terminals first, in point order.
    const rep = graph.rep.items;
    const node = try arena.alloc(u32, rep.len);
    @memset(node, std.math.maxInt(u32));
    var kept: u32 = 0;
    for (terms.point.items) |t| if (node[rep[t]] == std.math.maxInt(u32)) {
        node[rep[t]] = kept;
        kept += 1;
    };
    var count = kept;
    for (rep, 0..) |r, t| if (r == t and node[t] == std.math.maxInt(u32)) {
        node[t] = count;
        count += 1;
    };
    var edges: struct { a: std.ArrayList(u32) = .empty, b: std.ArrayList(u32) = .empty, g: std.ArrayList(f64) = .empty } = .{};
    for (graph.a.items, graph.b.items, graph.g.items) |a, b, g| try appendEdge(arena, &edges, node[rep[a]], node[rep[b]], g);
    for (terms.array_low.items, terms.array_high.items, terms.array_ohm.items) |low, high, ohm| {
        if (ohm > 0.0 and std.math.isFinite(ohm)) try appendEdge(arena, &edges, node[rep[low]], node[rep[high]], 1.0 / ohm);
    }
    const laplacian = try arena.alloc(f64, @as(usize, kept) * kept);
    try eliminate.reduceInto(arena, count, kept, .{ .a = edges.a.items, .b = edges.b.items, .g = edges.g.items }, laplacian);
    const between = try arena.alloc(f64, @as(usize, kept) * kept);
    try effectiveInto(arena, laplacian, kept, between);
    for (terms.point.items, 0..) |ti, i| for (terms.point.items, 0..) |tj, j| {
        out[i * points.len + j] = between[@as(usize, node[rep[ti]]) * kept + node[rep[tj]]];
    };
    return null;
}

// ---- private ----

fn appendEdge(arena: Allocator, edges: anytype, a: u32, b: u32, g: f64) Allocator.Error!void {
    assert(g > 0.0);
    if (a == b) return;
    try edges.a.append(arena, a);
    try edges.b.append(arena, b);
    try edges.g.append(arena, g);
}

/// The effective resistance between every two nodes of the Laplacian `l`
/// (`m²`) into `out`: per group its off-diagonals join, grounded at its
/// first node and inverted by Cholesky; NaN across groups.
fn effectiveInto(arena: Allocator, l: []const f64, m: u32, out: []f64) Allocator.Error!void {
    assert(l.len == @as(usize, m) * m and out.len == l.len);
    @memset(out, std.math.nan(f64));
    const group = try arena.alloc(u32, m);
    for (group, 0..) |*g, i| g.* = @intCast(i);
    // Joined: lowest index wins, repeated until stable (`m` rounds bound it).
    var changed = true;
    var rounds: u32 = 0;
    while (changed) : (rounds += 1) {
        assert(rounds <= m);
        changed = false;
        for (0..m) |i| for (0..m) |j| {
            if (!(l[i * m + j] < 0.0) or group[i] <= group[j]) continue;
            group[i] = group[j];
            changed = true;
        };
    }
    const member = try arena.alloc(u32, m);
    for (0..m) |root| {
        if (group[root] != root) continue;
        // The group's other members, grounded at `root`.
        var size: usize = 0;
        for (0..m) |i| if (group[i] == root and i != root) {
            member[size] = @intCast(i);
            size += 1;
        };
        const a = try arena.alloc(f64, size * size);
        for (0..size) |p| for (0..size) |q| {
            a[p * size + q] = l[@as(usize, member[p]) * m + member[q]];
        };
        const z = try arena.alloc(f64, size * size);
        try invertSpd(arena, a, size, z);
        const ids = try arena.alloc(u32, size + 1);
        ids[0] = @intCast(root);
        @memcpy(ids[1..], member[0..size]);
        for (ids, 0..) |i, p| for (ids, 0..) |j, q| {
            const zii = if (p == 0) 0.0 else z[(p - 1) * size + p - 1];
            const zjj = if (q == 0) 0.0 else z[(q - 1) * size + q - 1];
            const zij = if (p == 0 or q == 0) 0.0 else z[(p - 1) * size + q - 1];
            out[@as(usize, i) * m + j] = if (i == j) 0.0 else zii + zjj - 2.0 * zij;
        };
    }
}

/// The inverse of the symmetric positive definite `a` (`n²`) into `z`, by
/// its Cholesky factor.
fn invertSpd(arena: Allocator, a: []const f64, n: usize, z: []f64) Allocator.Error!void {
    assert(a.len == n * n and z.len == a.len);
    const c = try arena.dupe(f64, a);
    for (0..n) |j| {
        var d = c[j * n + j];
        for (0..j) |k| d -= c[j * n + k] * c[j * n + k];
        assert(d > 0.0);
        c[j * n + j] = @sqrt(d);
        for (j + 1..n) |i| {
            var s = c[i * n + j];
            for (0..j) |k| s -= c[i * n + k] * c[j * n + k];
            c[i * n + j] = s / c[j * n + j];
        }
    }
    const y = try arena.alloc(f64, n);
    for (0..n) |col| {
        // L y = e_col, then Lᵀ x = y.
        for (0..n) |i| {
            var s: f64 = if (i == col) 1.0 else 0.0;
            for (0..i) |k| s -= c[i * n + k] * y[k];
            y[i] = s / c[i * n + i];
        }
        var i = n;
        while (i > 0) {
            i -= 1;
            var s = y[i];
            for (i + 1..n) |k| s -= c[k * n + i] * z[k * n + col];
            z[i * n + col] = s / c[i * n + i];
        }
    }
}
