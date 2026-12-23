//! ERC on a netlist alone (report E02): a flat reference netlist → the
//! design every topological rule reads, with no polygon, and the run of
//! those rules over it. The rules that measure geometry are recorded
//! `skipped: needs_layout` by name, never clean; each finding names its
//! net or device (`Violations.subjectOf`) in place of a shape.
//!
//! A netlist device's terminals take the roles a layout's recogniser gives
//! them (`topology.device.roleAt`), from the card's order: MOS drain, gate,
//! source, bulk; BJT collector, base, emitter; a resistor's or capacitor's
//! two ends pins 0 and 1, a third its bulk; anything else pins by
//! position. The top subcircuit's ports and the global nets are the ports
//! a layout's labels would be: they key the intent and `labels_are_ports`.
//!
//! Contents:
//! - `pub const NetlistDesign = struct`, `deinit`, `design(nd: *const NetlistDesign) Design`
//! - `pub fn internNamesInto(gpa: Allocator, flat: *const Netlist, strings: *StrTable) Allocator.Error!void`
//! - `pub fn designInto(gpa: Allocator, flat: *const Netlist, strings: *const StrTable, out: *NetlistDesign) Allocator.Error!void`
//! - `pub const topological: std.EnumSet(Kind)`
//! - `pub const Inputs = struct`
//! - `pub fn check(gpa: Allocator, rs: *const RuleSet, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const DesignIntent = ingest.intent.DesignIntent;
const report = @import("../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const net_ = @import("../topology/net.zig");
const NetId = net_.NetId;
const NetTable = net_.NetTable;
const device_ = @import("../topology/device.zig");
const DeviceTable = device_.DeviceTable;
const DeviceId = device_.DeviceId;
const PortTable = @import("../topology/port.zig").PortTable;
const head = @import("head.zig");
const Design = head.Design;
const Names = head.Names;
const Kind = @import("kinds.zig").Kind;
const facts = @import("facts.zig");
const voltage = @import("voltage.zig");
const Process = @import("power/root.zig").grid.Process;
const Kelvin = @import("electrical/root.zig").tables.Kelvin;
const RuleSet = @import("rule_set.zig").RuleSet;
const Scratch = @import("scratch.zig").Scratch;
const run_ = @import("run.zig");

/// The netlist as a design: nets with no polygon, devices with no marker,
/// the top's ports, and every net's and device's name.
pub const NetlistDesign = struct {
    store: geom.GeometryStore = .empty,
    nets: NetTable = .{},
    devices: DeviceTable = .{},
    ports: PortTable = .{},
    net_name: std.ArrayList(StrId) = .empty,
    device_name: std.ArrayList(StrId) = .empty,
    names: Names = .{ .net = &.{}, .device = &.{} },

    pub fn deinit(nd: *NetlistDesign, gpa: Allocator) void {
        nd.nets.deinit(gpa);
        nd.devices.deinit(gpa);
        nd.ports.deinit(gpa);
        nd.net_name.deinit(gpa);
        nd.device_name.deinit(gpa);
    }

    /// The design the rules read; valid while `nd` is neither moved nor
    /// written.
    pub fn design(nd: *const NetlistDesign) Design {
        assert(nd.names.net.len == nd.nets.netCount() and nd.names.device.len == nd.devices.len());
        return .{ .store = &nd.store, .nets = &nd.nets, .devices = &nd.devices, .names = &nd.names };
    }
};

/// The kinds that read only devices, terminals, models, nets, ports and
/// intent: these run on a netlist; every other kind needs a layout.
pub const topological: std.EnumSet(Kind) = .initMany(&.{
    .floating_gate, .fanout,       .multiple_drivers,   .supply_path,
    .gate_path,     .net_type,     .combinational_loop, .tie_high_low,
    .gate_oxide,    .drain_source, .well_bias,
});

/// What a netlist-only run reads besides the rules.
pub const Inputs = struct {
    design: Design,
    ports: *const PortTable,
    /// Null skips the intent rules.
    intent: ?*const DesignIntent,
    /// Net names, which the intent's net types match.
    strings: *const StrTable,
    /// The deck's grid, stack and connectivity.
    process: Process,
    temperature: ?Kelvin,
};

/// Interns every device's full name of the flat netlist `flat` into
/// `strings`, the table its names are in: what `designInto` reads.
pub fn internNamesInto(gpa: Allocator, flat: *const Netlist, strings: *StrTable) Allocator.Error!void {
    assert(flat.subcktCount() == 1);
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    for (0..flat.device_kind.items.len) |i| {
        try fullNameInto(gpa, flat, @intCast(i), strings, &joined);
        _ = try strings.intern(gpa, joined.items);
    }
    assert(strings.count() >= flat.device_kind.items.len);
}

/// The flat netlist `flat` (one subcircuit, `flattenTop`'s) as a design
/// into `out` (empty on entry); each device's full name must be in
/// `strings` (`internNamesInto`).
pub fn designInto(gpa: Allocator, flat: *const Netlist, strings: *const StrTable, out: *NetlistDesign) Allocator.Error!void {
    assert(flat.subcktCount() == 1);
    assert(out.nets.netCount() == 0 and out.devices.len() == 0);
    const nets: u32 = @intCast(flat.net_name.items.len);
    const count = flat.device_kind.items.len;
    try out.net_name.appendSlice(gpa, flat.net_name.items);
    try out.nets.net_start.appendNTimes(gpa, 0, nets + 1);
    try out.nets.global_only.appendNTimes(gpa, false, nets);
    const d = &out.devices;
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    try d.terminal_start.append(gpa, 0);
    try d.param_start.appendNTimes(gpa, 0, count + 1);
    for (0..count) |i| {
        const kind = flat.device_kind.items[i];
        try d.kind.append(gpa, kind);
        try d.marker.append(gpa, report.no_shape);
        try d.model.append(gpa, flat.device_model.items[i]);
        try d.value.append(gpa, .{});
        for (flat.terminalsOf(@intCast(i)), 0..) |net, position| {
            try d.terminal_net.append(gpa, @fromBackingInt(@backingInt(net)));
            try d.terminal_role.append(gpa, cardRole(kind, position));
        }
        try d.terminal_start.append(gpa, @intCast(d.terminal_net.items.len));
        try fullNameInto(gpa, flat, @intCast(i), strings, &joined);
        try out.device_name.append(gpa, strings.get(joined.items).?);
    }
    try devicesByNet(gpa, nets, d);
    try portsInto(gpa, flat, &out.ports);
    out.names = .{ .net = out.net_name.items, .device = out.device_name.items };
    assert(d.terminal_start.items.len == count + 1 and d.net_start.items.len == nets + 1);
}

/// Runs every topological rule of `rs` and every deck `measure` rule over
/// `in.design`, a netlist's; records each other row `skipped:
/// needs_layout`, in deck order, after them.
pub fn check(gpa: Allocator, rs: *const RuleSet, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const d = in.design;
    assert(d.names != null and d.store.polyCount() == 0);
    const runs_before = runs.items.len;
    var net_facts: facts.NetFacts = .{};
    defer net_facts.deinit(gpa);
    try facts.classifyNetsInto(gpa, d.nets, d.devices, &net_facts);
    var intent: facts.IntentMap = .{};
    defer intent.deinit(gpa);
    try facts.resolveIntentInto(gpa, in.intent, in.ports, d.nets, &intent);
    var net_types: facts.NetTypes = .{};
    defer net_types.deinit(gpa);
    try facts.resolveNetTypesInto(gpa, in.intent, in.ports, d.nets, d.devices, &intent, in.strings, &net_types);
    var derived: voltage.DerivedSupplies = .{};
    defer derived.deinit(gpa);
    try voltage.resolveDerivedInto(gpa, rs.derived_supplies, in.ports, &intent, &derived);
    var reach: voltage.NetVoltage = .{};
    defer reach.deinit(gpa);
    try voltage.propagateDerivedInto(gpa, d.nets, d.devices, &intent, &derived, &reach);
    // The same rules with every geometric kind's table empty: a view, its
    // tables borrowed, never freed.
    var view = rs.*;
    inline for (@typeInfo(Kind).@"enum".field_names) |name| {
        if (!topological.contains(@field(Kind, name))) @field(view.tables, name) = .{};
    }
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    try run_.run(gpa, gpa, &view, .{
        .design = d,
        .facts = &net_facts,
        .ports = in.ports,
        .intent = &intent,
        .net_types = &net_types,
        .voltage = &reach,
        .networks = null,
        .power = .no_supply,
        .rms_intent = &intent,
        .peak_intent = &intent,
        .die = geom.Bbox.empty,
        .process = in.process,
        .temperature = in.temperature,
    }, &scratch, out, runs);
    var skipped: u32 = 0;
    for (rs.order.items) |slot| if (!topological.contains(slot.kind)) {
        try report.recordRun(gpa, runs, out, out.len(), rs.head(slot.kind).rule.items[slot.row], .{ .skipped = .needs_layout }, 0);
        skipped += 1;
    };
    assert(runs.items.len == runs_before + rs.len() + rs.measures.rule.items.len);
    assert(skipped <= rs.len());
}

// ---- private ----

/// A card's terminal `position` as a layout's recogniser names it.
fn cardRole(kind: ingest.deck.DeviceKind, position: usize) device_.TerminalRole {
    if ((kind == .resistor or kind == .capacitor) and position == 2) return .bulk;
    const named: []const device_.TerminalRole = switch (kind) {
        .mos => &.{ .drain, .gate, .source, .bulk },
        .bjt => &.{ .collector, .base, .emitter },
        .resistor, .capacitor, .diode, .inductor, .cell => &.{},
    };
    if (position < named.len) return named[position];
    return .{ .pin = @intCast(@min(position, std.math.maxInt(u16))) };
}

/// Device `i`'s full name into `out`: its innermost placement's path, a
/// dot, then its card name; a device of the top, its card name.
fn fullNameInto(gpa: Allocator, flat: *const Netlist, i: u32, strings: *const StrTable, out: *std.ArrayList(u8)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var path: ?StrId = null;
    // Placements list an outer one before those inside it: the last that
    // holds the device is the innermost.
    for (flat.placements.items) |p| if (i >= p.devices[0] and i < p.devices[1]) {
        path = p.path;
    };
    if (path) |p| try out.print(gpa, "{s}.", .{strings.resolve(p)});
    try out.appendSlice(gpa, strings.resolve(flat.device_name.items[i]));
}

/// `net_start`/`net_device`: the devices on each net, ascending, each once.
fn devicesByNet(gpa: Allocator, nets: u32, d: *DeviceTable) Allocator.Error!void {
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    for (0..d.len()) |i| for (d.terminalsOf(@fromBackingInt(@as(u32, @intCast(i)))).nets) |net| {
        try pairs.append(gpa, .{ @backingInt(net), @intCast(i) });
    };
    std.mem.sortUnstable([2]u32, pairs.items, {}, lessPair);
    try d.net_start.ensureTotalCapacity(gpa, nets + 1);
    d.net_start.appendAssumeCapacity(0);
    var k: usize = 0;
    for (0..nets) |n| {
        while (k < pairs.items.len and pairs.items[k][0] == n) : (k += 1) {
            const dev: DeviceId = @fromBackingInt(pairs.items[k][1]);
            const listed = d.net_device.items[d.net_start.items[n]..];
            if (listed.len == 0 or listed[listed.len - 1] != dev) try d.net_device.append(gpa, dev);
        }
        d.net_start.appendAssumeCapacity(@intCast(d.net_device.items.len));
    }
    assert(k == pairs.items.len);
}

/// The top's ports and the global nets, each net once by name, sorted both
/// ways as `bindPortsInto` leaves them.
fn portsInto(gpa: Allocator, flat: *const Netlist, out: *PortTable) Allocator.Error!void {
    var bound: std.ArrayList([2]u32) = .empty;
    defer bound.deinit(gpa);
    for (flat.portsOf(@fromBackingInt(0))) |net| try bound.append(gpa, .{ @backingInt(net), @backingInt(flat.net_name.items[@backingInt(net)]) });
    for (flat.net_name.items, 0..) |name, n| {
        if (std.mem.indexOfScalar(StrId, flat.global_net.items, name) != null) try bound.append(gpa, .{ @intCast(n), @backingInt(name) });
    }
    std.mem.sortUnstable([2]u32, bound.items, {}, lessPair);
    var kept: usize = 0;
    for (bound.items, 0..) |b, i| if (i == 0 or !std.mem.eql(u32, &b, &bound.items[i - 1])) {
        bound.items[kept] = b;
        kept += 1;
    };
    for (bound.items[0..kept]) |b| {
        try out.net.append(gpa, @fromBackingInt(b[0]));
        try out.name.append(gpa, @fromBackingInt(b[1]));
        try out.poly.append(gpa, report.no_shape);
    }
    for (bound.items[0..kept]) |*b| b.* = .{ b[1], b[0] };
    std.mem.sortUnstable([2]u32, bound.items[0..kept], {}, lessPair);
    for (bound.items[0..kept]) |b| {
        try out.by_name.append(gpa, @fromBackingInt(b[0]));
        try out.by_name_net.append(gpa, @fromBackingInt(b[1]));
    }
    assert(out.net.items.len == kept and out.by_name.items.len == kept);
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
