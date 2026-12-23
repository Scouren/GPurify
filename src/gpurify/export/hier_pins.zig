//! The device terminals on each net of one hierarchical SPEF document. In:
//! a hierarchical run's devices (hier_pex/cards.zig). Out: one `Pin` a
//! terminal, by net.
//!
//! A SPEF reader reaches a net's elements from its pins, so a net with
//! none is read and then ignored. A device has the name its SPICE
//! subcircuit gives it (hier_netlist.zig), `M0:g`; in the top's document
//! one inside an instance is under that instance's, `X0/M0:g`. A terminal
//! whose net has no node (a net on global layers alone) is left out.
//!
//! Contents:
//! - `pub const Pin = struct { net, node, inst, name, kind, terminal }`
//! - `pub fn of(pins: []const Pin, net: u32) []const Pin`
//! - `pub fn ofMaster(arena: Allocator, cards: *const Cards, m: usize) Allocator.Error![]const Pin`
//! - `pub fn ofTop(arena: Allocator, cards: *const Cards) Allocator.Error![]const Pin`
//! - `pub fn writeName(w: *std.Io.Writer, pin: Pin) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const NodeId = @import("extract").network.NodeId;
const DeviceKind = @import("ingest").deck.DeviceKind;
const cards_ = @import("../hier_pex/cards.zig");
const Cards = cards_.Cards;
const layoutName = @import("../subckt_build.zig").layoutName;
const writePin = @import("subckt.zig").writePin;

/// One terminal: its net and node in the document's network, the instance
/// its device is written under (`cards.none`: the document's own), the
/// device's name and family, and the terminal's place on the card.
pub const Pin = struct { net: u32, node: NodeId, inst: u32, name: []const u8, kind: DeviceKind, terminal: u32 };

/// The run of `pins` (`ofMaster`'s, `ofTop`'s) on `net`.
pub fn of(pins: []const Pin, net: u32) []const Pin {
    const from, const to = std.sort.equalRange(Pin, pins, net, orderNet);
    assert(from <= to);
    return pins[from..to];
}

/// Master `m`'s device terminals on the nets it extracts, nets ascending.
pub fn ofMaster(arena: Allocator, cards: *const Cards, m: usize) Allocator.Error![]const Pin {
    var pins: std.ArrayList(Pin) = .empty;
    for (cards.master[m], 0..) |d, j| {
        const name = try nameOf(arena, cards, d, j);
        const from = cards.flat.terminal_start.items[d];
        for (cards.terminal[from..cards.flat.terminal_start.items[d + 1]], 0..) |t, k| switch (t) {
            .pin => {}, // on a net of the top's document
            .inner => |in| if (in.node != .ground) try pins.append(arena, .{ .net = in.class, .node = in.node, .inst = cards_.none, .name = name, .kind = cards.flat.device_kind.items[d], .terminal = @intCast(k) }),
        };
    }
    std.mem.sort(Pin, pins.items, {}, lessNet);
    return pins.items;
}

/// Every device terminal on a net the top extracts, on the run's flat
/// network, nets ascending.
pub fn ofTop(arena: Allocator, cards: *const Cards) Allocator.Error![]const Pin {
    var pins: std.ArrayList(Pin) = .empty;
    for (cards.inst, 0..) |devices, i| try topPins(arena, cards, devices.items, @intCast(i), &pins);
    try topPins(arena, cards, cards.top, cards_.none, &pins);
    assert(pins.items.len <= cards.terminal.len);
    std.mem.sort(Pin, pins.items, {}, lessNet);
    return pins.items;
}

/// `M0:g`, or `X0/M0:g` inside an instance.
pub fn writeName(w: *Writer, pin: Pin) Writer.Error!void {
    if (pin.inst != cards_.none) try w.print("X{d}/", .{pin.inst});
    try w.print("{s}:", .{pin.name});
    try writePin(w, pin.kind, pin.terminal);
}

// ---- private ----

fn topPins(arena: Allocator, cards: *const Cards, devices: []const u32, inst: u32, pins: *std.ArrayList(Pin)) Allocator.Error!void {
    for (devices, 0..) |d, j| {
        const name = try nameOf(arena, cards, d, j);
        const t = cards.flat.terminalsOf(d);
        for (t.nets, t.nodes, 0..) |n, node, k| {
            if (node == .ground or cards.net_owner[n] != cards_.none) continue;
            try pins.append(arena, .{ .net = n, .node = node, .inst = inst, .name = name, .kind = cards.flat.device_kind.items[d], .terminal = @intCast(k) });
        }
    }
}

/// Flat device `d`, place `j` in its subcircuit, as that names it.
fn nameOf(arena: Allocator, cards: *const Cards, d: u32, j: usize) Allocator.Error![]const u8 {
    const s = &cards.flat;
    return layoutName(arena, s.device_kind.items[d], s.device_called.items[d], s.terminalsOf(d).nets.len, j);
}

fn lessNet(_: void, a: Pin, b: Pin) bool {
    return a.net < b.net;
}

fn orderNet(net: u32, p: Pin) std.math.Order {
    return std.math.order(net, p.net);
}
