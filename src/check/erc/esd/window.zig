//! The ESD design window (`esd_window`, catalog ERC-C8, report E12): under
//! a forced current from each pin to each declared supply its clamps
//! reach, every clamp held at its own model's holding voltage in series
//! with its resistance, each protected device's own terminal voltages
//! against its model's failure voltage; a snapback clamp's trigger voltage
//! against the failure of every protected device across the same two nets
//! (the clamp must turn on first); and a snapback clamp's holding voltage
//! against the operating voltage across it (a clamp that holds below it
//! stays on after the zap). No foundry publishes these values, so the deck
//! states them, and a row that states none is refused. In: the design, the
//! intent, the propagated voltages, the process, the table. Out:
//! violations at device markers and one `RuleRun` per row.
//!
//! The window's upper edge is Industry Council White Paper 2 §2.9.3 (the
//! pin voltage under the stress current, clamp turn-on voltages included)
//! applied at each protected device's terminals rather than at the pin;
//! the lower edge is the holding voltage above the supply (ESDA TR18.0-01
//! §2.1, the design window).
//!
//! Contents:
//! - `pub const EsdWindowTable`
//! - `pub fn checkEsdWindow(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, process: Process, t: *const EsdWindowTable, scratch: *Scratch) Allocator.Error!void`
//! - `pub fn esdWindow(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, process: Process, t: *const EsdWindowTable, scratch: *Scratch) Allocator.Error!void`
//! - `pub fn protectedInto(gpa: Allocator, design: Design, protected: []const StrId, path_nets: []const NetId, out: *std.ArrayList(DeviceId)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Outcome = report.Outcome;
const Millivolts = report.Millivolts;
const Microamps = report.Microamps;
const Ohms = report.Ohms;
const NetId = @import("../../topology/net.zig").NetId;
const DeviceId = @import("../../topology/device.zig").DeviceId;
const head_ = @import("../head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
const power = @import("../power/root.zig");
const Process = power.grid.Process;
const PowerSolution = power.grid.PowerSolution;
const PowerDiag = power.grid.PowerDiag;
const StressGrid = power.extract.StressGrid;
const conductsOn = @import("../../topology/ends.zig").conductsOn;
const currentNets = @import("../../topology/ends.zig").currentNets;
const clamp_reach = @import("../clamp_reach.zig");
const Scratch = @import("../scratch.zig").Scratch;
const path = @import("path.zig");

/// `esd_window` rows: the pad layer, the clamp models (CSR) with each
/// one's holding and trigger voltage (CSR by `value_start`: one per clamp,
/// or none when the row states none), the stress current and clamp
/// resistance, and the protected models (CSR) with each one's failure
/// voltage (one per protected model, or none).
pub const EsdWindowTable = struct {
    head: RuleHead = .{},
    pad: std.ArrayList(LayerId) = .empty,
    clamp_start: std.ArrayList(u32) = .empty,
    clamp: std.ArrayList(StrId) = .empty,
    value_start: std.ArrayList(u32) = .empty,
    holding: std.ArrayList(Millivolts) = .empty,
    trigger: std.ArrayList(Millivolts) = .empty,
    current: std.ArrayList(Microamps) = .empty,
    clamp_resistance: std.ArrayList(Ohms) = .empty,
    protected_start: std.ArrayList(u32) = .empty,
    protected: std.ArrayList(StrId) = .empty,
    failure: std.ArrayList(Millivolts) = .empty,
};

/// A protected device's edges have this resistance: they place its
/// attach nodes on the network and carry no current a solve can see
/// (1 V across is 1e-27 µA).
const open_ohms: f64 = 1e30;

/// What one row keeps across its pin pairs: per device, the worst voltage
/// across its terminals (null: never judged).
const Worst = struct {
    across: std.ArrayList(?f64) = .empty,

    fn deinit(w: *Worst, gpa: Allocator) void {
        w.across.deinit(gpa);
    }
};

/// One row's value lists, each aligned with its models.
const Values = struct {
    clamps: []const StrId,
    holding: []const Millivolts,
    trigger: []const Millivolts,
    protected: []const StrId,
    failure: []const Millivolts,
};

/// Skips every row without usable intent (the supplies are the sinks),
/// else `esdWindow`.
pub fn checkEsdWindow(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, process: Process, t: *const EsdWindowTable, scratch: *Scratch) Allocator.Error!void {
    if (!intent.isUsable()) return r.skipRows(&t.head);
    try esdWindow(r, design, intent, voltage, process, t, scratch);
}

/// Every row over every pin of its pad layer (the caller has checked the
/// intent is usable). `examined` counts pin pairs solved. A row without
/// holding, trigger and failure voltages is refused; so is one whose
/// network cannot be built, solved or held (a clamp driven backwards).
pub fn esdWindow(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, process: Process, t: *const EsdWindowTable, scratch: *Scratch) Allocator.Error!void {
    const gpa = r.gpa;
    var walk: clamp_reach.Walk = .{};
    defer walk.deinit(gpa);
    var nets: std.ArrayList(NetId) = .empty;
    defer nets.deinit(gpa);
    var devices: std.ArrayList(DeviceId) = .empty;
    defer devices.deinit(gpa);
    var stress: StressGrid = .{};
    defer stress.deinit(gpa);
    var solution: PowerSolution = .{};
    defer solution.deinit(gpa);
    var held: std.ArrayList(Millivolts) = .empty;
    defer held.deinit(gpa);
    var worst: Worst = .{};
    defer worst.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const v = values(t, row);
        if (v.holding.len == 0 or v.failure.len == 0) {
            try r.run(rule, before, .refused, 0);
            continue;
        }
        worst.across.clearRetainingCapacity();
        try worst.across.appendNTimes(gpa, null, design.devices.len());
        var examined: u64 = 0;
        var outcome: Outcome = .ran;
        const rows = design.store.polysOnLayer(t.pad.items[row]);
        pins: for (rows.start..rows.end) |p| {
            const source: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
            const net = design.nets.netOf(source);
            if (net == .none or design.nets.holes.isHole(source)) continue;
            try clamp_reach.clampReachInto(gpa, design, intent, v.clamps, net, &walk);
            nets.clearRetainingCapacity();
            try nets.appendSlice(gpa, walk.reached.items);
            std.mem.sortUnstable(NetId, nets.items, {}, lessNet);
            try path.clampDevicesInto(gpa, design, intent, v.clamps, nets.items, &devices);
            try protectedInto(gpa, design, v.protected, nets.items, &devices);
            for (nets.items) |sink| {
                if (intent.supply(sink) == null) continue;
                const ok = try solvePair(gpa, design, process, t, row, source, sink, nets.items, devices.items, &stress, &solution, &held, scratch);
                if (!ok) {
                    outcome = .refused;
                    break :pins;
                }
                examined += 1;
                across(design, &stress, &solution, &worst);
            }
        }
        if (outcome == .ran) try findings(r, design, voltage, v, rule, severity, &worst);
        try r.run(rule, before, outcome, examined);
    }
}

/// Appends every device of a `protected` model on a path net that is not
/// already in `out` (a clamp), keeping `out` ascending.
pub fn protectedInto(gpa: Allocator, design: Design, protected: []const StrId, path_nets: []const NetId, out: *std.ArrayList(DeviceId)) Allocator.Error!void {
    const ds = design.devices;
    const clamps = out.items.len;
    for (path_nets) |on| for (ds.devicesOn(on)) |d| {
        if (std.mem.indexOfScalar(StrId, protected, ds.model.items[@backingInt(d)]) == null or !conductsOn(ds, d, on)) continue;
        if (std.mem.indexOfScalar(DeviceId, out.items, d) != null) continue;
        try out.append(gpa, d);
    };
    std.mem.sortUnstable(DeviceId, out.items, {}, lessDevice);
    assert(out.items.len >= clamps);
}

// ---- private ----

fn values(t: *const EsdWindowTable, row: usize) Values {
    const c = [2]u32{ t.clamp_start.items[row], t.clamp_start.items[row + 1] };
    const k = [2]u32{ t.value_start.items[row], t.value_start.items[row + 1] };
    const q = [2]u32{ t.protected_start.items[row], t.protected_start.items[row + 1] };
    const out: Values = .{
        .clamps = t.clamp.items[c[0]..c[1]],
        .holding = t.holding.items[k[0]..k[1]],
        .trigger = t.trigger.items[k[0]..k[1]],
        .protected = t.protected.items[q[0]..q[1]],
        .failure = t.failure.items[q[0]..q[1]],
    };
    assert(out.holding.len == 0 or out.holding.len == out.clamps.len);
    assert(out.failure.len == 0 or out.failure.len == out.protected.len);
    return out;
}

/// Builds, solves and holds one pin pair's network: clamp edges at the
/// row's clamp resistance and, where the resistive solve sends current
/// through them, their models' holding voltages; protected devices' edges
/// open. False when it cannot be built, solved or held.
fn solvePair(gpa: Allocator, design: Design, process: Process, t: *const EsdWindowTable, row: usize, source: PolyId, sink: NetId, nets: []const NetId, devices: []const DeviceId, stress: *StressGrid, solution: *PowerSolution, held: *std.ArrayList(Millivolts), scratch: *Scratch) Allocator.Error!bool {
    const v = values(t, row);
    var pins: std.ArrayList(PolyId) = .empty;
    defer pins.deinit(gpa);
    for (design.nets.polysOf(sink)) |q| if (design.store.polyLayer(q) == t.pad.items[row] and !design.nets.holes.isHole(q)) try pins.append(gpa, q);
    var diag: PowerDiag = .{};
    power.extract.extractStressInto(gpa, design.store, design.nets, design.devices, process, .{
        .nets = nets,
        .source = source,
        .current = t.current.items[row],
        .sink = sink,
        .pins = pins.items,
        .devices = devices,
        .device_resistance = t.clamp_resistance.items[row],
    }, stress, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    const g = &stress.grid;
    const first = g.edgeCount() - @as(u32, @intCast(stress.device.items.len));
    held.clearRetainingCapacity();
    for (stress.device.items, first..) |d, edge| {
        const k = std.mem.indexOfScalar(StrId, v.clamps, design.devices.model.items[@backingInt(d)]);
        if (k) |i| {
            try held.append(gpa, v.holding[i]);
        } else {
            g.edge_resistance.items[edge] = .{ .raw = open_ohms };
            try held.append(gpa, .{ .raw = 0 });
        }
    }
    power.solve.solveInto(gpa, g, &scratch.solve, solution, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    // A clamp the resistive solve sends no current through (a dead end
    // past the sink) is off: it holds nothing, so what hangs beyond it
    // stays where its resistance leaves it.
    const floor = @abs(t.current.items[row].raw) * 1e-9;
    for (held.items, first..) |*h, edge| if (!(@abs(solution.branch_current.items[edge].raw) > floor)) {
        h.* = .{ .raw = 0 };
    };
    assert(held.items.len == stress.device.items.len);
    return path.turnOn(gpa, stress, solution, held.items, t.current.items[row], scratch);
}

/// Each device edge's voltage across, kept per device at its worst.
fn across(design: Design, stress: *const StressGrid, solution: *const PowerSolution, worst: *Worst) void {
    const g = &stress.grid;
    const first = g.edgeCount() - @as(u32, @intCast(stress.device.items.len));
    assert(worst.across.items.len == design.devices.len());
    for (stress.device.items, first..) |d, edge| {
        const a = solution.node_voltage.items[g.edge_from.items[edge]].raw;
        const b = solution.node_voltage.items[g.edge_to.items[edge]].raw;
        const slot = &worst.across.items[@backingInt(d)];
        slot.* = @max(slot.* orelse 0, @abs(a - b));
    }
}

/// The row's findings, device order: a protected device past its failure
/// voltage; a snapback clamp triggering at or past the failure of a
/// protected device across the same two nets; a snapback clamp holding
/// below the operating voltage across it.
fn findings(r: Record, design: Design, voltage: *const NetVoltage, v: Values, rule: StrId, severity: report.Severity, worst: *const Worst) Allocator.Error!void {
    const ds = design.devices;
    assert(v.holding.len == v.clamps.len and v.failure.len == v.protected.len);
    for (0..ds.len()) |d| {
        const model = ds.model.items[d];
        if (std.mem.indexOfScalar(StrId, v.protected, model)) |k| if (worst.across.items[d]) |seen| {
            const limit = Measurement.voltage(v.failure[k]);
            const measured = Measurement.voltage(.{ .raw = seen });
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        };
        const k = std.mem.indexOfScalar(StrId, v.clamps, model) orelse continue;
        if (!(v.trigger[k].raw > v.holding[k].raw)) continue;
        const pair = twoNets(design, @intCast(d)) orelse continue;
        if (worst.across.items[d] != null) if (lowestFailure(design, v, pair, worst)) |fail| {
            const trigger = Measurement.voltage(v.trigger[k]);
            const limit = Measurement.voltage(.{ .raw = fail });
            if (trigger.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, trigger, limit);
        };
        if (voltage.worstDelta(pair[0], pair[1])) |operating| {
            const measured = Measurement.voltage(.{ .raw = operating });
            const limit = Measurement.voltage(v.holding[k]);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        }
    }
}

/// The lowest failure voltage of a protected device judged in some pair
/// whose terminals touch both of `pair`; null when there is none.
fn lowestFailure(design: Design, v: Values, pair: [2]NetId, worst: *const Worst) ?f64 {
    const ds = design.devices;
    var out: ?f64 = null;
    for (0..ds.len()) |d| {
        const k = std.mem.indexOfScalar(StrId, v.protected, ds.model.items[d]) orelse continue;
        if (worst.across.items[d] == null) continue;
        const nets = currentNets(ds, @fromBackingInt(@as(u32, @intCast(d))));
        if (std.mem.indexOfScalar(NetId, nets, pair[0]) == null or std.mem.indexOfScalar(NetId, nets, pair[1]) == null) continue;
        out = if (out) |o| @min(o, v.failure[k].raw) else v.failure[k].raw;
    }
    assert(out == null or out.? > 0);
    return out;
}

/// The first two distinct nets a clamp conducts between; null with fewer.
fn twoNets(design: Design, d: u32) ?[2]NetId {
    const nets = currentNets(design.devices, @fromBackingInt(d));
    for (nets, 0..) |a, i| for (nets[i + 1 ..]) |b| if (a != b and a != .none and b != .none) return .{ a, b };
    return null;
}

fn lessNet(_: void, a: NetId, b: NetId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn lessDevice(_: void, a: DeviceId, b: DeviceId) bool {
    return @backingInt(a) < @backingInt(b);
}
