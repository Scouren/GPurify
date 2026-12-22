//! Through-silicon vias on an extracted network. The liner test is ported
//! from tests/engine/def.rs's
//! `a_through_silicon_via_adds_its_liner_capacitance` at the extract level:
//! the DEF's shapes are drawn here, their one net stated
//! (construct-from-answer). The depletion, coupling and resistance tests
//! are new (PEX-015).
//!
//! Contents: the tests, `Layout` (two plates joined by cuts, one net per
//! cut pair), `poissonBias`, `chargeSimulationFf`.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

const vias: extract.Vias = .{ .cut = &.{@fromBackingInt(1)}, .connects = &.{.{ @fromBackingInt(0), @fromBackingInt(2) }} };
const rows: fixture.Rows = .of(
    .{ .thickness = 100, .height = 1000, .sheet = 0.1, .k = 3.9, .area = 0, .fringe = 0 },
    .{ .thickness = 100, .height = 1100, .sheet = 0.05, .k = 3.9, .area = 0, .fringe = 0 },
    .{ .thickness = 100, .height = 1200, .sheet = 0.1, .k = 3.9, .area = 0, .fringe = 0 },
);
const base: extract.tsv.Tsv = .{ .layer = @fromBackingInt(1), .length_nm = 50_000, .liner_nm = 200, .liner_k = 3.9 };

/// SI: ε₀, the elementary charge, a doping of 10¹⁵ cm⁻³ in m⁻³.
const eps0 = 8.8541878128e-12;
const q_e = 1.602176634e-19;
const doping = 1e21;

// ---- private ----

/// Two 6 µm plates per cut, joined by a `side_nm` square cut at `x`; one
/// net per `[x, net]`, the plates of one net joined by a top bar; the
/// network after the analytical extraction and `tsv.addInto`.
fn layout(cuts: []const [2]i64, side_nm: i64, tsv: extract.tsv.Tsv, o: struct { second_cut_nm: ?i64 = null }) !ParasiticNetwork {
    var boxes: std.ArrayList(Box) = .empty;
    defer boxes.deinit(gpa);
    for (cuts, 0..) |c, i| {
        const x = c[0];
        const net: u32 = @intCast(c[1]);
        const half = @divExact(if (i == 1) o.second_cut_nm orelse side_nm else side_nm, 2);
        try boxes.append(gpa, .{ .layer = 0, .net = net, .r = .{ x - 3_000, 7_000, x + 3_000, 13_000 } });
        try boxes.append(gpa, .{ .layer = 1, .net = extract.none, .r = .{ x - half, 10_000 - half, x + half, 10_000 + half } });
        try boxes.append(gpa, .{ .layer = 2, .net = net, .r = .{ x - 3_000, 7_000, x + 3_000, 13_000 } });
    }
    if (cuts.len == 2 and cuts[0][1] == cuts[1][1]) try boxes.append(gpa, .{ .layer = 0, .net = @intCast(cuts[0][1]), .r = .{ cuts[0][0], 7_000, cuts[1][0], 13_000 } });
    var c = try fixture.Case.init(boxes.items, &.{}, 3);
    defer c.deinit();
    var n: ParasiticNetwork = .empty;
    errdefer n.deinit(gpa);
    var cut_laws: std.ArrayList(extract.analytical.CutLaw) = .empty;
    defer cut_laws.deinit(gpa);
    try extract.tsv.cutLawsInto(gpa, &.{tsv}, &cut_laws);
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .global = &.{}, .vias = vias, .stack = rows.stack(), .halo = 10.0, .grid = fixture.grid, .cut_laws = cut_laws.items }, &n, &refusal);
    var tsv_refusal: extract.tsv.Refusal = .{};
    try extract.tsv.addInto(gpa, &n, &c.store, c.poly_net, vias, &.{tsv}, fixture.grid, &tsv_refusal);
    return n;
}

fn coupling(n: *const ParasiticNetwork) f64 {
    var sum: f64 = 0.0;
    for (n.kind.items, n.value.items) |k, v| sum += if (k == .coupling_cap) v else 0.0;
    return sum;
}

/// How many resistances of `n` are `ohm`, to round-off.
fn ohmCount(n: *const ParasiticNetwork, ohm: f64) usize {
    var count: usize = 0;
    for (n.kind.items, n.value.items) |k, v| count += @intFromBool(k == .resistance and @abs(v - ohm) <= 1e-12 * ohm);
    return count;
}

fn radii(area_um2: f64) [2]f64 {
    const r_m = @sqrt(area_um2 / std.math.pi) * 1e-6;
    return .{ r_m, r_m + 200e-9 };
}

/// Simpson's rule over `[a, b]`, 2000 intervals.
fn simpson(f: anytype, ctx: anytype, a: f64, b: f64) f64 {
    const n = 2000;
    const h = (b - a) / n;
    var sum = f(ctx, a) + f(ctx, b);
    for (1..n) |i| sum += @as(f64, if (i % 2 == 1) 4 else 2) * f(ctx, a + h * @as(f64, @floatFromInt(i)));
    return sum * h / 3.0;
}

/// The silicon's potential, V, across a depletion region ending at `r_d_um`,
/// from the field the enclosed charge gives at each radius.
fn siliconVolts(r_d_um: f64, area: f64) f64 {
    const r = radii(area);
    const r_d = r_d_um * 1e-6;
    const field = struct {
        fn at(edge: f64, x: f64) f64 {
            return q_e * doping * (edge * edge - x * x) / (2.0 * eps0 * 11.9 * x);
        }
    }.at;
    return simpson(field, r_d, r[1], r_d);
}

/// The bias, V, that holds a depletion region ending at `r_d_um`.
fn poissonBias(r_d_um: f64, area: f64) f64 {
    const r = radii(area);
    const r_d = r_d_um * 1e-6;
    const per_length = q_e * doping * std.math.pi * (r_d * r_d - r[1] * r[1]);
    const field = struct {
        fn at(lambda: f64, x: f64) f64 {
            return lambda / (2.0 * std.math.pi * eps0 * 3.9 * x);
        }
    }.at;
    return siliconVolts(r_d_um, area) + simpson(field, per_length, r[0], r[1]);
}

/// The depletion edge, µm, that holds `volts`, by bisection.
fn radiusFor(volts: f64, area: f64) f64 {
    var lo = radii(area)[1] * 1e6;
    var hi = lo * 4.0;
    for (0..200) |_| {
        const mid = (lo + hi) / 2.0;
        if (poissonBias(mid, area) < volts) lo = mid else hi = mid;
    }
    return (lo + hi) / 2.0;
}

/// The charge, fC, a 50 µm depletion region ending at `r_d_um` holds.
fn chargeFf(r_d_um: f64, area: f64) f64 {
    const r_ox = radii(area)[1];
    const r_d = r_d_um * 1e-6;
    return q_e * doping * std.math.pi * (r_d * r_d - r_ox * r_ox) * 50e-6 * 1e15;
}

/// Silicon's capacitance per µm, fF, between circles of radii `a` and `b`
/// at pitch `p` (µm), by 48 line charges per circle at 0.6 of its radius.
fn chargeSimulationFf(a: f64, b: f64, p: f64) f64 {
    const m = 48;
    const k = 2 * m + 1;
    var mat: [k][k + 1]f64 = undefined;
    const centres = [2][2]f64{ .{ 0, 0 }, .{ p, 0 } };
    const r = [2]f64{ a, b };
    // Unknowns: the 2m charges (per 2π ε), then the potential's constant.
    for (0..2 * m) |row| {
        const ci = row / m;
        const t = 2.0 * std.math.pi * @as(f64, @floatFromInt(row % m)) / m;
        const x = centres[ci][0] + r[ci] * @cos(t);
        const y = centres[ci][1] + r[ci] * @sin(t);
        for (0..2 * m) |col| {
            const cj = col / m;
            const s = 2.0 * std.math.pi * @as(f64, @floatFromInt(col % m)) / m;
            const sx = centres[cj][0] + 0.6 * r[cj] * @cos(s);
            const sy = centres[cj][1] + 0.6 * r[cj] * @sin(s);
            mat[row][col] = -@log(@sqrt((x - sx) * (x - sx) + (y - sy) * (y - sy)));
        }
        mat[row][2 * m] = 1.0;
        mat[row][k] = if (ci == 0) 0.5 else -0.5;
    }
    for (0..k) |col| mat[2 * m][col] = if (col < m) 1.0 else if (col < 2 * m) 1.0 else 0.0;
    mat[2 * m][k] = 0.0;
    // Gaussian elimination with partial pivoting.
    for (0..k) |col| {
        var best = col;
        for (col + 1..k) |row| if (@abs(mat[row][col]) > @abs(mat[best][col])) {
            best = row;
        };
        std.mem.swap([k + 1]f64, &mat[col], &mat[best]);
        for (col + 1..k) |row| {
            const f = mat[row][col] / mat[col][col];
            for (col..k + 1) |j| mat[row][j] -= f * mat[col][j];
        }
    }
    var x: [k]f64 = undefined;
    var i: usize = k;
    while (i > 0) {
        i -= 1;
        var sum = mat[i][k];
        for (i + 1..k) |j| sum -= mat[i][j] * x[j];
        x[i] = sum / mat[i][i];
    }
    var q: f64 = 0.0;
    for (x[0..m]) |v| q += v;
    // C' = Q / V with Q = 2π ε Σq and V = 1; ε of silicon, fF per µm.
    return 2.0 * std.math.pi * eps0 * 11.9 * q * 1e15 * 1e-6;
}

test "a through silicon via adds its liner capacitance" {
    // Oracle: closed form (Katti et al., IEEE TED 57(1), 2010, eq. 2): a 5 ×
    // 5 µm cut is a cylinder of radius `5/√π` µm; 50 µm long in a 0.2 µm
    // liner of k = 3.9 it is `2π ε₀ k L / ln((r + t)/r)` to ground, and two
    // of them twice that. The plates carry no capacitance of their own and
    // one net couples to nothing, so the net's capacitance is the liners'.
    var n = try layout(&.{ .{ 10_000, 0 }, .{ 30_000, 0 } }, 5_000, base, .{});
    defer n.deinit(gpa);
    var totals: std.ArrayList(f64) = .empty;
    defer totals.deinit(gpa);
    try n.capacitancePerNetInto(gpa, &totals);
    const r = 5.0 / @sqrt(std.math.pi);
    const one = 2.0 * std.math.pi * 8.8541878128e-3 * 3.9 * 50.0 / @log((r + 0.2) / r);
    try testing.expectApproxEqRel(2.0 * one, totals.items[0], 1e-12);
}

test "the depletion radius holds the bias by Gauss's law" {
    // Oracle: a reference implementation by another route: the potential
    // across the liner and the depletion region integrated numerically
    // (Simpson) from the field Gauss's law gives at each radius, the bias's
    // radius found by bisection on that integral, and the capacitance as
    // the finite-difference slope dQ/dV of the charge it holds; the code
    // uses the closed-form integral and the two coaxial capacitances in
    // series. Their equality is the MOS capacitor's small-signal identity.
    const area = 25.0;
    for ([_]f64{ 50, 200, 400 }) |bias_mv| {
        var tsv = base;
        tsv.depletion = .{ .doping_per_cm3 = 1e15, .substrate = .p, .bias_mv = bias_mv };
        const r_d = radiusFor(bias_mv / 1000.0, area);
        try testing.expectApproxEqRel(r_d, extract.tsv.depletionRadiusUm(tsv, area), 1e-7);
        const h = 1e-4;
        const q_hi = chargeFf(radiusFor(bias_mv / 1000.0 + h, area), area);
        const q_lo = chargeFf(radiusFor(bias_mv / 1000.0 - h, area), area);
        try testing.expectApproxEqRel((q_hi - q_lo) / (2.0 * h), extract.tsv.capacitanceFf(tsv, area), 1e-5);
        try testing.expect(extract.tsv.capacitanceFf(tsv, area) < extract.tsv.linerCapacitanceFf(tsv, area));
    }
}

test "past inversion the depletion stops growing" {
    // Oracle: the high-frequency MOS law (Katti et al. 2010, II-B): the
    // depletion ends where the silicon holds `2 φ_F = 2 kT/q ln(N/n_i)`, so
    // every bias beyond reads the same capacitance; the silicon's potential
    // at that radius integrated numerically is `2 φ_F`; an n substrate
    // under the opposite bias reads the same.
    const area = 25.0;
    var at = base;
    at.depletion = .{ .doping_per_cm3 = 1e15, .substrate = .p, .bias_mv = 5_000 };
    var far = at;
    far.depletion.?.bias_mv = 50_000;
    var n_type = at;
    n_type.depletion = .{ .doping_per_cm3 = 1e15, .substrate = .n, .bias_mv = -5_000 };
    try testing.expectEqual(extract.tsv.capacitanceFf(at, area), extract.tsv.capacitanceFf(far, area));
    try testing.expectEqual(extract.tsv.capacitanceFf(at, area), extract.tsv.capacitanceFf(n_type, area));
    const r_d = extract.tsv.depletionRadiusUm(at, area);
    const two_phi = 2.0 * 1.380649e-23 * 300.0 / 1.602176634e-19 * @log(1e15 / 9.65e9);
    try testing.expectApproxEqRel(two_phi, siliconVolts(r_d, area), 1e-6);
}

test "two parallel cylinders are the charge simulation's" {
    // Oracle: a reference implementation by another method: the charge
    // simulation method (line charges inside each circle, potentials
    // matched at points on both surfaces, total charge zero) in 2D,
    // against the closed form `2π ε L / acosh((p² − a² − b²)/2ab)`.
    for ([_][3]f64{ .{ 3, 2, 9 }, .{ 2.5, 2.5, 7 }, .{ 1, 4, 12 } }) |c| {
        try testing.expectApproxEqRel(chargeSimulationFf(c[0], c[1], c[2]) * 10.0, extract.tsv.cylindersFf(extract.tsv.silicon_k, 10.0, c[0], c[1], c[2]), 1e-8);
    }
}

test "two tsvs of different nets couple through the silicon in series" {
    // Oracle: the pair model's definition (Xu et al. 2010, lossless
    // limit): the coupling is the two cuts' capacitances and the
    // silicon's between their depletion edges in series, each value from
    // the functions the oracles above hold; one net's cuts, or two cuts
    // beyond the reach, do not couple; cuts whose depletion edges meet are
    // refused.
    var tsv = base;
    tsv.coupling_reach_nm = 20_000;
    var n = try layout(&.{ .{ 10_000, 0 }, .{ 25_000, 1 } }, 5_000, tsv, .{});
    defer n.deinit(gpa);
    const one = extract.tsv.capacitanceFf(tsv, 25.0);
    const radius = extract.tsv.depletionRadiusUm(tsv, 25.0);
    const silicon = extract.tsv.cylindersFf(extract.tsv.silicon_k, 50.0, radius, radius, 15.0);
    try testing.expectApproxEqRel(1.0 / (2.0 / one + 1.0 / silicon), coupling(&n), 1e-12);
    tsv.coupling_reach_nm = 14_000;
    var far = try layout(&.{ .{ 10_000, 0 }, .{ 25_000, 1 } }, 5_000, tsv, .{});
    defer far.deinit(gpa);
    try testing.expectEqual(0.0, coupling(&far));
    tsv.coupling_reach_nm = 20_000;
    var same = try layout(&.{ .{ 10_000, 0 }, .{ 25_000, 0 } }, 5_000, tsv, .{});
    defer same.deinit(gpa);
    try testing.expectEqual(0.0, coupling(&same));
    tsv.depletion = .{ .doping_per_cm3 = 1e13, .substrate = .p, .bias_mv = 5_000 };
    try testing.expectError(error.Overlap, layout(&.{ .{ 10_000, 0 }, .{ 25_000, 1 } }, 5_000, tsv, .{}));
}

test "a tsv's resistivity gives each cut its own resistance" {
    // Oracle: hand-worked: ρ = 0.0172 Ω·µm over 50 µm, a 5 × 5 µm cut
    // reads 0.0172 · 50 / 25 = 0.0344 Ω and a 4 × 4 µm one 0.05375 Ω, where
    // the `pex` row alone gives each 0.05 Ω whatever its size.
    var tsv = base;
    tsv.resistivity_ohm_um = 0.0172;
    var n = try layout(&.{ .{ 10_000, 0 }, .{ 30_000, 1 } }, 5_000, tsv, .{ .second_cut_nm = 4_000 });
    defer n.deinit(gpa);
    try testing.expectEqual(1, ohmCount(&n, 0.0344));
    try testing.expectEqual(1, ohmCount(&n, 0.05375));
    try testing.expectEqual(0, ohmCount(&n, 0.05));
    var plain = try layout(&.{ .{ 10_000, 0 }, .{ 30_000, 1 } }, 5_000, base, .{ .second_cut_nm = 4_000 });
    defer plain.deinit(gpa);
    try testing.expectEqual(2, ohmCount(&plain, 0.05));
    try testing.expectEqual(0, ohmCount(&plain, 0.0344));
}
