//! Static voltage propagation from the declared supplies, conditional on
//! gate voltage, with a threshold drop and the body effect where the deck
//! states them. In: nets, devices, an `IntentMap`, the deck's derived
//! supplies. Out: `NetVoltage`, per net the span of voltages (and domain
//! nominals, and power/ground domain bits) that can reach it through
//! conducting device channels.
//!
//! Model: MOS source to drain and every pin of a resistor, diode or BJT
//! conduct; gates, bulks and capacitors pass nothing; a supply net is fixed
//! at its domain's nominal (power) or 0 V (ground), a derived supply (a
//! charge pump's or regulator's output, `derived_supply`) at its stated
//! range, and each stops propagation. A MOS whose deck row states
//! `on_gate_min` (`on_gate_max`) conducts only while its gate can reach
//! that voltage or more (less), judged on its gate net's range (Calibre
//! PERC's conditional propagation, Siemens white paper 81822, figure 1). A
//! gate no supply could reach even with every channel on is driven from
//! outside, so its switch may conduct; so may a switch whose gate floats.
//!
//! Threshold drop (catalog ERC-F1, report E04): a MOS row stating `vth`
//! passes a level only as far as its gate lets the channel stay on. An
//! n-channel (`on_gate_min`) passes at most `Vmax`, the source voltage at
//! which `Vgs` falls to the threshold, its gate at the top of its range; a
//! p-channel (`on_gate_max`) at least `Vmin`, its gate at the bottom. With
//! `gamma` and `phi` the threshold rises with the source-to-bulk voltage
//! (SPICE level 1's `Vt = vth + gamma (sqrt(phi + Vsb) - sqrt(phi))`, the
//! bulk at the end of its range that lowers the threshold); `Vmax` then
//! solves `V = Vg - Vt(V - Vb)`, a quadratic in `sqrt(phi + V - Vb)`. A
//! range `[lo, hi]` crosses as `[min(lo, Vmax), min(hi, Vmax)]`
//! (n-channel) or `[max(lo, Vmin), max(hi, Vmin)]` (p-channel); a channel
//! that could only turn on below the lowest (above the highest) seeded
//! voltage passes nothing. A free or floating gate has no known top, so its
//! channel drops nothing. The result is the least fixed point. Ported from
//! crates/check/src/erc/voltage.rs; the drop and the derived supplies are
//! new.
//!
//! Contents:
//! - `pub const NetVoltage = struct`, `deinit`, `known(v, net: NetId) bool`, `worstDelta(v, a: NetId, b: NetId) ?f64`,
//!   `powerOf(v, net: NetId) u64`, `groundOf(v, net: NetId) u64`
//! - `pub const DerivedSupplies = struct { net, lo_mv, hi_mv }`, `deinit`
//! - `pub fn isChannel(kind: DeviceKind, role: TerminalRole) bool`
//! - `pub fn propagateInto(gpa: Allocator, nets: *const NetTable, devices: *const DeviceTable, intent: *const IntentMap, out: *NetVoltage) Allocator.Error!void`
//! - `pub fn propagateDerivedInto(gpa: Allocator, nets: *const NetTable, devices: *const DeviceTable, intent: *const IntentMap, derived: *const DerivedSupplies, out: *NetVoltage) Allocator.Error!void`
//! - `pub fn resolveDerivedInto(gpa: Allocator, rows: []const DerivedSupply, ports: *const PortTable, supplies: *const IntentMap, out: *DerivedSupplies) Allocator.Error!void`
//! - `pub fn passHigh(gate_v: f64, vth_v: f64, gamma: f64, phi_v: f64, bulk_v: ?f64) f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const DeviceKind = @import("ingest").deck.DeviceKind;
const net_ = @import("../topology/net.zig");
const NetId = net_.NetId;
const NetTable = net_.NetTable;
const device_ = @import("../topology/device.zig");
const DeviceTable = device_.DeviceTable;
const TerminalRole = device_.TerminalRole;
const isEnd = @import("../topology/ends.zig").isEnd;
const IntentMap = @import("facts.zig").IntentMap;
const PortTable = @import("../topology/port.zig").PortTable;
const DerivedSupply = @import("ingest").deck.DerivedSupply;

/// What each net can see, indexed by `NetId`; every column has one row per
/// net of the extraction `propagateInto` was given.
pub const NetVoltage = struct {
    /// Lowest reachable voltage, mV; `lo > hi` when no supply reaches.
    lo: std.ArrayList(f64) = .empty,
    /// Highest reachable voltage, mV; -inf when no supply reaches.
    hi: std.ArrayList(f64) = .empty,
    /// Lowest domain nominal among the reaching supplies (a ground counts
    /// its domain's nominal here, not 0 V).
    nominal_lo: std.ArrayList(f64) = .empty,
    nominal_hi: std.ArrayList(f64) = .empty,
    /// Bit `d`: a power (ground) supply of domain `d` reaches the net.
    power: std.ArrayList(u64) = .empty,
    ground: std.ArrayList(u64) = .empty,

    pub fn deinit(v: *NetVoltage, gpa: Allocator) void {
        inline for (columns) |f| @field(v, f).deinit(gpa);
    }

    /// Some supply reaches `net`; false for `.none`.
    pub fn known(v: *const NetVoltage, net: NetId) bool {
        if (net == .none) return false;
        const i = @backingInt(net);
        return v.lo.items[i] <= v.hi.items[i];
    }

    /// The largest `|V(a) - V(b)|` the two nets can reach, mV; null unless
    /// both are known.
    pub fn worstDelta(v: *const NetVoltage, a: NetId, b: NetId) ?f64 {
        if (!v.known(a) or !v.known(b)) return null;
        const i = @backingInt(a);
        const j = @backingInt(b);
        return @max(v.hi.items[i] - v.lo.items[j], v.hi.items[j] - v.lo.items[i]);
    }

    pub fn powerOf(v: *const NetVoltage, net: NetId) u64 {
        return if (net == .none) 0 else v.power.items[@backingInt(net)];
    }

    pub fn groundOf(v: *const NetVoltage, net: NetId) u64 {
        return if (net == .none) 0 else v.ground.items[@backingInt(net)];
    }

    const columns = .{ "lo", "hi", "nominal_lo", "nominal_hi", "power", "ground" };

    fn reset(v: *NetVoltage, gpa: Allocator, count: usize) Allocator.Error!void {
        inline for (columns) |f| @field(v, f).clearRetainingCapacity();
        try v.lo.appendNTimes(gpa, inf, count);
        try v.nominal_lo.appendNTimes(gpa, inf, count);
        try v.hi.appendNTimes(gpa, -inf, count);
        try v.nominal_hi.appendNTimes(gpa, -inf, count);
        try v.power.appendNTimes(gpa, 0, count);
        try v.ground.appendNTimes(gpa, 0, count);
    }

    fn range(v: *const NetVoltage, net: usize) Range {
        return .{ .lo = v.lo.items[net], .hi = v.hi.items[net], .nominal_lo = v.nominal_lo.items[net], .nominal_hi = v.nominal_hi.items[net], .power = v.power.items[net], .ground = v.ground.items[net] };
    }

    /// Widens row `net` to cover `with`; true when anything grew.
    fn widen(v: *NetVoltage, net: usize, with: Range) bool {
        const old = v.range(net);
        const new = old.merge(with);
        if (std.meta.eql(new, old)) return false;
        v.lo.items[net] = new.lo;
        v.hi.items[net] = new.hi;
        v.nominal_lo.items[net] = new.nominal_lo;
        v.nominal_hi.items[net] = new.nominal_hi;
        v.power.items[net] = new.power;
        v.ground.items[net] = new.ground;
        return true;
    }
};

/// The deck's derived supplies over extracted nets (`derived_supply`),
/// one row per supply net a run keeps: net `net[i]` is held within
/// `[lo_mv[i], hi_mv[i]]`. Invariant: the columns are parallel, each range
/// finite with its low end at most its high end.
pub const DerivedSupplies = struct {
    net: std.ArrayList(NetId) = .empty,
    lo_mv: std.ArrayList(f64) = .empty,
    hi_mv: std.ArrayList(f64) = .empty,

    pub fn deinit(t: *DerivedSupplies, gpa: Allocator) void {
        t.net.deinit(gpa);
        t.lo_mv.deinit(gpa);
        t.hi_mv.deinit(gpa);
    }
};

const inf = std.math.inf(f64);

/// One net's row of `NetVoltage`.
const Range = struct {
    lo: f64,
    hi: f64,
    nominal_lo: f64,
    nominal_hi: f64,
    power: u64,
    ground: u64,

    /// Nothing reached: the identity of `merge`.
    const empty: Range = .{ .lo = inf, .hi = -inf, .nominal_lo = inf, .nominal_hi = -inf, .power = 0, .ground = 0 };

    fn merge(a: Range, b: Range) Range {
        return .{ .lo = @min(a.lo, b.lo), .hi = @max(a.hi, b.hi), .nominal_lo = @min(a.nominal_lo, b.nominal_lo), .nominal_hi = @max(a.nominal_hi, b.nominal_hi), .power = a.power | b.power, .ground = a.ground | b.ground };
    }
};

/// A MOS switch's gate net, when it conducts, and its threshold drop.
const Switch = struct {
    gate: NetId,
    /// `on_gate_min` (true: an n-channel, conducts at or above `at`) or
    /// `on_gate_max` (a p-channel).
    at_least: bool,
    /// mV.
    at: f64,
    /// `vth`, V; 0 drops nothing.
    vth_v: f64 = 0,
    /// `gamma`, sqrt(V), and `phi`, V; a zero `gamma` has no body effect.
    gamma: f64 = 0,
    phi_v: f64 = 0,
    /// The bulk terminal's net; `.none` without one.
    bulk: NetId = .none,

    /// Null for a channel that always conducts: not a MOS, or no condition.
    fn of(devices: *const DeviceTable, d: u32) ?Switch {
        if (devices.kind.items[d] != .mos) return null;
        const value = if (d < devices.value.items.len) devices.value.items[d] else @import("ingest").deck.DeviceValue{};
        const at_least, const at = if (value.on_gate_min_mv) |v| .{ true, v } else if (value.on_gate_max_mv) |v| .{ false, v } else return null;
        const t = devices.terminalsOf(@fromBackingInt(d));
        var out: Switch = .{ .gate = .none, .at_least = at_least, .at = at };
        for (t.roles, t.nets) |role, net| switch (role) {
            .gate => if (out.gate == .none) {
                out.gate = net;
            },
            .bulk => out.bulk = net,
            else => {},
        };
        if (value.vth_mv) |vth| {
            assert(vth > 0);
            out.vth_v = vth / 1000.0;
            if (value.body_gamma) |gamma| {
                out.gamma = gamma;
                out.phi_v = value.body_phi_mv.? / 1000.0;
                assert(out.gamma > 0 and out.phi_v > 0);
            }
        }
        return out;
    }

    /// The gate's range can turn the switch on; false while unreached.
    fn canTurnOn(s: Switch, v: *const NetVoltage) bool {
        if (!reached(v, s.gate)) return false;
        const g = @backingInt(s.gate);
        return if (s.at_least) v.hi.items[g] >= s.at else v.lo.items[g] <= s.at;
    }

    /// What of `r` crosses the channel, its gate reached: clipped to the
    /// level the threshold lets through, or nothing when that level lies
    /// past `bounds` (the lowest and highest seeded voltages, mV).
    fn pass(s: Switch, v: *const NetVoltage, r: Range, bounds: [2]f64) Range {
        if (s.vth_v == 0 or r.lo > r.hi) return r;
        assert(reached(v, s.gate));
        const g = @backingInt(s.gate);
        const bulk = reached(v, s.bulk);
        var out = r;
        if (s.at_least) {
            const vb: ?f64 = if (bulk) v.hi.items[@backingInt(s.bulk)] / 1000.0 else null;
            const top = 1000.0 * passHigh(v.hi.items[g] / 1000.0, s.vth_v, s.gamma, s.phi_v, vb);
            if (!(top > bounds[0])) return Range.empty;
            out.lo = @min(r.lo, top);
            out.hi = @min(r.hi, top);
        } else {
            // A p-channel is an n-channel with every voltage negated.
            const vb: ?f64 = if (bulk) -v.lo.items[@backingInt(s.bulk)] / 1000.0 else null;
            const bottom = -1000.0 * passHigh(-v.lo.items[g] / 1000.0, s.vth_v, s.gamma, s.phi_v, vb);
            if (!(bottom < bounds[1])) return Range.empty;
            out.lo = @max(r.lo, bottom);
            out.hi = @max(r.hi, bottom);
        }
        assert(out.lo <= out.hi);
        return out;
    }
};

/// What a propagation reads besides the voltages it writes.
const Graph = struct {
    devices: *const DeviceTable,
    /// Per net: a declared or derived supply, fixed.
    supply: []const bool,
    /// Devices on each net, CSR.
    start: []const u32,
    adjacent: []const u32,
    switches: []const ?Switch,
    /// The lowest and highest seeded voltage, mV.
    bounds: [2]f64,

    /// Runs the queued devices to a fixed point: a conducting device widens
    /// each non-supply channel net to the union of what every channel net
    /// passes through it, and a net that grows queues every device on it.
    fn relax(g: Graph, free: []const bool, queue: *std.ArrayList(u32), queued: []bool, out: *NetVoltage) void {
        // Each pop either widens a net toward a value it can only reach
        // finitely often or does nothing; a generous bound catches a loop.
        const max_pops: u64 = (@as(u64, g.devices.len()) + 1) * (@as(u64, g.supply.len) + 1) * 64 + 1024;
        var pops: u64 = 0;
        while (queue.pop()) |d| {
            pops += 1;
            assert(pops <= max_pops);
            queued[d] = false;
            const sw = g.switches[d];
            const on = if (sw) |s| free[d] or s.canTurnOn(out) else true;
            if (!on) continue;
            const kind = g.devices.kind.items[d];
            const t = g.devices.terminalsOf(@fromBackingInt(d));
            var merged = Range.empty;
            for (t.nets, t.roles) |net, role| if (g.onChannel(kind, net, role)) {
                const r = out.range(@backingInt(net));
                // A free gate's top is unknown: its channel drops nothing.
                const passed = if (sw) |s| (if (free[d]) r else s.pass(out, r, g.bounds)) else r;
                merged = merged.merge(passed);
            };
            for (t.nets, t.roles) |net, role| {
                if (!g.onChannel(kind, net, role)) continue;
                const i = @backingInt(net);
                if (g.supply[i] or !out.widen(i, merged)) continue;
                for (g.adjacent[g.start[i]..g.start[i + 1]]) |next| if (!queued[next]) {
                    queued[next] = true;
                    queue.appendAssumeCapacity(next);
                };
            }
        }
    }

    fn onChannel(g: Graph, kind: DeviceKind, net: NetId, role: TerminalRole) bool {
        return net != .none and @backingInt(net) < g.supply.len and isChannel(kind, role);
    }
};

/// A terminal in this role conducts DC through the device.
pub fn isChannel(kind: DeviceKind, role: TerminalRole) bool {
    return switch (kind) {
        .resistor, .diode, .inductor => isEnd(kind, role),
        .capacitor => false,
        .mos, .bjt, .cell => role != .gate and role != .bulk,
    };
}

/// `propagateDerivedInto` with no derived supply.
pub fn propagateInto(gpa: Allocator, nets: *const NetTable, devices: *const DeviceTable, intent: *const IntentMap, out: *NetVoltage) Allocator.Error!void {
    return propagateDerivedInto(gpa, nets, devices, intent, &.{}, out);
}

/// Propagates the declared and the derived supplies over conducting
/// channels; `out` is refilled to `nets.netCount()` rows. Three passes:
/// every channel on and dropping nothing, to find the gates no supply can
/// reach (their switches are free); then the switches judged on their
/// gates, from the supplies alone; then, while a switch's gate is still
/// unreached (it floats), that switch freed and the propagation resumed.
/// Ranges only grow, so this ends.
pub fn propagateDerivedInto(gpa: Allocator, nets: *const NetTable, devices: *const DeviceTable, intent: *const IntentMap, derived: *const DerivedSupplies, out: *NetVoltage) Allocator.Error!void {
    assert(derived.net.items.len == derived.lo_mv.items.len and derived.net.items.len == derived.hi_mv.items.len);
    const count = nets.netCount();
    const n_dev = devices.len();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const supply = try arena.alloc(bool, count);
    @memset(supply, false);
    for (intent.supply_net.items) |net| if (net != .none and @backingInt(net) < count) {
        supply[@backingInt(net)] = true;
    };
    for (derived.net.items) |net| if (net != .none and @backingInt(net) < count) {
        supply[@backingInt(net)] = true;
    };
    // Devices on each net, CSR.
    const start = try arena.alloc(u32, count + 1);
    @memset(start, 0);
    for (devices.terminal_net.items) |net| if (net != .none and @backingInt(net) < count) {
        start[@backingInt(net) + 1] += 1;
    };
    for (1..start.len) |at| start[at] += start[at - 1];
    const fill = try arena.dupe(u32, start);
    const adjacent = try arena.alloc(u32, start[count]);
    for (0..n_dev) |d| for (devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d)))).nets) |net| {
        if (net == .none or @backingInt(net) >= count) continue;
        adjacent[fill[@backingInt(net)]] = @intCast(d);
        fill[@backingInt(net)] += 1;
    };
    const switches = try arena.alloc(?Switch, n_dev);
    for (switches, 0..) |*s, d| s.* = Switch.of(devices, @intCast(d));

    var queue: std.ArrayList(u32) = .empty;
    try queue.ensureTotalCapacity(arena, n_dev);
    const queued = try arena.alloc(bool, n_dev);
    const all_free = try arena.alloc(bool, n_dev);
    @memset(all_free, true);

    // Every channel conducting: which gates any supply can reach at all.
    const bounds = try seed(gpa, intent, derived, count, out);
    const g: Graph = .{ .devices = devices, .supply = supply, .start = start, .adjacent = adjacent, .switches = switches, .bounds = bounds };
    enqueueAll(&queue, queued, n_dev);
    g.relax(all_free, &queue, queued, out);
    const free = try arena.alloc(bool, n_dev);
    for (free, switches) |*f, s| f.* = if (s) |sw| !reached(out, sw.gate) else false;

    _ = try seed(gpa, intent, derived, count, out);
    enqueueAll(&queue, queued, n_dev);
    // Each round frees at least one switch or ends.
    for (0..n_dev + 1) |_| {
        g.relax(free, &queue, queued, out);
        for (switches, 0..) |s, d| {
            const floating = if (s) |sw| !reached(out, sw.gate) else false;
            if (floating and !free[d]) {
                free[d] = true;
                queued[d] = true;
                queue.appendAssumeCapacity(@intCast(d));
            }
        }
        if (queue.items.len == 0) return;
    } else unreachable;
}

/// The deck's derived supplies keyed onto extracted nets; `out` is
/// refilled. A supply goes on every net its name labels, and is dropped
/// when no net carries the name, or when it is made `from` a supply that
/// `supplies` does not hold (switched off in a power state, or not
/// declared), as an intent supply no label carries is.
pub fn resolveDerivedInto(gpa: Allocator, rows: []const DerivedSupply, ports: *const PortTable, supplies: *const IntentMap, out: *DerivedSupplies) Allocator.Error!void {
    out.net.clearRetainingCapacity();
    out.lo_mv.clearRetainingCapacity();
    out.hi_mv.clearRetainingCapacity();
    for (rows) |row| {
        assert(row.min_mv <= row.max_mv);
        if (row.from) |from| {
            const on = for (ports.netsOf(from)) |net| {
                if (supplies.supply(net) != null) break true;
            } else false;
            if (!on) continue;
        }
        for (ports.netsOf(row.net)) |net| {
            try out.net.append(gpa, net);
            try out.lo_mv.append(gpa, row.min_mv);
            try out.hi_mv.append(gpa, row.max_mv);
        }
    }
    assert(out.net.items.len == out.lo_mv.items.len and out.net.items.len == out.hi_mv.items.len);
}

/// The highest voltage an n-channel passes, V: the source voltage `V` at
/// which its gate, at `gate_v`, sits one threshold above it, the threshold
/// `vth_v` raised by the body effect `gamma (sqrt(phi_v + V - bulk_v) -
/// sqrt(phi_v))` while the source is above its bulk. A null bulk, or a
/// zero `gamma`, is no body effect. Never above `gate_v - vth_v`.
pub fn passHigh(gate_v: f64, vth_v: f64, gamma: f64, phi_v: f64, bulk_v: ?f64) f64 {
    assert(vth_v >= 0 and gamma >= 0);
    const plain = gate_v - vth_v;
    const vb = bulk_v orelse return plain;
    if (gamma == 0 or !(plain > vb)) return plain;
    assert(phi_v > 0);
    // With x = sqrt(phi + V - vb): x^2 + gamma x - c = 0, c > phi > 0; the
    // positive root, in the form that never subtracts near-equal numbers.
    const c = plain - vb + gamma * @sqrt(phi_v) + phi_v;
    const x = 2.0 * c / (gamma + @sqrt(gamma * gamma + 4.0 * c));
    const v = vb + x * x - phi_v;
    assert(v <= plain + 1e-9 * @abs(plain) + 1e-12);
    return @min(v, plain);
}

// ---- private ----

/// Every supply's own row, refilled from nothing: a declared supply at its
/// voltage, a derived one at its range. Returns the lowest and highest
/// seeded voltage, mV (`.{ inf, -inf }` when nothing is seeded).
fn seed(gpa: Allocator, intent: *const IntentMap, derived: *const DerivedSupplies, count: u32, out: *NetVoltage) Allocator.Error![2]f64 {
    try out.reset(gpa, count);
    var bounds: [2]f64 = .{ inf, -inf };
    for (intent.supply_net.items, 0..) |net, row| {
        if (net == .none or @backingInt(net) >= count) continue;
        const nominal = intent.supply_voltage.items[row].raw;
        const b = @as(u64, 1) << @intCast(@backingInt(intent.supply_domain.items[row]));
        const volts: f64, const power: u64, const ground: u64 = switch (intent.supply_role.items[row]) {
            .power => .{ nominal, b, 0 },
            .ground => .{ 0.0, 0, b },
        };
        _ = out.widen(@backingInt(net), .{ .lo = volts, .hi = volts, .nominal_lo = nominal, .nominal_hi = nominal, .power = power, .ground = ground });
        bounds = .{ @min(bounds[0], volts), @max(bounds[1], volts) };
    }
    for (derived.net.items, derived.lo_mv.items, derived.hi_mv.items) |net, lo, hi| {
        if (net == .none or @backingInt(net) >= count) continue;
        assert(lo <= hi);
        _ = out.widen(@backingInt(net), .{ .lo = lo, .hi = hi, .nominal_lo = lo, .nominal_hi = hi, .power = 0, .ground = 0 });
        bounds = .{ @min(bounds[0], lo), @max(bounds[1], hi) };
    }
    return bounds;
}

/// Every device queued, device 0 popped first.
fn enqueueAll(queue: *std.ArrayList(u32), queued: []bool, n: u32) void {
    queue.clearRetainingCapacity();
    var d = n;
    while (d > 0) {
        d -= 1;
        queue.appendAssumeCapacity(d);
    }
    @memset(queued, true);
}

/// Some supply reaches `net`, a net of `v`'s extraction.
fn reached(v: *const NetVoltage, net: NetId) bool {
    return net != .none and @backingInt(net) < v.lo.items.len and v.known(net);
}
