//! Port text layers (`lvs port_text`, catalog LVS-022, report id L07): the
//! names the placed labels on the deck's port text layers give, which make
//! the nets they name the layout's ports. In: a `Provenance`'s placed
//! labels and the port text layers. Out: the names, ascending, each once.
//!
//! Contents:
//! - `pub fn portNames(arena: Allocator, p: *const Provenance, layers: []const LayerId) Allocator.Error![]const StrId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const LayerId = geom.LayerId;
const provenance = @import("provenance.zig");
const Provenance = provenance.Provenance;

/// The names of the placed labels on any of `layers`, ascending by id,
/// each once. Run after colon labels lose their colon.
pub fn portNames(arena: Allocator, p: *const Provenance, layers: []const LayerId) Allocator.Error![]const StrId {
    assert(layers.len > 0);
    var names: std.ArrayList(StrId) = .empty;
    for (p.placed.items(.layer), p.placed.items(.name)) |layer, name| {
        if (std.mem.indexOfScalar(LayerId, layers, layer) != null) try names.append(arena, name);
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
    const names = try portNames(arena, &p, &.{@fromBackingInt(7)});
    try std.testing.expectEqualSlices(StrId, &.{ @fromBackingInt(0), @fromBackingInt(1) }, names);
}
