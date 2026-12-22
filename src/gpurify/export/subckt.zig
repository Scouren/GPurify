//! The extracted circuit as the SPICE and DSPF writers print it: one
//! subcircuit's name and pins, every layout net's name and pin node, and the
//! devices with their terminals on the parasitic network's nodes. In: what
//! `gpurify.subckt_build.buildInto` fills. Out: the device cards, written
//! here for both writers, which name nodes their own way.
//!
//! Contents:
//! - `pub const Value = union(enum) { length, area, count, number }`
//! - `pub const Subckt = struct`, `deinit`, `clear`, `deviceCount`, `terminalsOf`, `referenceOf`, `paramsOf`
//! - `pub const Terminal = struct { net, device, position }`
//! - `pub const Tied = struct`, `add(t: *Tied, arena: Allocator, s: *const Subckt, device: usize) Allocator.Error!void`, `write(t: *const Tied, w: *std.Io.Writer) std.Io.Writer.Error!void`
//! - `pub fn terminalsByNetInto(gpa: Allocator, s: *const Subckt, out: *std.ArrayList(Terminal)) Allocator.Error!void`
//! - `pub fn terminalsOn(sorted: []const Terminal, id: u32) []const Terminal`
//! - `pub fn cardNodes(kind: DeviceKind, terminals: usize) usize`
//! - `pub fn writeCard(w: *std.Io.Writer, network: *const ParasiticNetwork, s: *const Subckt, device: usize, names: Names, diag: *Diagnostic) Error!void`
//! - `pub fn writeParams(w: *std.Io.Writer, s: *const Subckt, device: usize) std.Io.Writer.Error!void`
//! - `pub fn writePin(w: *std.Io.Writer, kind: DeviceKind, position: u32) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const float = @import("geom").float;
const DeviceKind = @import("ingest").deck.DeviceKind;
const network_mod = @import("extract").network;
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const header = @import("header.zig");
const Header = header.Header;
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const Names = net.Names;

/// A device parameter: a length in database units, an area in their square
/// (both written divided by the scale, as `.option scale` reads them back),
/// a count, or a dimensionless number (a well-proximity integral).
pub const Value = union(enum) { length: f64, area: f64, count: u32, number: f64 };

/// One subcircuit. Nets are the layout's `NetId` rows. Invariants: the
/// `*_start` columns are CSR, one longer than the device columns;
/// `net_name` and `pin_node` hold one row per layout net; every
/// `terminal_node` and `pin_node` that is not `.ground` is a node of its
/// net.
pub const Subckt = struct {
    /// The `.subckt` name: the reference's top cell, or the layout file's
    /// stem. Every name is text the run owns.
    name: []const u8 = "",
    /// Whether the names are the reference's, through the LVS pairing, not
    /// the layout's own.
    by_reference: bool = false,
    /// The pins in order, each a layout net.
    pin_net: std.ArrayList(u32) = .empty,
    /// Each net's name, and whether GPurify made it up (network.zig
    /// `nameRestInto`).
    net_name: std.ArrayList(?[]const u8) = .empty,
    net_generated: std.ArrayList(bool) = .empty,
    /// Each pin net's pin node, which SPICE writes bare; `.ground` for a
    /// net that is no pin, or has no node.
    pin_node: std.ArrayList(NodeId) = .empty,
    /// Each device's card name, its letter first (`XM1`).
    device_name: std.ArrayList([]const u8) = .empty,
    device_model: std.ArrayList([]const u8) = .empty,
    device_kind: std.ArrayList(DeviceKind) = .empty,
    /// Whether the device's model is called as a subcircuit.
    device_called: std.ArrayList(bool) = .empty,
    /// Terminals in card order: MOS drain, gate, source, bulk; BJT
    /// collector, base, emitter; a passive's pins in turn.
    terminal_start: std.ArrayList(u32) = .empty,
    terminal_net: std.ArrayList(u32) = .empty,
    /// The node each terminal sits on; `.ground` when its net has none.
    terminal_node: std.ArrayList(NodeId) = .empty,
    param_start: std.ArrayList(u32) = .empty,
    /// The card's names for them (`w`, `nf`, `ad`, ...).
    param_name: std.ArrayList([]const u8) = .empty,
    param_value: std.ArrayList(Value) = .empty,
    /// The written length unit, nm: the deck's `netlist_scale`, or the
    /// metre (1e9).
    unit_nm: f64 = 1e9,
    /// Database units per written length unit.
    dbu_per_unit: f64 = 1.0,

    pub fn deinit(s: *Subckt, gpa: Allocator) void {
        inline for (@typeInfo(Subckt).@"struct".field_names) |f| {
            if (@typeInfo(@FieldType(Subckt, f)) == .@"struct") @field(s, f).deinit(gpa);
        }
    }

    /// Every row gone, the CSR columns holding their first offset.
    pub fn clear(s: *Subckt, gpa: Allocator) Allocator.Error!void {
        inline for (@typeInfo(Subckt).@"struct".field_names) |f| {
            if (@typeInfo(@FieldType(Subckt, f)) == .@"struct") @field(s, f).clearRetainingCapacity();
        }
        try s.terminal_start.append(gpa, 0);
        try s.param_start.append(gpa, 0);
    }

    pub fn deviceCount(s: *const Subckt) usize {
        return s.device_name.items.len;
    }

    /// One device's terminals: their nets and nodes, card order.
    pub fn terminalsOf(s: *const Subckt, device: usize) struct { nets: []const u32, nodes: []const NodeId } {
        const from = s.terminal_start.items[device];
        const to = s.terminal_start.items[device + 1];
        return .{ .nets = s.terminal_net.items[from..to], .nodes = s.terminal_node.items[from..to] };
    }

    /// The reference a file named after this circuit states: `head`'s, null
    /// when the names are the layout's own.
    pub fn referenceOf(s: *const Subckt, head: *const Header) ?[]const u8 {
        assert(s.net_name.items.len == s.pin_node.items.len);
        return if (s.by_reference) head.reference_path else null;
    }

    pub fn paramsOf(s: *const Subckt, device: usize) struct { names: []const []const u8, values: []const Value } {
        const from = s.param_start.items[device];
        const to = s.param_start.items[device + 1];
        return .{ .names = s.param_name.items[from..to], .values = s.param_value.items[from..to] };
    }
};

/// A device terminal that sits on a node: its net, and its position on
/// device `device`'s card.
pub const Terminal = struct { net: u32, device: u32, position: u32 };

/// The cards of one netlist whose bulk `cardNodes` ties to the source, by
/// model: an assumption the simulated threshold follows, so the netlist
/// states it.
pub const Tied = struct {
    cards: std.StringArrayHashMapUnmanaged(u32) = .empty,

    /// Counts `device`'s card if it is one.
    pub fn add(t: *Tied, arena: Allocator, s: *const Subckt, device: usize) Allocator.Error!void {
        const terminals = s.terminalsOf(device).nets.len;
        if (cardNodes(s.device_kind.items[device], terminals) == terminals) return;
        const count = try t.cards.getOrPutValue(arena, s.device_model.items[device], 0);
        assert(count.value_ptr.* < s.deviceCount());
        count.value_ptr.* += 1;
    }

    /// The netlist's comment line; nothing when no card is tied.
    pub fn write(t: *const Tied, w: *Writer) Writer.Error!void {
        if (t.cards.count() == 0) return;
        try w.writeAll("* bulk not in the deck's device line: tied to the source on");
        for (t.cards.keys(), t.cards.values(), 0..) |model, n, k| {
            assert(n > 0);
            try w.print("{s} {d} card{s} of {s}", .{ if (k == 0) "" else ",", n, if (n == 1) "" else "s", model });
        }
        try w.writeByte('\n');
    }
};

/// Every terminal of `s` on a node into `out` (cleared), by net, then
/// device, then card position.
pub fn terminalsByNetInto(gpa: Allocator, s: *const Subckt, out: *std.ArrayList(Terminal)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (0..s.deviceCount()) |d| {
        const t = s.terminalsOf(d);
        for (t.nets, t.nodes, 0..) |n, node, position| if (node != .ground) {
            try out.append(gpa, .{ .net = n, .device = @intCast(d), .position = @intCast(position) });
        };
    }
    std.mem.sort(Terminal, out.items, {}, lessNet);
    assert(out.items.len <= s.terminal_net.items.len);
}

/// The run of `sorted` (`terminalsByNetInto`'s) on net `id`.
pub fn terminalsOn(sorted: []const Terminal, id: u32) []const Terminal {
    const range = std.sort.equalRange(Terminal, sorted, id, orderNet);
    return sorted[range[0]..range[1]];
}

/// The nodes on the card of a device with `terminals`: one each, and a
/// fourth for a MOS the deck recognises without a bulk, its last
/// terminal's, the source's, once more.
pub fn cardNodes(kind: DeviceKind, terminals: usize) usize {
    return if (kind == .mos and terminals == 3) 4 else terminals;
}

/// `device`'s card and a newline: its name, each terminal's node as
/// `names` spells it (its net's bare name where the net has no node;
/// `cardNodes` of them), its model and its parameters.
pub fn writeCard(w: *Writer, network: *const ParasiticNetwork, s: *const Subckt, device: usize, names: Names, diag: *Diagnostic) Error!void {
    try w.writeAll(s.device_name.items[device]);
    const t = s.terminalsOf(device);
    for (0..cardNodes(s.device_kind.items[device], t.nets.len)) |k| {
        const at = @min(k, t.nets.len - 1);
        try w.writeByte(' ');
        if (t.nodes[at] == .ground) try net.writeNameAs(w, t.nets[at], names, diag) else try net.writeNodeAs(w, network, t.nodes[at], names, diag);
    }
    try w.print(" {s}", .{s.device_model.items[device]});
    try writeParams(w, s, device);
    try w.writeByte('\n');
}

/// A terminal's pin name: `d g s b` on a MOS card, `c b e s` on a BJT's,
/// else its position from 1 (DSPF's `*|I` lines, SPEF's `*R_NET` loads).
pub fn writePin(w: *Writer, kind: DeviceKind, position: u32) Writer.Error!void {
    const named: []const u8 = switch (kind) {
        .mos => "dgsb",
        .bjt => "cbes",
        .resistor, .capacitor, .diode, .inductor, .cell => "",
    };
    if (position < named.len) return w.writeByte(named[position]);
    try w.print("{d}", .{position + 1});
}

/// ` name=value` for each of `device`'s parameters: a length divided by
/// the scale, an area by its square, each one division from database units
/// so `4200` nm at 1 µm reads `4.2`, in the shortest digits that read back
/// (`4.2e-6` below 1e-4); a count as itself; a number in its shortest
/// digits.
pub fn writeParams(w: *Writer, s: *const Subckt, device: usize) Writer.Error!void {
    const params = s.paramsOf(device);
    for (params.names, params.values) |name, value| {
        try w.print(" {s}=", .{name});
        switch (value) {
            .length => |dbu| try float.debug(w, dbu / s.dbu_per_unit),
            .area => |dbu2| try float.debug(w, dbu2 / (s.dbu_per_unit * s.dbu_per_unit)),
            .count => |n| try w.print("{d}", .{n}),
            .number => |x| try float.debug(w, x),
        }
    }
}

// ---- private ----

/// Stable over the device order, so devices and positions stay ascending.
fn lessNet(_: void, a: Terminal, b: Terminal) bool {
    return a.net < b.net;
}

fn orderNet(id: u32, t: Terminal) std.math.Order {
    return std.math.order(id, t.net);
}
