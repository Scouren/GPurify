//! A grounded RLC network walked in time by backward Euler: the
//! supply grid with its feeds, package and wires as series R-L branches,
//! its decap as capacitors to the reference, and its loads as trapezoid
//! current pulses (catalog ERC-E11, reports E22 and E23). In: a `Circuit`
//! (mV, µA, ps, Ω, nH, pF; vertex 0 the reference, the ideal supply at zero
//! drop) and a step. Out: a `Walk` the caller advances one step at a time,
//! reading every vertex's drop, branch current and capacitor current
//! between steps, so the caller owns what it keeps (peaks, waveforms).
//!
//! Method: backward Euler. Each step solves the companion network
//! `G d = b` at `t + h`: a branch of `R` and `L` is the conductance
//! `1 / (R + L/h)` with its past current as the source `g (L/h) i₀`; a
//! capacitor is `C/h` to the reference with the source `(C/h) d₀`; a pulse
//! injects its value at `t + h`. `G` does not change with time, so it is
//! factorised once per step size (power/ldl.zig, an exact `L D Lᵀ`) and a
//! step is one forward and one backward sweep, `O(nnz(L))`.
//!
//! Why backward Euler: it is L-stable. A load reached from the supply only
//! through inductance with no capacitance on the way (a net with feed
//! inductance and no decap) has its current imposed on the inductor, and
//! its drop is exactly `L di/dt`; backward Euler gives that on every step of
//! a ramp, where the trapezoidal rule (A- but not L-stable) rings between
//! twice the value and zero. With no inductance it is the RC walk's own
//! method (transient.zig), so an RC grid gives that walk's numbers. Its
//! cost is numerical damping: the energy identity holds with a loss of
//! `½C Δd² + ½L Δi²` per step (first order in `h`), and a resonance
//! sampled `N` times a period reads its first extreme low by about
//! `1 − e^{−π²/N}`: 0.48 % at `N = 2048`.
//!
//! Step rule (`stepFor`): the shortest of a 64th of every pulse ramp (a
//! triangle's base takes 128 steps, as in the RC walk) and a 2048th of
//! `2π √(L C)` for every inductive branch, `C` the series capacitance of
//! its two ends (the loop the branch rings in): an end at the reference,
//! or one with no capacitor, drops out. A pulse's value is left-continuous, zero at its start, so a walk
//! from rest starts consistent.
//!
//! Contents:
//! - `pub const steps_per_ramp: u32`, `pub const steps_per_period: u32`, `pub const max_steps: u32`
//! - `pub const Circuit = struct`, `deinit`, `reset(c)`, `vertex(c) u32`, `branch(c, gpa, from, to, ohms, nh) Allocator.Error!u32`,
//!   `capacitor(c, gpa, v, pf) Allocator.Error!u32`, `pulse(c, gpa, v, start, rise, flat, fall, peak) Allocator.Error!void`, `pulseValue(c, k, t) f64`
//! - `pub const Walk = struct`, `deinit`, `time(w) f64`
//! - `pub fn stepFor(gpa: Allocator, c: *const Circuit) Allocator.Error!?f64`
//! - `pub fn startInto(gpa: Allocator, c: *const Circuit, step_ps: f64, w: *Walk) Allocator.Error!bool`
//! - `pub fn advance(w: *Walk, c: *const Circuit) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ElimGraph = @import("elim.zig").ElimGraph;
const ldl = @import("ldl.zig");
const Factor = ldl.Factor;

/// Steps per pulse ramp: a triangle's base takes twice this.
pub const steps_per_ramp: u32 = 64;
/// Steps per period of the fastest LC pair a branch closes.
pub const steps_per_period: u32 = 2048;
/// The most steps one walk may take; a longer one is the caller's refusal.
pub const max_steps: u32 = 1 << 22;

/// The network, SoA per element kind. Vertex 0 is the reference. A branch
/// joins two distinct vertices with `ohms ≥ 0` and `nh ≥ 0`, not both zero;
/// a capacitor joins a vertex other than the reference to it with
/// `pf > 0`; a pulse draws `peak` µA (signed as a grid load) at a vertex
/// (at the reference it is drawn straight from the supply and moves no
/// drop, but its reader still sees it in `Walk.source`), rising over `rise`, holding over `flat`
/// (infinite for a step that stays), falling over `fall`, all ps.
pub const Circuit = struct {
    vertices: u32 = 1,
    branch_from: std.ArrayList(u32) = .empty,
    branch_to: std.ArrayList(u32) = .empty,
    branch_ohms: std.ArrayList(f64) = .empty,
    branch_nh: std.ArrayList(f64) = .empty,
    cap_vertex: std.ArrayList(u32) = .empty,
    cap_pf: std.ArrayList(f64) = .empty,
    pulse_vertex: std.ArrayList(u32) = .empty,
    pulse_start: std.ArrayList(f64) = .empty,
    pulse_rise: std.ArrayList(f64) = .empty,
    pulse_flat: std.ArrayList(f64) = .empty,
    pulse_fall: std.ArrayList(f64) = .empty,
    pulse_peak: std.ArrayList(f64) = .empty,

    pub fn deinit(c: *Circuit, gpa: Allocator) void {
        inline for (@typeInfo(Circuit).@"struct".field_names[1..]) |f| @field(c, f).deinit(gpa);
    }

    /// Empties the circuit down to the reference.
    pub fn reset(c: *Circuit) void {
        c.vertices = 1;
        inline for (@typeInfo(Circuit).@"struct".field_names[1..]) |f| @field(c, f).clearRetainingCapacity();
    }

    /// A new vertex's index.
    pub fn vertex(c: *Circuit) u32 {
        assert(c.vertices < std.math.maxInt(u32));
        c.vertices += 1;
        return c.vertices - 1;
    }

    /// A series R-L branch; returns its row. Asserts the contract above.
    pub fn branch(c: *Circuit, gpa: Allocator, from: u32, to: u32, ohms: f64, nh: f64) Allocator.Error!u32 {
        assert(from != to and from < c.vertices and to < c.vertices);
        assert(ohms >= 0.0 and nh >= 0.0 and ohms + nh > 0.0 and std.math.isFinite(ohms + nh));
        try c.branch_from.append(gpa, from);
        try c.branch_to.append(gpa, to);
        try c.branch_ohms.append(gpa, ohms);
        try c.branch_nh.append(gpa, nh);
        return @intCast(c.branch_from.items.len - 1);
    }

    /// A capacitor from `v` to the reference; returns its row.
    pub fn capacitor(c: *Circuit, gpa: Allocator, v: u32, pf: f64) Allocator.Error!u32 {
        assert(v != 0 and v < c.vertices);
        assert(pf > 0.0 and std.math.isFinite(pf));
        try c.cap_vertex.append(gpa, v);
        try c.cap_pf.append(gpa, pf);
        return @intCast(c.cap_vertex.items.len - 1);
    }

    /// A trapezoid pulse drawn at `v`.
    pub fn pulse(c: *Circuit, gpa: Allocator, v: u32, start: f64, rise: f64, flat: f64, fall: f64, peak: f64) Allocator.Error!void {
        assert(v < c.vertices);
        assert(std.math.isFinite(start) and std.math.isFinite(peak) and std.math.isFinite(rise) and std.math.isFinite(fall));
        assert(rise >= 0.0 and fall >= 0.0 and flat >= 0.0);
        try c.pulse_vertex.append(gpa, v);
        try c.pulse_start.append(gpa, start);
        try c.pulse_rise.append(gpa, rise);
        try c.pulse_flat.append(gpa, flat);
        try c.pulse_fall.append(gpa, fall);
        try c.pulse_peak.append(gpa, peak);
    }

    /// Pulse `k`'s current at `t` ps: zero up to its start, then the
    /// trapezoid, then zero (or `peak` forever when `flat` is infinite).
    pub fn pulseValue(c: *const Circuit, k: u32, t: f64) f64 {
        const tau = t - c.pulse_start.items[k];
        const rise = c.pulse_rise.items[k];
        const flat = c.pulse_flat.items[k];
        const fall = c.pulse_fall.items[k];
        const shape: f64 = if (tau <= 0.0) 0.0 else if (tau < rise) tau / rise else if (tau <= rise + flat) 1.0 else if (tau < rise + flat + fall) 1.0 - (tau - rise - flat) / fall else 0.0;
        assert(shape >= 0.0 and shape <= 1.0);
        return c.pulse_peak.items[k] * shape;
    }
};

/// One walk's state after `at` steps of `step_ps`, from rest. `drop` per
/// vertex (the reference's reads 0), `current` per branch (from → to, in
/// the drop network: the negative of the supply current), `cap_current`
/// per capacitor (vertex → reference), `source` per vertex (the pulses'
/// sum drawn there now).
pub const Walk = struct {
    step_ps: f64 = 0.0,
    at: u32 = 0,
    drop: std.ArrayList(f64) = .empty,
    current: std.ArrayList(f64) = .empty,
    cap_current: std.ArrayList(f64) = .empty,
    source: std.ArrayList(f64) = .empty,
    /// Per branch, the companion conductance and `g L / h`.
    g: std.ArrayList(f64) = .empty,
    lag: std.ArrayList(f64) = .empty,
    /// Pulses by start, the next to begin, and those under way.
    order: std.ArrayList(u32) = .empty,
    next: u32 = 0,
    active: std.ArrayList(u32) = .empty,
    rhs: std.ArrayList(f64) = .empty,
    factor: Factor = .{},
    elim: ElimGraph = .{},
    edge_from: std.ArrayList(u32) = .empty,
    edge_to: std.ArrayList(u32) = .empty,
    edge_g: std.ArrayList(f64) = .empty,

    pub fn deinit(w: *Walk, gpa: Allocator) void {
        inline for (.{ "drop", "current", "cap_current", "source", "g", "lag", "order", "active", "rhs", "factor", "elim", "edge_from", "edge_to", "edge_g" }) |f| @field(w, f).deinit(gpa);
    }

    /// The time the state is at, ps.
    pub fn time(w: *const Walk) f64 {
        return @as(f64, @floatFromInt(w.at)) * w.step_ps;
    }
};

/// µA per mV per Ω: a resistance in Ω is `R / 1000` mV per µA.
const mv_per_ua_ohm: f64 = 1.0e-3;
/// µA·ps per mV per pF: `pF · mV / ps = mA`.
const ua_ps_per_mv_pf: f64 = 1.0e3;
/// `√(nH · pF)` in ps: `√(1e-21) s`.
const ps_per_sqrt_nh_pf: f64 = 31.622776601683793;

/// The step the rule (module doc) picks, ps; null when nothing bounds it
/// (no ramp and no inductive branch facing a capacitor).
pub fn stepFor(gpa: Allocator, c: *const Circuit) Allocator.Error!?f64 {
    var best: ?f64 = null;
    const per_ramp: f64 = @floatFromInt(steps_per_ramp);
    for (c.pulse_rise.items, c.pulse_fall.items) |rise, fall| for ([2]f64{ rise, fall }) |ramp| {
        if (ramp > 0.0) best = @min(best orelse ramp / per_ramp, ramp / per_ramp);
    };
    const at_vertex = try gpa.alloc(f64, c.vertices);
    defer gpa.free(at_vertex);
    @memset(at_vertex, 0.0);
    for (c.cap_vertex.items, c.cap_pf.items) |v, pf| at_vertex[v] += pf;
    at_vertex[0] = 0.0;
    const per_period: f64 = @floatFromInt(steps_per_period);
    for (c.branch_from.items, c.branch_to.items, c.branch_nh.items) |a, b, nh| {
        // Series capacitance: 1 / (1/Ca + 1/Cb) over the ends that have one.
        var elastance: f64 = 0.0;
        for ([2]u32{ a, b }) |v| if (at_vertex[v] > 0.0) {
            elastance += 1.0 / at_vertex[v];
        };
        if (!(nh > 0.0 and elastance > 0.0)) continue;
        const pf = 1.0 / elastance;
        const period = 2.0 * std.math.pi * ps_per_sqrt_nh_pf * @sqrt(nh * pf);
        best = @min(best orelse period / per_period, period / per_period);
    }
    if (best) |h| assert(h > 0.0 and std.math.isFinite(h));
    return best;
}

/// Factorises the companion network for `step_ps` and puts the walk at
/// rest at time 0. False when some vertex reaches the reference through no
/// branch or capacitor (its drop is not determined). Asserts the circuit
/// keeps its contract and the step is positive and finite.
pub fn startInto(gpa: Allocator, c: *const Circuit, step_ps: f64, w: *Walk) Allocator.Error!bool {
    assert(step_ps > 0.0 and std.math.isFinite(step_ps));
    assert(c.branch_from.items.len == c.branch_nh.items.len and c.cap_vertex.items.len == c.cap_pf.items.len);
    const n = c.vertices;
    w.step_ps = step_ps;
    w.at = 0;
    w.next = 0;
    inline for (.{ "drop", "source", "rhs" }) |f| {
        @field(w, f).clearRetainingCapacity();
        try @field(w, f).appendNTimes(gpa, 0.0, n);
    }
    inline for (.{ "current", "g", "lag" }) |f| {
        @field(w, f).clearRetainingCapacity();
        try @field(w, f).appendNTimes(gpa, 0.0, c.branch_from.items.len);
    }
    w.cap_current.clearRetainingCapacity();
    try w.cap_current.appendNTimes(gpa, 0.0, c.cap_vertex.items.len);
    w.edge_from.clearRetainingCapacity();
    w.edge_to.clearRetainingCapacity();
    w.edge_g.clearRetainingCapacity();
    for (c.branch_from.items, c.branch_to.items, c.branch_ohms.items, c.branch_nh.items, w.g.items, w.lag.items) |a, b, ohms, nh, *g, *lag| {
        const r = ohms * mv_per_ua_ohm;
        g.* = 1.0 / (r + nh / step_ps);
        lag.* = g.* * nh / step_ps;
        try w.edge_from.append(gpa, a);
        try w.edge_to.append(gpa, b);
        try w.edge_g.append(gpa, g.*);
    }
    for (c.cap_vertex.items, c.cap_pf.items) |v, pf| {
        try w.edge_from.append(gpa, v);
        try w.edge_to.append(gpa, 0);
        try w.edge_g.append(gpa, ua_ps_per_mv_pf * pf / step_ps);
    }
    if (!try ldl.factorInto(gpa, n, 0, w.edge_from.items, w.edge_to.items, w.edge_g.items, &w.elim, &w.factor)) return false;
    w.order.clearRetainingCapacity();
    for (0..c.pulse_vertex.items.len) |k| try w.order.append(gpa, @intCast(k));
    std.mem.sort(u32, w.order.items, c, byStart);
    w.active.clearRetainingCapacity();
    try w.active.ensureTotalCapacity(gpa, c.pulse_vertex.items.len);
    assert(w.factor.pivotCount() == n - 1);
    return true;
}

/// One backward-Euler step: the state moves from `t` to `t + h`.
pub fn advance(w: *Walk, c: *const Circuit) void {
    assert(w.drop.items.len == c.vertices);
    assert(w.current.items.len == c.branch_from.items.len);
    w.at += 1;
    const t = w.time();
    const rhs = w.rhs.items;
    const d = w.drop.items;
    // History terms, from the state at `t`, kept in place of the
    // currents: a branch's `g (L/h) i₀`, a capacitor's `(C/h) d₀`.
    @memset(rhs, 0.0);
    for (c.branch_from.items, c.branch_to.items, w.lag.items, w.current.items) |a, b, lag, *i| {
        i.* *= lag;
        rhs[a] -= i.*;
        rhs[b] += i.*;
    }
    const gc_per_pf = ua_ps_per_mv_pf / w.step_ps;
    for (c.cap_vertex.items, c.cap_pf.items, w.cap_current.items) |v, pf, *i| {
        i.* = gc_per_pf * pf * d[v];
        rhs[v] += i.*;
    }
    // The pulses at `t + h`: start the ones begun, drop the ones ended.
    @memset(w.source.items, 0.0);
    const order = w.order.items;
    while (w.next < order.len and c.pulse_start.items[order[w.next]] < t) : (w.next += 1) w.active.appendAssumeCapacity(order[w.next]);
    var kept: usize = 0;
    for (w.active.items) |k| {
        w.source.items[c.pulse_vertex.items[k]] += c.pulseValue(k, t);
        const end = c.pulse_start.items[k] + c.pulse_rise.items[k] + c.pulse_flat.items[k] + c.pulse_fall.items[k];
        if (t >= end) continue;
        w.active.items[kept] = k;
        kept += 1;
    }
    w.active.shrinkRetainingCapacity(kept);
    for (rhs, w.source.items) |*b, s| b.* += s;
    @memcpy(d, rhs);
    ldl.solveInPlace(&w.factor, d);
    for (c.cap_vertex.items, c.cap_pf.items, w.cap_current.items) |v, pf, *i| i.* = gc_per_pf * pf * d[v] - i.*;
    for (c.branch_from.items, c.branch_to.items, w.g.items, w.current.items) |a, b, g, *i| i.* += g * (d[a] - d[b]);
}

// ---- private ----

fn byStart(c: *const Circuit, a: u32, b: u32) bool {
    const sa = c.pulse_start.items[a];
    const sb = c.pulse_start.items[b];
    return sa < sb or (sa == sb and a < b);
}
