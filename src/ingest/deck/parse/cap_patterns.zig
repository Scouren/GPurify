//! The pattern capacitance statements: `pex_patterns`, `pex_pattern` and
//! `pex_field` → their rows of the `DeckSource` (cap_patterns.zig), every
//! value one a field solve can give (docs/src/reference/deck/extraction.md,
//! Pattern capacitance). New for P01, P02 and P04. Each statement's keys
//! come through a local reader's `read`, as `Parser.keyed` calls it.
//!
//! Contents:
//! - `pub fn pexPatterns(p: *Parser, span: Span) PErr!void`
//! - `pub fn pexPattern(p: *Parser) PErr!void`
//! - `pub fn pexField(p: *Parser) PErr!void`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const convert = @import("../convert.zig");
const kinds = @import("../kinds.zig");
const cap = @import("../cap_patterns.zig");

/// The most keys a `pex_pattern` row has.
const max_keys = 7;

/// `pex_patterns stack "<hash>" solver "<name>" mesh "<settings>" error
/// <fraction>`: the tables' provenance, every key once, at most one line.
pub fn pexPatterns(p: *Parser, span: Span) PErr!void {
    if (p.out.pex_models.patterns.provenance != null) return p.fail(span, "pex_patterns is stated twice", .{});
    const Reader = struct {
        text: [3]?[]const u8 = @splat(null),
        bound: ?f64 = null,
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            if (at == 3) {
                const v = try q.value();
                const f = try convert.physical(q, v, .scalar, key);
                if (!(f >= 0.0 and std.math.isFinite(f))) return q.fail(v.span(), "pex_patterns error is a relative change, zero or more and finite", .{});
                defer r.bound = f;
                return r.bound == null;
            }
            const t = q.peek();
            const s = try q.quoted("a quoted value");
            if (s.len == 0) return q.failTok(t, "pex_patterns {s} is not empty", .{key});
            defer r.text[at] = s;
            return r.text[at] == null;
        }
    };
    var r: Reader = .{};
    try p.keyed("pex_patterns", &.{ "stack", "solver", "mesh", "error" }, "a pex_patterns key", "stack, solver, mesh or error", &r);
    for (r.text, [_][]const u8{ "stack", "solver", "mesh" }) |t, key| if (t == null) return p.fail(span, "pex_patterns states no {s}", .{key});
    if (r.bound == null) return p.fail(span, "pex_patterns states no error", .{});
    p.out.pex_models.patterns.provenance = .{ .stack = r.text[0].?, .solver = r.text[1].?, .mesh = r.text[2].?, .error_bound = r.bound.? };
}

/// `pex_pattern <layer> width <w> area_cap <a> fringe_cap <f> corner <c>`, `pex_pattern
/// <layer> spacing <s> coupling <c> fringe_cap <f>` or `pex_pattern
/// <upper> over <lower> area_cap <a> fringe_down <f> fringe_up <f>
/// fringe_under <f> corner <c> corner_upper <c> corner_lower <c>`: one
/// table row, every key required and
/// once. A layer's width row, a layer's spacing and a pair are each stated
/// once; the order of spacings and the layers' heights are the PEX
/// stage's to check against the stack.
pub fn pexPattern(p: *Parser) PErr!void {
    const at = p.peek();
    const layer = try p.layerWord();
    const t = &p.out.pex_models.patterns;
    if (p.eat("over")) {
        const lower = try p.layerWord();
        if (eql(lower, layer)) return p.failTok(at, "pex_pattern {s} over itself", .{layer});
        const v = try values(p, &.{ "area_cap", "fringe_down", "fringe_up", "fringe_under", "corner", "corner_upper", "corner_lower" }, &.{ .cap_per_area, .cap_per_length, .cap_per_length, .cap_per_length, .capacitance, .capacitance, .capacitance });
        for (t.pair.items) |row| if (eql(row.upper, layer) and eql(row.lower, lower)) return p.failTok(at, "pex_pattern {s} over {s} is stated twice", .{ layer, lower });
        return t.pair.append(p.arena, .{ .upper = layer, .lower = lower, .area_af_um2 = v[0], .down_af_um = v[1], .up_af_um = v[2], .under_af_um = v[3], .corner_af = v[4], .corner_upper_af = v[5], .corner_lower_af = v[6] });
    }
    if (p.is("spacing")) {
        const v = try values(p, &.{ "spacing", "coupling", "fringe_cap" }, &.{ .length, .cap_per_length, .cap_per_length });
        if (!(v[0] > 0.0)) return p.failTok(at, "pex_pattern {s}: a spacing is positive", .{layer});
        for (t.spacing.items) |row| if (eql(row.layer, layer) and row.spacing_nm == v[0]) return p.failTok(at, "pex_pattern {s} spacing {d}nm is stated twice", .{ layer, v[0] });
        return t.spacing.append(p.arena, .{ .layer = layer, .spacing_nm = v[0], .coupling_af_um = v[1], .fringe_af_um = v[2] });
    }
    if (!p.is("width")) return p.failTok(p.peek(), "pex_pattern {s}: expected width, spacing or over, found {s}", .{ layer, try p.found(p.peek()) });
    const v = try values(p, &.{ "width", "area_cap", "fringe_cap", "corner" }, &.{ .length, .cap_per_area, .cap_per_length, .capacitance });
    if (!(v[0] > 0.0)) return p.failTok(at, "pex_pattern {s}: a width is positive", .{layer});
    for (t.layer.items) |row| if (eql(row.layer, layer)) return p.failTok(at, "pex_pattern {s} width is stated twice", .{layer});
    try t.layer.append(p.arena, .{ .layer = layer, .width_nm = v[0], .area_af_um2 = v[1], .fringe_af_um = v[2], .corner_af = v[3] });
}

/// `pex_field nets "<net>" ..`, `pex_field layers [<layer>, ..]` or
/// `pex_field uncovered`: each form any number of times, the field solve
/// takes the union (P04).
pub fn pexField(p: *Parser) PErr!void {
    const word = try p.ident("nets, layers or uncovered");
    const f = &p.out.pex_models.field;
    if (eql(word.name, "uncovered")) {
        if (!p.lineEnd()) return p.failTok(p.peek(), "pex_field uncovered takes nothing after it", .{});
        f.uncovered = true;
        return;
    }
    if (eql(word.name, "layers")) {
        const layers = try p.layerList();
        if (layers.len == 0) return p.fail(word.span, "pex_field layers names one or more layers", .{});
        return f.layers.appendSlice(p.arena, layers);
    }
    if (!eql(word.name, "nets")) return p.fail(word.span, "unknown pex_field form `{s}`; expected nets, layers or uncovered", .{word.name});
    const was = f.nets.items.len;
    while (p.peek().tok == .str) {
        const t = p.peek();
        const name = try p.quoted("a net name in quotes");
        if (name.len == 0) return p.failTok(t, "a net name is not empty", .{});
        try f.nets.append(p.arena, name);
    }
    if (f.nets.items.len == was) return p.fail(word.span, "pex_field nets names one or more nets in quotes", .{});
}

// ---- private ----

/// One value per key, every key required and once, each zero or more and
/// finite but a `corner*`, which is signed; `keys[i]` in `dims[i]`'s unit.
fn values(p: *Parser, keys: []const []const u8, dims: []const kinds.Dim) PErr![max_keys]f64 {
    assert(keys.len == dims.len and keys.len <= max_keys);
    const Reader = struct {
        dims: []const kinds.Dim,
        row: [max_keys]?f64 = @splat(null),
        pub fn read(r: *@This(), q: *Parser, at: usize, key: []const u8) PErr!bool {
            const v = try q.value();
            const number = (try convert.quantity(q, v, r.dims[at], key)).toF64();
            const signed = std.mem.startsWith(u8, key, "corner");
            if (!(std.math.isFinite(number) and (signed or number >= 0.0))) return q.fail(v.span(), "pex_pattern {s} must be {s}", .{ key, if (signed) "finite" else "zero or more, and finite" });
            defer r.row[at] = number;
            return r.row[at] == null;
        }
    };
    const start = p.peek();
    var r: Reader = .{ .dims = dims };
    const list = try std.mem.join(p.scratch, ", ", keys);
    try p.keyed("pex_pattern", keys, "a pex_pattern key", list, &r);
    var out: [max_keys]f64 = @splat(0.0);
    for (keys, 0..) |key, i| out[i] = r.row[i] orelse return p.failTok(start, "pex_pattern states no {s}", .{key});
    return out;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
