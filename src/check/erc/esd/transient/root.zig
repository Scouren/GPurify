//! The ESD transient (`esd_transient`, catalog ERC-C7 to ERC-C9, reports
//! E13 and E14): each pin of a row's pad layer zapped, in turn, against
//! every declared supply its clamps reach, by the row's pulse, walked in
//! time (engine.zig) through the pin's network: the conductors' resistance
//! and, with `bus_inductance`, their inductance per length; every clamp
//! the deck's snapback model (trigger, holding, on resistance) with its
//! lumped thermal node; every protected device a probe across its
//! terminals. Out: a protected device whose voltage across peaks past its
//! failure voltage, a clamp whose current peaks past its failure current
//! (the TLP `It2`), a clamp whose temperature rise peaks past the row's
//! limit; one `RuleRun` per row, `examined` counting pin and supply pairs.
//!
//! The pulses. HBM: the ANSI/ESDA/JEDEC JS-001 equivalent circuit, 100 pF
//! charged to `voltage` discharging through 1500 Ω into the pin, the
//! supply grounded; its rise-time parasitics are left out (the pin steps).
//! CDM (ANSI/ESDA/JEDEC JS-002's field-induced discharge): the whole die
//! charged to `voltage`, its charge on `body_capacitance` from the
//! supply (the substrate) to the ground plane, discharging through the
//! clamps to the pin and out through `package_inductance` and
//! `discharge_resistance` to ground. Neither standard's device values
//! (clamp curves, package, body) are public: the deck states them all.
//!
//! The walk: `steps` backward-Euler steps over a window, 1 µs for HBM
//! (6.7 time constants of its source) and ten of the CDM discharge's time
//! constants (the larger of `R C` and `√(L C)`) for CDM.
//!
//! Contents:
//! - `pub const Pulse = enum(u8)`, `pub const EsdTransientTable`
//! - `pub const hbm_farads: f64`, `pub const hbm_ohms: f64`, `pub const hbm_window: f64`, `pub const steps: u32`
//! - `pub fn checkEsdTransient(r: Record, design: Design, intent: *const IntentMap, process: Process, t: *const EsdTransientTable) Allocator.Error!void`
//! - `pub const engine` (engine.zig): the circuit walk
//! - `pub const Elements = struct`, `deinit`
//! - `pub fn networkInto(gpa: Allocator, design: Design, process: Process, t: *const EsdTransientTable, row: usize, stress: *const StressGrid, net: *engine.Network, elements: *Elements) Allocator.Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const PolyId = geom.PolyId;
const report = @import("../../../report.zig");
const Measurement = report.Measurement;
const Outcome = report.Outcome;
const Severity = report.Severity;
const Millivolts = report.Millivolts;
const Microamps = report.Microamps;
const Ohms = report.Ohms;
const NetId = @import("../../../topology/net.zig").NetId;
const DeviceId = @import("../../../topology/device.zig").DeviceId;
const head_ = @import("../../head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const IntentMap = @import("../../facts.zig").IntentMap;
const power = @import("../../power/root.zig");
const Process = power.grid.Process;
const PowerDiag = power.grid.PowerDiag;
const StressGrid = power.extract.StressGrid;
const clamp_reach = @import("../../clamp_reach.zig");
const path = @import("../path.zig");
const window = @import("../window.zig");
pub const engine = @import("engine.zig");

/// The discharge a row applies.
pub const Pulse = enum(u8) { hbm, cdm };

/// `esd_transient` rows. Per row: the pad layer, the pulse and its
/// voltage; the clamp models (CSR by `clamp_start`) and, aligned with
/// them, each one's trigger, holding, on resistance, failure current and
/// thermal node (K/W and pJ/K; 0 for none); the temperature-rise limit,
/// K; the protected models (CSR) with a failure voltage each; the bus
/// inductance, pH/µm (0 for none); and the CDM values (package nH, body aF,
/// discharge resistance), 0 or null on an HBM row.
pub const EsdTransientTable = struct {
    head: RuleHead = .{},
    pad: std.ArrayList(LayerId) = .empty,
    pulse: std.ArrayList(Pulse) = .empty,
    voltage: std.ArrayList(Millivolts) = .empty,
    clamp_start: std.ArrayList(u32) = .empty,
    clamp: std.ArrayList(StrId) = .empty,
    trigger: std.ArrayList(Millivolts) = .empty,
    holding: std.ArrayList(Millivolts) = .empty,
    on_resistance: std.ArrayList(Ohms) = .empty,
    failure_current: std.ArrayList(Microamps) = .empty,
    thermal_resistance: std.ArrayList(f64) = .empty,
    heat_capacity: std.ArrayList(f64) = .empty,
    max_temperature_rise: std.ArrayList(?f64) = .empty,
    protected_start: std.ArrayList(u32) = .empty,
    protected: std.ArrayList(StrId) = .empty,
    failure: std.ArrayList(Millivolts) = .empty,
    bus_inductance: std.ArrayList(f64) = .empty,
    package_inductance: std.ArrayList(f64) = .empty,
    body_capacitance: std.ArrayList(f64) = .empty,
    discharge_resistance: std.ArrayList(?Ohms) = .empty,
};

/// The JS-001 HBM source: its capacitance, F, and series resistance, Ω.
pub const hbm_farads: f64 = 100e-12;
pub const hbm_ohms: f64 = 1500;
/// How long an HBM zap is followed, s.
pub const hbm_window: f64 = 1e-6;
/// Steps per zap. With the window above, an HBM step is 0.25 ns, 1/600
/// of the source's time constant; a CDM step is 1/400 of its own.
pub const steps: u32 = 4000;

/// Which device each engine clamp and probe stands for.
pub const Elements = struct {
    clamp_device: std.ArrayList(DeviceId) = .empty,
    probe_device: std.ArrayList(DeviceId) = .empty,
    vertex: std.ArrayList(u32) = .empty,

    pub fn deinit(e: *Elements, gpa: Allocator) void {
        e.clamp_device.deinit(gpa);
        e.probe_device.deinit(gpa);
        e.vertex.deinit(gpa);
    }
};

/// Per device, the worst over a row's zaps (null: never in a network).
const Worst = struct {
    across: std.ArrayList(?f64) = .empty,
    current: std.ArrayList(?f64) = .empty,
    rise: std.ArrayList(?f64) = .empty,

    fn deinit(w: *Worst, gpa: Allocator) void {
        w.across.deinit(gpa);
        w.current.deinit(gpa);
        w.rise.deinit(gpa);
    }

    fn reset(w: *Worst, gpa: Allocator, devices: usize) Allocator.Error!void {
        inline for (.{ &w.across, &w.current, &w.rise }) |col| {
            col.clearRetainingCapacity();
            try col.appendNTimes(gpa, null, devices);
        }
        assert(w.across.items.len == devices and w.rise.items.len == devices);
    }
};

/// What one row keeps across its zaps.
const Scratch = struct {
    walk: clamp_reach.Walk = .{},
    nets: std.ArrayList(NetId) = .empty,
    devices: std.ArrayList(DeviceId) = .empty,
    pins: std.ArrayList(PolyId) = .empty,
    stress: StressGrid = .{},
    net: engine.Network = .{},
    elements: Elements = .{},
    work: engine.Work = .{},
    result: engine.Result = .{},
    worst: Worst = .{},

    fn deinit(s: *Scratch, gpa: Allocator) void {
        s.walk.deinit(gpa);
        s.nets.deinit(gpa);
        s.devices.deinit(gpa);
        s.pins.deinit(gpa);
        s.stress.deinit(gpa);
        s.net.deinit(gpa);
        s.elements.deinit(gpa);
        s.work.deinit(gpa);
        s.result.deinit(gpa);
        s.worst.deinit(gpa);
    }
};

/// Skips every row without usable intent (the supplies are the
/// grounds), else zaps every pin of every row.
pub fn checkEsdTransient(r: Record, design: Design, intent: *const IntentMap, process: Process, t: *const EsdTransientTable) Allocator.Error!void {
    assert(t.pad.items.len == t.head.len());
    assert(t.clamp_start.items.len == if (t.head.len() == 0) @as(usize, 0) else t.head.len() + 1);
    if (!intent.isUsable()) return r.skipRows(&t.head);
    const gpa = r.gpa;
    var s: Scratch = .{};
    defer s.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        try s.worst.reset(gpa, design.devices.len());
        var examined: u64 = 0;
        var outcome: Outcome = .ran;
        const pads = design.store.polysOnLayer(t.pad.items[row]);
        pins: for (pads.start..pads.end) |p| {
            const pin: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
            const net = design.nets.netOf(pin);
            if (net == .none or design.nets.holes.isHole(pin)) continue;
            try clamp_reach.clampReachInto(gpa, design, intent, clampsOf(t, row), net, &s.walk);
            s.nets.clearRetainingCapacity();
            try s.nets.appendSlice(gpa, s.walk.reached.items);
            std.mem.sortUnstable(NetId, s.nets.items, {}, lessNet);
            try path.clampDevicesInto(gpa, design, intent, clampsOf(t, row), s.nets.items, &s.devices);
            try window.protectedInto(gpa, design, protectedOf(t, row), s.nets.items, &s.devices);
            for (s.nets.items) |sink| {
                if (sink == net or intent.supply(sink) == null) continue;
                if (!try zap(gpa, design, process, t, row, pin, sink, &s)) {
                    outcome = .refused;
                    break :pins;
                }
                examined += 1;
            }
        }
        if (outcome == .ran) try findings(r, design, t, row, .{ rule, severity }, &s.worst);
        try r.run(rule, before, outcome, examined);
    }
}

/// Fills `net` with the transient network of `stress` (a pin's stress
/// grid for `t`'s row `row`) and `elements` with the device of each clamp
/// and probe; returns the walk's window, s. The grid's held pins become
/// the ground (HBM) or the charged body (CDM).
pub fn networkInto(gpa: Allocator, design: Design, process: Process, t: *const EsdTransientTable, row: usize, stress: *const StressGrid, net: *engine.Network, elements: *Elements) Allocator.Error!f64 {
    const g = &stress.grid;
    const nodes = g.nodeCount();
    const cdm = t.pulse.items[row] == .cdm;
    const v0 = t.voltage.items[row].raw / 1000;
    assert(v0 > 0);
    assert(stress.entry < nodes);
    // Vertices: the grid's nodes, the ground, then the source (HBM) or
    // the body (CDM).
    try net.reset(gpa, nodes + 2, nodes, if (cdm) v0 else 0);
    const extra = nodes + 1;
    elements.vertex.clearRetainingCapacity();
    for (0..nodes) |n| try elements.vertex.append(gpa, @intCast(n));
    for (g.source_node.items) |held| elements.vertex.items[held] = if (cdm) extra else nodes;
    const vx = elements.vertex.items;
    // A held node's own vertex is left without edges; a 1 Ω tie to the
    // vertex it became carries no current and keeps it determined.
    for (g.source_node.items) |held| try net.branch(gpa, held, vx[held], 1, 0);
    const first = g.edgeCount() - @as(u32, @intCast(stress.device.items.len));
    const henries_per_m = t.bus_inductance.items[row] * 1e-6;
    for (0..first) |e| {
        const a = vx[g.edge_from.items[e]];
        const b = vx[g.edge_to.items[e]];
        if (a == b) continue;
        const l = if (g.edge_kind.items[e] == .metal) henries_per_m * process.grid.toLength(g.edge_length.items[e]).base() else 0;
        try net.branch(gpa, a, b, g.edge_resistance.items[e].raw, l);
    }
    elements.clamp_device.clearRetainingCapacity();
    elements.probe_device.clearRetainingCapacity();
    const clamps = clampsOf(t, row);
    const c0 = t.clamp_start.items[row];
    for (stress.device.items, first..) |d, e| {
        const a = vx[g.edge_from.items[e]];
        const b = vx[g.edge_to.items[e]];
        if (a == b) continue;
        const model = design.devices.model.items[@backingInt(d)];
        if (std.mem.indexOfScalar(StrId, clamps, model)) |k| {
            try net.clamp(gpa, a, b, .{
                .trigger = t.trigger.items[c0 + k].raw / 1000,
                .holding = t.holding.items[c0 + k].raw / 1000,
                .on_ohms = t.on_resistance.items[c0 + k].raw,
                .thermal_resistance = t.thermal_resistance.items[c0 + k],
                .heat_capacity = t.heat_capacity.items[c0 + k] * 1e-12,
            });
            try elements.clamp_device.append(gpa, d);
        } else {
            try net.branch(gpa, a, b, engine.off_ohms, 0);
            try net.probe(gpa, a, b);
            try elements.probe_device.append(gpa, d);
        }
    }
    const entry = vx[stress.entry];
    if (cdm) {
        const farads = t.body_capacitance.items[row] * 1e-18;
        const ohms = t.discharge_resistance.items[row].?.raw;
        const henries = t.package_inductance.items[row] * 1e-9;
        try net.capacitor(gpa, extra, farads);
        try net.branch(gpa, entry, nodes, ohms, henries);
        return 10 * @max(ohms * farads, @sqrt(henries * farads));
    }
    net.start.items[extra] = v0;
    try net.capacitor(gpa, extra, hbm_farads);
    try net.branch(gpa, extra, entry, hbm_ohms, 0);
    return hbm_window;
}

// ---- private ----

fn clampsOf(t: *const EsdTransientTable, row: usize) []const StrId {
    assert(row + 1 < t.clamp_start.items.len);
    return t.clamp.items[t.clamp_start.items[row]..t.clamp_start.items[row + 1]];
}

fn protectedOf(t: *const EsdTransientTable, row: usize) []const StrId {
    assert(row + 1 < t.protected_start.items.len);
    return t.protected.items[t.protected_start.items[row]..t.protected_start.items[row + 1]];
}

/// One pin zapped against one supply: the network built, walked, and its
/// peaks kept per device. False when the network cannot be built or
/// walked.
fn zap(gpa: Allocator, design: Design, process: Process, t: *const EsdTransientTable, row: usize, pin: PolyId, sink: NetId, s: *Scratch) Allocator.Error!bool {
    s.pins.clearRetainingCapacity();
    for (design.nets.polysOf(sink)) |q| if (design.store.polyLayer(q) == t.pad.items[row] and !design.nets.holes.isHole(q)) try s.pins.append(gpa, q);
    var diag: PowerDiag = .{};
    power.extract.extractStressInto(gpa, design.store, design.nets, design.devices, process, .{
        .nets = s.nets.items,
        .source = pin,
        .current = .{ .raw = 1e6 },
        .sink = sink,
        .pins = s.pins.items,
        .devices = s.devices.items,
        .device_resistance = .{ .raw = 1 },
    }, &s.stress, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    const span = try networkInto(gpa, design, process, t, row, &s.stress, &s.net, &s.elements);
    if (!(span > 0 and std.math.isFinite(span))) return false;
    if (!try engine.simulateInto(gpa, &s.net, span / @as(f64, steps), steps, &s.work, &s.result)) return false;
    const w = &s.worst;
    for (s.elements.probe_device.items, s.result.probe_peak.items) |d, v| keep(&w.across.items[@backingInt(d)], v);
    for (s.elements.clamp_device.items, s.result.clamp_peak.items, s.result.clamp_rise.items) |d, i, rise| {
        keep(&w.current.items[@backingInt(d)], i);
        keep(&w.rise.items[@backingInt(d)], rise);
    }
    assert(s.result.probe_peak.items.len == s.elements.probe_device.items.len);
    return true;
}

fn keep(slot: *?f64, v: f64) void {
    assert(std.math.isFinite(v));
    slot.* = @max(slot.* orelse v, v);
}

/// The row's findings in device order: a protected device past its
/// failure voltage, a clamp past its failure current, a clamp heated past
/// the row's limit (a ratio in K: no temperature measurement exists).
fn findings(r: Record, design: Design, t: *const EsdTransientTable, row: usize, id: struct { StrId, Severity }, worst: *const Worst) Allocator.Error!void {
    const clamps = clampsOf(t, row);
    const protected = protectedOf(t, row);
    const c0 = t.clamp_start.items[row];
    const p0 = t.protected_start.items[row];
    assert(worst.across.items.len == design.devices.len());
    for (0..design.devices.len()) |d| {
        const model = design.devices.model.items[d];
        if (std.mem.indexOfScalar(StrId, protected, model)) |k| if (worst.across.items[d]) |seen| {
            const measured = Measurement.voltage(.{ .raw = seen * 1000 });
            const limit = Measurement.voltage(t.failure.items[p0 + k]);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), id[0], id[1], measured, limit);
        };
        const k = std.mem.indexOfScalar(StrId, clamps, model) orelse continue;
        if (worst.current.items[d]) |amps| {
            const measured = Measurement.current(.{ .raw = amps * 1e6 });
            const limit = Measurement.current(t.failure_current.items[c0 + k]);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), id[0], id[1], measured, limit);
        }
        if (t.max_temperature_rise.items[row]) |max_rise| if (worst.rise.items[d]) |rise| {
            const measured = Measurement.ratio(rise);
            const limit = Measurement.ratio(max_rise);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), id[0], id[1], measured, limit);
        };
    }
}

fn lessNet(_: void, a: NetId, b: NetId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test {
    _ = engine;
}
