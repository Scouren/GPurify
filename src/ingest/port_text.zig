//! Port text and polygon layers (`lvs port_text`, `lvs port_polygon`,
//! catalog LVS-022, report id L07): the names the placed labels on the
//! deck's port text layers give, which make the nets they name the
//! layout's ports; with port polygon layers, only the labels lying in one
//! of their shapes. In: a `Provenance`'s placed labels, the port text
//! layers, the store and the port polygon layers. Out: the names,
//! ascending, each once.
//!
//! Contents:
//! - `pub fn portNames(arena: Allocator, p: *const Provenance, layers: []const LayerId, store: *const GeometryStore, polygons: []const LayerId) Allocator.Error![]const StrId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const LayerId = geom.LayerId;
const Point = geom.Point;
const GeometryStore = geom.GeometryStore;
const provenance = @import("provenance.zig");
const Provenance = provenance.Provenance;

/// The names of the placed labels on any of `layers`, ascending by id,
/// each once; with `polygons`, only those of labels lying in a shape on one
/// of them, boundary inclusive. Run after colon labels lose their colon.
pub fn portNames(arena: Allocator, p: *const Provenance, layers: []const LayerId, store: *const GeometryStore, polygons: []const LayerId) Allocator.Error![]const StrId {
    assert(layers.len > 0);
    var names: std.ArrayList(StrId) = .empty;
    for (p.placed.items(.layer), p.placed.items(.name), p.placed.items(.x), p.placed.items(.y)) |layer, name, x, y| {
        if (std.mem.indexOfScalar(LayerId, layers, layer) == null) continue;
        if (polygons.len > 0 and !inAny(store, polygons, .{ .x = x, .y = y })) continue;
        try names.append(arena, name);
    }
    std.mem.sortUnstable(StrId, names.items, {}, lessId);
    var kept: usize = 0;
    for (names.items) |n| {
        if (kept > 0 and names.items[kept - 1] == n) continue;
        names.items[kept] = n;
        kept += 1;
    }
    assert(kept <= p.placed.len);
    return names.items[0..kept];
}

// ---- private ----

/// Whether `at` lies in a shape on one of `polygons`, boundary inclusive.
/// Every shape of each layer is tried: port polygons are pins, few.
fn inAny(store: *const GeometryStore, polygons: []const LayerId, at: Point) bool {
    for (polygons) |layer| {
        if (@backingInt(layer) >= store.layerCount()) continue;
        const rows = store.polysOnLayer(layer);
        for (store.layerBboxes(layer), rows.start..) |b, row| {
            if (at.x < b.xlo or at.x > b.xhi or at.y < b.ylo or at.y > b.yhi) continue;
            if (store.polyContainsPoint(@fromBackingInt(@as(u32, @intCast(row))), at)) return true;
        }
    }
    return false;
}

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test "the names on port text layers, once each" {
    // Oracle: the statement's definition, worked by hand: labels A and B on
    // layer 7, A again on 7, C on layer 5; the port layer 7 gives A and B.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var p: Provenance = .{};
    const rows = [_]struct { u16, u32 }{ .{ 7, 1 }, .{ 5, 3 }, .{ 7, 0 }, .{ 7, 1 } };
    for (rows) |r| try p.placed.append(arena, .{ .x = 0, .y = 0, .layer = @fromBackingInt(r[0]), .name = @fromBackingInt(r[1]) });
    const store: GeometryStore = .empty;
    const names = try portNames(arena, &p, &.{@fromBackingInt(7)}, &store, &.{});
    try std.testing.expectEqualSlices(StrId, &.{ @fromBackingInt(0), @fromBackingInt(1) }, names);
}
