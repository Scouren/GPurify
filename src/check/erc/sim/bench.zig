//! The simulated kinds' benches (catalog ERC-H5, report E08): for every
//! row and every supply state (every declared supply on, then each declared
//! power state), one SPICE deck a batch simulator runs as it stands, and
//! the probes its output answers. In: the design, the intent, the states,
//! the three tables, the model files. Out: a `Plan`, which the caller runs
//! (gpurify/simulate.zig) and the judge (root.zig) reads back by
//! `parseInto`.
//!
//! The circuit is every recognised device's card (topology/card.zig) on
//! nodes `n<net id>`, the interconnect ideal. Each supply on in the state
//! is a DC source at its voltage (a ground at 0 V), each supply the state
//! switches off a source at 0 V, each net the state holds a source at its
//! voltage, and `.option rshunt` puts the row's leakage from every node to
//! ground. A bench answers by `print`ing `p<k> = <value>` per probe.
//!
//! - `sim_dc_path`: an operating point; per supply on in the state at a
//!   voltage above 0, the current its source carries, A.
//! - `sim_floating_gate`: per floating gate net (a MOS gate on it, no
//!   terminal that conducts DC: only gates and capacitor plates, not a
//!   supply, not held), a transient from the row's start voltage (`.ic`,
//!   `uic`) for its time; the net's voltage then, V.
//! - `sim_operating`: an operating point; per MOS of a listed model, the
//!   larger of its gate's voltages to its two ends (a recogniser cannot
//!   tell source from drain) and `|Vds|`, for the limits the row states, V.
//!
//! Contents:
//! - `pub const Kind = enum`, `pub const Quantity = enum`, `pub const Tables = struct`, `pub const Setup = struct`
//! - `pub const Plan = struct`, `deinit`, `len`, `textOf(p, b: u32) []const u8`, `probesOf(p, b: u32) [2]u32`
//! - `pub fn planInto(gpa: Allocator, design: Design, intent: *const IntentMap, states: []const StateMap, t: Tables, setup: Setup, out: *Plan) Allocator.Error!void`
//! - `pub fn parseInto(p: *const Plan, b: u32, stdout: []const u8, values: []f64) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const NetId = @import("../../topology/net.zig").NetId;
const DeviceId = @import("../../topology/device.zig").DeviceId;
const isBody = @import("../../topology/ends.zig").isBody;
const card = @import("../../topology/card.zig");
const DeviceRecognition = @import("ingest").deck.DeviceRecognition;
const head_ = @import("../head.zig");
const Design = head_.Design;
const terminalNet = head_.terminalNet;
const facts = @import("../facts.zig");
const IntentMap = facts.IntentMap;
const StateMap = facts.StateMap;
const tables = @import("tables.zig");

/// Which kind a bench answers.
pub const Kind = enum(u8) { dc_path, floating_gate, operating };

/// What a probe reads: a supply's current (subject a net), a floating
/// gate's voltage (a net), a transistor's `|Vgs|` or `|Vds|` (a device).
pub const Quantity = enum(u8) { supply_current, gate_voltage, vgs, vds };

/// The three kinds' rows.
pub const Tables = struct {
    dc_path: *const tables.SimDcPathTable,
    floating_gate: *const tables.SimFloatingGateTable,
    operating: *const tables.SimOperatingTable,
};

/// How the benches are written.
pub const Setup = struct {
    /// Model names and rule names.
    strings: *const StrTable,
    /// The files each bench `.include`s, in order: the device models.
    includes: []const []const u8 = &.{},
    /// Which models a card calls as a subcircuit.
    recognition: *const DeviceRecognition,
    /// Database units per written length unit (topology/card.zig).
    dbu_per_unit: f64,
    /// The deck's `netlist_scale` in metres, written as `.option scale`;
    /// null when sizes are in metres.
    scale_m: ?f64 = null,
};

/// The benches, by state (every supply on first), then kind, then row,
/// and their probes (CSR).
pub const Plan = struct {
    kind: std.ArrayList(Kind) = .empty,
    row: std.ArrayList(u32) = .empty,
    /// The power state's name; null for every supply on.
    state: std.ArrayList(?StrId) = .empty,
    text_start: std.ArrayList(u32) = .empty,
    text: std.ArrayList(u8) = .empty,
    probe_start: std.ArrayList(u32) = .empty,
    subject: std.ArrayList(u32) = .empty,
    quantity: std.ArrayList(Quantity) = .empty,

    pub fn deinit(p: *Plan, gpa: Allocator) void {
        inline for (.{ "kind", "row", "state", "text_start", "text", "probe_start", "subject", "quantity" }) |f| @field(p, f).deinit(gpa);
    }

    /// How many benches.
    pub fn len(p: *const Plan) u32 {
        return @intCast(p.kind.items.len);
    }

    /// Bench `b`'s deck.
    pub fn textOf(p: *const Plan, b: u32) []const u8 {
        assert(b < p.len());
        return p.text.items[p.text_start.items[b]..p.text_start.items[b + 1]];
    }

    /// Bench `b`'s probes, `[from, to)` of `subject` and `quantity`; its
    /// `print` names them `p0` up.
    pub fn probesOf(p: *const Plan, b: u32) [2]u32 {
        assert(b < p.len());
        return .{ p.probe_start.items[b], p.probe_start.items[b + 1] };
    }
};

/// One state's supplies: the sources it holds, the supplies it switches
/// off, its name.
const On = struct { supplies: *const IntentMap, off: []const NetId, name: ?StrId };

const Builder = struct {
    gpa: Allocator,
    design: Design,
    setup: Setup,
    circuit: []const u8,
    out: *Plan,

    fn dcPath(b: Builder, rule: StrId, row: u32, on: On, shunt: f64) Allocator.Error!void {
        var body: Writer.Allocating = .init(b.gpa);
        defer body.deinit();
        const w = &body.writer;
        const first = b.out.subject.items.len;
        w.writeAll("op\n") catch return error.OutOfMemory;
        for (on.supplies.supply_net.items, 0..) |net, k| {
            if (on.supplies.supply_role.items[k] != .power or on.supplies.heldAt(k).raw <= 0.0) continue;
            w.print("let p{d} = abs(i(vs{d}))\n", .{ b.out.subject.items.len - first, k }) catch return error.OutOfMemory;
            try b.probe(@backingInt(net), .supply_current);
        }
        try b.finish(.dc_path, rule, row, on, shunt, "", body.written(), first);
    }

    fn floatingGate(b: Builder, rule: StrId, row: u32, on: On, t: *const tables.SimFloatingGateTable) Allocator.Error!void {
        var ic: Writer.Allocating = .init(b.gpa);
        defer ic.deinit();
        var body: Writer.Allocating = .init(b.gpa);
        defer body.deinit();
        const first = b.out.subject.items.len;
        const ns = t.time_ns.items[row];
        writeTran(&body.writer, ns) catch return error.OutOfMemory;
        const nets = b.design.nets;
        for (0..nets.netCount()) |n| {
            const net: NetId = @fromBackingInt(@as(u32, @intCast(n)));
            if (!b.floating(net, on)) continue;
            writeHeld(&ic.writer, &body.writer, b.out.subject.items.len - first, @intCast(n), t.start.items[row].raw / 1000.0, ns) catch return error.OutOfMemory;
            try b.probe(@intCast(n), .gate_voltage);
        }
        try b.finish(.floating_gate, rule, row, on, t.shunt.items[row].raw, ic.written(), body.written(), first);
    }

    fn operating(b: Builder, rule: StrId, row: u32, on: On, t: *const tables.SimOperatingTable) Allocator.Error!void {
        var body: Writer.Allocating = .init(b.gpa);
        defer body.deinit();
        const w = &body.writer;
        const first = b.out.subject.items.len;
        w.writeAll("op\n") catch return error.OutOfMemory;
        const models = t.model.items[t.model_start.items[row]..t.model_start.items[row + 1]];
        const devices = b.design.devices;
        for (devices.kind.items, devices.model.items, 0..) |kind, model, d| {
            if (kind != .mos or std.mem.indexOfScalar(StrId, models, model) == null) continue;
            const terms = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
            const g = terminalNet(terms.nets, terms.roles, .gate);
            const s = terminalNet(terms.nets, terms.roles, .source);
            const dr = terminalNet(terms.nets, terms.roles, .drain);
            if (g == .none or s == .none or dr == .none) continue;
            const ng, const ns, const nd = .{ @backingInt(g), @backingInt(s), @backingInt(dr) };
            if (t.max_vgs.items[row] != null) {
                // A recogniser cannot tell source from drain: the gate's
                // larger voltage to either end, max(a, b) = (a + b + |a - b|) / 2.
                w.print("let p{d} = (abs(v(n{d})-v(n{d}))+abs(v(n{d})-v(n{d}))+abs(abs(v(n{d})-v(n{d}))-abs(v(n{d})-v(n{d}))))/2\n", .{ b.out.subject.items.len - first, ng, ns, ng, nd, ng, ns, ng, nd }) catch return error.OutOfMemory;
                try b.probe(@intCast(d), .vgs);
            }
            if (t.max_vds.items[row] != null) {
                w.print("let p{d} = abs(v(n{d})-v(n{d}))\n", .{ b.out.subject.items.len - first, nd, ns }) catch return error.OutOfMemory;
                try b.probe(@intCast(d), .vds);
            }
        }
        try b.finish(.operating, rule, row, on, t.shunt.items[row].raw, "", body.written(), first);
    }

    /// A net with a MOS gate, no terminal that conducts DC, and no source
    /// in the state.
    fn floating(b: Builder, net: NetId, on: On) bool {
        if (on.supplies.supply(net) != null or std.mem.indexOfScalar(NetId, on.off, net) != null) return false;
        const devices = b.design.devices;
        var gate = false;
        for (devices.devicesOn(net)) |d| {
            const terms = devices.terminalsOf(d);
            const kind = devices.kind.items[@backingInt(d)];
            for (terms.nets, terms.roles) |n, role| {
                if (n != net) continue;
                const is_gate = kind == .mos and role == .gate;
                if (!is_gate and kind != .capacitor and !isBody(kind, role)) return false;
                gate = gate or is_gate;
            }
        }
        return gate;
    }

    fn probe(b: Builder, subject: u32, q: Quantity) Allocator.Error!void {
        try b.out.subject.append(b.gpa, subject);
        try b.out.quantity.append(b.gpa, q);
    }

    /// Writes the bench whose probes start at `first`, or drops it with
    /// none: its header, models, options, circuit, sources, `ic` lines,
    /// then the control block `body` begins and the `print` that ends it.
    fn finish(b: Builder, kind: Kind, rule: StrId, row: u32, on: On, shunt: f64, ic: []const u8, body: []const u8, first: usize) Allocator.Error!void {
        const count = b.out.subject.items.len - first;
        if (count == 0) return;
        const out = b.out;
        var text: Writer.Allocating = .fromArrayList(b.gpa, &out.text);
        defer out.text = text.toArrayList();
        writeBench(&text.writer, b.setup, rule, on, shunt, b.circuit, ic, body, count) catch return error.OutOfMemory;
        try out.text_start.append(b.gpa, @intCast(text.writer.end));
        try out.kind.append(b.gpa, kind);
        try out.row.append(b.gpa, row);
        try out.state.append(b.gpa, on.name);
        try out.probe_start.append(b.gpa, @intCast(out.subject.items.len));
    }
};

/// Fills `out` (cleared first) with every bench that has a probe. Asserts
/// the intent is usable (the judge skips the rows otherwise).
pub fn planInto(gpa: Allocator, design: Design, intent: *const IntentMap, states: []const StateMap, t: Tables, setup: Setup, out: *Plan) Allocator.Error!void {
    assert(intent.isUsable());
    assert(setup.dbu_per_unit > 0);
    out.deinit(gpa);
    out.* = .{};
    try out.text_start.append(gpa, 0);
    try out.probe_start.append(gpa, 0);
    var circuit: Writer.Allocating = .init(gpa);
    defer circuit.deinit();
    writeCircuit(gpa, &circuit.writer, design, setup) catch return error.OutOfMemory;
    const b: Builder = .{ .gpa = gpa, .design = design, .setup = setup, .circuit = circuit.written(), .out = out };
    for (0..states.len + 1) |s| {
        const state: ?*const StateMap = if (s == 0) null else &states[s - 1];
        var in_state = if (state) |st| try intent.inState(gpa, st) else IntentMap{};
        defer if (state != null) in_state.deinit(gpa);
        const supplies = if (state != null) &in_state else intent;
        const on: On = .{ .supplies = supplies, .off = if (state) |st| st.off.items else &.{}, .name = if (state) |st| st.name else null };
        for (t.dc_path.head.rule.items, 0..) |rule, row| try b.dcPath(rule, @intCast(row), on, t.dc_path.shunt.items[row].raw);
        for (t.floating_gate.head.rule.items, 0..) |rule, row| try b.floatingGate(rule, @intCast(row), on, t.floating_gate);
        for (t.operating.head.rule.items, 0..) |rule, row| try b.operating(rule, @intCast(row), on, t.operating);
    }
    assert(out.probe_start.items.len == out.kind.items.len + 1);
}

/// Bench `b`'s probe values from the simulator's `stdout` into `values`
/// (one per probe); false when one is missing or not finite.
pub fn parseInto(p: *const Plan, b: u32, stdout: []const u8, values: []f64) bool {
    const span = p.probesOf(b);
    assert(values.len == span[1] - span[0]);
    for (values, 0..) |*v, k| {
        var name_buf: [16]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "p{d}", .{k}) catch unreachable;
        v.* = printed(stdout, name) orelse return false;
        if (!std.math.isFinite(v.*)) return false;
    }
    return true;
}

// ---- private ----

/// A transient over `ns` in a thousand steps from the `.ic` values.
fn writeTran(w: *Writer, ns: f64) Writer.Error!void {
    assert(ns > 0);
    try w.writeAll("tran ");
    try float.debug(w, ns / 1000.0);
    try w.writeAll("n ");
    try float.debug(w, ns);
    try w.writeAll("n uic\n");
}

/// Net `n` starting at `volts` (`.ic` into `ic`) and probe `k` its voltage
/// at `ns` (`meas` into `body`).
fn writeHeld(ic: *Writer, body: *Writer, k: usize, n: u32, volts: f64, ns: f64) Writer.Error!void {
    try ic.print(".ic v(n{d})=", .{n});
    try float.debug(ic, volts);
    try ic.writeByte('\n');
    try body.print("meas tran p{d} find v(n{d}) at=", .{ k, n });
    try float.debug(body, ns);
    try body.writeAll("n\n");
}

fn writeBench(w: *Writer, setup: Setup, rule: StrId, on: On, shunt: f64, circuit: []const u8, ic: []const u8, body: []const u8, count: usize) Writer.Error!void {
    assert(count > 0);
    assert(shunt > 0);
    try w.print("* {s}: ", .{setup.strings.resolve(rule)});
    if (on.name) |name| try w.print("power state {s}\n", .{setup.strings.resolve(name)}) else try w.writeAll("every supply on\n");
    for (setup.includes) |path| try w.print(".include \"{s}\"\n", .{path});
    try w.writeAll(".option rshunt=");
    try float.debug(w, shunt);
    try w.writeByte('\n');
    if (setup.scale_m) |m| {
        try w.writeAll(".option scale=");
        try float.debug(w, m);
        try w.writeByte('\n');
    }
    try w.writeAll(circuit);
    const s = on.supplies;
    for (s.supply_net.items, 0..) |net, k| {
        try w.print("vs{d} n{d} 0 dc ", .{ k, @backingInt(net) });
        try float.debug(w, s.heldAt(k).raw / 1000.0);
        try w.writeByte('\n');
    }
    for (on.off, 0..) |net, k| try w.print("vo{d} n{d} 0 dc 0\n", .{ k, @backingInt(net) });
    try w.writeAll(ic);
    try w.writeAll(".control\nset numdgt=15\n");
    try w.writeAll(body);
    try w.writeAll("print");
    for (0..count) |k| try w.print(" p{d}", .{k});
    try w.writeAll("\n.endc\n.end\n");
}

/// Every device's card on nodes `n<net id>`, then which cards' bulk is an
/// assumption (`card.Tied`).
fn writeCircuit(gpa: Allocator, w: *Writer, design: Design, setup: Setup) (Allocator.Error || Writer.Error)!void {
    const devices = design.devices;
    var tied: card.Tied = .{};
    defer tied.cards.deinit(gpa);
    var names: [card.max_terminals][16]u8 = undefined;
    var nodes: [card.max_terminals][]const u8 = undefined;
    for (0..devices.len()) |d| {
        const id: DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        const terms = devices.terminalsOf(id);
        assert(terms.nets.len <= card.max_terminals);
        for (terms.nets, 0..) |n, k| nodes[k] = std.fmt.bufPrint(&names[k], "n{d}", .{@backingInt(n)}) catch unreachable;
        // A subcircuit takes every size its parameters name.
        const called = setup.recognition.calls(devices.model.items[d]);
        try card.writeCard(w, devices.kind.items[d], called, @intCast(d), terms.roles, nodes[0..terms.nets.len], setup.strings.resolve(devices.model.items[d]), devices.paramsOf(id), setup.dbu_per_unit, if (called) .all else .primitive);
        try tied.add(gpa, devices.kind.items[d], terms.nets.len, setup.strings.resolve(devices.model.items[d]));
    }
    try tied.write(w);
}

/// The number on `name`'s `name = value` line, or null.
fn printed(stdout: []const u8, name: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    var bound: usize = 0;
    while (lines.next()) |line| : (bound += 1) {
        assert(bound <= stdout.len);
        const t = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, t, name)) continue;
        const rest = std.mem.trimStart(u8, t[name.len..], " \t");
        if (rest.len == 0 or rest[0] != '=') continue;
        return std.fmt.parseFloat(f64, std.mem.trim(u8, rest[1..], " \t")) catch null;
    }
    return null;
}

// ---- tests ----

test "parseInto reads each probe's printed value and refuses a missing one" {
    // Oracle: spec example: ngspice's `print p0 p1` in batch mode writes
    // one `name = value` line per scalar.
    const gpa = std.testing.allocator;
    var p: Plan = .{};
    defer p.deinit(gpa);
    try p.kind.append(gpa, .dc_path);
    try p.row.append(gpa, 0);
    try p.state.append(gpa, null);
    try p.text_start.appendSlice(gpa, &.{ 0, 0 });
    try p.probe_start.appendSlice(gpa, &.{ 0, 2 });
    try p.subject.appendSlice(gpa, &.{ 3, 4 });
    try p.quantity.appendSlice(gpa, &.{ .supply_current, .supply_current });
    var values: [2]f64 = undefined;
    try std.testing.expect(parseInto(&p, 0, "Note: ...\np0 = 1.800000000000000e-03\np1 = -2.5e+00\n", &values));
    try std.testing.expectEqual(@as(f64, 1.8e-3), values[0]);
    try std.testing.expectEqual(@as(f64, -2.5), values[1]);
    try std.testing.expect(!parseInto(&p, 0, "p0 = 1.0\n", &values));
    try std.testing.expect(!parseInto(&p, 0, "p0 = 1.0\np1 = nan\n", &values));
}
