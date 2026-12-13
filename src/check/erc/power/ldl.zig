//! A grounded conductance network factorised once as `L D Lᵀ` and solved
//! for as many right-hand sides as a caller has: every vertex but the
//! ground Kron-eliminated in minimum-degree order (elim.zig), each pivot
//! the vertex's conductance at its elimination and each column of `L` the
//! fringe it folds its current into. Gaussian elimination on a Laplacian is
//! exactly this, so the factor is exact (no drop tolerance, no iteration):
//! a solve is one forward and one backward sweep over the recorded fringes,
//! `O(nnz(L))`. In: vertices, a ground, conductances between vertices. Out:
//! a `Factor`, then node voltages per injected current vector.
//!
//! What it is for: bump-to-bump resistance with many bumps (esd/bumps.zig),
//! `K − 1` unit injections against one factorisation where a pair-by-pair
//! solve would factor `K (K − 1) / 2` times; and the fixed-step ESD
//! transient (esd/transient), refactored only when a clamp changes state.
//!
//! Determinism: the elimination order is the min-degree queue's, tie-broken
//! by vertex; each pivot and fill is a left fold in fringe order. The same
//! network gives the same bits every run.
//!
//! Contents:
//! - `pub const Factor = struct`, `deinit`, `pivotCount(f) u32`
//! - `pub fn factorInto(gpa: Allocator, vertices: u32, ground: u32, from: []const u32, to: []const u32, conductance: []const f64, elim: *ElimGraph, out: *Factor) Allocator.Error!bool`
//! - `pub fn solveInPlace(f: *const Factor, x: []f64) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const elim_ = @import("elim.zig");
const ElimGraph = elim_.ElimGraph;

/// One factorisation, SoA by pivot: pivot `p` eliminates `vertex[p]` with
/// conductance `pivot[p]`, and its fringe (the ground left out) is the run
/// `start[p] .. start[p + 1]` of `other` and `weight`. Invariant: `start`
/// is one longer than `vertex` once a factor exists; every pivot is
/// positive and finite; `ground` is no `vertex` and no `other`.
pub const Factor = struct {
    vertices: u32 = 0,
    ground: u32 = 0,
    vertex: std.ArrayList(u32) = .empty,
    pivot: std.ArrayList(f64) = .empty,
    start: std.ArrayList(u32) = .empty,
    other: std.ArrayList(u32) = .empty,
    weight: std.ArrayList(f64) = .empty,

    pub fn deinit(f: *Factor, gpa: Allocator) void {
        f.vertex.deinit(gpa);
        f.pivot.deinit(gpa);
        f.start.deinit(gpa);
        f.other.deinit(gpa);
        f.weight.deinit(gpa);
    }

    /// How many vertices were eliminated: every one but the ground.
    pub fn pivotCount(f: *const Factor) u32 {
        return @intCast(f.vertex.items.len);
    }
};

/// Factorises the network whose edge `e` joins `from[e]` and `to[e]` with
/// conductance `conductance[e]` (parallel edges add; a self loop is
/// ignored), grounded at `ground`. False, the factor partial, when some
/// vertex reaches the ground through no positive conductance (its voltage
/// is not determined). Asserts the columns are parallel, every vertex is
/// below `vertices` and every conductance is positive and finite.
pub fn factorInto(gpa: Allocator, vertices: u32, ground: u32, from: []const u32, to: []const u32, conductance: []const f64, elim: *ElimGraph, out: *Factor) Allocator.Error!bool {
    assert(from.len == to.len);
    assert(from.len == conductance.len);
    assert(ground < vertices);
    out.vertex.clearRetainingCapacity();
    out.pivot.clearRetainingCapacity();
    out.start.clearRetainingCapacity();
    out.other.clearRetainingCapacity();
    out.weight.clearRetainingCapacity();
    out.vertices = vertices;
    out.ground = ground;
    try out.start.append(gpa, 0);
    const e = elim;
    try e.reset(gpa, vertices);
    for (from, to, conductance) |a, b, g| {
        assert(a < vertices and b < vertices);
        assert(g > 0.0 and std.math.isFinite(g));
        if (a != b) try e.link(gpa, a, b, g);
    }
    for (0..vertices) |v| if (v != ground) try e.queue.push(gpa, .{ .degree = e.refresh(@intCast(v)), .v = @intCast(v) });
    // A popped entry whose degree is stale is re-queued at its current one.
    while (e.queue.pop()) |top| {
        if (!e.alive.items[top.v]) continue;
        const now = e.refresh(top.v);
        if (now != top.degree) {
            try e.queue.push(gpa, .{ .degree = now, .v = top.v });
            continue;
        }
        try e.eliminate(gpa, top.v);
        // The pivot is the fold `eliminate` divides by, in its order.
        var total: f64 = 0.0;
        for (e.fringe.items) |f| total += f.w;
        if (!(total > 0.0 and std.math.isFinite(total))) return false;
        try out.vertex.append(gpa, top.v);
        try out.pivot.append(gpa, total);
        for (e.fringe.items) |f| {
            if (f.v != ground) try e.queue.push(gpa, .{ .degree = e.refresh(f.v), .v = f.v });
            if (f.v == ground) continue;
            try out.other.append(gpa, f.v);
            try out.weight.append(gpa, f.w);
        }
        try out.start.append(gpa, @intCast(out.other.items.len));
    }
    assert(out.pivotCount() == vertices - 1);
    assert(out.start.items.len == out.vertex.items.len + 1);
    return true;
}

/// Overwrites `x`, the current injected at each vertex (amperes in, or any
/// unit whose ratio to the conductances' is a voltage), with each vertex's
/// voltage above the ground; `x[ground]` reads 0. Asserts `x` has one row
/// per vertex.
pub fn solveInPlace(f: *const Factor, x: []f64) void {
    assert(x.len == f.vertices);
    assert(f.start.items.len == f.vertex.items.len + 1);
    const start = f.start.items;
    // Forward: each eliminated vertex hands its current to its fringe in
    // proportion to the conductance it shares.
    for (f.vertex.items, f.pivot.items, 0..) |v, d, p| {
        const share = x[v] / d;
        for (f.other.items[start[p]..start[p + 1]], f.weight.items[start[p]..start[p + 1]]) |u, w| x[u] += w * share;
    }
    x[f.ground] = 0.0;
    // Backward: each vertex from its fringe's voltages, last pivot first.
    var p = f.vertex.items.len;
    while (p > 0) {
        p -= 1;
        var sum = x[f.vertex.items[p]];
        for (f.other.items[start[p]..start[p + 1]], f.weight.items[start[p]..start[p + 1]]) |u, w| sum += w * x[u];
        x[f.vertex.items[p]] = sum / f.pivot.items[p];
    }
}

// ---- tests ----

test "the factor solves random grounded networks as a dense Gaussian elimination does" {
    // Oracle: reference implementation: the reduced Laplacian (ground row
    // and column removed) assembled densely and solved by Gaussian
    // elimination with partial pivoting, independent of the elimination
    // order and of elim.zig; random connected networks of 2 to 12 vertices,
    // a random ground and current vector each, agreeing to 1e-9 relative.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(0x5eed_1d1);
    const rand = prng.random();
    var elim: ElimGraph = .{};
    defer elim.deinit(gpa);
    var f: Factor = .{};
    defer f.deinit(gpa);
    for (0..200) |_| {
        const n: u32 = rand.intRangeAtMost(u32, 2, 12);
        var from: std.ArrayList(u32) = .empty;
        defer from.deinit(gpa);
        var to: std.ArrayList(u32) = .empty;
        defer to.deinit(gpa);
        var g: std.ArrayList(f64) = .empty;
        defer g.deinit(gpa);
        // A random spanning tree keeps it connected, then extra edges.
        for (1..n) |v| {
            try from.append(gpa, @intCast(v));
            try to.append(gpa, rand.uintLessThan(u32, @intCast(v)));
            try g.append(gpa, 0.1 + rand.float(f64) * 10.0);
        }
        for (0..rand.uintAtMost(u32, 2 * n)) |_| {
            try from.append(gpa, rand.uintLessThan(u32, n));
            try to.append(gpa, rand.uintLessThan(u32, n));
            try g.append(gpa, 0.1 + rand.float(f64) * 10.0);
        }
        const ground = rand.uintLessThan(u32, n);
        try std.testing.expect(try factorInto(gpa, n, ground, from.items, to.items, g.items, &elim, &f));
        var x: [12]f64 = undefined;
        var b: [12]f64 = undefined;
        for (b[0..n]) |*v| v.* = rand.float(f64) * 2.0 - 1.0;
        @memcpy(x[0..n], b[0..n]);
        solveInPlace(&f, x[0..n]);
        const want = denseSolve(n, ground, from.items, to.items, g.items, b[0..n]);
        for (0..n) |i| try std.testing.expectApproxEqRel(want[i], x[i], 1e-9);
    }
}

test "a vertex the ground cannot reach refuses the factor" {
    // Oracle: hand-built: vertices 0-1 joined, 2-3 joined, ground 0: 2 and
    // 3 float, so no voltage is determined for them.
    const gpa = std.testing.allocator;
    var elim: ElimGraph = .{};
    defer elim.deinit(gpa);
    var f: Factor = .{};
    defer f.deinit(gpa);
    try std.testing.expect(!try factorInto(gpa, 4, 0, &.{ 0, 2 }, &.{ 1, 3 }, &.{ 1.0, 1.0 }, &elim, &f));
    try std.testing.expect(try factorInto(gpa, 4, 0, &.{ 0, 2, 1 }, &.{ 1, 3, 2 }, &.{ 1.0, 1.0, 1.0 }, &elim, &f));
    // A chain of three 1 S edges: 1 A into vertex 3 raises it to 3 V.
    var x = [_]f64{ 0, 0, 0, 1 };
    solveInPlace(&f, &x);
    try std.testing.expectEqualSlices(f64, &.{ 0, 1, 2, 3 }, &x);
}

/// Each vertex's voltage by dense Gaussian elimination with partial
/// pivoting on the grounded Laplacian; `ground` reads 0.
fn denseSolve(n: u32, ground: u32, from: []const u32, to: []const u32, g: []const f64, b: []const f64) [12]f64 {
    var a: [12][13]f64 = @splat(@splat(0.0));
    for (from, to, g) |u, v, w| {
        if (u == v) continue;
        a[u][u] += w;
        a[v][v] += w;
        a[u][v] -= w;
        a[v][u] -= w;
    }
    for (0..n) |i| a[i][n] = b[i];
    // The ground's row becomes `x_ground = 0`.
    for (0..n + 1) |j| a[ground][j] = 0.0;
    a[ground][ground] = 1.0;
    for (0..n) |i| a[i][ground] = if (i == ground) 1.0 else 0.0;
    for (0..n) |c| {
        var best = c;
        for (c + 1..n) |r| if (@abs(a[r][c]) > @abs(a[best][c])) {
            best = r;
        };
        std.mem.swap([13]f64, &a[c], &a[best]);
        for (c + 1..n) |r| {
            const m = a[r][c] / a[c][c];
            for (c..n + 1) |j| a[r][j] -= m * a[c][j];
        }
    }
    var x: [12]f64 = @splat(0.0);
    var i = n;
    while (i > 0) {
        i -= 1;
        var s = a[i][n];
        for (i + 1..n) |j| s -= a[i][j] * x[j];
        x[i] = s / a[i][i];
    }
    return x;
}
