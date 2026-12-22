//! Nodes inside devices (report P13, catalog PEX-011): the MOS devices
//! whose model a `pex_device` line gives a `gate_sheet` or a
//! `trench_contact` → the rows `extract.device_region.innerInto` puts a
//! node inside the device for, and the stacked devices (a CFET) refused.
//! In: the loaded and extracted design, the shapes PEX extracted and the
//! network so far. Out: per device and terminal, the node of the region
//! the terminal touches and the resistance to the node inside. New.
//!
//! The gate's resistance is `gate_sheet` times its effective squares at
//! its contacts' positions (`extract.device_region.gateSquares`); the
//! source's and the drain's each `trench_contact / W`, the contact's
//! resistance times width over the gate's width, as a trench contact runs
//! the channel's width along each side.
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
//! device with no `W` (finned, `finNotes`) or `L` has no row, nor a
//! terminal that touches no region.
//!
//! Two MOS channels whose boxes overlap in plan are a stacked pair (a
//! complementary FET, one device over the other): the parasitics inside
//! them, and between them, are not modelled, so a `pex_device` line on
//! either's model refuses the stage by name (`stackedOf`).
//!
//! ponytail: each gate grows its pieces over its net's every piece on the
//! gate layers and scans every cut; a per-net grouping and a spatial index
//! when a gate net holds thousands of poly pieces.
//!
//! Contents:
//! - `pub fn innerOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const GeometryStore, nets: *const NetPolys, field_solved: []const u32, network: *const ParasiticNetwork) subckt_build.Error!Inner`
//! - `pub fn stackedOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!?[2]u32`
//! - `pub fn finNotes(arena: Allocator, loaded: *const Loaded, devices: *const topology.DeviceTable) Allocator.Error![]const []const u8`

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
const Inner = extract.device_region.Inner;
const Terminal = extract.network.Terminal;
const NetPolys = extract.NetPolys;
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const subckt_build = @import("subckt_build.zig");

/// A channel's measured width and length, in database units.
const Size = struct { width: f64, length: f64 };

/// Every row (module doc), ascending by device then terminal, in
/// `arena`; none when no `pex_device` line states `gate_sheet` or
/// `trench_contact`. Refused as `subckt_build.terminalNodesInto` refuses.
pub fn innerOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const GeometryStore, nets: *const NetPolys, field_solved: []const u32, network: *const ParasiticNetwork) subckt_build.Error!Inner {
    const models = loaded.deck.deck.pex_models.device.items;
    const any = for (models) |m| {
        if (m.gate_sheet_ohm > 0.0 or m.trench_contact_ohm_um > 0.0) break true;
    } else false;
    if (!any) return .{ .device = &.{}, .terminal = &.{}, .node = &.{}, .ohm = &.{} };
    const devices = &extracted.devices;
    const terminal_node = try arena.alloc(NodeId, devices.terminal_net.items.len);
    try subckt_build.terminalNodesInto(arena, loaded, extracted, store, nets, field_solved, network, terminal_node);
    const per_um: f64 = @floatFromInt(loaded.grid.dbu_per_um);
    assert(per_um > 0.0);
    var device: std.ArrayList(u32) = .empty;
    var terminal: std.ArrayList(Terminal) = .empty;
    var node: std.ArrayList(NodeId) = .empty;
    var ohm: std.ArrayList(f64) = .empty;
    var contacts: std.ArrayList(f64) = .empty;
    for (0..devices.len()) |d| {
        if (devices.kind.items[d] != .mos) continue;
        const name = loaded.strings.resolve(devices.model.items[d]);
        const m = for (models) |m| (if (std.mem.eql(u8, m.model, name)) break m) else continue;
        if (!(m.gate_sheet_ohm > 0.0 or m.trench_contact_ohm_um > 0.0)) continue;
        const id: DeviceId = @fromBackingInt(@intCast(d));
        const size = sizeOf(devices.paramsOf(id)) orelse continue;
        const terms = devices.terminalsOf(id);
        // In `Terminal` order: the gate, then the source and the drain.
        for ([_]Terminal{ .gate, .source, .drain }) |t| {
            const sheet = if (t == .gate) m.gate_sheet_ohm else m.trench_contact_ohm_um;
            if (!(sheet > 0.0)) continue;
            const i = for (terms.roles, 0..) |r, i| (if (r == roleOf(t)) break i) else continue;
            const at = terminal_node[devices.terminal_start.items[d] + i];
            if (at == .ground) continue;
            const r = if (t == .gate) blk: {
                contacts.clearRetainingCapacity();
                const channel = loaded.store.polyBbox(devices.marker.items[d]);
                try contactsInto(arena, loaded, store, nets, devices.model.items[d], @backingInt(terms.nets[i]), channel, size, &contacts);
                break :blk sheet * extract.device_region.gateSquares(size.width, size.length, contacts.items);
            } else sheet / (size.width / per_um);
            try device.append(arena, @intCast(d));
            try terminal.append(arena, t);
            try node.append(arena, at);
            try ohm.append(arena, r);
        }
    }
    assert(device.items.len == ohm.items.len and node.items.len == terminal.items.len);
    return .{ .device = device.items, .terminal = terminal.items, .node = node.items, .ohm = ohm.items };
}

/// The first pair of MOS devices, ascending, whose channels' boxes
/// overlap in plan with a positive area while a `pex_device` line names
/// either's model (module doc); null for none.
pub fn stackedOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!?[2]u32 {
    const models = loaded.deck.deck.pex_models.device.items;
    if (models.len == 0) return null;
    const devices = &extracted.devices;
    var mos: std.ArrayList(u32) = .empty;
    for (0..devices.len()) |d| if (devices.kind.items[d] == .mos) try mos.append(arena, @intCast(d));
    assert(mos.items.len <= devices.len());
    const Ctx = struct {
        store: *const GeometryStore,
        marker: []const PolyId,
        fn less(c: @This(), a: u32, b: u32) bool {
            const ka = c.store.polyBbox(c.marker[a]).xlo;
            const kb = c.store.polyBbox(c.marker[b]).xlo;
            return ka < kb or (ka == kb and a < b);
        }
    };
    const ctx: Ctx = .{ .store = &loaded.store, .marker = devices.marker.items };
    std.mem.sortUnstable(u32, mos.items, ctx, Ctx.less);
    var first: ?[2]u32 = null;
    // A sweep along x: each channel meets only those starting before it
    // ends.
    for (mos.items, 0..) |a, i| {
        const box = loaded.store.polyBbox(devices.marker.items[a]);
        for (mos.items[i + 1 ..]) |b| {
            const other = loaded.store.polyBbox(devices.marker.items[b]);
            if (other.xlo >= box.xhi) break;
            const shared = box.intersection(other) orelse continue;
            if (shared.xlo == shared.xhi or shared.ylo == shared.yhi) continue;
            if (!modelled(loaded, devices.model.items[a]) and !modelled(loaded, devices.model.items[b])) continue;
            const pair: [2]u32 = .{ @min(a, b), @max(a, b) };
            if (first == null or pair[0] < first.?[0] or (pair[0] == first.?[0] and pair[1] < first.?[1])) first = pair;
        }
    }
    assert(first == null or first.?[0] < first.?[1]);
    return first;
}

/// One line per `pex_device` model with MOS devices sized by their fins,
/// which measure no width and so get none of the line's parasitics: a
/// reader must not take their gates' capacitance and resistance for
/// complete. In the deck's order.
pub fn finNotes(arena: Allocator, loaded: *const Loaded, devices: *const topology.DeviceTable) Allocator.Error![]const []const u8 {
    var notes: std.ArrayList([]const u8) = .empty;
    for (loaded.deck.deck.pex_models.device.items) |m| {
        var finned: u32 = 0;
        for (devices.kind.items, devices.model.items, 0..) |kind, model, d| {
            if (kind != .mos or !std.mem.eql(u8, m.model, loaded.strings.resolve(model))) continue;
            const names = devices.paramsOf(@fromBackingInt(@as(u32, @intCast(d)))).names;
            finned += @intFromBool(std.mem.findScalar(topology.device.DeviceParam, names, .width) == null and std.mem.findScalar(topology.device.DeviceParam, names, .fins) != null);
        }
        assert(finned <= devices.len());
        if (finned > 0) try notes.append(arena, try std.fmt.allocPrint(arena, "pex_device {s}: {d} MOS device{s} sized by {s} fins {s} no width, so the capacitance and resistance this line gives a gate are left out there", .{ m.model, finned, if (finned == 1) "" else "s", if (finned == 1) "its" else "their", if (finned == 1) "has" else "have" }));
    }
    return notes.items;
}

// ---- private ----

/// The device role a terminal of a node inside sits on.
fn roleOf(t: Terminal) std.meta.Tag(topology.TerminalRole) {
    return switch (t) {
        .gate => .gate,
        .source => .source,
        .drain => .drain,
    };
}

/// Whether a `pex_device` line names the model `name`.
fn modelled(loaded: *const Loaded, name: geom.StrId) bool {
    const text = loaded.strings.resolve(name);
    for (loaded.deck.deck.pex_models.device.items) |m| if (std.mem.eql(u8, m.model, text)) return true;
    return false;
}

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
