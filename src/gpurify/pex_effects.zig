//! The PEX stage's process effects (reports P10, P11, P12): the deck's
//! `pex_etch`, `pex_sheet`, `pex_density`, `pex_colour`, `pex_profile`
//! and `pex_via` rows as `extract.process.Effects`, and the header notes
//! for the layers whose tables were read outside their grids. In: the
//! loaded deck (its rows checked by lowering: every layer declared, each
//! effect on a conductor, each `pex_via` on a cut). Out: the effects, in
//! the extractor's units (widths, spacings and cut area in µm and µm²,
//! current in mA, biases, thicknesses and windows in nm). New.
//!
//! Contents:
//! - `pub fn effectsOf(arena: Allocator, loaded: *const Loaded) Allocator.Error!extract.process.Effects`
//! - `pub fn clampNotes(arena: Allocator, loaded: *const Loaded, clamps: *const extract.process.Clamps) Allocator.Error![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const extract = @import("extract");
const process = extract.process;
const Loaded = @import("load.zig").Loaded;

/// The deck's process-effect rows as the extractor's `Effects`, one
/// `Layer` per affected conductor and one `Via` per affected cut, in deck
/// order; empty when the deck states none.
pub fn effectsOf(arena: Allocator, loaded: *const Loaded) Allocator.Error!process.Effects {
    const models = &loaded.deck.deck.pex_models;
    if (models.effects.items.len == 0 and models.via_effects.items.len == 0) return .{};
    var layers: std.ArrayList(process.Layer) = .empty;
    for (models.effects.items) |row| {
        const id = idOf(loaded, row.layer);
        const at = for (layers.items, 0..) |l, i| {
            if (l.layer == id) break i;
        } else blk: {
            try layers.append(arena, .{ .layer = id });
            break :blk layers.items.len - 1;
        };
        const l = &layers.items[at];
        switch (row.effect) {
            .etch => |t| l.bias = try grid(arena, t),
            .sheet => |t| l.sheet = try grid(arena, t),
            .density => |d| l.density = .{ .window_nm = d.window_nm, .thickness = try line(arena, d.points, 1.0) },
            .colour => |c| l.colour = .{ .masks = .{ idOf(loaded, c.masks[0]), idOf(loaded, c.masks[1]) }, .sheet_ohm_sq = c.sheet_ohm_sq, .shift_nm = c.shift_nm },
            .profile => |f| l.profile = .{ .sidewall_deg = f.sidewall_deg, .air_gap_nm = f.air_gap_nm, .damage_nm = f.damage_nm, .damage_k = f.damage_k },
        }
    }
    const vias = try arena.alloc(process.Via, models.via_effects.items.len);
    for (models.via_effects.items, vias) |row, *v| {
        // nm² → µm², µA → mA.
        v.* = .{
            .layer = idOf(loaded, row.layer),
            .area = if (row.area) |t| try line(arena, t, 1e-6) else null,
            .coverage = if (row.coverage) |t| try line(arena, t, 1.0) else null,
            .current = if (row.current) |t| try line(arena, t, 1e-3) else null,
        };
    }
    assert(layers.items.len <= models.effects.items.len);
    return .{ .layers = layers.items, .vias = vias };
}

/// One header note per layer in `clamps`: its process table was read
/// outside its grid there and held at the edge value.
pub fn clampNotes(arena: Allocator, loaded: *const Loaded, clamps: *const process.Clamps) Allocator.Error![]const []const u8 {
    const notes = try arena.alloc([]const u8, clamps.layers.items.len);
    for (clamps.layers.items, notes) |layer, *n| {
        const name = loaded.strings.resolve(loaded.deck.deck.layers.name(layer));
        n.* = try std.fmt.allocPrint(arena, "layer {s}: a process table was read outside its grid and held at its edge value", .{name});
    }
    return notes;
}

// ---- private ----

/// A layer lowering has declared.
fn idOf(loaded: *const Loaded, name: []const u8) LayerId {
    return loaded.deck.deck.layers.id(&loaded.strings, name).?;
}

/// A width-by-spacing table with its grids nm → µm.
fn grid(arena: Allocator, t: anytype) Allocator.Error!process.Table2 {
    const widths = try arena.alloc(f64, t.widths_nm.len);
    for (t.widths_nm, widths) |x, *o| o.* = x / 1000.0;
    const spacings = try arena.alloc(f64, t.spacings_nm.len);
    for (t.spacings_nm, spacings) |x, *o| o.* = x / 1000.0;
    assert(t.values.len == widths.len * spacings.len);
    return .{ .widths = widths, .spacings = spacings, .values = t.values };
}

/// Points `(x, y)` as a 1-D table, `x` scaled by `x_scale`.
fn line(arena: Allocator, points: []const [2]f64, x_scale: f64) Allocator.Error!process.Table1 {
    const xs = try arena.alloc(f64, points.len);
    const ys = try arena.alloc(f64, points.len);
    for (points, xs, ys) |p, *x, *y| {
        x.* = p[0] * x_scale;
        y.* = p[1];
    }
    return .{ .xs = xs, .ys = ys };
}
