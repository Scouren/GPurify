//! The ESD transient: a grounded network of resistor-inductor branches,
//! capacitors to ground and snapback clamps, walked in fixed backward-Euler
//! steps from a stated start. In: a `Network` (SI units: V, A, Ω, H, F,
//! K/W, J/K) and a step. Out: per probe its peak voltage across, per clamp
//! its peak current, peak temperature rise and when it fired.
//!
//! Each step solves the nodal companion network `G v = b` with power/ldl.zig:
//! a branch of `R` and `L` is the conductance `1 / (R + L/h)` with its past
//! current as a source; a capacitor is `C/h` to ground with its past
//! voltage as one; a clamp is its leakage `1 / off_ohms` always and, once
//! on, `1 / on_ohms` behind its holding voltage. The factor is redone only
//! when a clamp changes state.
//!
//! A clamp (a TLP curve reduced to its pieces: trigger, holding, on
//! resistance; symmetric, so a negative pulse mirrors a positive one)
//! fires when the magnitude across it reaches its trigger, and lets go when
//! its on current would flow against its voltage (below its holding).
//! Competitive triggering: when a step carries several off clamps past
//! their triggers, the one that gets there first (the smallest fraction of
//! the step, linear between the two solves; the lower index on a tie)
//! fires alone and the step is solved again, so a clamp that fires first
//! can hold the others below their triggers. Each probe's peak includes
//! its value at every firing, interpolated the same way: the voltage a
//! gate sees as the clamp snaps back. A clamp changes state at most once
//! per step, so a step is solved at most `clamps + 1` times.
//!
//! Self-heating: each clamp's lumped thermal node `C_th dT/dt = P − T/R_th`
//! (`P` the clamp's power, `T` its rise over ambient), stepped by backward
//! Euler with the circuit. Ker and Chen, "Modeling of ESD Protection
//! Devices" and the Wunsch–Bell lumped model (Wunsch and Bell, IEEE Trans.
//! Nucl. Sci., 1968) are the form; no foundry publishes the values.
//!
//! Contents:
//! - `pub const off_ohms: f64`
//! - `pub const Clamp = struct`
//! - `pub const Network = struct`, `deinit`, `reset(n, gpa, vertices, ground, start) Allocator.Error!void`, `vertex(n, gpa, start) Allocator.Error!u32`,
//!   `branch(n, gpa, a, b, ohms, henries)`, `capacitor(n, gpa, v, farads)`, `clamp(n, gpa, a, b, model) Allocator.Error!void`, `probe(n, gpa, a, b)`
//! - `pub const Result = struct`, `deinit`
//! - `pub const Work = struct`, `deinit`
//! - `pub fn simulateInto(gpa: Allocator, net: *const Network, step: f64, steps: u32, work: *Work, out: *Result) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const power = @import("../../power/root.zig");
const ElimGraph = power.elim.ElimGraph;
const Factor = power.ldl.Factor;

/// The resistance of an off clamp, and of a protected device's gate, Ω:
/// every vertex keeps a path to ground, and 1 kV across leaks 1 µA.
pub const off_ohms: f64 = 1e9;

/// One clamp's model. Invariant: `0 ≤ holding ≤ trigger`, `on_ohms > 0`;
/// a thermal node when `thermal_resistance` and `heat_capacity` are both
/// positive, none when either is zero.
pub const Clamp = struct {
    /// V.
    trigger: f64,
    /// V.
    holding: f64,
    /// Ω.
    on_ohms: f64,
    /// K/W.
    thermal_resistance: f64 = 0,
    /// J/K.
    heat_capacity: f64 = 0,
};

/// The circuit, SoA per element. Vertex `ground` is the 0 V reference;
/// `start` is each vertex's voltage at time zero (a capacitor starts at
/// its vertex's; every inductor at 0 A). Invariant: every column of one
/// element kind is as long as the others of that kind.
pub const Network = struct {
    ground: u32 = 0,
    start: std.ArrayList(f64) = .empty,
    branch_from: std.ArrayList(u32) = .empty,
    branch_to: std.ArrayList(u32) = .empty,
    branch_ohms: std.ArrayList(f64) = .empty,
    branch_henries: std.ArrayList(f64) = .empty,
    cap_vertex: std.ArrayList(u32) = .empty,
    cap_farads: std.ArrayList(f64) = .empty,
    clamp_from: std.ArrayList(u32) = .empty,
    clamp_to: std.ArrayList(u32) = .empty,
    clamp_model: std.ArrayList(Clamp) = .empty,
    probe_from: std.ArrayList(u32) = .empty,
    probe_to: std.ArrayList(u32) = .empty,

    pub fn deinit(n: *Network, gpa: Allocator) void {
        n.start.deinit(gpa);
        n.branch_from.deinit(gpa);
        n.branch_to.deinit(gpa);
        n.branch_ohms.deinit(gpa);
        n.branch_henries.deinit(gpa);
        n.cap_vertex.deinit(gpa);
        n.cap_farads.deinit(gpa);
        n.clamp_from.deinit(gpa);
        n.clamp_to.deinit(gpa);
        n.clamp_model.deinit(gpa);
        n.probe_from.deinit(gpa);
        n.probe_to.deinit(gpa);
    }

    /// Empties the network to `vertices` vertices starting at `start` V,
    /// the ground among them at 0 V.
    pub fn reset(n: *Network, gpa: Allocator, vertices: u32, ground: u32, start: f64) Allocator.Error!void {
        assert(ground < vertices);
        assert(std.math.isFinite(start));
        const info = @typeInfo(Network).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            if (T != u32) @field(n, name).clearRetainingCapacity();
        }
        n.ground = ground;
        try n.start.appendNTimes(gpa, start, vertices);
        n.start.items[ground] = 0;
    }

    /// A new vertex starting at `start` V; its index.
    pub fn vertex(n: *Network, gpa: Allocator, start: f64) Allocator.Error!u32 {
        assert(std.math.isFinite(start));
        assert(n.start.items.len < std.math.maxInt(u32));
        try n.start.append(gpa, start);
        return @intCast(n.start.items.len - 1);
    }

    /// A branch of `ohms` (positive) in series with `henries` (zero or
    /// more) from `a` to `b`.
    pub fn branch(n: *Network, gpa: Allocator, a: u32, b: u32, ohms: f64, henries: f64) Allocator.Error!void {
        assert(a < n.start.items.len and b < n.start.items.len);
        assert(ohms > 0 and std.math.isFinite(ohms) and henries >= 0 and std.math.isFinite(henries));
        try n.branch_from.append(gpa, a);
        try n.branch_to.append(gpa, b);
        try n.branch_ohms.append(gpa, ohms);
        try n.branch_henries.append(gpa, henries);
    }

    /// `farads` (positive) from `v` to the ground.
    pub fn capacitor(n: *Network, gpa: Allocator, v: u32, farads: f64) Allocator.Error!void {
        assert(v < n.start.items.len and v != n.ground);
        assert(farads > 0 and std.math.isFinite(farads));
        try n.cap_vertex.append(gpa, v);
        try n.cap_farads.append(gpa, farads);
    }

    /// A clamp of `model` from `a` to `b`.
    pub fn clamp(n: *Network, gpa: Allocator, a: u32, b: u32, model: Clamp) Allocator.Error!void {
        assert(a < n.start.items.len and b < n.start.items.len);
        assert(model.holding >= 0 and model.trigger >= model.holding and model.on_ohms > 0);
        try n.clamp_from.append(gpa, a);
        try n.clamp_to.append(gpa, b);
        try n.clamp_model.append(gpa, model);
    }

    /// A probe of the voltage from `a` to `b` (it draws no current).
    pub fn probe(n: *Network, gpa: Allocator, a: u32, b: u32) Allocator.Error!void {
        assert(a < n.start.items.len and b < n.start.items.len);
        assert(n.probe_from.items.len == n.probe_to.items.len);
        try n.probe_from.append(gpa, a);
        try n.probe_to.append(gpa, b);
    }

    fn vertexCount(n: *const Network) u32 {
        return @intCast(n.start.items.len);
    }
};

/// One walk's results. Invariant: the probe column has one row per probe,
/// the clamp columns one per clamp; `trace` one row per step when asked.
pub const Result = struct {
    /// V, the largest magnitude.
    probe_peak: std.ArrayList(f64) = .empty,
    /// A, the largest magnitude (leakage included).
    clamp_peak: std.ArrayList(f64) = .empty,
    /// K, the largest rise over ambient; 0 without a thermal node.
    clamp_rise: std.ArrayList(f64) = .empty,
    /// s, when the clamp first fired; null when it never did.
    clamp_fired: std.ArrayList(?f64) = .empty,
    /// Probe 0's voltage at the end of each step, when `trace` is set.
    trace: std.ArrayList(f64) = .empty,

    pub fn deinit(r: *Result, gpa: Allocator) void {
        r.probe_peak.deinit(gpa);
        r.clamp_peak.deinit(gpa);
        r.clamp_rise.deinit(gpa);
        r.clamp_fired.deinit(gpa);
        r.trace.deinit(gpa);
    }
};

/// What one walk reuses: the state, the factor and its scratch.
pub const Work = struct {
    /// Record probe 0 per step into `Result.trace`.
    trace: bool = false,
    v: std.ArrayList(f64) = .empty,
    x: std.ArrayList(f64) = .empty,
    current: std.ArrayList(f64) = .empty,
    on: std.ArrayList(bool) = .empty,
    sign: std.ArrayList(f64) = .empty,
    changed: std.ArrayList(bool) = .empty,
    rise: std.ArrayList(f64) = .empty,
    from: std.ArrayList(u32) = .empty,
    to: std.ArrayList(u32) = .empty,
    conductance: std.ArrayList(f64) = .empty,
    elim: ElimGraph = .{},
    factor: Factor = .{},

    pub fn deinit(w: *Work, gpa: Allocator) void {
        w.v.deinit(gpa);
        w.x.deinit(gpa);
        w.current.deinit(gpa);
        w.on.deinit(gpa);
        w.sign.deinit(gpa);
        w.changed.deinit(gpa);
        w.rise.deinit(gpa);
        w.from.deinit(gpa);
        w.to.deinit(gpa);
        w.conductance.deinit(gpa);
        w.elim.deinit(gpa);
        w.factor.deinit(gpa);
    }
};

const Fire = struct { clamp: usize, theta: f64 };

/// Walks `net` for `steps` steps of `step` s from its start, filling
/// `out`. False when some vertex has no path to ground (the step's system
/// is singular); `out` is then partial. Asserts a positive finite step and
/// at least one step.
pub fn simulateInto(gpa: Allocator, net: *const Network, step: f64, steps: u32, work: *Work, out: *Result) Allocator.Error!bool {
    assert(step > 0 and std.math.isFinite(step));
    assert(steps > 0);
    const clamps = net.clamp_model.items.len;
    const n = net.vertexCount();
    try fill(f64, gpa, &work.v, net.start.items);
    try fill(f64, gpa, &work.x, net.start.items);
    try zeroed(f64, gpa, &work.current, net.branch_ohms.items.len, 0);
    try zeroed(bool, gpa, &work.on, clamps, false);
    try zeroed(f64, gpa, &work.sign, clamps, 0);
    try zeroed(bool, gpa, &work.changed, clamps, false);
    try zeroed(f64, gpa, &work.rise, clamps, 0);
    try zeroed(f64, gpa, &out.probe_peak, net.probe_from.items.len, 0);
    try zeroed(f64, gpa, &out.clamp_peak, clamps, 0);
    try zeroed(f64, gpa, &out.clamp_rise, clamps, 0);
    try zeroed(?f64, gpa, &out.clamp_fired, clamps, null);
    out.trace.clearRetainingCapacity();
    var stale = true;
    for (0..steps) |k| {
        @memset(work.changed.items, false);
        const t0 = @as(f64, @floatFromInt(k)) * step;
        var solves: usize = 0;
        while (true) : (solves += 1) {
            assert(solves <= clamps);
            if (stale) {
                if (!try factor(gpa, net, step, work)) return false;
                stale = false;
            }
            rhs(net, step, work);
            power.ldl.solveInPlace(&work.factor, work.x.items);
            if (first(net, work)) |fire| {
                const c = fire.clamp;
                peaks(net, work, fire.theta, out);
                work.on.items[c] = true;
                work.sign.items[c] = if (across(net.clamp_from.items[c], net.clamp_to.items[c], work.x.items) < 0) -1 else 1;
                work.changed.items[c] = true;
                if (out.clamp_fired.items[c] == null) out.clamp_fired.items[c] = t0 + fire.theta * step;
                stale = true;
                continue;
            }
            if (letGo(net, work)) {
                stale = true;
                continue;
            }
            break;
        }
        accept(net, step, work, out);
        if (work.trace) try out.trace.append(gpa, across(net.probe_from.items[0], net.probe_to.items[0], work.v.items));
    }
    assert(work.v.items.len == n);
    return true;
}

// ---- private ----

fn fill(comptime T: type, gpa: Allocator, list: *std.ArrayList(T), from: []const T) Allocator.Error!void {
    list.clearRetainingCapacity();
    try list.appendSlice(gpa, from);
    assert(list.items.len == from.len);
}

fn zeroed(comptime T: type, gpa: Allocator, list: *std.ArrayList(T), len: usize, value: T) Allocator.Error!void {
    list.clearRetainingCapacity();
    try list.appendNTimes(gpa, value, len);
    assert(list.items.len == len);
}

fn across(a: u32, b: u32, v: []const f64) f64 {
    assert(a < v.len and b < v.len);
    return v[a] - v[b];
}

fn branchConductance(ohms: f64, henries: f64, step: f64) f64 {
    const g = 1.0 / (ohms + henries / step);
    assert(g > 0 and std.math.isFinite(g));
    return g;
}

fn clampConductance(model: Clamp, on: bool) f64 {
    const g = 1.0 / off_ohms + if (on) 1.0 / model.on_ohms else 0.0;
    assert(g > 0);
    return g;
}

/// Factorises the step's conductances under the clamps' present states.
fn factor(gpa: Allocator, net: *const Network, step: f64, work: *Work) Allocator.Error!bool {
    work.from.clearRetainingCapacity();
    work.to.clearRetainingCapacity();
    work.conductance.clearRetainingCapacity();
    for (net.branch_from.items, net.branch_to.items, net.branch_ohms.items, net.branch_henries.items) |a, b, r, l| {
        try work.from.append(gpa, a);
        try work.to.append(gpa, b);
        try work.conductance.append(gpa, branchConductance(r, l, step));
    }
    for (net.cap_vertex.items, net.cap_farads.items) |v, c| {
        try work.from.append(gpa, v);
        try work.to.append(gpa, net.ground);
        try work.conductance.append(gpa, c / step);
    }
    for (net.clamp_from.items, net.clamp_to.items, net.clamp_model.items, work.on.items) |a, b, m, on| {
        try work.from.append(gpa, a);
        try work.to.append(gpa, b);
        try work.conductance.append(gpa, clampConductance(m, on));
    }
    assert(work.from.items.len == work.conductance.items.len);
    return power.ldl.factorInto(gpa, net.vertexCount(), net.ground, work.from.items, work.to.items, work.conductance.items, &work.elim, &work.factor);
}

/// The step's injections into `work.x`, from the last accepted state.
fn rhs(net: *const Network, step: f64, work: *Work) void {
    const x = work.x.items;
    assert(x.len == work.v.items.len);
    @memset(x, 0);
    for (net.branch_from.items, net.branch_to.items, net.branch_ohms.items, net.branch_henries.items, work.current.items) |a, b, r, l, i| {
        if (l == 0) continue;
        const past = branchConductance(r, l, step) * (l / step) * i;
        x[a] -= past;
        x[b] += past;
    }
    for (net.cap_vertex.items, net.cap_farads.items) |v, c| x[v] += c / step * work.v.items[v];
    for (net.clamp_from.items, net.clamp_to.items, net.clamp_model.items, work.on.items, work.sign.items) |a, b, m, on, s| {
        if (!on) continue;
        const held = s * m.holding / m.on_ohms;
        x[a] += held;
        x[b] -= held;
    }
    assert(std.math.isFinite(x[net.ground]));
}

/// The off clamp this step carries past its trigger first, and how far
/// into the step; null when none.
fn first(net: *const Network, work: *const Work) ?Fire {
    var best: ?Fire = null;
    for (net.clamp_from.items, net.clamp_to.items, net.clamp_model.items, work.on.items, work.changed.items, 0..) |a, b, m, on, changed, c| {
        if (on or changed) continue;
        const was = @abs(across(a, b, work.v.items));
        const now = @abs(across(a, b, work.x.items));
        if (!(now >= m.trigger)) continue;
        const theta = if (was >= m.trigger) 0.0 else (m.trigger - was) / (now - was);
        assert(theta >= 0 and theta <= 1);
        if (best == null or theta < best.?.theta) best = .{ .clamp = c, .theta = theta };
    }
    return best;
}

/// Turns off every on clamp whose on current flows against its voltage
/// (and that did not fire this step); true when any did.
fn letGo(net: *const Network, work: *Work) bool {
    var any = false;
    for (net.clamp_from.items, net.clamp_to.items, net.clamp_model.items, work.on.items, work.sign.items, work.changed.items) |a, b, m, *on, s, *changed| {
        if (!on.* or changed.*) continue;
        if (s * across(a, b, work.x.items) - m.holding >= 0) continue;
        on.* = false;
        changed.* = true;
        any = true;
    }
    assert(work.on.items.len == work.changed.items.len);
    return any;
}

/// Each probe's peak against its value `theta` of the way from the last
/// accepted state to this solve.
fn peaks(net: *const Network, work: *const Work, theta: f64, out: *Result) void {
    assert(theta >= 0 and theta <= 1);
    assert(out.probe_peak.items.len == net.probe_from.items.len);
    for (net.probe_from.items, net.probe_to.items, out.probe_peak.items) |a, b, *peak| {
        const was = across(a, b, work.v.items);
        const now = across(a, b, work.x.items);
        peak.* = @max(peak.*, @abs(was + theta * (now - was)));
    }
}

/// Takes the solve as the step's end: peaks, clamp currents and heat,
/// inductor currents, then the state.
fn accept(net: *const Network, step: f64, work: *Work, out: *Result) void {
    const x = work.x.items;
    peaks(net, work, 1, out);
    for (net.clamp_from.items, net.clamp_to.items, net.clamp_model.items, work.on.items, work.sign.items, work.rise.items, out.clamp_peak.items, out.clamp_rise.items) |a, b, m, on, s, *rise, *peak, *hot| {
        const v = across(a, b, x);
        const i = v / off_ohms + if (on) (v - s * m.holding) / m.on_ohms else 0.0;
        peak.* = @max(peak.*, @abs(i));
        if (m.thermal_resistance > 0 and m.heat_capacity > 0) {
            const tau = m.thermal_resistance * m.heat_capacity;
            rise.* = (rise.* + step * @abs(v * i) / m.heat_capacity) / (1 + step / tau);
            hot.* = @max(hot.*, rise.*);
        }
    }
    for (net.branch_from.items, net.branch_to.items, net.branch_ohms.items, net.branch_henries.items, work.current.items) |a, b, r, l, *i| {
        const g = branchConductance(r, l, step);
        i.* = g * across(a, b, x) + g * (l / step) * i.*;
    }
    @memcpy(work.v.items, x);
    assert(std.math.isFinite(x[net.ground]));
}

// ---- tests ----

const testing = std.testing;
const gpa_t = testing.allocator;

/// A charged capacitor `c` at `v0` on vertex 1, ground 0.
fn charged(n: *Network, v0: f64, c: f64) !u32 {
    try n.reset(gpa_t, 2, 0, 0);
    n.start.items[1] = v0;
    try n.capacitor(gpa_t, 1, c);
    return 1;
}

test "an RC discharge follows V0 e^(-t/RC)" {
    // Oracle: closed form, v(t) = V0 e^(-t/τ). Backward Euler's error at
    // h/τ = 1e-3 is at most (h/τ)/2 · V0/e ≈ 1.8e-4 V0.
    var n: Network = .{};
    defer n.deinit(gpa_t);
    const s = try charged(&n, 10, 100e-12);
    try n.branch(gpa_t, s, 0, 1500, 0);
    try n.probe(gpa_t, s, 0);
    var w: Work = .{ .trace = true };
    defer w.deinit(gpa_t);
    var r: Result = .{};
    defer r.deinit(gpa_t);
    const tau: f64 = 1500 * 100e-12;
    const h = tau / 1000;
    try testing.expect(try simulateInto(gpa_t, &n, h, 3000, &w, &r));
    for (r.trace.items, 1..) |v, k| try testing.expectApproxEqAbs(10 * @exp(-@as(f64, @floatFromInt(k)) * h / tau), v, 2.5e-3);
}

test "a series RLC rings as its closed form" {
    // Oracle: closed form of the underdamped series RLC from a charged C:
    // v(t) = V0 e^(-αt) (cos ωt + α/ω sin ωt), α = R/2L, ω² = 1/LC − α².
    // At 10 000 steps per ring period backward Euler's damping costs
    // under 0.3 % of V0 over two periods.
    var n: Network = .{};
    defer n.deinit(gpa_t);
    const r_ohm: f64 = 10.0;
    const l_h: f64 = 5e-9;
    const c_f: f64 = 10e-12;
    const s = try charged(&n, 100, c_f);
    try n.branch(gpa_t, s, 0, r_ohm, l_h);
    try n.probe(gpa_t, s, 0);
    var w: Work = .{ .trace = true };
    defer w.deinit(gpa_t);
    var r: Result = .{};
    defer r.deinit(gpa_t);
    const alpha = r_ohm / (2 * l_h);
    const omega = @sqrt(1 / (l_h * c_f) - alpha * alpha);
    const h = 2 * std.math.pi / omega / 10_000;
    try testing.expect(try simulateInto(gpa_t, &n, h, 20_000, &w, &r));
    for (r.trace.items, 1..) |v, k| {
        const t = @as(f64, @floatFromInt(k)) * h;
        const want = 100 * @exp(-alpha * t) * (@cos(omega * t) + alpha / omega * @sin(omega * t));
        try testing.expectApproxEqAbs(want, v, 0.3);
    }
}

/// An HBM-like source (`c` at `v0` behind `rs`) onto pad vertex 2.
fn source(n: *Network, v0: f64, rs: f64, c: f64) !u32 {
    try n.reset(gpa_t, 3, 0, 0);
    n.start.items[1] = v0;
    try n.capacitor(gpa_t, 1, c);
    try n.branch(gpa_t, 1, 2, rs, 0);
    return 2;
}

test "a snapback clamp: the gate sees the trigger, then the holding voltage plus the on drop" {
    // Oracle: closed form. A 100 pF source at V0 behind 1500 Ω onto a pad
    // with a clamp (trigger 8 V, holding 4 V, 2 Ω) and a probe across it.
    // The pad rises to the trigger in the first step, where the gate sees
    // exactly 8 V; then the pad sits at Vh + Ron (V0 − Vh)/(Rs + Ron), the
    // source barely discharged (h/τ = 1e-4). At 2 kV that is 6.66 V, under
    // the trigger; at 4 kV, 9.32 V, over it.
    for ([_]f64{ 2000, 4000 }) |v0| {
        var n: Network = .{};
        defer n.deinit(gpa_t);
        const pad = try source(&n, v0, 1500, 100e-12);
        try n.clamp(gpa_t, pad, 0, .{ .trigger = 8, .holding = 4, .on_ohms = 2 });
        try n.probe(gpa_t, pad, 0);
        var w: Work = .{};
        defer w.deinit(gpa_t);
        var r: Result = .{};
        defer r.deinit(gpa_t);
        const tau = 1502 * 100e-12;
        try testing.expect(try simulateInto(gpa_t, &n, tau * 1e-4, 50_000, &w, &r));
        const on = 4 + 2 * (v0 - 4) / 1502;
        try testing.expectApproxEqRel(@max(8, on), r.probe_peak.items[0], 2e-4);
        try testing.expectApproxEqRel((v0 - 4) / 1502, r.clamp_peak.items[0], 2e-4);
        try testing.expect(r.clamp_fired.items[0].? < tau * 1e-4);
    }
}

test "competitive triggering: of two clamps the lower trigger fires and holds the other off" {
    // Oracle: model relation. Two clamps across one pad, triggers 5 V and
    // 8 V, holding 2 V, 1 Ω: the 5 V clamp fires first and pins the pad
    // to about 2 + 1 · 1.33 V, below 8 V, so the other never fires and
    // carries only leakage. Metamorphic: listing the clamps the other way
    // round changes nothing but the indices.
    for ([_]bool{ false, true }) |swap| {
        var n: Network = .{};
        defer n.deinit(gpa_t);
        const pad = try source(&n, 2000, 1500, 100e-12);
        const low: Clamp = .{ .trigger = 5, .holding = 2, .on_ohms = 1 };
        const high: Clamp = .{ .trigger = 8, .holding = 2, .on_ohms = 1 };
        try n.clamp(gpa_t, pad, 0, if (swap) high else low);
        try n.clamp(gpa_t, pad, 0, if (swap) low else high);
        try n.probe(gpa_t, pad, 0);
        var w: Work = .{};
        defer w.deinit(gpa_t);
        var r: Result = .{};
        defer r.deinit(gpa_t);
        try testing.expect(try simulateInto(gpa_t, &n, 1e-11, 20_000, &w, &r));
        const l: usize = if (swap) 1 else 0;
        try testing.expect(r.clamp_fired.items[l] != null);
        try testing.expectEqual(@as(?f64, null), r.clamp_fired.items[1 - l]);
        try testing.expect(r.clamp_peak.items[1 - l] < 1e-8);
        try testing.expectApproxEqRel(@as(f64, 5), r.probe_peak.items[0], 1e-9);
    }
}

test "a clamp's lumped thermal node follows its closed form under the decaying pulse" {
    // Oracle: closed form. The clamp (holding 0, 10 Ω) on from the first
    // step carries i = V0/(Rs + Ron) e^(-t/τ), so P = P0 e^(-at), a = 2/τ;
    // C dT/dt = P − T/R gives T(t) = (P0/C) (e^(-at) − e^(-t/τth)) /
    // (1/τth − a), peaking at t* = ln(a τth)/(a − 1/τth). Backward Euler at
    // h = τ/2000 reads the peak within 0.2 %.
    var n: Network = .{};
    defer n.deinit(gpa_t);
    const pad = try source(&n, 100, 1490, 100e-12);
    const rth: f64 = 2000.0;
    const cth: f64 = 1e-10;
    try n.clamp(gpa_t, pad, 0, .{ .trigger = 0.5, .holding = 0, .on_ohms = 10, .thermal_resistance = rth, .heat_capacity = cth });
    var w: Work = .{};
    defer w.deinit(gpa_t);
    var r: Result = .{};
    defer r.deinit(gpa_t);
    const tau: f64 = 1500 * 100e-12;
    try testing.expect(try simulateInto(gpa_t, &n, tau / 2000, 20_000, &w, &r));
    const p0 = (100.0 / 1500.0) * (100.0 / 1500.0) * 10;
    const a = 2 / tau;
    const tth = rth * cth;
    const t_star = @log(a * tth) / (a - 1 / tth);
    const peak = p0 / cth * (@exp(-a * t_star) - @exp(-t_star / tth)) / (1 / tth - a);
    try testing.expectApproxEqRel(peak, r.clamp_rise.items[0], 2e-3);
}

test "a vertex with no path to ground refuses the walk" {
    // Oracle: spec. Vertex 2 hangs on nothing: its voltage is undetermined.
    var n: Network = .{};
    defer n.deinit(gpa_t);
    try n.reset(gpa_t, 3, 0, 0);
    try n.branch(gpa_t, 1, 0, 1, 0);
    var w: Work = .{};
    defer w.deinit(gpa_t);
    var r: Result = .{};
    defer r.deinit(gpa_t);
    try testing.expect(!try simulateInto(gpa_t, &n, 1e-12, 1, &w, &r));
}
