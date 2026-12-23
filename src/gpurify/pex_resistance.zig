//! The deck's `resistance` line as extract reads it (catalog PEX-001,
//! PEX-016): a loaded and extracted design → `extract.resist.Options`, its
//! meshed nets resolved to net ids and its pins to the label points on
//! conductors.
//!
//! A pin is every `TEXT` on a label layer, at its anchor, on the conductor
//! the deck says the label names; one on no shape of that conductor is no
//! terminal.
//!
//! Contents:
//! - `pub fn optionsOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, why: *[]const u8) Allocator.Error!?Options`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const Options = @import("extract").resist.spine.Options;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const unplaced = @import("unplaced.zig");

/// The options for the deck's `resistance` line, in `arena`; the default
/// (`region`) with none. Null with `why` set when a meshed net's name
/// labels no net.
pub fn optionsOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, why: *[]const u8) Allocator.Error!?Options {
    const deck = &loaded.deck.deck;
    const line = deck.resistance;
    switch (line.model) {
        .region => return .{},
        .path, .mesh => {},
    }
    assert(line.cell > 0);
    const mesh_net = try arena.alloc(bool, extracted.nets.netCount());
    @memset(mesh_net, false);
    for (line.mesh_nets) |name| {
        const nets = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
        if (nets.len == 0) {
            why.* = try std.fmt.allocPrint(arena, "resistance: no net is named {s}, so it cannot be meshed{s}", .{ name, try unplaced.clause(arena, loaded, name) });
            return null;
        }
        for (nets) |n| mesh_net[@backingInt(n)] = true;
    }
    const conn = &deck.connectivity;
    assert(conn.label_layer.len == conn.label_names.len);
    var at: std.ArrayList([2]Dbu) = .empty;
    var layer: std.ArrayList(LayerId) = .empty;
    const placed = loaded.provenance.placed.slice();
    for (placed.items(.x), placed.items(.y), placed.items(.layer)) |x, y, text| {
        const row = std.mem.findScalar(LayerId, conn.label_layer, text) orelse continue;
        try at.append(arena, .{ x, y });
        try layer.append(arena, conn.label_names[row]);
    }
    return .{
        .model = switch (line.model) {
            .region => unreachable,
            .path => .path,
            .mesh => .mesh,
        },
        .cell = line.cell,
        .plate_ratio = line.plate_ratio,
        .mesh_net = mesh_net,
        .pins = .{ .at = at.items, .layer = layer.items },
    };
}
