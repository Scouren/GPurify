//! `pex <layer> sheet unstated`: a conductor whose process states no sheet
//! resistance → `Connectivity.unstated` and `Connectivity.bare`, and the
//! refusals (Malformed) of every other line that would need the number or
//! state one: a `pex` row, a corner, sensitivity or `pex_*` line, a
//! resistor's body, an electromigration limit, a rule stating a sheet.
//! Semantics: docs/src/reference/deck/extraction.md (A layer with no
//! stated resistance).
//!
//! Contents:
//! - `pub fn resolve(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: *tables.Connectivity) Error!void`
//! - `pub fn check(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: *const tables.Connectivity) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const tables = @import("../tables.zig");
const LayerTable = @import("../layers.zig").LayerTable;
const DeckSource = @import("../source.zig").DeckSource;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;

/// The rule kinds whose limit or stated sheet is on the layer itself.
const layer_kinds = [_][]const u8{ "em_current_density", "em_rms", "em_peak", "em_thermal", "thermal_map", "latchup_margin" };

/// Fills `conn.unstated` (ascending) and `conn.bare` from the lines, each
/// naming a conductor once.
pub fn resolve(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: *tables.Connectivity) Error!void {
    const names = doc.connectivity.unstated.items;
    conn.bare = conn.global;
    if (names.len == 0) return;
    const out = try c.arena.alloc(LayerId, names.len);
    for (names, out) |name, *l| {
        l.* = try c.layerOf(layers, name, "pex");
        if (std.mem.findScalar(LayerId, conn.conductors, l.*) == null) return c.malformed("pex {s} sheet unstated: not a `connect conductors` layer, so it has no sheet resistance to state", .{name});
    }
    std.mem.sortUnstable(LayerId, out, {}, ascending);
    for (out[1..], out[0 .. out.len - 1]) |a, b| if (a == b) return c.malformed("pex {s} sheet unstated: stated twice", .{c.strings.resolve(layers.name(a))});
    conn.unstated = out;
    conn.bare = try std.mem.concat(c.arena, LayerId, &.{ conn.global, out });
    assert(conn.bare.len == conn.global.len + out.len);
}

/// Refuses every line that states or needs a value of an unstated layer.
/// `doc.connectivity.unstated` was resolved.
pub fn check(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: *const tables.Connectivity) Error!void {
    assert(doc.connectivity.unstated.items.len == conn.unstated.len);
    for (doc.connectivity.unstated.items) |name| {
        for (doc.pex.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex` row states its values");
        for (doc.corners.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `corner` varies it");
        for (doc.corner_states.items) |row| switch (row.state) {
            .bias => |b| if (eql(b.layer, name)) return needs(c, name, "a `corner` edits it"),
            .shift => |s| if (eql(s.layer, name)) return needs(c, name, "a `corner` edits it"),
            .temperature_k => {},
        };
        for (doc.sensitivities.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `sensitivity` varies it");
        const m = &doc.pex_models;
        for (m.fill.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex_fill` line treats it");
        for (m.effects.items) |row| if (eql(row.layer, name)) return needs(c, name, "a process effect changes it");
        for (m.junctions.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex_junction` line models it");
        for (m.contacts.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex_contact` line models it");
        for (m.regions.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex_doping` or `pex_trench` line models it");
        for (m.field.layers.items) |l| if (eql(l, name)) return needs(c, name, "a `pex_field` line picks its nets");
        for (m.patterns.layer.items) |row| if (eql(row.layer, name)) return needs(c, name, "a `pex_pattern` line prices it");
        if (m.substrate) |s| for (s.ports) |l| if (eql(l, name)) return needs(c, name, "it is a `pex_substrate` port");
        const id = layers.id(c.strings, name).?;
        for (doc.devices.items) |d| if (d.kind == .resistor and bodyOf(c, layers, d.marker, id)) return c.malformed("pex {s} sheet unstated: device \"{s}\" is a resistor whose body is that layer", .{ name, d.model });
        for (doc.rules.items) |r| {
            const reads = for (layer_kinds) |k| {
                if (eql(r.kind, k)) break true;
            } else false;
            if (!reads) continue;
            for (r.layers) |l| if (eql(l, name)) return c.malformed("pex {s} sheet unstated: rule {s} ({s}) limits or states what that layer carries", .{ name, r.id, r.kind });
        }
    }
}

// ---- private ----

fn needs(c: Ctx, name: []const u8, why: []const u8) Error {
    return c.malformed("pex {s} sheet unstated: {s}; the line stands alone, with no value of the layer stated anywhere", .{ name, why });
}

/// Whether the body `marker` is cut from `layer`: the layer itself, or a
/// derived one whose first operand is, down to a drawn layer.
fn bodyOf(c: Ctx, layers: *const LayerTable, marker: []const u8, layer: LayerId) bool {
    var at = layers.id(c.strings, marker) orelse return false;
    // Each operand is declared before its row, so the chain ends.
    for (0..layers.len()) |_| {
        if (at == layer) return true;
        if (!layers.isDerived(at)) return false;
        const operands = layers.operands(at);
        if (operands.len == 0) return false;
        at = operands[0];
    }
    return false;
}

fn ascending(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
