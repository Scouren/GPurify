//! Where a hierarchical SPICE or DSPF netlist writes each device. In: the
//! run's flat devices, each terminal on a node of its flat network
//! (subckt_build.zig), and the hierarchical netlist. Out: `Cards`.
//!
//! A device belongs to the instance that extracts one of its terminals'
//! nets; one on context nets alone is the top's. A master writes its
//! representative's devices once, so every instance must have the same
//! ones: the same models and sizes on the same nodes of its internal
//! nets, matched by those (`keyOf`), or the netlist is refused. A
//! terminal on a net the master does not extract gets a pin of its own,
//! which each call ties to the very node the terminal sits on in the top,
//! so no wire resistance between device and net is lost.
//!
//! Names: the hierarchy has no schematic names, so a device is its
//! family's letter and its place in its subcircuit, and a top net is its
//! label when that label is on no other net, else `n<id>`: a label drawn
//! in a cell is on a net per placement and names none of them.
//!
//! Contents:
//! - `pub const Terminal = union(enum) { inner, pin }`, `pub const Cards = struct`, `pub const none: u32`
//! - `pub fn cardsInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, out: *Cards, why: *[]const u8) Error!void`
//! - `pub fn topNames(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Given`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const extract = @import("extract");
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const Outputs = @import("../run.zig").Outputs;
const Subckt = @import("../export/subckt.zig").Subckt;
const subckt_build = @import("../subckt_build.zig");
const naming = @import("../export/network.zig");
const HierPex = @import("root.zig").HierPex;

/// A device terminal inside a master: on class `class`'s node `node` of
/// the master's nominal network (`.ground`: the net has none), or on a pin
/// of its own.
pub const Terminal = union(enum) { inner: struct { class: u32, node: NodeId }, pin };

/// The devices of a hierarchical netlist, in the arena `cardsInto` was
/// given.
pub const Cards = struct {
    /// Every device of the flat layout: its card data, its terminals'
    /// flat nets.
    flat: Subckt = .{},
    /// Per flat terminal (`flat.terminal_net`'s rows): where its card
    /// writes it, and its node in the top's nominal network (`.ground`:
    /// none, or not a top net).
    terminal: []Terminal = &.{},
    top_node: []NodeId = &.{},
    /// The top's devices, ascending.
    top: []const u32 = &.{},
    /// Per instance its devices, in the order every instance of its
    /// master has them.
    inst: []const std.ArrayList(u32) = &.{},
    /// Per master its devices: its first instance's.
    master: []const []const u32 = &.{},
    /// Per flat net, the instance whose master extracts it (`none`: the
    /// top) and its class there.
    net_owner: []const u32 = &.{},
    net_class: []const u32 = &.{},
};

/// `Cards.net_owner` of a net the top extracts.
pub const none: u32 = std.math.maxInt(u32);

/// The cards of `outputs.pex_hier` (module doc). Refused, with `why`: a
/// device on two instances' nets, one that differs between two placements
/// of a cell, a layer no terminal can be placed on.
pub fn cardsInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, out: *Cards, why: *[]const u8) subckt_build.Error!void {
    const hp = &outputs.pex_hier.?;
    const network = &outputs.parasitics.?;
    out.* = .{};
    // The flat cards under the layout's own names: neither the schematic
    // nor a label split over placements names anything here.
    try subckt_build.buildAnywayInto(arena, loaded, extracted, outputs, false, "", network, &out.flat, why);
    const net_count = extracted.nets.netCount();
    const net_owner = try arena.alloc(u32, net_count);
    const net_class = try arena.alloc(u32, net_count);
    @memset(net_owner, none);
    @memset(net_class, 0);
    out.net_owner = net_owner;
    out.net_class = net_class;
    for (hp.inst_master, 0..) |m, i| {
        const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
        for (hp.masters[m].role, nets, 0..) |r, n, c| if (r == .keep) {
            net_owner[n] = @intCast(i);
            net_class[n] = @intCast(c);
        };
    }
    const s = &out.flat;
    out.terminal = try arena.alloc(Terminal, s.terminal_net.items.len);
    out.top_node = try arena.alloc(NodeId, s.terminal_net.items.len);
    for (s.terminal_net.items, s.terminal_node.items, out.terminal, out.top_node) |n, node, *t, *top| {
        const i = net_owner[n];
        t.* = .pin;
        top.* = if (i == none) sameNode(network, n, node, &hp.top[0], n) else .ground;
        if (i != none) t.* = .{ .inner = .{ .class = net_class[n], .node = sameNode(network, n, node, &hp.masters[hp.inst_master[i]].networks[0], net_class[n]) } };
    }
    try placeInto(arena, hp, net_owner, out, why);
}

/// Each flat net's name in the top (module doc); no two alike whatever
/// their case, as SPICE reads them.
pub fn topNames(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!naming.Given {
    const name = try arena.alloc(?[]const u8, extracted.nets.netCount());
    const generated = try arena.alloc(bool, name.len);
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    for (name, 0..) |*out, n| {
        out.* = null;
        for (extracted.ports.namesOf(@fromBackingInt(@intCast(n)))) |label| {
            if (extracted.ports.netOf(label) == null) continue;
            const text = loaded.strings.resolve(label);
            if ((try taken.getOrPut(arena, try std.ascii.allocLowerString(arena, text))).found_existing) continue;
            out.* = text;
            break;
        }
    }
    assert(taken.count() <= name.len);
    try naming.nameRestInto(arena, name, generated);
    return .{ .name = name, .generated = generated };
}

// ---- private ----

/// `node` of net `n` in `from`, as the same place of net `m` in `to`.
fn sameNode(from: *const ParasiticNetwork, n: u32, node: NodeId, to: *const ParasiticNetwork, m: u32) NodeId {
    if (node == .ground) return .ground;
    const first = to.firstNode(m) orelse return .ground;
    const k = @backingInt(node) - @backingInt(from.firstNode(n).?);
    assert(to.node_net.items[@backingInt(first) + k] == m);
    return NodeId.at(@backingInt(first) + k);
}

/// Each device to its instance or the top, then every instance's checked
/// against its master's first.
fn placeInto(arena: Allocator, hp: *const HierPex, net_owner: []const u32, out: *Cards, why: *[]const u8) subckt_build.Error!void {
    const s = &out.flat;
    const inst = try arena.alloc(std.ArrayList(u32), hp.inst_master.len);
    @memset(inst, .empty);
    var top: std.ArrayList(u32) = .empty;
    const keys = try arena.alloc([]const u8, s.deviceCount());
    for (keys, 0..) |*key, d| {
        var at: u32 = none;
        for (s.terminalsOf(d).nets) |n| {
            const i = net_owner[n];
            if (i == none) continue;
            if (at != none and at != i) {
                why.* = try std.fmt.allocPrint(arena, "device {s} joins nets of two placements, so no one subcircuit holds it", .{s.device_name.items[d]});
                return error.Refused;
            }
            at = i;
        }
        key.* = try keyOf(arena, out, d);
        try (if (at == none) &top else &inst[at]).append(arena, @intCast(d));
    }
    const first = try arena.alloc(u32, hp.masters.len);
    @memset(first, none);
    for (inst, hp.inst_master, 0..) |*devices, m, i| {
        std.mem.sort(u32, devices.items, keys, lessKey);
        if (first[m] == none) first[m] = @intCast(i);
        const want = inst[first[m]].items;
        const same = devices.items.len == want.len and for (devices.items, want) |a, b| {
            if (!std.mem.eql(u8, keys[a], keys[b])) break false;
        } else true;
        if (!same) {
            why.* = try std.fmt.allocPrint(arena, "the devices of {s} differ between its placements X{d} and X{d}, so no one subcircuit holds them", .{ hp.masters[m].name, first[m], i });
            return error.Refused;
        }
    }
    const master = try arena.alloc([]const u32, hp.masters.len);
    for (master, first) |*m, i| m.* = if (i == none) &.{} else inst[i].items;
    out.master = master;
    out.inst = inst;
    out.top = top.items;
}

/// What two placements of one device share: its family, model, sizes and
/// the nodes of the master's own nets it is on.
fn keyOf(arena: Allocator, out: *const Cards, d: usize) Allocator.Error![]const u8 {
    const s = &out.flat;
    var key: std.ArrayList(u8) = .empty;
    try key.print(arena, "{t} {s}", .{ s.device_kind.items[d], s.device_model.items[d] });
    for (out.terminal[s.terminal_start.items[d]..s.terminal_start.items[d + 1]]) |t| switch (t) {
        .inner => |in| try key.print(arena, " {d}:{d}", .{ in.class, @backingInt(in.node) }),
        .pin => try key.appendSlice(arena, " -"),
    };
    const params = s.paramsOf(d);
    for (params.names, params.values) |name, value| switch (value) {
        .length, .area, .number => |v| try key.print(arena, " {s}={x}", .{ name, @as(u64, @bitCast(v)) }),
        .count => |n| try key.print(arena, " {s}={d}", .{ name, n }),
    };
    return key.items;
}

fn lessKey(keys: []const []const u8, a: u32, b: u32) bool {
    return switch (std.mem.order(u8, keys[a], keys[b])) {
        .lt => true,
        .gt => false,
        .eq => a < b,
    };
}
