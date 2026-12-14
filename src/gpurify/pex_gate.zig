//! Gate resistance by contact position (report P13, catalog PEX-011): the
//! MOS devices whose model a `pex_device ... gate_sheet` line names → the
//! rows `extract.device_region.gatesInto` gives a node inside the device.
//! In: the loaded and extracted design, the shapes PEX extracted and the
//! network so far. Out: per device, the node of the region its gate
//! terminal touches and the gate's effective squares. New.
//!
//! A contact is a cut of a via (`connect via`) with a plate on one of the
//! model's gate layers (position 0 of its recognisers' terminals) whose
//! centre lies on a gate polygon: one of the gate net's polygons on those
//! layers that holds the channel's centre, or whose box touches one that
//! does, transitively. Its position is its centre's
//! along the channel's width, from the channel's low end, scaled onto the
//! measured `W`; one beyond an end counts at that end, one over the
//! channel where it is. The width runs along the axis the gate polygon
//! continues past the channel on (its end cap); where that is not one
//! axis, the channel box's side nearer `W`. The squares are
//! `extract.device_region.gateSquares` at the device's `W` and `L`. A
//! device with no `W` (finned) or `L`, or whose gate touches no region,
//! has no row.
//!
//! ponytail: each gate grows its pieces over its net's every piece on the
//! gate layers and scans every cut; a per-net grouping and a spatial index
//! when a gate net holds thousands of poly pieces.
//!
//! Contents:
//! - `pub fn gatesOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const GeometryStore, nets: *const NetPolys, field_solved: []const u32, network: *const ParasiticNetwork) subckt_build.Error!Gates`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const Point = geom.Point;
const PolyId = geom.PolyId;
const check = @import("check");
const topology = check.topology;
const DeviceId = topology.DeviceId;
const extract = @import("extract");
const Gates = extract.device_region.Gates;
const NetPolys = extract.NetPolys;
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const subckt_build = @import("subckt_build.zig");

/// A channel's measured width and length, in database units.
const Size = struct { width: f64, length: f64 };

/// Every gated device's row (module doc), ascending by device, in
/// `arena`; no rows when no `pex_device` line states `gate_sheet`.
/// Refused as `subckt_build.terminalNodesInto` refuses.
pub fn gatesOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const GeometryStore, nets: *const NetPolys, field_solved: []const u32, network: *const ParasiticNetwork) subckt_build.Error!Gates {
    const models = loaded.deck.deck.pex_models.device.items;
    const none: Gates = .{ .device = &.{}, .model = &.{}, .node = &.{}, .squares = &.{} };
    const any = for (models) |m| {
        if (m.gate_sheet_ohm > 0.0) break true;
    } else false;
    if (!any) return none;
    const devices = &extracted.devices;
    const terminal_node = try arena.alloc(NodeId, devices.terminal_net.items.len);
    try subckt_build.terminalNodesInto(arena, loaded, extracted, store, nets, field_solved, network, terminal_node);
    var device: std.ArrayList(u32) = .empty;
    var model: std.ArrayList(u32) = .empty;
    var node: std.ArrayList(NodeId) = .empty;
    var squares: std.ArrayList(f64) = .empty;
    var contacts: std.ArrayList(f64) = .empty;
    for (0..devices.len()) |d| {
        if (devices.kind.items[d] != .mos) continue;
        const name = loaded.strings.resolve(devices.model.items[d]);
        const row = for (models, 0..) |m, i| (if (std.mem.eql(u8, m.model, name)) break i) else continue;
        if (!(models[row].gate_sheet_ohm > 0.0)) continue;
        const id: DeviceId = @fromBackingInt(@intCast(d));
        const size = sizeOf(devices.paramsOf(id)) orelse continue;
        const terms = devices.terminalsOf(id);
        const gate = for (terms.roles, 0..) |r, i| (if (r == .gate) break i) else continue;
        const at = terminal_node[devices.terminal_start.items[d] + gate];
        if (at == .ground) continue;
        contacts.clearRetainingCapacity();
        const channel = loaded.store.polyBbox(devices.marker.items[d]);
        try contactsInto(arena, loaded, store, nets, devices.model.items[d], @backingInt(terms.nets[gate]), channel, size, &contacts);
        try device.append(arena, @intCast(d));
        try model.append(arena, @intCast(row));
        try node.append(arena, at);
        try squares.append(arena, extract.device_region.gateSquares(size.width, size.length, contacts.items));
    }
    assert(device.items.len == squares.items.len and node.items.len == squares.items.len);
    return .{ .device = device.items, .model = model.items, .node = node.items, .squares = squares.items };
}

// ---- private ----

/// The device's `W` and `L` as lengths; null when it lacks either.
fn sizeOf(params: topology.device.Params) ?Size {
    var width: ?f64 = null;
    var length: ?f64 = null;
    for (params.names, params.measures) |name, measure| {
        const v: f64 = switch (measure) {
            .length => |l| @floatFromInt(l),
            .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)),
            else => continue,
        };
        switch (name) {
            .width => width = v,
            .length => length = v,
            else => {},
        }
    }
    const w = width orelse return null;
    const l = length orelse return null;
    if (!(w > 0.0 and l > 0.0)) return null;
    return .{ .width = w, .length = l };
}

/// Each contact's position on the gate of model `model_name` over
/// `channel` (module doc), into `out`.
fn contactsInto(arena: Allocator, loaded: *const Loaded, store: *const GeometryStore, nets: *const NetPolys, model_name: geom.StrId, gate_net: u32, channel: Bbox, size: Size, out: *std.ArrayList(f64)) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    const rec = &deck.devices;
    var layers: std.ArrayList(LayerId) = .empty;
    for (rec.model, rec.kind, 0..) |m, kind, row| {
        if (m != model_name or kind != .mos or rec.terminal_start[row + 1] == rec.terminal_start[row]) continue;
        const l = rec.terminal[rec.terminal_start[row]];
        if (std.mem.findScalar(LayerId, layers.items, l) == null) try layers.append(arena, l);
    }
    const centre: Point = .{ .x = @divFloor(channel.xlo + channel.xhi, 2), .y = @divFloor(channel.ylo + channel.yhi, 2) };
    // The gate: the pieces on those layers that hold the channel's centre,
    // and every piece whose box touches one of them, to a fixed point.
    var pieces: std.ArrayList(PolyId) = .empty;
    for (nets.polysOf(gate_net)) |poly| {
        if (std.mem.findScalar(LayerId, layers.items, store.polyLayer(poly)) != null) try pieces.append(arena, poly);
    }
    var gates: std.ArrayList(PolyId) = .empty;
    for (pieces.items) |poly| if (store.polyContainsPoint(poly, centre)) try gates.append(arena, poly);
    var grown: usize = 0;
    while (grown < gates.items.len) : (grown += 1) {
        const box = store.polyBbox(gates.items[grown]);
        for (pieces.items) |poly| {
            if (std.mem.findScalar(PolyId, gates.items, poly) != null or !box.overlaps(store.polyBbox(poly))) continue;
            try gates.append(arena, poly);
        }
    }
    assert(gates.items.len <= pieces.items.len);
    if (gates.items.len == 0) return;
    const along_y = widthAlongY(store, gates.items, channel, centre, size);
    const lo: f64 = @floatFromInt(if (along_y) channel.ylo else channel.xlo);
    const extent: f64 = @floatFromInt(if (along_y) channel.yhi - channel.ylo else channel.xhi - channel.xlo);
    assert(extent > 0.0);
    const conn = &deck.connectivity;
    for (conn.via_cut, conn.via_connects) |cut, plates| {
        if (std.mem.findScalar(LayerId, layers.items, plates[0]) == null and std.mem.findScalar(LayerId, layers.items, plates[1]) == null) continue;
        if (@backingInt(cut) >= store.layerCount()) continue;
        for (store.layerBboxes(cut)) |b| {
            const c: Point = .{ .x = @divFloor(b.xlo + b.xhi, 2), .y = @divFloor(b.ylo + b.yhi, 2) };
            const on = for (gates.items) |g| {
                if (store.polyContainsPoint(g, c)) break true;
            } else false;
            if (!on) continue;
            const at: f64 = @floatFromInt(if (along_y) c.y else c.x);
            try out.append(arena, (at - lo) / extent * size.width);
        }
    }
}

/// Whether the channel's width runs along y: the gate continues past the
/// channel on y and not x, or the other way; else the box side nearer `W`
/// is the width (y on a tie).
fn widthAlongY(store: *const GeometryStore, gates: []const PolyId, channel: Bbox, centre: Point, size: Size) bool {
    assert(gates.len > 0);
    var past_y = false;
    var past_x = false;
    for (gates) |g| {
        past_y = past_y or store.polyContainsPoint(g, .{ .x = centre.x, .y = channel.yhi + 1 }) or store.polyContainsPoint(g, .{ .x = centre.x, .y = channel.ylo - 1 });
        past_x = past_x or store.polyContainsPoint(g, .{ .x = channel.xhi + 1, .y = centre.y }) or store.polyContainsPoint(g, .{ .x = channel.xlo - 1, .y = centre.y });
    }
    if (past_y != past_x) return past_y;
    const ex: f64 = @floatFromInt(channel.xhi - channel.xlo);
    const ey: f64 = @floatFromInt(channel.yhi - channel.ylo);
    return @abs(ey - size.width) + @abs(ex - size.length) <= @abs(ex - size.width) + @abs(ey - size.length);
}
