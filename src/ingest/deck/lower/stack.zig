//! The parasitic stack, its process corners and its sensitivities → the
//! `Deck`'s `stack`, `corners` and `sensitivities`. Ported from
//! crates/ingest/src/deck/source.rs (`build_stack`, `temperature_factor`,
//! `build_corners`); a corner's own temperature, the permittivity's
//! temperature coefficient, the geometry edits and the sensitivities are
//! new (P19, P20, P22, P23).
//!
//! A row's values are stated at the nominal temperature `T0` of `temperature
//! T nominal T0`. At a temperature `T` (the deck's, or a corner's own) its
//! sheet is `R(T0)(1 + tc1 ΔT + tc2 ΔT²)` (the ngspice resistor law), and,
//! with a `dielectric_tc`, its dielectric, area and fringe capacitance each
//! `x(T0)(1 + dielectric_tc ΔT)`: `C ∝ ε(T)`; `ΔT = T − T0`. A corner is
//! the nominal rows with its lines' values in place, read at its own
//! temperature, over the drawn shapes with its edits. A `side_dielectric`
//! is another material than the row's `dielectric` and stays as stated:
//! `dielectric_tc` moves only the row's own permittivity.
//!
//! Contents:
//! - `pub fn buildStack(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error!tables.ProcessStack`
//! - `pub fn buildCorners(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: tables.Connectivity) Error![]const tables.ProcessCorner`
//! - `pub fn buildSensitivities(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: tables.Connectivity) Error![]const tables.Sensitivity`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const tables = @import("../tables.zig");
const LayerTable = @import("../layers.zig").LayerTable;
const source = @import("../source.zig");
const DeckSource = source.DeckSource;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;

/// The PEX stack, a column per parameter indexed by `LayerId`, each row
/// read at the deck's operating temperature.
pub fn buildStack(c: Ctx, doc: *const DeckSource, layers: *const LayerTable) Error!tables.ProcessStack {
    if (doc.pex.items.len == 0) return .{};
    return stackAt(c, doc, layers, &.{}, null, "");
}

/// Each corner's stack, temperature and edits, corners in the order the
/// deck first names them (`corner_names`, then any name only a source
/// built in code holds). A corner's `sheet` moves to its temperature by its
/// own `tc1`/`tc2` where it gives both, else by the row's.
pub fn buildCorners(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: tables.Connectivity) Error![]const tables.ProcessCorner {
    var names: std.ArrayList([]const u8) = .empty;
    for (doc.corner_names.items) |n| try addName(c.arena, &names, n);
    for (doc.corners.items) |line| try addName(c.arena, &names, line.corner);
    for (doc.corner_states.items) |line| try addName(c.arena, &names, line.corner);
    const corners = try c.arena.alloc(tables.ProcessCorner, names.items.len);
    for (names.items, corners) |name, *corner| {
        var lines: std.ArrayList(source.CornerSource) = .empty;
        var stated: std.ArrayList(tables.CornerStated) = .empty;
        for (doc.corners.items) |line| {
            if (!std.mem.eql(u8, line.corner, name)) continue;
            const user = try std.fmt.allocPrint(c.arena, "corner {s} {s}", .{ line.corner, line.layer });
            if (rowOf(doc, line.layer) == null) return c.malformed("corner {s}: layer {s} has no pex row to vary", .{ line.corner, line.layer });
            for (line.values) |v| {
                if (v != null) break;
            } else return c.malformed("{s}: states nothing", .{user});
            const layer = try c.layerOf(layers, line.layer, user);
            for (stated.items) |s| if (s.layer == layer) return c.malformed("{s}: the layer is stated twice", .{user});
            try stated.append(c.arena, .{ .layer = layer, .values = line.values });
            try lines.append(c.arena, line);
        }
        var temperature_k: ?f64 = null;
        var edits: std.ArrayList(tables.CornerEdit) = .empty;
        for (doc.corner_states.items) |line| {
            if (!std.mem.eql(u8, line.corner, name)) continue;
            switch (line.state) {
                .temperature_k => |k| {
                    if (temperature_k != null) return c.malformed("corner {s}: the temperature is stated twice", .{name});
                    if (doc.temperature == null) return c.malformed("corner {s}: states a temperature, and the deck states no `temperature <operating> nominal <nominal>` for its pex rows' values to be read from", .{name});
                    temperature_k = k;
                },
                .bias => |b| (try editOf(c, layers, conn, doc, &edits, name, b.layer, "bias")).bias = b.per_side,
                .shift => |s| (try editOf(c, layers, conn, doc, &edits, name, s.layer, "shift")).shift = .{ s.dx, s.dy },
            }
        }
        std.mem.sort(tables.CornerEdit, edits.items, {}, editLess);
        corner.* = .{
            .name = try c.strings.intern(c.gpa, name),
            .stack = try stackAt(c, doc, layers, lines.items, temperature_k, name),
            .stated = stated.items,
            .temperature_k = temperature_k,
            .unmoved = try unmovedOf(c, doc, layers, lines.items, temperature_k),
            .edits = edits.items,
        };
    }
    return corners;
}

/// Each `sensitivity` line, checked: a layer with a `pex` row whose
/// parameter can move by the step both ways (a conductor for `width`, a
/// stated dielectric for `dielectric`, a thickness or height above the step).
pub fn buildSensitivities(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, conn: tables.Connectivity) Error![]const tables.Sensitivity {
    const out = try c.arena.alloc(tables.Sensitivity, doc.sensitivities.items.len);
    for (doc.sensitivities.items, out) |line, *o| {
        const user = try std.fmt.allocPrint(c.arena, "sensitivity {s} {t}", .{ line.layer, line.parameter });
        const layer = try c.layerOf(layers, line.layer, user);
        const row = rowOf(doc, line.layer) orelse return c.malformed("{s}: the layer has no pex row to vary", .{user});
        assert(line.step > 0.0);
        const room = switch (line.parameter) {
            .width => if (std.mem.findScalar(LayerId, conn.conductors, layer) == null) return c.malformed("{s}: a width is a conductor's, and the layer is not one", .{user}) else std.math.inf(f64),
            .thickness => row.thickness_nm,
            .height => row.height_nm,
            .dielectric => row.dielectric_k,
        };
        if (!(room > line.step)) return c.malformed("{s}: the step takes the {t} to zero or below, from {d}", .{ user, line.parameter, room });
        o.* = .{ .layer = layer, .parameter = line.parameter, .step = line.step };
    }
    return out;
}

// ---- private ----

fn addName(arena: Allocator, names: *std.ArrayList([]const u8), name: []const u8) Allocator.Error!void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    try names.append(arena, name);
}

/// The `pex` row of the layer named `name`.
fn rowOf(doc: *const DeckSource, name: []const u8) ?source.StackSource {
    for (doc.pex.items) |pex| if (std.mem.eql(u8, pex.layer, name)) return pex.row;
    return null;
}

/// Every `pex` row with `lines`' values in place of its own, read at
/// `corner_k` (null: the deck's operating temperature). `corner` names
/// the corner in a refusal, empty for the nominal stack.
fn stackAt(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, lines: []const source.CornerSource, corner_k: ?f64, corner: []const u8) Error!tables.ProcessStack {
    var stack: tables.ProcessStack = undefined;
    inline for (@typeInfo(tables.ProcessStack).@"struct".field_names) |f| {
        @field(stack, f) = try c.arena.alloc(f64, layers.len());
        @memset(@field(stack, f), 0);
    }
    const at_k: ?source.Temperature = if (doc.temperature) |t| .{ .operating_k = corner_k orelse t.operating_k, .nominal_k = t.nominal_k } else null;
    for (doc.pex.items) |pex| {
        var name = try std.fmt.allocPrint(c.arena, "pex {s}", .{pex.layer});
        const row = for (lines) |line| {
            if (!std.mem.eql(u8, line.layer, pex.layer)) continue;
            name = try std.fmt.allocPrint(c.arena, "corner {s} {s}", .{ corner, pex.layer });
            break try withLine(c, name, pex.row, line.values);
        } else pex.row;
        const resistance = try temperatureFactor(c, name, at_k, row.tc);
        const permittivity = try permittivityFactor(c, name, at_k, row.dielectric_tc);
        const at = @backingInt(try c.layerOf(layers, pex.layer, "pex"));
        stack.thickness_nm[at] = row.thickness_nm;
        stack.height_nm[at] = row.height_nm;
        stack.sheet_res_ohm_sq[at] = row.sheet_res_ohm_sq * resistance;
        stack.area_cap_af_um2[at] = row.area_cap_af_um2 * permittivity;
        stack.fringe_cap_af_um[at] = row.fringe_cap_af_um * permittivity;
        stack.dielectric_k[at] = row.dielectric_k * permittivity;
        stack.side_k[at] = row.side_k;
    }
    return stack;
}

/// `base` with a corner line's stated values in place.
fn withLine(c: Ctx, name: []const u8, base: source.StackSource, values: tables.CornerValues) Error!source.StackSource {
    var row = base;
    const columns = [_]*f64{ &row.thickness_nm, &row.height_nm, &row.sheet_res_ohm_sq, &row.dielectric_k, &row.area_cap_af_um2, &row.fringe_cap_af_um };
    for (columns, values[0..6]) |column, value| if (value) |v| {
        column.* = v;
    };
    if ((values[6] == null) != (values[7] == null)) return c.malformed("{s}: gives one of tc1 and tc2; give both, or neither", .{name});
    if (values[6]) |tc1| row.tc = .{ tc1, values[7].? };
    if (values[8]) |tc| row.dielectric_tc = tc;
    if (values[9]) |k| row.side_k = k;
    return row;
}

/// The factor `1 + tc1·ΔT + tc2·ΔT²` (the ngspice resistor law) moving a
/// sheet resistance stated at nominal to the operating temperature; 1
/// without a temperature. Refuses coefficients without a temperature, a
/// temperature without coefficients, and a factor that is not positive.
fn temperatureFactor(c: Ctx, name: []const u8, temperature: ?source.Temperature, tc: ?[2]f64) Error!f64 {
    const t = temperature orelse {
        if (tc == null) return 1.0;
        return c.malformed("{s}: tc1 and tc2 need a `temperature` statement to say how far from nominal the run is", .{name});
    };
    const coefficients = tc orelse return c.malformed("{s}: the deck states a temperature, so the row needs tc1 and tc2 (0/K and 0/K2 for a resistance that does not vary)", .{name});
    const delta = t.operating_k - t.nominal_k;
    const factor = 1.0 + coefficients[0] * delta + coefficients[1] * delta * delta;
    if (std.math.isFinite(factor) and factor > 0.0) return factor;
    return c.malformed("{s}: tc1 and tc2 scale its resistance by {d} at the deck's temperature; a resistance stays positive", .{ name, factor });
}

/// The factor `1 + dielectric_tc·ΔT` moving a row's permittivity, and so
/// its area and fringe capacitance, to the temperature; 1 without a
/// coefficient. Refuses a coefficient without a temperature and a factor
/// that is not positive.
fn permittivityFactor(c: Ctx, name: []const u8, temperature: ?source.Temperature, tc: ?f64) Error!f64 {
    const coefficient = tc orelse return 1.0;
    const t = temperature orelse return c.malformed("{s}: dielectric_tc needs a `temperature` statement to say how far from nominal the run is", .{name});
    const factor = 1.0 + coefficient * (t.operating_k - t.nominal_k);
    if (std.math.isFinite(factor) and factor > 0.0) return factor;
    return c.malformed("{s}: dielectric_tc scales its permittivity by {d} at the temperature; a permittivity stays positive", .{ name, factor });
}

/// The layers with a capacitance (a dielectric, area or fringe value) and
/// no `dielectric_tc`, in `pex` row order, when the corner's own temperature
/// is not the nominal one: their capacitance stays at the nominal
/// temperature's.
fn unmovedOf(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, lines: []const source.CornerSource, corner_k: ?f64) Error![]const LayerId {
    const k = corner_k orelse return &.{};
    if (k == doc.temperature.?.nominal_k) return &.{};
    var out: std.ArrayList(LayerId) = .empty;
    for (doc.pex.items) |pex| {
        const row = for (lines) |line| {
            if (std.mem.eql(u8, line.layer, pex.layer)) break try withLine(c, "corner", pex.row, line.values);
        } else pex.row;
        const capacitive = row.dielectric_k > 0.0 or row.area_cap_af_um2 > 0.0 or row.fringe_cap_af_um > 0.0;
        if (capacitive and row.dielectric_tc == null) try out.append(c.arena, try c.layerOf(layers, pex.layer, "pex"));
    }
    return out.items;
}

/// The corner's edit of `name`, added when new: a conductor with a `pex`
/// row; refused for any other layer.
fn editOf(c: Ctx, layers: *const LayerTable, conn: tables.Connectivity, doc: *const DeckSource, edits: *std.ArrayList(tables.CornerEdit), corner: []const u8, name: []const u8, what: []const u8) Error!*tables.CornerEdit {
    const user = try std.fmt.allocPrint(c.arena, "corner {s} {s} {s}", .{ corner, what, name });
    const layer = try c.layerOf(layers, name, user);
    if (std.mem.findScalar(LayerId, conn.conductors, layer) == null or std.mem.findScalar(LayerId, conn.global, layer) != null)
        return c.malformed("{s}: only a conductor's shapes move, and the layer is not one", .{user});
    if (rowOf(doc, name) == null) return c.malformed("{s}: the layer has no pex row", .{user});
    for (edits.items) |*e| if (e.layer == layer) return e;
    try edits.append(c.arena, .{ .layer = layer });
    return &edits.items[edits.items.len - 1];
}

fn editLess(_: void, a: tables.CornerEdit, b: tables.CornerEdit) bool {
    return @backingInt(a.layer) < @backingInt(b.layer);
}
