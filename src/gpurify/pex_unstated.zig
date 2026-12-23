//! Layers with no stated sheet resistance (`pex <layer> sheet unstated`) in
//! PEX: the shapes extracted and the network the closed forms made of
//! their other layers → one node on each net only such a layer joins or is
//! drawn on, and the notes that say what the network leaves out.
//!
//! The network has no resistance and no capacitance for such a layer nor
//! for a cut into it. A net its other layers hold together keeps every
//! other element. A net in pieces without the layer, however many and
//! whether a wire, a via's landing or a tap, has no known resistance
//! between them: it is one node with its other layers' capacitance, and
//! its refusal names it. A device terminal or port on the layer itself
//! sits on its net's first node through no resistance, as on a net's one
//! node: the layer's own resistance is what nobody states, and a bulk
//! with no node would leave the device off the netlist.
//!
//! Contents:
//! - `pub const Unstated = struct { bridged: []const Bridged, bare: []const Bare }`
//! - `pub fn inShapes(arena: Allocator, loaded: *const Loaded, store: *const GeometryStore, poly_net: []const u32, net_count: u32) Allocator.Error!Unstated`
//! - `pub fn settle(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, u: Unstated, selected: []const u32, network: *ParasiticNetwork) Allocator.Error!?[]const u8`
//! - `pub fn netRefusal(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, row: Bridged) Allocator.Error![]const u8`
//! - `pub fn notesOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, u: Unstated) Allocator.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const check = @import("check");
const topology = check.topology;
const bridge = topology.bridge;
const Bridged = bridge.Bridged;
const extract = @import("extract");
const Bare = extract.one_node.Bare;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const pex_corners = @import("pex_corners.zig");
const layerName = pex_corners.layerName;
const netName = pex_corners.netName;

/// The nets of one drawing a network cannot resolve, each list ascending;
/// both empty for a deck with no such layer.
pub const Unstated = struct {
    /// In pieces without the layer.
    bridged: []const Bridged = &.{},
    /// Drawn on such layers alone.
    bare: []const Bare = &.{},
};

/// `store`'s nets the unstated layers alone hold together or are all of,
/// `poly_net` the net of each polygon. A net with a shape on a `connect
/// global` layer has no node and is never bare.
pub fn inShapes(arena: Allocator, loaded: *const Loaded, store: *const GeometryStore, poly_net: []const u32, net_count: u32) Allocator.Error!Unstated {
    const conn = &loaded.deck.deck.connectivity;
    if (conn.unstated.len == 0) return .{};
    assert(poly_net.len == store.polyCount());
    var bridged: std.ArrayList(Bridged) = .empty;
    var nets: topology.NetTable = .{};
    try topology.extractNetsInto(arena, arena, store, conn, &nets);
    try bridge.bridgedInto(arena, arena, store, conn, nets.hardJoins(), poly_net, net_count, &bridged);
    const layer_of = try arena.alloc(?LayerId, net_count);
    @memset(layer_of, null);
    const other = try arena.alloc(bool, net_count);
    @memset(other, false);
    for (poly_net, 0..) |net, row| {
        if (net == extract.none) continue;
        const layer = store.polyLayer(@as(PolyId, @fromBackingInt(@as(u32, @intCast(row)))));
        if (std.mem.findScalar(LayerId, conn.unstated, layer) == null) {
            other[net] = true;
        } else if (layer_of[net] == null) layer_of[net] = layer;
    }
    var bare: std.ArrayList(Bare) = .empty;
    for (layer_of, other, 0..) |layer, o, net| if (layer != null and !o) try bare.append(arena, .{ .net = @intCast(net), .layer = layer.? });
    return .{ .bridged = bridged.items, .bare = bare.items };
}

/// One node on each net of `u` (extract/one_node.zig), every other net's
/// elements untouched: `network` as the closed forms leave it. Null; or,
/// in `run_arena`, why a field solve cannot take one of `selected`.
pub fn settle(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, u: Unstated, selected: []const u32, network: *ParasiticNetwork) Allocator.Error!?[]const u8 {
    if (try solveRefusal(run_arena, loaded, extracted, u, selected)) |why| return why;
    const lumped = try scratch.alloc(u32, u.bridged.len);
    for (u.bridged, lumped) |b, *n| n.* = @backingInt(b.net);
    try extract.one_node.settle(scratch, network, lumped, u.bare);
    return null;
}

/// Why `row`'s net has no resistance, naming it and the layer.
pub fn netRefusal(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, row: Bridged) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "only layer {s} joins the pieces of net {s}, and the deck does not state its sheet resistance (`pex {s} sheet unstated`), so the net's resistance is unknown", .{ layerName(loaded, row.layer), try netName(arena, loaded, extracted, @backingInt(row.net)), layerName(loaded, row.layer) });
}

/// What a network with `u` settled leaves out: one line per unstated
/// layer, then one per bridged net.
pub fn notesOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, u: Unstated) Allocator.Error![]const []const u8 {
    var notes: std.ArrayList([]const u8) = .empty;
    for (loaded.deck.deck.connectivity.unstated) |layer| {
        try notes.append(arena, try std.fmt.allocPrint(arena, "layer {s}: its sheet resistance is unstated, so its resistance, its capacitance and the vias into it are not in this file, and a net on it has more capacitance than its total here; a device terminal or port on it joins its net through no resistance", .{layerName(loaded, layer)}));
    }
    for (u.bridged) |b| try notes.append(arena, try std.fmt.allocPrint(arena, "net {s}: one node with no resistance: {s}", .{ try netName(arena, loaded, extracted, @backingInt(b.net)), try netRefusal(arena, loaded, extracted, b) }));
    return notes.items;
}

// ---- private ----

/// Why a field solve cannot take `nets` (ascending): the first of them in
/// `u`; null when none is.
fn solveRefusal(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, u: Unstated, nets: []const u32) Allocator.Error!?[]const u8 {
    for (nets) |net| {
        for (u.bridged) |b| if (@backingInt(b.net) == net) return try std.fmt.allocPrint(arena, "field solve: {s}", .{try netRefusal(arena, loaded, extracted, b)});
        for (u.bare) |b| if (b.net == net) return try std.fmt.allocPrint(arena, "field solve: net {s} is drawn on layer {s} alone, whose parasitics the deck does not state", .{ try netName(arena, loaded, extracted, net), layerName(loaded, b.layer) });
    }
    return null;
}
