//! The process-effect statements (report P10, P11, P12): `pex_etch`,
//! `pex_sheet`, `pex_density`, `pex_colour`, `pex_profile` and `pex_via`
//! → their rows of the `DeckSource` (`PexModels.effects`,
//! `PexModels.via_effects`), every value one a process can have
//! (docs/src/reference/deck/extraction.md, Process effects). New.
//!
//! Contents:
//! - `pub fn widthSpacing(p: *Parser, span: Span, sheet: bool) PErr!void`
//! - `pub fn density(p: *Parser, span: Span) PErr!void`, `pub fn colour(p: *Parser, span: Span) PErr!void`,
//!   `pub fn profile(p: *Parser, span: Span) PErr!void`, `pub fn via(p: *Parser, span: Span) PErr!void`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Val = parser.Val;
const tables = @import("../tables.zig");
const EffectRow = tables.EffectRow;
const Dim = @import("../kinds.zig").Dim;
const convert = @import("../convert.zig");

/// `pex_etch|pex_sheet <layer> widths [..] spacings [..] values [..]`:
/// both grids strictly ascending lengths, one value per pair (a width
/// change for `pex_etch`, a positive resistance for `pex_sheet`).
pub fn widthSpacing(p: *Parser, span: Span, sheet: bool) PErr!void {
    const layer = try p.layerWord();
    var lists: [3]?[]const f64 = .{ null, null, null };
    const keys = [3][]const u8{ "widths", "spacings", "values" };
    var steps: usize = 0;
    while (!p.lineEnd()) : (steps += 1) {
        assert(steps <= keys.len);
        const key = try p.ident("widths, spacings or values");
        const at = for (keys, 0..) |k, i| {
            if (eql(k, key.name)) break i;
        } else return p.fail(key.span, "unknown key `{s}`; expected widths, spacings or values", .{key.name});
        if (lists[at] != null) return p.fail(key.span, "`{s}` is given twice", .{key.name});
        const dim: Dim = if (at < 2 or !sheet) .length else .resistance;
        lists[at] = try numbers(p, try p.value(), dim, key.name);
    }
    for (lists, keys) |l, k| if (l == null) return p.fail(span, "{s} states widths, spacings and values; no `{s}`", .{ if (sheet) "pex_sheet" else "pex_etch", k });
    const w = lists[0].?;
    const s = lists[1].?;
    const v = lists[2].?;
    if (!ascending(w) or !ascending(s)) return p.fail(span, "widths and spacings ascend strictly from zero or more", .{});
    if (v.len != w.len * s.len) return p.fail(span, "{d} values for {d} widths by {d} spacings", .{ v.len, w.len, s.len });
    if (sheet) for (v) |x| if (!(x > 0.0)) return p.fail(span, "a sheet resistance is positive", .{});
    const table: tables.WidthSpacing = .{ .widths_nm = w, .spacings_nm = s, .values = v };
    try push(p, span, layer, if (sheet) .{ .sheet = table } else .{ .etch = table });
}

/// `pex_density <layer> window <len> thickness [(<density>, <len>), ..]`:
/// a positive window, densities ascending within 0 to 1, thicknesses
/// positive.
pub fn density(p: *Parser, span: Span) PErr!void {
    const layer = try p.layerWord();
    _ = try p.expect("window");
    const wv = try p.value();
    const window = try convert.physical(p, wv, .length, "window");
    if (!(window > 0.0 and std.math.isFinite(window))) return p.fail(wv.span(), "a density window is positive", .{});
    _ = try p.expect("thickness");
    const points = try pairs(p, try p.value(), .scalar, .length, "thickness");
    for (points) |pt| if (!(pt[0] >= 0.0 and pt[0] <= 1.0 and pt[1] > 0.0)) return p.fail(span, "a density is 0 to 1 and a thickness positive", .{});
    if (!p.lineEnd()) return p.failTok(p.peek(), "pex_density ends after its thickness table", .{});
    try push(p, span, layer, .{ .density = .{ .window_nm = window, .points = points } });
}

/// `pex_colour <layer> masks [<a>, <b>] sheet [<res>, <res>] [shift <dx> <dy>]`.
pub fn colour(p: *Parser, span: Span) PErr!void {
    const layer = try p.layerWord();
    _ = try p.expect("masks");
    const masks = try p.layerList();
    if (masks.len != 2 or eql(masks[0], masks[1])) return p.fail(span, "pex_colour names two different mask layers", .{});
    _ = try p.expect("sheet");
    const sv = try p.value();
    const sheets = try numbers(p, sv, .resistance, "sheet");
    if (sheets.len != 2 or !(sheets[0] > 0.0 and sheets[1] > 0.0)) return p.fail(sv.span(), "pex_colour gives each mask a positive sheet resistance", .{});
    var shift: [2]f64 = .{ 0, 0 };
    if (p.eat("shift")) {
        for (&shift, [2][]const u8{ "shift x", "shift y" }) |*d, what| d.* = try convert.physical(p, try p.value(), .length, what);
    }
    if (!p.lineEnd()) return p.failTok(p.peek(), "pex_colour ends after its sheet and shift", .{});
    try push(p, span, layer, .{ .colour = .{ .masks = .{ masks[0], masks[1] }, .sheet_ohm_sq = .{ sheets[0], sheets[1] }, .shift_nm = shift } });
}

/// `pex_profile <layer> [sidewall <deg>] [air_gap <len>] [damage <len>
/// damage_k <k>]`: at least one; an angle in (0, 180), positive lengths,
/// a damaged film only on vertical sidewalls.
pub fn profile(p: *Parser, span: Span) PErr!void {
    const layer = try p.layerWord();
    var out: @FieldType(EffectRow.Effect, "profile") = .{};
    var seen: [4]bool = @splat(false);
    const keys = [4][]const u8{ "sidewall", "air_gap", "damage", "damage_k" };
    var steps: usize = 0;
    while (!p.lineEnd()) : (steps += 1) {
        assert(steps <= keys.len);
        const key = try p.ident("sidewall, air_gap, damage or damage_k");
        const at = for (keys, 0..) |k, i| {
            if (eql(k, key.name)) break i;
        } else return p.fail(key.span, "unknown pex_profile key `{s}`; expected sidewall, air_gap, damage or damage_k", .{key.name});
        if (seen[at]) return p.fail(key.span, "`{s}` is given twice", .{key.name});
        seen[at] = true;
        const v = try p.value();
        const x = try convert.physical(p, v, if (at == 1 or at == 2) .length else .scalar, key.name);
        const ok = if (at == 0) x > 0.0 and x < 180.0 else x > 0.0 and std.math.isFinite(x);
        if (!ok) return p.fail(v.span(), "{s} is {s}", .{ key.name, if (at == 0) "an angle between 0 and 180 degrees" else "positive" });
        switch (at) {
            0 => out.sidewall_deg = x,
            1 => out.air_gap_nm = x,
            2 => out.damage_nm = x,
            else => out.damage_k = x,
        }
    }
    if (!(seen[0] or seen[1] or seen[2] or seen[3])) return p.fail(span, "pex_profile states sidewall, air_gap or damage", .{});
    if (seen[2] != seen[3]) return p.fail(span, "pex_profile states damage and damage_k together", .{});
    if (seen[2] and out.sidewall_deg != 90.0) return p.fail(span, "a damaged film on a sloped sidewall is not modelled", .{});
    try push(p, span, layer, .{ .profile = out });
}

/// `pex_via <cut> [area [(<area>, <res>), ..]] [coverage [(<fraction>,
/// <factor>), ..]] [current [(<current>, <factor>), ..]]`: at least one,
/// each grid ascending, every value positive, a coverage within 0 to 1.
pub fn via(p: *Parser, span: Span) PErr!void {
    const layer = try p.layerWord();
    for (p.out.pex_models.via_effects.items) |row| if (eql(row.layer, layer)) return p.fail(span, "pex_via {s} is stated twice", .{layer});
    var row: tables.ViaEffectRow = .{ .layer = layer };
    var steps: usize = 0;
    while (!p.lineEnd()) : (steps += 1) {
        assert(steps <= 3);
        const key = try p.ident("area, coverage or current");
        const Key = struct { slot: *?[]const [2]f64, x: Dim, y: Dim };
        const k: Key = if (eql(key.name, "area"))
            .{ .slot = &row.area, .x = .area, .y = .resistance }
        else if (eql(key.name, "coverage"))
            .{ .slot = &row.coverage, .x = .scalar, .y = .scalar }
        else if (eql(key.name, "current"))
            .{ .slot = &row.current, .x = .current, .y = .scalar }
        else
            return p.fail(key.span, "unknown pex_via key `{s}`; expected area, coverage or current", .{key.name});
        const slot = k.slot;
        if (slot.* != null) return p.fail(key.span, "`{s}` is given twice", .{key.name});
        const points = try pairs(p, try p.value(), k.x, k.y, key.name);
        for (points) |pt| if (!(pt[1] > 0.0) or (slot == &row.coverage and pt[0] > 1.0)) return p.fail(key.span, "{s}: every value positive{s}", .{ key.name, if (slot == &row.coverage) ", every coverage 0 to 1" else "" });
        slot.* = points;
    }
    if (row.area == null and row.coverage == null and row.current == null) return p.fail(span, "pex_via states area, coverage or current", .{});
    try p.out.pex_models.via_effects.append(p.arena, row);
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Appends `effect` on `layer`, refusing a second line of its kind there.
fn push(p: *Parser, span: Span, layer: []const u8, effect: EffectRow.Effect) PErr!void {
    for (p.out.pex_models.effects.items) |row| {
        if (eql(row.layer, layer) and std.meta.activeTag(row.effect) == std.meta.activeTag(effect)) return p.fail(span, "{s} {s} is stated twice", .{ effect.word(), layer });
    }
    try p.out.pex_models.effects.append(p.arena, .{ .layer = layer, .effect = effect });
}

/// A list `[v, ..]` of `dim` values, at least one.
fn numbers(p: *Parser, v: Val, dim: Dim, key: []const u8) PErr![]const f64 {
    if (v != .list or v.list.items.len == 0) return p.fail(v.span(), "{s} is a list [..] of at least one value", .{key});
    const out = try p.arena.alloc(f64, v.list.items.len);
    for (v.list.items, out) |item, *o| {
        o.* = try convert.physical(p, item, dim, key);
        if (!std.math.isFinite(o.*)) return p.fail(item.span(), "{s}: not a finite value", .{key});
    }
    return out;
}

/// A list `[(x, y), ..]`, at least one, `x` strictly ascending from zero
/// or more.
fn pairs(p: *Parser, v: Val, x_dim: Dim, y_dim: Dim, key: []const u8) PErr![]const [2]f64 {
    if (v != .list or v.list.items.len == 0) return p.fail(v.span(), "{s} is a list [(x, y), ..] of at least one point", .{key});
    const out = try p.arena.alloc([2]f64, v.list.items.len);
    for (v.list.items, out, 0..) |item, *o, i| {
        if (item != .tuple or item.tuple.items.len != 2) return p.fail(item.span(), "{s}: a point is (x, y)", .{key});
        o.* = .{ try convert.physical(p, item.tuple.items[0], x_dim, key), try convert.physical(p, item.tuple.items[1], y_dim, key) };
        if (!std.math.isFinite(o[0]) or !std.math.isFinite(o[1])) return p.fail(item.span(), "{s}: not a finite value", .{key});
        if (!(o[0] >= 0.0) or (i > 0 and !(o[0] > out[i - 1][0]))) return p.fail(item.span(), "{s}: the points ascend strictly from zero or more", .{key});
    }
    return out;
}

fn ascending(xs: []const f64) bool {
    if (!(xs[0] >= 0.0)) return false;
    for (xs[0 .. xs.len - 1], xs[1..]) |a, b| if (!(b > a)) return false;
    return true;
}
