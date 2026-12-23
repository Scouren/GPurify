//! Layers selected by net, lowered: a deck's derived rows → which of them
//! are derived after extraction (a selection by net, or a row reading
//! one), and the refusals that keep the two derivations apart: extraction
//! reading such a layer (E3601), a selection on a layer that carries no
//! net (E3602), a touching selection reading one (E3603), a supply
//! selection with no `lvs supply` names (E3604). The parser refuses these
//! with a location first; a source built in code meets them here, each
//! message led by its code. Semantics: docs/src/reference/deck/layers.md
//! (Selection by net).
//!
//! Contents:
//! - `pub fn netRows(c: Ctx, doc: *const DeckSource, drawn: *const LayerTable) Error!?[]const bool`
//! - `pub fn refuseCycle(c: Ctx, doc: *const DeckSource, net_rows: []const bool) Error!void`
//! - `pub fn checkSelections(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, connectivity: tables.Connectivity) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const tables = @import("../tables.zig");
const LayerTable = @import("../layers.zig").LayerTable;
const DeckSource = @import("../source.zig").DeckSource;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;

/// Per row of `doc.derived`, whether it is derived after extraction: it
/// selects by net, or an operand is such a row. Null when no row is, and
/// then nothing was checked here. Otherwise every operand is a drawn layer
/// of `drawn` or a row declared before (as declaration order requires),
/// and no name is declared twice: the rows are then pushed in two runs,
/// so the checks the single run made in order are made here first.
pub fn netRows(c: Ctx, doc: *const DeckSource, drawn: *const LayerTable) Error!?[]const bool {
    const rows = doc.derived.items;
    assert(drawn.derivedCount() == 0);
    const by_net = try c.arena.alloc(bool, rows.len);
    var seen: std.StringHashMapUnmanaged(u32) = .empty;
    var any = false;
    for (rows, by_net, 0..) |row, *net, i| {
        net.* = row.op.selectsByNet();
        for (row.layers) |name| if (seen.get(name)) |at| {
            net.* = net.* or by_net[at];
        };
        any = any or net.*;
        try seen.put(c.arena, row.name, @intCast(i));
    }
    if (!any) return null;
    seen.clearRetainingCapacity();
    for (rows, 0..) |row, i| {
        if (drawn.id(c.strings, row.name) != null or seen.contains(row.name)) return c.malformed("layer {s} is declared twice", .{row.name});
        for (row.layers) |name| {
            if (drawn.id(c.strings, name) == null and !seen.contains(name)) return c.malformed("{s}: unknown layer {s}", .{ row.name, name });
        }
        try seen.put(c.arena, row.name, @intCast(i));
    }
    assert(seen.count() <= rows.len);
    return by_net;
}

/// Refuses (E3601) a `connect` or `device` statement naming a row derived
/// after extraction (`net_rows`, from `netRows`): extraction reads those
/// layers to make the nets the row is selected by.
pub fn refuseCycle(c: Ctx, doc: *const DeckSource, net_rows: []const bool) Error!void {
    assert(net_rows.len == doc.derived.items.len);
    const con = &doc.connectivity;
    for (doc.derived.items, net_rows) |row, by_net| {
        if (!by_net) continue;
        const name = row.name;
        var read = contains(con.conductors.items, name) or contains(con.global.items, name);
        for (con.vias.items) |v| read = read or eql(v.layer, name) or contains(&v.connects, name) or contains(v.below, name);
        for (con.soft_vias.items) |v| read = read or eql(v.layer, name) or contains(&v.connects, name);
        for (con.labels.items) |l| read = read or eql(l.layer, name) or eql(l.names, name);
        if (read) return c.malformed("E3601: connect reads layer {s}, which is selected by net", .{name});
        for (doc.devices.items) |d| {
            const fins = if (d.fins) |f| eql(f, name) else false;
            if (eql(d.marker, name) or contains(d.terminals, name) or fins) return c.malformed("E3601: device \"{s}\" reads layer {s}, which is selected by net", .{ d.model, name });
        }
    }
}

/// Every selection by net reads a conductor or global layer (E3602), a
/// touching selection a layer derived before extraction (E3603), and a
/// supply selection a deck with `lvs supply` names (E3604).
pub fn checkSelections(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, connectivity: tables.Connectivity) Error!void {
    const first = layers.netStart();
    assert(first <= layers.len());
    for (first..layers.len()) |i| {
        const id: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        const op = layers.op(id).?;
        if (!op.selectsByNet()) continue;
        const operands = layers.operands(id);
        const name = c.strings.resolve(layers.name(id));
        const receiver = operands[0];
        const netted = std.mem.indexOfScalar(LayerId, connectivity.conductors, receiver) != null or
            std.mem.indexOfScalar(LayerId, connectivity.global, receiver) != null;
        if (!netted) return c.malformed("E3602: layer {s} selects by net on {s}, which is not a conductor", .{ name, c.strings.resolve(layers.name(receiver)) });
        switch (op) {
            .nets => |sel| if (sel.count == 0 or operands.len != 1) return c.malformed("layer {s}: a net-name selection reads one layer and one pattern or more", .{name}),
            .nets_touching => if (operands.len != 2 or @backingInt(operands[1]) >= first) return c.malformed("E3603: layer {s} reads the nets, so its layer must be derived before them", .{name}),
            .supply_nets => if (doc.lvs.supply.items.len == 0) return c.malformed("E3604: layer {s} selects supply nets, and the deck names none", .{name}),
            // `selectsByNet` holds only for the three above.
            .@"and", .@"or", .not, .sized, .gaps, .interacting, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners, .extent, .with_area, .with_width, .with_bbox, .with_holes, .with_rect, .rectangles, .edges, .part, .with_length, .oriented, .with_text, .texts_outside, .extended, .in_cells, .placements, .decompose => unreachable,
        }
    }
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (eql(n, name)) return true;
    return false;
}
