//! The networks the multi-feed laws and the ngspice comparison share
//! (catalog ERC-E8): a supply network in plain arrays, its random
//! generator, the engine's grid and solve of it, and the solve's stated
//! error bound, from the dense reduced matrix and its inverse. Nothing
//! here states an answer; the oracles are in multi_feed_laws.zig and
//! multi_feed_ngspice.zig.
//!
//! Contents:
//! - `pub const Spec = struct`, `nodes`, `part`, `pub const Answer = struct`, `pub const Norms = struct`
//! - `pub fn randomSpec(arena, seed, at_nominal) !Spec`, `pub fn gridOf(spec, nominal_mv) !PowerGrid`, `pub fn solved(arena, spec, nominal_mv) !Answer`, `pub fn voltsOf(arena, s) ![]f64`
//! - `pub fn normsOf(arena, spec) !Norms`, `pub fn gauss(a, b, n, cols) !void`, `pub fn residual(arena, spec, volts) ![]f64`, `pub fn initialResidual(arena, spec, nominal_mv) !f64`
//! - `pub fn residualBound(norms, r0, v) f64`, `pub fn voltBound(norms, r0, v) f64`, `pub fn conductanceAt(spec, node) f64`, `pub fn vmax(v) f64`, `pub fn norm2(v) f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const check = @import("check");
const testgen = @import("testgen");
const erc = check.erc;
const PowerGrid = erc.power_grid.PowerGrid;
const PowerSolution = erc.power_grid.PowerSolution;
const not_a_node = erc.power_grid.not_a_node;
const relative_tolerance = erc.power_solve.relative_tolerance;
const common = @import("common.zig");
const gpa = common.gpa;

/// A supply network in plain arrays: a load per node (µA), resistors,
/// ideal pads (ascending, distinct nodes) and ties (a source behind a
/// resistance; a tie may share a pad's node).
pub const Spec = struct {
    load: []f64,
    edge_from: []u32,
    edge_to: []u32,
    edge_ohm: []f64,
    pad_node: []u32,
    pad_mv: []f64,
    tie_node: []u32,
    tie_mv: []f64,
    tie_ohm: []f64,

    /// How many nodes.
    pub fn nodes(s: Spec) u32 {
        return @intCast(s.load.len);
    }

    /// The same network with every source at `scale` times its voltage,
    /// pad `pad` and tie `tie` excepted (those keep theirs), and the loads
    /// times `load_scale`.
    pub fn part(s: Spec, arena: Allocator, pad: ?usize, tie: ?usize, load_scale: f64) !Spec {
        var out = s;
        out.pad_mv = try arena.alloc(f64, s.pad_mv.len);
        out.tie_mv = try arena.alloc(f64, s.tie_mv.len);
        out.load = try arena.alloc(f64, s.load.len);
        for (out.pad_mv, s.pad_mv, 0..) |*o, v, k| o.* = if (pad == k) v else 0.0;
        for (out.tie_mv, s.tie_mv, 0..) |*o, v, k| o.* = if (tie == k) v else 0.0;
        for (out.load, s.load) |*o, l| o.* = l * load_scale;
        return out;
    }
};

/// What the dense oracle solves: every node's voltage, every feed's
/// current (pads first, then ties, as `gridOf` orders the feed rows).
pub const Answer = struct { volts: []f64, feed: []f64 };

/// The dense reduced system's measures the bound needs: `‖A⁻¹‖∞`,
/// `‖A‖∞` and how many unknowns.
pub const Norms = struct { inverse: f64, matrix: f64, unknowns: u32 };

const eps = std.math.floatEps(f64);

/// A connected random network: a path, chords, 0 to 3 pads and 0 to 3
/// ties (at least one source), loads up to 800 µA; sources at 1.8 V, or
/// within ±20 mV of it unless `at_nominal`.
pub fn randomSpec(arena: Allocator, seed: u64, at_nominal: bool) !Spec {
    var rng = testgen.Rng.init(seed);
    const n: u32 = @intCast(12 + rng.below(30));
    const load = try arena.alloc(f64, n);
    for (load) |*l| l.* = @floatFromInt(rng.below(800));
    var from: std.ArrayList(u32) = .empty;
    var to: std.ArrayList(u32) = .empty;
    var ohm: std.ArrayList(f64) = .empty;
    for (0..n - 1) |k| {
        try from.append(arena, @intCast(k));
        try to.append(arena, @intCast(k + 1));
        try ohm.append(arena, 0.05 + 2.0 * rng.unit());
    }
    for (0..n / 2) |_| {
        const a: u32 = @intCast(rng.below(n));
        const b: u32 = @intCast(rng.below(n));
        if (a == b) continue;
        try from.append(arena, a);
        try to.append(arena, b);
        try ohm.append(arena, 0.05 + 2.0 * rng.unit());
    }
    const pads: usize = @intCast(rng.below(4));
    const ties: usize = if (pads == 0) 1 + @as(usize, @intCast(rng.below(3))) else @intCast(rng.below(4));
    const order = try arena.alloc(u32, n);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    rng.shuffle(u32, order);
    const pad_node = order[0..pads];
    std.mem.sortUnstable(u32, pad_node, {}, std.sort.asc(u32));
    const offset: f64 = if (at_nominal) 0.0 else 40.0;
    const pad_mv = try arena.alloc(f64, pads);
    for (pad_mv) |*v| v.* = 1800.0 + offset * (rng.unit() - 0.5);
    const tie_node = try arena.alloc(u32, ties);
    const tie_mv = try arena.alloc(f64, ties);
    const tie_ohm = try arena.alloc(f64, ties);
    for (tie_node, tie_mv, tie_ohm) |*t, *v, *r| {
        t.* = @intCast(rng.below(n));
        v.* = 1800.0 + offset * (rng.unit() - 0.5);
        r.* = 0.1 + 3.0 * rng.unit();
    }
    return .{ .load = load, .edge_from = from.items, .edge_to = to.items, .edge_ohm = ohm.items, .pad_node = pad_node, .pad_mv = pad_mv, .tie_node = tie_node, .tie_mv = tie_mv, .tie_ohm = tie_ohm };
}

/// `spec` as the engine's grid at `nominal_mv`: one feed row per pad (ideal)
/// then per tie. The caller deinits it.
pub fn gridOf(spec: Spec, nominal_mv: f64) !PowerGrid {
    var g: PowerGrid = .{};
    errdefer g.deinit(gpa);
    for (spec.load, 0..) |l, k| try g.pushNode(gpa, .{ .net = @fromBackingInt(0), .at = .{ .x = @as(i64, @intCast(k)) * 1000, .y = 0 }, .poly = @fromBackingInt(@as(u32, @intCast(k))), .layer = @fromBackingInt(0), .nominal = .{ .raw = nominal_mv }, .load = .{ .raw = l } });
    for (spec.edge_from, spec.edge_to, spec.edge_ohm) |a, b, r| try g.pushEdge(gpa, .{ .from = a, .to = b, .ohms = r, .width = 1000, .length = 1000, .layer = @fromBackingInt(0), .kind = .metal });
    var feed: u32 = 0;
    for (spec.pad_node, spec.pad_mv) |node, v| {
        try g.source_node.append(gpa, node);
        try g.source_voltage.append(gpa, .{ .raw = v });
        try appendFeed(&g, node, not_a_node, &feed);
    }
    for (spec.tie_node, spec.tie_mv, spec.tie_ohm, 0..) |node, v, r, t| {
        try g.tie_node.append(gpa, node);
        try g.tie_voltage.append(gpa, .{ .raw = v });
        try g.tie_resistance.append(gpa, .{ .raw = r });
        try appendFeed(&g, node, @intCast(t), &feed);
    }
    return g;
}

/// The engine's solve of `spec` as plain arrays in the arena.
pub fn solved(arena: Allocator, spec: Spec, nominal_mv: f64) !Answer {
    var grid = try gridOf(spec, nominal_mv);
    defer grid.deinit(gpa);
    var solution = try common.solve(&grid);
    defer solution.deinit(gpa);
    const feed = try arena.alloc(f64, solution.feed_current.items.len);
    for (feed, solution.feed_current.items) |*f, i| f.* = i.raw;
    return .{ .volts = try voltsOf(arena, &solution), .feed = feed };
}

/// The solved voltages, mV, as plain floats in the arena.
pub fn voltsOf(arena: Allocator, s: *const PowerSolution) ![]f64 {
    const out = try arena.alloc(f64, s.node_voltage.items.len);
    for (out, s.node_voltage.items) |*o, v| o.* = v.raw;
    return out;
}

/// The reduced matrix (one row per node no pad holds, ties on the
/// diagonal) and its inverse, dense: their infinity norms.
pub fn normsOf(arena: Allocator, spec: Spec) !Norms {
    const n = spec.nodes();
    const index = try arena.alloc(u32, n);
    var unknowns: u32 = 0;
    for (index, 0..) |*x, node| {
        x.* = if (std.mem.indexOfScalar(u32, spec.pad_node, @intCast(node)) == null) unknowns else not_a_node;
        unknowns += @intFromBool(x.* != not_a_node);
    }
    const u: usize = unknowns;
    const a = try arena.alloc(f64, u * u);
    const inv = try arena.alloc(f64, u * u);
    @memset(a, 0.0);
    @memset(inv, 0.0);
    for (spec.edge_from, spec.edge_to, spec.edge_ohm) |f, t, r| {
        const g = 1000.0 / r;
        const x = index[f];
        const y = index[t];
        if (x != not_a_node) a[x * u + x] += g;
        if (y != not_a_node) a[y * u + y] += g;
        if (x == not_a_node or y == not_a_node) continue;
        a[x * u + y] -= g;
        a[y * u + x] -= g;
    }
    for (spec.tie_node, spec.tie_ohm) |node, r| if (index[node] != not_a_node) {
        a[index[node] * u + index[node]] += 1000.0 / r;
    };
    for (0..u) |k| inv[k * u + k] = 1.0;
    const matrix = rowNorm(a, u);
    try gauss(a, inv, u, u);
    return .{ .inverse = rowNorm(inv, u), .matrix = matrix, .unknowns = unknowns };
}

/// Solves `a x = b` in place (`b` is `n × cols`, row-major), Gaussian
/// elimination with partial pivoting. A zero pivot is a singular system.
pub fn gauss(a: []f64, b: []f64, n: usize, cols: usize) !void {
    std.debug.assert(a.len == n * n);
    std.debug.assert(b.len == n * cols);
    for (0..n) |k| {
        var pivot = k;
        for (k + 1..n) |row| if (@abs(a[row * n + k]) > @abs(a[pivot * n + k])) {
            pivot = row;
        };
        if (a[pivot * n + k] == 0.0) return error.Singular;
        for (0..n) |c| std.mem.swap(f64, &a[k * n + c], &a[pivot * n + c]);
        for (0..cols) |c| std.mem.swap(f64, &b[k * cols + c], &b[pivot * cols + c]);
        for (k + 1..n) |row| {
            const f = a[row * n + k] / a[k * n + k];
            if (f == 0.0) continue;
            for (k..n) |c| a[row * n + c] -= f * a[k * n + c];
            for (0..cols) |c| b[row * cols + c] -= f * b[k * cols + c];
        }
    }
    var row = n;
    while (row > 0) {
        row -= 1;
        for (0..cols) |c| {
            var sum = b[row * cols + c];
            for (row + 1..n) |j| sum -= a[row * n + j] * b[j * cols + c];
            b[row * cols + c] = sum / a[row * n + row];
        }
    }
}

/// Every node's current-law residual (µA leaving minus none), pads zeroed:
/// the solve's `b − A x` up to sign.
pub fn residual(arena: Allocator, spec: Spec, volts: []const f64) ![]f64 {
    const out = try arena.alloc(f64, spec.nodes());
    for (out, spec.load) |*o, l| o.* = l;
    for (spec.edge_from, spec.edge_to, spec.edge_ohm) |f, t, r| {
        const i = (volts[f] - volts[t]) * 1000.0 / r;
        out[f] += i;
        out[t] -= i;
    }
    for (spec.tie_node, spec.tie_mv, spec.tie_ohm) |node, v, r| out[node] -= (v - volts[node]) * 1000.0 / r;
    for (spec.pad_node) |node| out[node] = 0.0;
    return out;
}

/// ‖r₀‖₂: the residual at the solve's starting guess, every node at
/// `nominal_mv` and every pad at its voltage.
pub fn initialResidual(arena: Allocator, spec: Spec, nominal_mv: f64) !f64 {
    const guess = try arena.alloc(f64, spec.nodes());
    @memset(guess, nominal_mv);
    for (spec.pad_node, spec.pad_mv) |node, v| guess[node] = v;
    return norm2(try residual(arena, spec, guess));
}

/// The residual the solve stops at: `1e-10 ‖r₀‖₂`, plus the drift of a
/// recursively updated residual from the true one (a few roundings of
/// `A x`, `64 ε ‖A‖∞ max|v| √n`).
pub fn residualBound(norms: Norms, r0: f64, v: f64) f64 {
    const n: f64 = @floatFromInt(norms.unknowns);
    return relative_tolerance * r0 + 64.0 * eps * norms.matrix * v * @sqrt(n);
}

/// `|e|∞ ≤ ‖A⁻¹‖∞ ‖r‖∞ ≤ ‖A⁻¹‖∞ ‖r‖₂`: the voltage error the stated stop
/// allows. The rounding term also covers the dense oracle's own error,
/// `ε κ∞ max|v|` with `κ∞ = ‖A‖∞ ‖A⁻¹‖∞`.
pub fn voltBound(norms: Norms, r0: f64, v: f64) f64 {
    return norms.inverse * residualBound(norms, r0, v);
}

/// Σ conductance at `node` (µA/mV): resistors and ties.
pub fn conductanceAt(spec: Spec, node: u32) f64 {
    var g: f64 = 0.0;
    for (spec.edge_from, spec.edge_to, spec.edge_ohm) |f, t, r| if (f == node or t == node) {
        g += 1000.0 / r;
    };
    for (spec.tie_node, spec.tie_ohm) |t, r| if (t == node) {
        g += 1000.0 / r;
    };
    return g;
}

/// The largest magnitude in `v`.
pub fn vmax(v: []const f64) f64 {
    var out: f64 = 0.0;
    for (v) |x| out = @max(out, @abs(x));
    return out;
}

/// The Euclidean norm of `v`.
pub fn norm2(v: []const f64) f64 {
    var sum: f64 = 0.0;
    for (v) |x| sum += x * x;
    return @sqrt(sum);
}

// ---- private ----

fn appendFeed(g: *PowerGrid, node: u32, tie: u32, feed: *u32) !void {
    try g.feed_node.append(gpa, node);
    try g.feed_tie.append(gpa, tie);
    try g.feed_name.append(gpa, @fromBackingInt(feed.*));
    try g.feed_limit.append(gpa, null);
    feed.* += 1;
}

fn rowNorm(a: []const f64, n: usize) f64 {
    var out: f64 = 0.0;
    for (0..n) |row| {
        var sum: f64 = 0.0;
        for (a[row * n .. (row + 1) * n]) |x| sum += @abs(x);
        out = @max(out, sum);
    }
    return out;
}
