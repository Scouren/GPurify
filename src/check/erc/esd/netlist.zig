//! The ESD sub-network as a SPICE netlist (catalog ERC-C15, report E09):
//! for every `esd_path` row, every pin of its source layer and every
//! declared supply its clamps reach, the network that row's static check
//! solves (path.zig): the pin's net, the supply and every net between them
//! as the interconnect's extracted resistors (power/extract.zig's chains),
//! and each clamp as its own device card on the nodes it attaches to, in
//! place of the fixed resistance the static check gives it. One `.subckt`
//! per pin and supply, the human-body-model pin combination (JS-001: the
//! zapped pin against one supply, every other pin open), its ports the pin
//! and the supply, then each clamp terminal off the path, which a bench
//! ties. With the foundry's device models included and a pulse source on
//! the pin, a transient run simulates the discharge. A pin into its own
//! supply crosses no clamp and is not written.
//!
//! Nodes: the pin's entry node is its net's name, every pin of the supply
//! the supply's name (so they are one node, as the static check holds them
//! all at 0 V), any other node `name#k`, `k` counting the net's nodes from
//! 1 in network order; a net is named by its label, `n<id>` without one
//! or with one a card cannot carry. Two nets of one name refuse the write.
//!
//! Contents:
//! - `pub const Naming = struct { strings, ports, recognition, dbu_per_unit }`
//! - `pub const Refusal = struct { rule, at, why }`, `pub const Why = enum`, `pub const Error`
//! - `pub fn writeSubnets(gpa: Allocator, w: *std.Io.Writer, design: Design, intent: *const IntentMap, process: Process, t: *const EsdPathTable, naming: Naming, refusal: *Refusal) Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const Point = geom.Point;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const NetId = @import("../../topology/net.zig").NetId;
const DeviceId = @import("../../topology/device.zig").DeviceId;
const PortTable = @import("../../topology/port.zig").PortTable;
const card = @import("../../topology/card.zig");
const DeviceRecognition = @import("ingest").deck.DeviceRecognition;
const head_ = @import("../head.zig");
const Design = head_.Design;
const IntentMap = @import("../facts.zig").IntentMap;
const power = @import("../power/root.zig");
const Process = power.grid.Process;
const PowerDiag = power.grid.PowerDiag;
const StressGrid = power.extract.StressGrid;
const clamp_reach = @import("../clamp_reach.zig");
const clampDevicesInto = @import("path.zig").clampDevicesInto;
const EsdPathTable = @import("tables.zig").EsdPathTable;

/// How nodes and sizes are written.
pub const Naming = struct {
    /// Label text.
    strings: *const StrTable,
    /// Each net's labels: its name.
    ports: *const PortTable,
    /// Which models a card calls as a subcircuit.
    recognition: *const DeviceRecognition,
    /// Database units per written length unit: the deck's `netlist_scale`,
    /// else the metre.
    dbu_per_unit: f64,
};

/// Why nothing more was written.
pub const Why = enum {
    /// The row's network could not be built (power/extract.zig's
    /// `PowerError`: a conductor with no sheet resistance, an island).
    unbuildable,
    /// Two nets of one network carry one name.
    name_clash,
};

/// The row and pin a write stopped at, and why.
pub const Refusal = struct { rule: StrId = @fromBackingInt(0), at: Point = .{ .x = 0, .y = 0 }, why: Why = .unbuildable };

/// `Refused`: `Refusal` says where and why.
pub const Error = error{Refused} || Allocator.Error || Writer.Error;

/// Writes one `.subckt esd<k>` per row, pin and supply (`k` from 1), each
/// after a comment naming its rule, pin and supply, and returns how many.
/// The caller has checked the intent is usable. Refused at the first
/// network that cannot be built or named; what was written stays.
pub fn writeSubnets(gpa: Allocator, w: *Writer, design: Design, intent: *const IntentMap, process: Process, t: *const EsdPathTable, naming: Naming, refusal: *Refusal) Error!u32 {
    assert(intent.isUsable());
    assert(naming.dbu_per_unit > 0);
    const store = design.store;
    const nets = design.nets;
    var walk: clamp_reach.Walk = .{};
    defer walk.deinit(gpa);
    var path: std.ArrayList(NetId) = .empty;
    defer path.deinit(gpa);
    var clamps_on: std.ArrayList(DeviceId) = .empty;
    defer clamps_on.deinit(gpa);
    var held: std.ArrayList(PolyId) = .empty;
    defer held.deinit(gpa);
    var stress: StressGrid = .{};
    defer stress.deinit(gpa);
    var written: u32 = 0;
    for (t.head.rule.items, 0..) |rule, row| {
        const clamps = t.clamp.items[t.clamp_start.items[row]..t.clamp_start.items[row + 1]];
        const pad_layer = t.pad.items[row];
        const pins = store.polysOnLayer(t.source.items[row]);
        for (pins.start..pins.end) |p| {
            const pin: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
            const net = nets.netOf(pin);
            if (net == .none or nets.holes.isHole(pin)) continue;
            try clamp_reach.clampReachInto(gpa, design, intent, clamps, net, &walk);
            path.clearRetainingCapacity();
            try path.appendSlice(gpa, walk.reached.items);
            std.mem.sortUnstable(NetId, path.items, {}, lessNet);
            try clampDevicesInto(gpa, design, intent, clamps, path.items, &clamps_on);
            for (path.items) |sink| {
                if (intent.supply(sink) == null or sink == net) continue;
                held.clearRetainingCapacity();
                for (nets.polysOf(sink)) |q| if (store.polyLayer(q) == pad_layer and !nets.holes.isHole(q)) try held.append(gpa, q);
                refusal.* = .{ .rule = rule, .at = store.firstVertex(pin) };
                var diag: PowerDiag = .{};
                power.extract.extractStressInto(gpa, store, nets, design.devices, process, .{
                    .nets = path.items,
                    .source = pin,
                    .current = t.current.items[row],
                    .sink = sink,
                    .pins = held.items,
                    .devices = clamps_on.items,
                    .device_resistance = t.clamp_resistance.items[row],
                }, &stress, &diag) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return error.Refused,
                };
                written += 1;
                try w.print("* esd{d}: esd_path {s}, the pin at ", .{ written, naming.strings.resolve(rule) });
                try umPoint(w, store.firstVertex(pin), process.grid.dbu_per_um);
                var buf: [16]u8 = undefined;
                try w.print(" um into {s}; the row forces {d} uA and holds each clamp at {d} ohm\n", .{ netName(naming, sink, &buf), t.current.items[row].raw, t.clamp_resistance.items[row].raw });
                try writeSubckt(gpa, w, design, &stress, written, naming, refusal);
            }
        }
    }
    return written;
}

// ---- private ----

/// One stress network as `.subckt esd<k>`: ports, the interconnect's
/// resistors, the clamps' cards.
fn writeSubckt(gpa: Allocator, w: *Writer, design: Design, stress: *const StressGrid, k: u32, naming: Naming, refusal: *Refusal) Error!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const g = &stress.grid;
    assert(g.source_node.items.len > 0);
    assert(stress.entry < g.nodeCount());
    const nodes = g.nodeCount();
    const entry = stress.entry;
    const sink = g.node_net.items[g.source_node.items[0]];
    // Each node's name: the entry and held nodes bare, the rest numbered
    // within their net.
    const node_name = try arena.alloc([]const u8, nodes);
    var seen: std.AutoHashMapUnmanaged(NetId, u32) = .empty;
    var taken: std.StringHashMapUnmanaged(NetId) = .empty;
    for (node_name, g.node_net.items, 0..) |*name, net, i| {
        const base = try nameOf(arena, naming, net, &taken, refusal);
        const bare = i == entry or std.sort.binarySearch(u32, g.source_node.items, @as(u32, @intCast(i)), orderU32) != null;
        if (bare) {
            name.* = base;
            continue;
        }
        const count = try seen.getOrPutValue(arena, net, 0);
        count.value_ptr.* += 1;
        name.* = try std.fmt.allocPrint(arena, "{s}#{d}", .{ base, count.value_ptr.* });
    }
    // Clamp terminals on no path net: ports after the pin and the supply.
    const devices = design.devices;
    var off_path: std.ArrayList(NetId) = .empty;
    const first_device = g.edgeCount() - @as(u32, @intCast(stress.device.items.len));
    for (stress.device.items, 0..) |d, e| {
        if (e > 0 and stress.device.items[e - 1] == d) continue;
        for (devices.terminalsOf(d).nets) |n| if (attachNode(stress, first_device, d, n) == null and std.mem.indexOfScalar(NetId, off_path.items, n) == null) try off_path.append(arena, n);
    }
    std.mem.sortUnstable(NetId, off_path.items, {}, lessNet);
    try w.print(".subckt esd{d} {s} {s}", .{ k, node_name[entry], try nameOf(arena, naming, sink, &taken, refusal) });
    for (off_path.items) |n| try w.print(" {s}", .{try nameOf(arena, naming, n, &taken, refusal)});
    try w.writeByte('\n');
    var tied: card.Tied = .{};
    var r: u32 = 0;
    for (0..first_device) |e| {
        const a = node_name[g.edge_from.items[e]];
        const b = node_name[g.edge_to.items[e]];
        if (std.mem.eql(u8, a, b)) continue;
        r += 1;
        try w.print("R{d} {s} {s} ", .{ r, a, b });
        try float.debug(w, g.edge_resistance.items[e].raw);
        try w.writeByte('\n');
    }
    for (stress.device.items, 0..) |d, e| {
        if (e > 0 and stress.device.items[e - 1] == d) continue;
        const terms = devices.terminalsOf(d);
        assert(terms.nets.len <= card.max_terminals);
        var term_name: [card.max_terminals][]const u8 = undefined;
        for (terms.nets, term_name[0..terms.nets.len]) |n, *name| {
            name.* = if (attachNode(stress, first_device, d, n)) |node| node_name[node] else try nameOf(arena, naming, n, &taken, refusal);
        }
        try card.writeCard(w, devices.kind.items[@backingInt(d)], naming.recognition.calls(devices.model.items[@backingInt(d)]), @backingInt(d), terms.roles, term_name[0..terms.nets.len], naming.strings.resolve(devices.model.items[@backingInt(d)]), devices.paramsOf(d), naming.dbu_per_unit, .all);
        try tied.add(arena, devices.kind.items[@backingInt(d)], terms.nets.len, naming.strings.resolve(devices.model.items[@backingInt(d)]));
    }
    try tied.write(w);
    try w.print(".ends esd{d}\n", .{k});
}

/// Device `d`'s attach node on net `n`: an end of one of its device edges
/// (the last edges of the grid, from `first`); null when it touches no
/// path net there.
fn attachNode(stress: *const StressGrid, first: u32, d: DeviceId, n: NetId) ?u32 {
    const g = &stress.grid;
    for (stress.device.items, first..) |dd, e| {
        if (dd != d) continue;
        for ([2]u32{ g.edge_from.items[e], g.edge_to.items[e] }) |node| if (g.node_net.items[node] == n) return node;
    }
    return null;
}

/// Net `n`'s name, held in `arena`; `taken` records each name's net, and a
/// second net taking a name refuses (`refusal.why` set).
fn nameOf(arena: Allocator, naming: Naming, n: NetId, taken: *std.StringHashMapUnmanaged(NetId), refusal: *Refusal) Error![]const u8 {
    var buf: [16]u8 = undefined;
    const text = try arena.dupe(u8, netName(naming, n, &buf));
    const slot = try taken.getOrPut(arena, text);
    if (!slot.found_existing) {
        slot.value_ptr.* = n;
    } else if (slot.value_ptr.* != n) {
        refusal.why = .name_clash;
        return error.Refused;
    }
    return text;
}

/// `n`'s label when a card can carry it (no blank, control byte, `=`, `,`,
/// quote, parenthesis or `#`), else `n<id>` written into `buf`.
fn netName(naming: Naming, n: NetId, buf: *[16]u8) []const u8 {
    if (naming.ports.nameOf(n)) |id| {
        const text = naming.strings.resolve(id);
        const usable = text.len > 0 and for (text) |c| {
            if (c <= ' ' or c == 0x7f or std.mem.indexOfScalar(u8, "=,'\"()#", c) != null) break false;
        } else true;
        if (usable) return text;
    }
    return std.fmt.bufPrint(buf, "n{d}", .{@backingInt(n)}) catch unreachable;
}

/// `(x, y)` in um.
fn umPoint(w: *Writer, at: Point, dbu_per_um: i64) Writer.Error!void {
    const per: f64 = @floatFromInt(dbu_per_um);
    try w.writeByte('(');
    try float.display(w, @as(f64, @floatFromInt(at.x)) / per);
    try w.writeAll(", ");
    try float.display(w, @as(f64, @floatFromInt(at.y)) / per);
    try w.writeByte(')');
}

fn lessNet(_: void, a: NetId, b: NetId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn orderU32(want: u32, item: u32) std.math.Order {
    return std.math.order(want, item);
}
