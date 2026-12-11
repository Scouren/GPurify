//! Supply nets fed at several points (catalog ERC-E8): ideal pads at their
//! own voltages and feeds behind a series resistance (ties), solved as one
//! network, against oracles that never run the engine's solve: a dense
//! modified nodal analysis (voltage sources as unknowns, Gaussian
//! elimination), superposition, Kirchhoff's current law over the feeds and
//! Tellegen's theorem. Every grid is random; every tolerance is the error
//! bound the solve states (solve.zig's header), computed here from the
//! dense reduced matrix's inverse.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const assertClose = testgen.assertClose;
const ms = @import("multi_feed_spec.zig");
const Spec = ms.Spec;
const Answer = ms.Answer;
const randomSpec = ms.randomSpec;
const gridOf = ms.gridOf;
const solved = ms.solved;
const voltsOf = ms.voltsOf;
const normsOf = ms.normsOf;
const gauss = ms.gauss;
const residual = ms.residual;
const initialResidual = ms.initialResidual;
const residualBound = ms.residualBound;
const voltBound = ms.voltBound;
const conductanceAt = ms.conductanceAt;
const vmax = ms.vmax;
const norm2 = ms.norm2;

const eps = std.math.floatEps(f64);

// ---- private ----

/// Modified nodal analysis, dense. Row `n` is node `n`'s current law
/// (Σ G (v_n − v_m) + Σ G_t (v_n − V_t) + load − Σ i_pad = 0), row
/// `nodes + s` pins pad `s` (v = V_s); the unknowns are every voltage and
/// every pad's current.
fn mna(arena: Allocator, spec: Spec) !Answer {
    const n = spec.nodes();
    const m = n + spec.pad_node.len;
    const a = try arena.alloc(f64, m * m);
    const b = try arena.alloc(f64, m);
    @memset(a, 0.0);
    @memset(b, 0.0);
    for (spec.load, 0..) |l, i| b[i] = -l;
    for (spec.edge_from, spec.edge_to, spec.edge_ohm) |f, t, r| {
        const g = 1000.0 / r;
        a[f * m + f] += g;
        a[t * m + t] += g;
        a[f * m + t] -= g;
        a[t * m + f] -= g;
    }
    for (spec.tie_node, spec.tie_mv, spec.tie_ohm) |node, v, r| {
        a[node * m + node] += 1000.0 / r;
        b[node] += 1000.0 / r * v;
    }
    for (spec.pad_node, spec.pad_mv, n..) |node, v, row| {
        a[node * m + row] -= 1.0;
        a[row * m + node] = 1.0;
        b[row] = v;
    }
    try gauss(a, b, m, 1);
    const feed = try arena.alloc(f64, spec.pad_node.len + spec.tie_node.len);
    @memcpy(feed[0..spec.pad_node.len], b[n..]);
    for (feed[spec.pad_node.len..], spec.tie_node, spec.tie_mv, spec.tie_ohm) |*f, node, v, r| f.* = (v - b[node]) * 1000.0 / r;
    return .{ .volts = b[0..n], .feed = feed };
}

test "multi-feed voltages and feed currents agree with a dense nodal solve to the stated bound" {
    // Oracle: modified nodal analysis, dense: one unknown per node and one
    // per ideal pad's current, solved by Gaussian elimination with partial
    // pivoting; the pad currents are unknowns of that system, never summed
    // from branch currents as the engine does. The tolerance is the bound
    // the solve states: |e|∞ ≤ ‖A⁻¹‖∞ (1e-10 ‖r₀‖₂ + rounding), ‖A⁻¹‖∞ from
    // the dense inverse of the reduced matrix.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..48) |seed| {
        const spec = try randomSpec(arena, 0xe21_0000 + seed, false);
        var grid = try gridOf(spec, 1800.0);
        defer grid.deinit(gpa);
        var solution = try common.solve(&grid);
        defer solution.deinit(gpa);
        const want = try mna(arena, spec);
        const norms = try normsOf(arena, spec);
        const bound = voltBound(norms, try initialResidual(arena, spec, 1800.0), vmax(want.volts));
        for (solution.node_voltage.items, want.volts) |got, v| try assertClose("node voltage, mV", got.raw, v, bound);
        try testing.expectEqual(spec.pad_node.len + spec.tie_node.len, solution.feed_current.items.len);
        for (solution.feed_current.items, want.feed, grid.feed_node.items) |got, i, node| {
            // A feed current is a sum of conductance times voltage
            // difference at its node: its error is that conductance times
            // the voltage bound, once for each solve.
            try assertClose("feed current, µA", got.raw, i, 2.0 * conductanceAt(spec, node) * bound);
        }
    }
}

test "the solve stops at the residual it states" {
    // Oracle: Kirchhoff's current law, summed here from the solved
    // voltages at every node no pad holds; the solve's stop is
    // ‖r‖₂ ≤ 1e-10 ‖r₀‖₂ on that residual, r₀ the residual of the
    // starting guess (nominal, pads at their voltage), plus the drift of
    // the recursively updated residual from the true one.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..48) |seed| {
        const spec = try randomSpec(arena, 0xe21_1000 + seed, false);
        var grid = try gridOf(spec, 1800.0);
        defer grid.deinit(gpa);
        var solution = try common.solve(&grid);
        defer solution.deinit(gpa);
        const volts = try voltsOf(arena, &solution);
        const norms = try normsOf(arena, spec);
        const r0 = try initialResidual(arena, spec, 1800.0);
        const r = norm2(try residual(arena, spec, volts));
        try testing.expect(r <= residualBound(norms, r0, vmax(volts)));
    }
}

test "a multi-feed solve is the sum of each feed alone with the others shorted, and of the loads alone" {
    // Oracle: superposition. The network is linear: the full solve equals
    // the sum of one solve per source (that source at its voltage, every
    // other at 0 V, no load) and one of the loads (every source at 0 V).
    // Each part is the engine's own solve of a different network, so the
    // tolerance is the sum of every solve's stated bound.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..16) |seed| {
        const spec = try randomSpec(arena, 0xe21_2000 + seed, false);
        const norms = try normsOf(arena, spec);
        const full = try solved(arena, spec, 1800.0);
        var tolerance = voltBound(norms, try initialResidual(arena, spec, 1800.0), vmax(full.volts));
        const sum_v = try arena.alloc(f64, spec.nodes());
        const sum_i = try arena.alloc(f64, full.feed.len);
        @memset(sum_v, 0.0);
        @memset(sum_i, 0.0);
        const parts = spec.pad_node.len + spec.tie_node.len + 1;
        for (0..parts) |k| {
            const pad: ?usize = if (k < spec.pad_node.len) k else null;
            const tie: ?usize = if (k >= spec.pad_node.len and k + 1 < parts) k - spec.pad_node.len else null;
            const p = try spec.part(arena, pad, tie, if (k + 1 == parts) 1.0 else 0.0);
            const got = try solved(arena, p, 0.0);
            tolerance += voltBound(norms, try initialResidual(arena, p, 0.0), vmax(got.volts));
            for (sum_v, got.volts) |*s, v| s.* += v;
            for (sum_i, got.feed) |*s, i| s.* += i;
        }
        for (full.volts, sum_v) |v, s| try assertClose("superposed voltage, mV", s, v, tolerance);
        for (full.feed, sum_i, 0..) |i, s, f| {
            const node = if (f < spec.pad_node.len) spec.pad_node[f] else spec.tie_node[f - spec.pad_node.len];
            try assertClose("superposed feed current, µA", s, i, 2.0 * conductanceAt(spec, node) * tolerance);
        }
    }
}

test "the feeds deliver what the loads draw, and the sources' power is what the grid dissipates" {
    // Oracle: Kirchhoff's current law over the whole net (the feed
    // currents sum to the loads) and Tellegen's theorem: Σ V_s I_s over
    // pads and ties = Σ I²R over resistors and ties + Σ load × voltage.
    // With every source at the nominal, that is Σ I²R = Σ load × drop.
    // Both hold to Σ |residual| of the solve, the stated stop.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..32) |seed| {
        const at_nominal = seed % 2 == 0;
        const spec = try randomSpec(arena, 0xe21_3000 + seed, at_nominal);
        var grid = try gridOf(spec, 1800.0);
        defer grid.deinit(gpa);
        var solution = try common.solve(&grid);
        defer solution.deinit(gpa);
        const volts = try voltsOf(arena, &solution);
        const norms = try normsOf(arena, spec);
        const r_bound = residualBound(norms, try initialResidual(arena, spec, 1800.0), vmax(volts));
        const unknowns: f64 = @floatFromInt(norms.unknowns);
        var fed: f64 = 0.0;
        var drawn: f64 = 0.0;
        var magnitude: f64 = 0.0;
        for (solution.feed_current.items) |i| fed += i.raw;
        for (spec.load) |l| drawn += l;
        for (solution.branch_current.items) |i| magnitude += 2.0 * @abs(i.raw);
        try assertClose("Σ feed currents, µA", fed, drawn, @sqrt(unknowns) * r_bound + 64.0 * eps * (magnitude + 2.0 * drawn));

        var supplied: f64 = 0.0;
        var dissipated: f64 = 0.0;
        var terms: f64 = 0.0;
        for (spec.pad_mv, solution.feed_current.items[0..spec.pad_mv.len]) |v, i| supplied += v * i.raw;
        for (spec.tie_mv, spec.tie_ohm, solution.feed_current.items[spec.pad_mv.len..]) |v, r, i| {
            supplied += v * i.raw;
            dissipated += i.raw * i.raw * r / 1000.0;
        }
        for (solution.branch_current.items, spec.edge_ohm) |i, r| dissipated += i.raw * i.raw * r / 1000.0;
        for (spec.load, volts) |l, v| {
            dissipated += l * v;
            terms += @abs(l * v);
        }
        terms += @abs(supplied) + @abs(dissipated);
        try assertClose("Tellegen, nW", dissipated, supplied, norm2(volts) * r_bound + 64.0 * eps * terms * unknowns);
        if (!at_nominal) continue;
        var heat: f64 = 0.0;
        var delivered: f64 = 0.0;
        for (solution.branch_current.items, spec.edge_ohm) |i, r| heat += i.raw * i.raw * r / 1000.0;
        for (spec.tie_ohm, solution.feed_current.items[spec.pad_mv.len..]) |r, i| heat += i.raw * i.raw * r / 1000.0;
        for (spec.load, solution.node_drop.items) |l, d| delivered += l * d.raw;
        const drops = try arena.alloc(f64, spec.nodes());
        for (drops, solution.node_drop.items) |*d, s| d.* = s.raw;
        try assertClose("Σ I²R = Σ load × drop, nW", heat, delivered, norm2(drops) * r_bound + 64.0 * eps * terms * unknowns);
    }
}
