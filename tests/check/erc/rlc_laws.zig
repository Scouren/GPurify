//! The RLC walk (power/rlc.zig; catalog ERC-E11, reports E22 and E23)
//! against closed forms worked in SI units, the backward-Euler energy
//! identity and its first-order loss, and two metamorphic relations.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const rlc = check.erc.power.rlc;
const Circuit = rlc.Circuit;
const Walk = rlc.Walk;
const gpa = testing.allocator;

/// The four sums of the energy identity, zJ.
const Energies = struct { in: f64, stored: f64, dissipated: f64, numerical: f64 };

// ---- private ----

/// Six vertices on a random tree to the reference plus chords, every branch
/// R + L, a capacitor at each, three triangle pulses.
fn randomNetwork(c: *Circuit, seed: u64) !void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const rand = prng.random();
    for (1..7) |v| {
        _ = c.vertex();
        _ = try c.branch(gpa, @intCast(v), rand.uintLessThan(u32, @intCast(v)), 0.5 + 5.0 * rand.float(f64), 0.01 + 0.1 * rand.float(f64));
        _ = try c.capacitor(gpa, @intCast(v), 0.5 + 2.0 * rand.float(f64));
    }
    for (0..4) |_| {
        const a = 1 + rand.uintLessThan(u32, 6);
        const b = 1 + rand.uintLessThan(u32, 6);
        if (a != b) _ = try c.branch(gpa, a, b, 0.5 + 5.0 * rand.float(f64), 0.05 * rand.float(f64));
    }
    for (0..3) |k| try c.pulse(gpa, 1 + rand.uintLessThan(u32, 6), 20.0 * @as(f64, @floatFromInt(k)), 50.0, 0, 50.0, 500.0 + 1000.0 * rand.float(f64));
}

/// The four sums of the energy identity over `window` ps, zJ (mV·µA·ps).
fn energies(c: *const Circuit, h: f64, window: f64) !Energies {
    var walk: Walk = .{};
    defer walk.deinit(gpa);
    try testing.expect(try rlc.startInto(gpa, c, h, &walk));
    const n = c.vertices;
    const before = try gpa.alloc(f64, n + c.branch_from.items.len);
    defer gpa.free(before);
    @memset(before, 0.0);
    var e: Energies = .{ .in = 0, .stored = 0, .dissipated = 0, .numerical = 0 };
    const steps: u32 = @intFromFloat(window / h);
    for (0..steps) |_| {
        rlc.advance(&walk, c);
        const d = walk.drop.items;
        for (walk.source.items, d) |s, x| e.in += h * s * x;
        for (c.branch_ohms.items, c.branch_nh.items, walk.current.items, before[n..]) |r, l, i, *prev| {
            e.dissipated += h * (r * 1e-3) * i * i;
            e.numerical += 0.5 * l * (i - prev.*) * (i - prev.*);
            prev.* = i;
        }
        for (c.cap_vertex.items, c.cap_pf.items) |v, pf| e.numerical += 0.5 * 1e3 * pf * (d[v] - before[v]) * (d[v] - before[v]);
        @memcpy(before[0..n], d);
    }
    for (c.cap_vertex.items, c.cap_pf.items) |v, pf| e.stored += 0.5 * 1e3 * pf * walk.drop.items[v] * walk.drop.items[v];
    for (c.branch_nh.items, walk.current.items) |l, i| e.stored += 0.5 * l * i * i;
    return e;
}

// ---- tests ----

test "a feed behind R and L into decap rings as the damped second-order step response" {
    // Oracle: closed form, worked in SI: a step I into C with R + L to the
    // supply obeys L C i'' + R C i' + i = I from rest, so the node's drop is
    // I [R (1 − e^{−αt}(cos ω_d t + α/ω_d sin ω_d t)) + L ω₀²/ω_d e^{−αt}
    // sin ω_d t], α = R/2L, ω₀ = 1/√(LC). 0.1 Ω, 1 nH, 1 nF, 1 A. Held to
    // 0.2 % of the peak: backward Euler at 20 000 steps a period loses
    // e^{−π²/20000} at the first extreme and lags a step by h.
    const R = 0.1;
    const L = 1e-9;
    const C = 1e-9;
    const I = 1.0;
    var c: Circuit = .{};
    defer c.deinit(gpa);
    const v = c.vertex();
    _ = try c.branch(gpa, v, 0, R, L * 1e9);
    _ = try c.capacitor(gpa, v, C * 1e12);
    try c.pulse(gpa, v, 0, 0, std.math.inf(f64), 0, I * 1e6);
    const w0 = 1.0 / @sqrt(L * C);
    const alpha = R / (2.0 * L);
    const wd = @sqrt(w0 * w0 - alpha * alpha);
    const period_ps = 2.0 * std.math.pi / w0 * 1e12;
    var walk: Walk = .{};
    defer walk.deinit(gpa);
    try testing.expect(try rlc.startInto(gpa, &c, period_ps / 20_000.0, &walk));
    var worst: f64 = 0.0;
    var peak: f64 = 0.0;
    for (0..60_000) |_| {
        rlc.advance(&walk, &c);
        const t = walk.time() * 1e-12;
        const e = @exp(-alpha * t);
        const want = I * (R * (1.0 - e * (@cos(wd * t) + alpha / wd * @sin(wd * t))) + L * w0 * w0 / wd * e * @sin(wd * t));
        worst = @max(worst, @abs(walk.drop.items[v] - want * 1e3));
        peak = @max(peak, @abs(want * 1e3));
    }
    try testing.expect(peak > 900.0);
    try testing.expect(worst <= 2e-3 * peak);
}

test "a ramp drawn through an inductance drops L di/dt on every step" {
    // Oracle: closed form: with no capacitance the inductor carries the
    // load's current, so the drop is L dI/dt = 2 nH × 1 mA / 100 ps = 20 mV
    // through the ramp and 0 after it; backward Euler's difference of a
    // linear current is exact, so every step agrees to rounding.
    var c: Circuit = .{};
    defer c.deinit(gpa);
    const v = c.vertex();
    _ = try c.branch(gpa, v, 0, 0, 2.0);
    try c.pulse(gpa, v, 0, 100.0, std.math.inf(f64), 0, 1000.0);
    var walk: Walk = .{};
    defer walk.deinit(gpa);
    const h = (try rlc.stepFor(gpa, &c)).?;
    try testing.expectEqual(100.0 / 64.0, h);
    try testing.expect(try rlc.startInto(gpa, &c, h, &walk));
    for (1..200) |k| {
        rlc.advance(&walk, &c);
        const want: f64 = if (k <= 64) 20.0 else 0.0;
        try testing.expectApproxEqAbs(want, walk.drop.items[v], 1e-9);
    }
}

test "energy in equals energy stored plus dissipated plus the method's first-order loss" {
    // Oracle: law (Tellegen at each step): for backward Euler, h Σ s₁d₁ =
    // Δ(½Cd² + ½Li²) + h Σ R i₁² + Σ(½C Δd² + ½L Δi²) exactly, summed from
    // the waveforms the walk exposes (none of its sums is the walk's); and
    // the last term, the numerical loss, halves when the step halves.
    var c: Circuit = .{};
    defer c.deinit(gpa);
    try randomNetwork(&c, 0xe6e7);
    var losses: [2]f64 = undefined;
    for ([2]f64{ 0.5, 0.25 }, &losses) |h, *loss| {
        const e = try energies(&c, h, 4000.0);
        try testing.expect(e.in > 0.0);
        try testing.expectApproxEqAbs(e.in, e.stored + e.dissipated + e.numerical, 1e-9 * e.in);
        loss.* = e.numerical / e.in;
    }
    try testing.expect(losses[0] / losses[1] > 1.8 and losses[0] / losses[1] < 2.2);
}

test "halving every inductance keeps the end state; scaling every load scales every drop" {
    // Oracle: metamorphic: at DC an inductor is a short, so a step load
    // settles to the resistive drop whatever L is (to the decay left after
    // 40 τ); the walk is linear, so loads times 3 give drops times 3 to
    // rounding.
    var c: Circuit = .{};
    defer c.deinit(gpa);
    try randomNetwork(&c, 0x51ab);
    for (c.pulse_flat.items, c.pulse_fall.items) |*flat, *fall| {
        flat.* = std.math.inf(f64);
        fall.* = 0.0;
    }
    const n = c.vertices;
    const ends = try gpa.alloc(f64, 2 * n);
    defer gpa.free(ends);
    var tripled: std.ArrayList(f64) = .empty;
    defer tripled.deinit(gpa);
    for (0..2) |round| {
        var walk: Walk = .{};
        defer walk.deinit(gpa);
        try testing.expect(try rlc.startInto(gpa, &c, 2.0, &walk));
        for (0..40_000) |_| rlc.advance(&walk, &c);
        @memcpy(ends[round * n ..][0..n], walk.drop.items);
        if (round == 0) {
            for (c.pulse_peak.items) |*p| p.* *= 3.0;
            var w3: Walk = .{};
            defer w3.deinit(gpa);
            try testing.expect(try rlc.startInto(gpa, &c, 2.0, &w3));
            for (0..40_000) |_| rlc.advance(&w3, &c);
            try tripled.appendSlice(gpa, w3.drop.items);
            for (c.pulse_peak.items) |*p| p.* /= 3.0;
            for (c.branch_nh.items) |*l| l.* /= 2.0;
        }
    }
    var biggest: f64 = 0.0;
    for (ends[0..n]) |d| biggest = @max(biggest, @abs(d));
    try testing.expect(biggest > 1.0);
    for (ends[0..n], ends[n..], tripled.items) |a, b, t| {
        try testing.expectApproxEqAbs(a, b, 1e-6 * biggest);
        try testing.expectApproxEqAbs(3.0 * a, t, 1e-9 * biggest);
    }
}

test "an inductor between two capacitors rings at their series capacitance, resolved by the step" {
    // Oracle: closed form: a current I ramped over r into C2, joined by L
    // to C1 (held by 1 MΩ, whose time constant is ten million periods):
    // u = d2 − d1 obeys u'' = −u / (L Cs), Cs = C1 C2 / (C1 + C2), so after
    // the ramp it swings to (I / C2) √(L Cs) sinc(ω r / 2), r a quarter
    // period. The walk reads that extreme low by at most the stated 0.5 %
    // (backward Euler loses about π²/(2N) over a quarter of a period sampled
    // N times: 0.24 % at 2048); a step sized from C1 + C2 would be the
    // ramp's 64th, 256 a period, and read about 1.9 % low. (The ngspice
    // differential found the step sized from the sum.)
    var c: Circuit = .{};
    defer c.deinit(gpa);
    const n1 = c.vertex();
    const n2 = c.vertex();
    _ = try c.branch(gpa, n1, 0, 1e6, 0.0);
    _ = try c.capacitor(gpa, n1, 100.0);
    _ = try c.branch(gpa, n2, n1, 0.0, 1.0);
    _ = try c.capacitor(gpa, n2, 1.0);
    const series = 100.0 / 101.0;
    // ps: 1 nH × 1 pF is (31.6 ps)².
    const period = 2.0 * std.math.pi * 31.622776601683793 * @sqrt(1.0 * series);
    const ramp = period / 4.0;
    try c.pulse(gpa, n2, 0.0, ramp, std.math.inf(f64), 0.0, 1000.0);
    const step = (try rlc.stepFor(gpa, &c)).?;
    var w: Walk = .{};
    defer w.deinit(gpa);
    try testing.expect(try rlc.startInto(gpa, &c, step, &w));
    var swing: f64 = 0.0;
    var steps: u32 = 0;
    while (w.time() < ramp + period / 2.0) : (steps += 1) {
        try testing.expect(steps < rlc.max_steps);
        rlc.advance(&w, &c);
        swing = @max(swing, w.drop.items[n2] - w.drop.items[n1]);
    }
    const half = std.math.pi / 4.0;
    // µA / pF = 1e-3 mV/ps, times √(L Cs) in ps.
    const want = 1000.0 / 1.0 * 1e-3 * 31.622776601683793 * @sqrt(series) * @sin(half) / half;
    try testing.expect(swing <= want);
    try testing.expect(swing >= want * (1.0 - 0.005));
}
