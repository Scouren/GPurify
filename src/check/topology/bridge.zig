//! Nets joined only through a layer with no stated resistance (`pex <layer>
//! sheet unstated`): the net table → the nets that fall into two pieces or
//! more once those layers and the cuts on them are out. A resistance
//! network leaves such a layer out, so of these nets, and of no other, it
//! would be in pieces: an extraction makes one node of the net, and a rule
//! or report that needs its resistance refuses it by name.
//!
//! Contents:
//! - `pub const Bridged = struct { net: NetId, layer: LayerId }`
//! - `pub fn bridgedInto(scratch: Allocator, gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, joins: []const [2]u32, poly_net: []const u32, net_count: u32, out: *std.ArrayList(Bridged)) Allocator.Error!void`
//! - `pub fn holds(bridged: []const Bridged, net: NetId) bool`
//! - `pub fn without(arena: Allocator, connectivity: *const Connectivity, out_of: []const bool) Allocator.Error!Connectivity`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const Connectivity = @import("ingest").deck.Connectivity;
const NetId = @import("net.zig").NetId;
const soft = @import("soft.zig");

/// A net in pieces without the unstated layers, and the lowest of those
/// layers it has a shape on.
pub const Bridged = struct { net: NetId, layer: LayerId };

/// The nets of `store` under `connectivity`, `joins` its joins but the soft
/// vias' (`NetTable.hardJoins`), `poly_net` each polygon's net
/// (`NetId.none` on none) of `net_count`, that only `connectivity.unstated`
/// layers hold together, ascending, into `out` (cleared). A net drawn on
/// such a layer alone has no piece and is none. Nets joined through a
/// `connect global` layer count as joined: that layer is one ideal node.
/// `out` grows by `gpa`, everything else by `scratch`.
pub fn bridgedInto(scratch: Allocator, gpa: Allocator, store: *const GeometryStore, connectivity: *const Connectivity, joins: []const [2]u32, poly_net: []const u32, net_count: u32, out: *std.ArrayList(Bridged)) Allocator.Error!void {
    assert(poly_net.len == store.polyCount());
    out.clearRetainingCapacity();
    if (connectivity.unstated.len == 0) return;
    var arena_state: std.heap.ArenaAllocator = .init(scratch);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const unstated = try arena.alloc(bool, store.layerCount());
    @memset(unstated, false);
    for (connectivity.unstated) |l| unstated[@backingInt(l)] = true;
    var pieces: std.ArrayList(u32) = .empty;
    defer pieces.deinit(scratch);
    try piecesInto(scratch, store, &try without(arena, connectivity, unstated), unstated, joins, &pieces);

    const none = @backingInt(NetId.none);
    const layer_of = try arena.alloc(?LayerId, net_count);
    @memset(layer_of, null);
    const piece_of = try arena.alloc(u32, net_count);
    @memset(piece_of, none);
    const broken = try arena.alloc(bool, net_count);
    @memset(broken, false);
    for (poly_net, pieces.items, 0..) |net, piece, row| {
        if (net == none) continue;
        const layer = store.polyLayer(@fromBackingInt(@as(u32, @intCast(row))));
        if (unstated[@backingInt(layer)]) {
            if (layer_of[net] == null) layer_of[net] = layer;
            continue;
        }
        if (piece_of[net] == none) piece_of[net] = piece;
        broken[net] = broken[net] or piece_of[net] != piece;
    }
    // Rows of one layer are together and layers ascend, so the first
    // unstated shape met is on the lowest such layer.
    for (broken, layer_of, 0..) |b, layer, net| if (b) try out.append(gpa, .{ .net = @fromBackingInt(@as(u32, @intCast(net))), .layer = layer.? });
}

/// Whether `net` is one of `bridged` (ascending by net).
pub fn holds(bridged: []const Bridged, net: NetId) bool {
    for (bridged) |b| if (b.net == net) return true;
    return false;
}

/// `connectivity` with every layer `out_of` marks, every cut on or into
/// one, and every soft via like it, taken out; its lists in `arena`.
pub fn without(arena: Allocator, connectivity: *const Connectivity, out_of: []const bool) Allocator.Error!Connectivity {
    var hard = connectivity.*;
    hard.conductors = try kept(arena, out_of, connectivity.conductors);
    hard.global = try kept(arena, out_of, connectivity.global);
    hard.via_cut, hard.via_connects = try keptCuts(arena, out_of, connectivity.via_cut, connectivity.via_connects);
    hard.soft_cut, hard.soft_connects = try keptCuts(arena, out_of, connectivity.soft_cut, connectivity.soft_connects);
    hard.via_stack = &.{};
    return hard;
}

// ---- private ----

/// Each row's component without the layers `out_of` marks, into `out`: a cut
/// joins two conductors, so the joins `hard` lacks are those that end on
/// one. A soft via's winner depends on the pieces, so those are asked again.
fn piecesInto(gpa: Allocator, store: *const GeometryStore, hard: *const Connectivity, out_of: []const bool, joins: []const [2]u32, out: *std.ArrayList(u32)) Allocator.Error!void {
    var left: std.ArrayList([2]u32) = .empty;
    defer left.deinit(gpa);
    for (joins) |j| {
        for (j) |row| {
            if (out_of[@backingInt(store.polyLayer(@fromBackingInt(row)))]) break;
        } else try left.append(gpa, j);
    }
    try geom.connectivity.componentsInto(gpa, store.polyCount(), left.items, out);
    if (hard.soft_cut.len == 0) return;
    var conflicts: std.ArrayList(soft.SoftConflict) = .empty;
    defer conflicts.deinit(gpa);
    _ = try soft.softEdgesAppend(gpa, store, hard, out.items, &left, &conflicts);
    try geom.connectivity.componentsInto(gpa, store.polyCount(), left.items, out);
}

fn kept(arena: Allocator, out_of: []const bool, layers: []const LayerId) Allocator.Error![]const LayerId {
    var list: std.ArrayList(LayerId) = .empty;
    for (layers) |l| if (!out_of[@backingInt(l)]) try list.append(arena, l);
    return list.items;
}

fn keptCuts(arena: Allocator, out_of: []const bool, cuts: []const LayerId, connects: []const [2]LayerId) Allocator.Error!struct { []const LayerId, []const [2]LayerId } {
    var cut: std.ArrayList(LayerId) = .empty;
    var ends: std.ArrayList([2]LayerId) = .empty;
    for (cuts, connects) |c, e| {
        if (out_of[@backingInt(c)] or out_of[@backingInt(e[0])] or out_of[@backingInt(e[1])]) continue;
        try cut.append(arena, c);
        try ends.append(arena, e);
    }
    return .{ cut.items, ends.items };
}
