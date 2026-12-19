//! The ERC sources' columns (report E01): the per-net tables a `measure`
//! rule over `nets` or `devices` reads, built once per run, and one batch
//! of a column filled from them by row. In: the design, the intent keyed by
//! net, the labelled nets, the propagated voltages. Out: `Facts`, and a
//! column's values over a batch of rows (`fill`). Conditions are 1 and 0,
//! voltages mV, counts whole. The columns: ingest's measure.zig.
//!
//! Contents:
//! - `pub const Col = enum(u8)`, `pub const col_of: [measure.columns.len]?Col`
//! - `pub const Facts = struct`, `deinit`, `pub fn factsInto(gpa: Allocator, design: Design, intent: *const IntentMap, out: *Facts) Allocator.Error!void`
//! - `pub const View = struct { design, facts, ports, intent, voltage }`
//! - `pub fn isVoltage(c: Col) bool`, `pub fn isIntent(c: Col) bool`
//! - `pub fn known(v: View, c: Col, item: u32) bool`
//! - `pub fn fill(v: View, c: Col, items: []const u32, out: []f64) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest_deck = @import("ingest").deck;
const measure = ingest_deck.measure;
const net_ = @import("../../topology/net.zig");
const NetId = net_.NetId;
const device_ = @import("../../topology/device.zig");
const DeviceId = device_.DeviceId;
const TerminalRole = device_.TerminalRole;
const PortTable = @import("../../topology/port.zig").PortTable;
const head = @import("../head.zig");
const Design = head.Design;
const terminalNet = head.terminalNet;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
const conduct = @import("../topology/conduct.zig");
const components = @import("geom").connectivity.componentsInto;

/// Every ERC column, by the name the deck reads it by.
pub const Col = enum(u8) {
    gates,
    sources,
    drains,
    bulks,
    bases,
    emitters,
    collectors,
    pins,
    terminals,
    devices,
    port,
    supply,
    ground,
    power_path,
    ground_path,
    vmax,
    vmin,
    gate_supply,
    gate_ground,
    source_supply,
    source_ground,
    drain_supply,
    drain_ground,
    bulk_supply,
    bulk_ground,
    power_terminals,
    ground_terminals,
    gate_vmax,
    gate_vmin,
    channel_vmax,
    channel_vmin,
    bulk_vmax,
    bulk_vmin,
};

/// Each measure column's ERC column; null for a DRC source's.
pub const col_of: [measure.columns.len]?Col = blk: {
    @setEvalBranchQuota(100_000);
    var out: [measure.columns.len]?Col = @splat(null);
    var found = 0;
    for (measure.columns, 0..) |c, i| if (c.source.isErc()) {
        for (@typeInfo(Col).@"enum".field_names, 0..) |name, k| {
            if (std.mem.eql(u8, name, c.name)) out[i] = @fromBackingInt(@intCast(k));
        }
        if (out[i] == null) @compileError("no ERC column " ++ c.name);
        found += 1;
    };
    if (found != @typeInfo(Col).@"enum".field_names.len) @compileError("an ERC column has no measure column");
    break :blk out;
};

/// The per-net tables, by `NetId`.
pub const Facts = struct {
    /// Terminals on the net by role (`Col.gates` .. `Col.pins`), every
    /// terminal, and the distinct devices: `count[c][net]`.
    count: [10]std.ArrayList(u32) = @splat(.empty),
    /// 1 a declared power supply, 2 a declared ground, 0 neither.
    rail: std.ArrayList(u8) = .empty,
    /// Bit 0 a path to power, bit 1 a path to ground (`power_path`).
    reach: std.ArrayList(u8) = .empty,

    pub fn deinit(f: *Facts, gpa: Allocator) void {
        for (&f.count) |*c| c.deinit(gpa);
        f.rail.deinit(gpa);
        f.reach.deinit(gpa);
    }
};

/// What a column reads.
pub const View = struct {
    design: Design,
    facts: *const Facts,
    ports: *const PortTable,
    intent: *const IntentMap,
    voltage: *const NetVoltage,
};

/// The tables of `design` under `intent`, into `out` (cleared first). The
/// paths join through MOS channels and resistor pins (`conduct.default`);
/// a declared supply breaks a path and gives it its role.
pub fn factsInto(gpa: Allocator, design: Design, intent: *const IntentMap, out: *Facts) Allocator.Error!void {
    const nets = design.nets.netCount();
    const devices = design.devices;
    for (&out.count) |*c| {
        c.clearRetainingCapacity();
        try c.appendNTimes(gpa, 0, nets);
    }
    // The last device counted on each net: a device on a net twice is one.
    const last = try gpa.alloc(u32, nets);
    defer gpa.free(last);
    @memset(last, std.math.maxInt(u32));
    for (0..devices.len()) |d| {
        const term = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
        for (term.nets, term.roles) |net, role| {
            if (net == .none) continue;
            const n = @backingInt(net);
            assert(n < nets);
            out.count[roleSlot(role)].items[n] += 1;
            out.count[8].items[n] += 1;
            if (last[n] != d) out.count[9].items[n] += 1;
            last[n] = @intCast(d);
        }
    }
    out.rail.clearRetainingCapacity();
    try out.rail.appendNTimes(gpa, 0, nets);
    for (intent.supply_net.items, intent.supply_role.items) |net, role| {
        if (@backingInt(net) < nets) out.rail.items[@backingInt(net)] = if (role == .power) 1 else 2;
    }
    try reachInto(gpa, design, out.rail.items, &out.reach);
}

/// A voltage column, which reads the propagation.
pub fn isVoltage(c: Col) bool {
    return switch (c) {
        .vmax, .vmin, .gate_vmax, .gate_vmin, .channel_vmax, .channel_vmin, .bulk_vmax, .bulk_vmin => true,
        else => false,
    };
}

/// A column that reads the declared supplies (a voltage column among them).
pub fn isIntent(c: Col) bool {
    return switch (c) {
        .supply, .ground, .power_path, .ground_path, .gate_supply, .gate_ground, .source_supply, .source_ground => true,
        .drain_supply, .drain_ground, .bulk_supply, .bulk_ground, .power_terminals, .ground_terminals => true,
        else => isVoltage(c),
    };
}

/// Whether the supplies reach what voltage column `c` reads on `item` (a
/// net or a device): always for any other column.
pub fn known(v: View, c: Col, item: u32) bool {
    if (!isVoltage(c)) return true;
    return switch (c) {
        .vmax, .vmin => v.voltage.known(@fromBackingInt(item)),
        .gate_vmax, .gate_vmin => v.voltage.known(netOf(v, item, .gate)),
        .bulk_vmax, .bulk_vmin => v.voltage.known(netOf(v, item, .bulk)),
        .channel_vmax, .channel_vmin => v.voltage.known(netOf(v, item, .source)) or v.voltage.known(netOf(v, item, .drain)),
        else => unreachable, // isVoltage lists eight
    };
}

/// Column `c` over `items` (nets for a net column, devices for a device
/// column) into `out[0..items.len]`. Asserts each read voltage is `known`.
pub fn fill(v: View, c: Col, items: []const u32, out: []f64) void {
    assert(items.len <= out.len);
    const f = v.facts;
    switch (c) {
        inline .gates, .sources, .drains, .bulks, .bases, .emitters, .collectors, .pins, .terminals, .devices => |k| {
            const column = f.count[@backingInt(k)].items;
            for (items, out[0..items.len]) |n, *o| o.* = @floatFromInt(column[n]);
        },
        .port => for (items, out[0..items.len]) |n, *o| {
            o.* = flag(v.ports.nameOf(@fromBackingInt(n)) != null);
        },
        .supply => for (items, out[0..items.len]) |n, *o| {
            o.* = flag(f.rail.items[n] == 1);
        },
        .ground => for (items, out[0..items.len]) |n, *o| {
            o.* = flag(f.rail.items[n] == 2);
        },
        .power_path => for (items, out[0..items.len]) |n, *o| {
            o.* = flag(f.reach.items[n] & 1 != 0);
        },
        .ground_path => for (items, out[0..items.len]) |n, *o| {
            o.* = flag(f.reach.items[n] & 2 != 0);
        },
        .vmax => for (items, out[0..items.len]) |n, *o| {
            o.* = v.voltage.hi.items[n];
        },
        .vmin => for (items, out[0..items.len]) |n, *o| {
            o.* = v.voltage.lo.items[n];
        },
        inline .gate_supply, .gate_ground, .source_supply, .source_ground, .drain_supply, .drain_ground, .bulk_supply, .bulk_ground => |k| {
            const name = @tagName(k);
            const role: TerminalRole = comptime roleNamed(name[0..std.mem.indexOfScalar(u8, name, '_').?]);
            const want: u8 = comptime if (std.mem.endsWith(u8, name, "_supply")) 1 else 2;
            for (items, out[0..items.len]) |d, *o| o.* = flag(railOf(v, netOf(v, d, role)) == want);
        },
        inline .power_terminals, .ground_terminals => |k| {
            const want: u8 = comptime if (k == .power_terminals) 1 else 2;
            for (items, out[0..items.len]) |d, *o| {
                var n: u32 = 0;
                for (v.design.devices.terminalsOf(@fromBackingInt(d)).nets) |net| n += @intFromBool(railOf(v, net) == want);
                o.* = @floatFromInt(n);
            }
        },
        inline .gate_vmax, .gate_vmin, .bulk_vmax, .bulk_vmin => |k| {
            const role: TerminalRole = comptime if (std.mem.startsWith(u8, @tagName(k), "gate")) .gate else .bulk;
            const high = comptime std.mem.endsWith(u8, @tagName(k), "vmax");
            for (items, out[0..items.len]) |d, *o| {
                const n = @backingInt(netOf(v, d, role));
                o.* = if (high) v.voltage.hi.items[n] else v.voltage.lo.items[n];
            }
        },
        .channel_vmax => for (items, out[0..items.len]) |d, *o| {
            o.* = channel(v, d, true);
        },
        .channel_vmin => for (items, out[0..items.len]) |d, *o| {
            o.* = channel(v, d, false);
        },
    }
}

// ---- private ----

fn flag(b: bool) f64 {
    return if (b) 1 else 0;
}

/// The count slot of a role: gate, source, drain, bulk, base, emitter,
/// collector, then every pin.
fn roleSlot(role: TerminalRole) usize {
    return switch (role) {
        .gate => 0,
        .source => 1,
        .drain => 2,
        .bulk => 3,
        .base => 4,
        .emitter => 5,
        .collector => 6,
        .pin => 7,
    };
}

fn roleNamed(comptime name: []const u8) TerminalRole {
    @setEvalBranchQuota(10_000);
    return std.meta.stringToEnum(std.meta.Tag(TerminalRole), name) orelse @compileError("no role " ++ name);
}

/// Device `d`'s first terminal of `role`, or `.none`.
fn netOf(v: View, d: u32, role: TerminalRole) NetId {
    const term = v.design.devices.terminalsOf(@fromBackingInt(d));
    return terminalNet(term.nets, term.roles, role);
}

fn railOf(v: View, net: NetId) u8 {
    if (net == .none) return 0;
    return v.facts.rail.items[@backingInt(net)];
}

/// The highest (or lowest) voltage over the source and drain the supplies
/// reach; `known` asserted one of them.
fn channel(v: View, d: u32, high: bool) f64 {
    var out: ?f64 = null;
    for ([_]TerminalRole{ .source, .drain }) |role| {
        const net = netOf(v, d, role);
        if (!v.voltage.known(net)) continue;
        const x = if (high) v.voltage.hi.items[@backingInt(net)] else v.voltage.lo.items[@backingInt(net)];
        out = if (out) |o| (if (high) @max(o, x) else @min(o, x)) else x;
    }
    return out.?;
}

/// Each net's paths to the supplies: a supply net reaches its own role;
/// any other net, the roles of the supplies its path (joined away from the
/// supplies) touches.
fn reachInto(gpa: Allocator, design: Design, rail: []const u8, out: *std.ArrayList(u8)) Allocator.Error!void {
    const count: u32 = @intCast(rail.len);
    var edges: std.ArrayList([2]u32) = .empty;
    defer edges.deinit(gpa);
    try conduct.edgesInto(gpa, design, count, conduct.default, &edges);
    var inner: std.ArrayList([2]u32) = .empty;
    defer inner.deinit(gpa);
    for (edges.items) |e| if (rail[e[0]] == 0 and rail[e[1]] == 0) try inner.append(gpa, e);
    var labels: std.ArrayList(u32) = .empty;
    defer labels.deinit(gpa);
    try components(gpa, count, inner.items, &labels);
    const path = try gpa.alloc(u8, count);
    defer gpa.free(path);
    @memset(path, 0);
    for (edges.items) |e| for ([2][2]u32{ e, .{ e[1], e[0] } }) |ft| {
        if (rail[ft[0]] != 0 or rail[ft[1]] == 0) continue;
        path[labels.items[ft[0]]] |= rail[ft[1]];
    };
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, count);
    for (rail, 0..) |r, n| out.appendAssumeCapacity(if (r != 0) r else path[labels.items[n]]);
    assert(out.items.len == count);
}
