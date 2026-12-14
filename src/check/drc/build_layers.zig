//! The deck builders of the multi-layer kinds that need more than a line:
//! density windows and bands, enclosures with wire bands, and the via and
//! cut kinds (`density`, `global_density`, `density_balance`,
//! `cover_density`, `via_redundancy`, `cut_area_change`, `min_enclosure`,
//! `asymmetric_enclosure`, `minimum_cut`, `via_stack`, `metal_width_via`,
//! `cut_spacing`, `cut_class_spacing`, `cut_orthogonal_spacing`,
//! `keep_out_zone`). In: one row's
//! `Ctx`. Out: its `Rule`, side tables filed into the set. Ported from the
//! matching arms of crates/check/src/drc/ruleset.rs `RuleSet::from_deck`.
//!
//! Contents:
//! - `pub fn density(c: Ctx) Error!Rule`, `globalDensity`, `densityBalance`, `coverDensity`,
//!   `viaRedundancy`, `cutAreaChange`, `minimumCut`, `viaStack`, `metalWidthVia`, `cutSpacing`,
//!   `cutClassSpacing`, `cutOrthogonalSpacing`, `keepOutZone`, `asymmetricEnclosure`
//! - `pub fn enclosure(r: Reader, param: []const u8) Error!Enclosure`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const build_spacing = @import("build_spacing.zig");
const rows = @import("rows.zig");
const Rule = rows.Rule;
const params = @import("params.zig");
const Error = params.Error;
const Reader = params.Reader;
const Ctx = @import("compile.zig").Ctx;
const tables = @import("tables.zig");

pub fn density(c: Ctx) Error!Rule {
    const r = c.r;
    const l = try r.bounded();
    const window = try r.length("window");
    const step = try r.length("step");
    return .{ .density = .{ .layer = l.layer, .boundary = l.other, .window = window, .step = step, .limit = try r.ratio("limit"), .sense = try r.sense() } };
}

pub fn globalDensity(c: Ctx) Error!Rule {
    const r = c.r;
    const l = try r.bounded();
    return .{ .global_density = .{ .layer = l.layer, .boundary = l.other, .limit = try r.ratio("limit"), .sense = try r.sense() } };
}

pub fn densityBalance(c: Ctx) Error!Rule {
    const r = c.r;
    const boundary = try thirdLayer(r);
    return .{ .density_balance = .{
        .a = r.layer(0),
        .b = r.layer(1),
        .boundary = boundary,
        .window = try r.length("window"),
        .step = try r.length("step"),
        .limit = try r.ratio("limit"),
    } };
}

pub fn coverDensity(c: Ctx) Error!Rule {
    const r = c.r;
    const boundary = try thirdLayer(r);
    const bands: tables.CoverBands = .{ .cover = try r.list(.ratio, "cover"), .density = try r.list(.ratio, "density"), .inclusive = try r.flag("inclusive") };
    if (!bands.isValid()) return r.badTable();
    const index = try c.rs.addCoverBands(c.gpa, bands);
    return .{ .cover_density = .{
        .layer = r.layer(0),
        .cover = r.layer(1),
        .boundary = boundary,
        .window = try r.length("window"),
        .step = try r.length("step"),
        .bands = index,
    } };
}

pub fn viaRedundancy(c: Ctx) Error!Rule {
    const r = c.r;
    try r.layerCount(3);
    return .{ .via_redundancy = .{
        .cut = r.layer(0),
        .lower = r.layer(1),
        .upper = r.layer(2),
        .pitch = try r.length("pitch"),
        .space = try r.atLeastZero("space"),
        .limit = try r.ratio("limit"),
    } };
}

pub fn cutAreaChange(c: Ctx) Error!Rule {
    const r = c.r;
    try r.layerCount(4);
    const bands: tables.CutAreaBands = .{ .cuts = try r.list(.count, "cuts"), .change = try r.list(.area, "change") };
    if (!bands.isValid()) return r.badTable();
    const index = try c.rs.addCutAreaBands(c.gpa, bands);
    return .{ .cut_area_change = .{ .pre = r.layer(0), .post = r.layer(1), .lower = r.layer(2), .upper = r.layer(3), .bands = index } };
}

/// `min_enclosure` and `asymmetric_enclosure`: two layers, the limit under
/// `param`, and the wire band.
pub fn enclosure(r: Reader, param: []const u8) Error!rows.Enclosure {
    const l = try r.two();
    return .{ .outer = l[0], .inner = l[1], .limit = try r.length(param), .wire = try r.wire() };
}

/// `asymmetric_enclosure`: the limit under `min_one_side`, or (`any`)
/// overhang pairs of which a cut meets one, each `a x b` normalized to
/// `a <= b` with `b` positive, filed in deck order (a shortfall tie goes to
/// the first) in `RuleSet.classes`.
pub fn asymmetricEnclosure(c: Ctx) Error!Rule {
    const r = c.r;
    if (!r.stated("any_short")) return .{ .asymmetric_enclosure = try enclosure(r, "min_one_side") };
    const l = try r.two();
    const short = try r.list(.length, "any_short");
    const long = try r.list(.length, "any_long");
    if (short.len != long.len or short.len == 0) return r.badTable();
    const pairs = try r.scratch.alloc([2]Dbu, short.len);
    for (pairs, short, long) |*k, a, b| {
        k.* = .{ @min(a, b), @max(a, b) };
        if (k[0] < 0) return r.nonPositive(k[0]);
        if (k[1] <= 0) return r.nonPositive(k[1]);
    }
    var least = pairs[0][1];
    for (pairs) |k| least = @min(least, k[1]);
    return .{ .asymmetric_enclosure = .{ .outer = l[0], .inner = l[1], .limit = least, .wire = try r.wire(), .any = try c.rs.classes.push(c.gpa, pairs) } };
}

pub fn minimumCut(c: Ctx) Error!Rule {
    const r = c.r;
    try r.layerCount(3);
    if (r.stated("area")) return r.fail(error.UndefinedCondition, "area");
    if (try r.optFlag("same_metal_overlap")) return r.fail(error.UndefinedCondition, "same_metal_overlap");
    if (try r.optFlag("fully_enclosed")) return r.fail(error.UndefinedCondition, "fully_enclosed");
    const width = try r.length("width");
    const within = try r.optLength("within");
    const min_count = try r.count("min_count", std.math.maxInt(u16));
    const thin: ?rows.Pair = if (r.stated("length")) .{ try r.length("length"), try r.length("distance") } else null;
    return .{ .minimum_cut = .{
        .cut = r.layer(0),
        .wide = r.layer(1),
        .other = r.layer(2),
        .width = width,
        .thin = thin,
        .within = within,
        .min_count = @intCast(min_count),
    } };
}

pub fn viaStack(c: Ctx) Error!Rule {
    const r = c.r;
    if (r.spec.layer_len < 2) return wrongCount(r, 2);
    const max_height = try r.count("max_height", std.math.maxInt(u16));
    const single = try r.optFlag("single");
    // Metals alternate with the cuts, a metal at each end.
    if (single and (r.spec.layer_len < 5 or r.spec.layer_len % 2 == 0)) return wrongCount(r, 5);
    const index = try c.rs.stacks.push(c.gpa, r.table.layersOf(r.spec));
    return .{ .via_stack = .{ .stack = index, .single = single, .max_height = @intCast(max_height) } };
}

pub fn metalWidthVia(c: Ctx) Error!Rule {
    const r = c.r;
    try r.layerCount(3);
    return .{ .metal_width_via = .{
        .cut = r.layer(0),
        .below = r.layer(1),
        .above = r.layer(2),
        .below_band = try band(r, "below_min", "below_max"),
        .above_band = try band(r, "above_min", "above_max"),
        .width = try r.length("cut_width"),
        .height = try r.length("cut_height"),
    } };
}

pub fn cutSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const center = try r.flag("center");
    // No `adjacent` holds every cut.
    var adjacent: u16 = 0;
    var within: Dbu = 0;
    // `EXCEPTSAMEPGNET` names the layer of the power and ground cuts.
    var except_pg: ?LayerId = null;
    // LEF58_SPACING ... ADJACENTCUTS n EXACTALIGNED k: no public text
    // defines it (D25).
    if (r.stated("exact_aligned")) return r.fail(error.UndefinedCondition, "exact_aligned");
    if (r.stated("adjacent")) {
        adjacent = @intCast(try r.count("adjacent", std.math.maxInt(u16)));
        within = try r.length("within");
        if (r.stated("except_pg")) {
            except_pg = try r.typed(.layer, "except_pg");
            try build_spacing.fileNetSources(c, except_pg.?);
        }
    }
    return .{ .cut_spacing = .{ .layer = layer, .center = center, .adjacent = adjacent, .within = within, .limit = try r.length("limit"), .except_pg = except_pg } };
}

/// `cut_class_space(L[, other]; ...)`: the class table and its options
/// (kinds.zig `cut_class_table`). Mask colours are not read, so
/// `same_mask` stated true is refused by name.
pub fn cutClassSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const two_layers = r.spec.layer_len == 2;
    const layer: LayerId, const other: ?LayerId = if (two_layers) .{ r.layer(0), r.layer(1) } else .{ try r.one(), null };
    if (try r.optFlag("same_mask")) return r.fail(error.NeedsMasks, "same_mask");
    var t: tables.CutClassTable = .{
        .short = try r.list(.length, "class_short"),
        .long = try r.list(.length, "class_long"),
        .space = try r.list(.length, "space"),
        .prl_space = try r.list(.length, "prl_space"),
        .exact = try build_spacing.optLengths(r, "exact_aligned"),
    };
    const center = try r.list(.count, "center_pairs");
    const center_edge = try r.list(.count, "center_edge_pairs");
    if (center.len + center_edge.len > 0) {
        const n = t.short.len;
        const measure = try r.scratch.alloc(tables.CutMeasure, n * n);
        @memset(measure, .edge);
        for ([2][]const u32{ center, center_edge }, [2]tables.CutMeasure{ .center, .center_and_edge }) |pairs, how| {
            if (pairs.len % 2 != 0) return r.badTable();
            for (0..pairs.len / 2) |k| {
                const i = pairs[2 * k];
                const j = pairs[2 * k + 1];
                if (i >= n or j >= n) return r.badTable();
                // On one layer a pair is unordered: both cells.
                const cells = [2][2]u32{ .{ i, j }, .{ j, i } };
                for (cells[0..if (two_layers) 1 else 2]) |cell| {
                    const at = &measure[cell[0] * n + cell[1]];
                    if (at.* != .edge and at.* != how) return r.badTable();
                    at.* = how;
                }
            }
        }
        t.measure = measure;
    }
    if (!t.isValid(two_layers)) return r.badTable();
    const nets: rows.Relation = if (r.stated("same_net")) (if (try r.flag("same_net")) .same else .different) else .any;
    if (nets != .any) {
        // A drawn cut is on no net: it takes the net of `net_metal` under it.
        const via: ?LayerId = if (r.stated("net_metal")) try r.typed(.layer, "net_metal") else null;
        for ([2]?LayerId{ layer, other }) |maybe| if (maybe) |cut| {
            if (via) |metal| try netsFrom(c, cut, metal) else try build_spacing.fileNetSources(c, cut);
        };
    }
    if (r.stated("same_metal") and r.stated("except_same_metal")) return r.badTable();
    const metal: rows.Relation = if (r.stated("same_metal")) .same else if (r.stated("except_same_metal")) .different else .any;
    const metal_layer: ?LayerId = switch (metal) {
        .any => null,
        .same => try r.typed(.layer, "same_metal"),
        .different => try r.typed(.layer, "except_same_metal"),
    };
    const exact_axis: rows.Along = if (r.stated("exact_axis")) (if (try r.count("exact_axis", 1) == 0) .horizontal else .vertical) else .both;
    return .{ .cut_class_spacing = .{
        .layer = layer,
        .other = other,
        .table = try c.rs.addCutClassTable(c.gpa, t),
        .prl = if (r.stated("prl")) try r.atLeastZero("prl") else 0,
        .nets = nets,
        .metal = metal,
        .metal_layer = metal_layer,
        .exact_axis = exact_axis,
        .no_stack = try r.optFlag("no_stack"),
    } };
}

/// `orthogonal_space(L; within: [..], space: [..])`: one to four rows.
pub fn cutOrthogonalSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const within = try r.list(.length, "within");
    const space = try r.list(.length, "space");
    if (within.len == 0 or within.len > 4 or space.len != within.len) return r.badTable();
    var table: [4]?rows.Pair = @splat(null);
    for (within, space, 0..) |w, s, k| table[k] = .{ w, s };
    return .{ .cut_orthogonal_spacing = .{ .layer = layer, .rows = table } };
}

/// `keep_out_zone(L; class, to, ...)`: the `ENDEXTENSION`/`SIDEEXTENSION`
/// zones or, with `extension_side`, the one `EXTENSION` zone. Refused by
/// name: `same_mask` (no mask colours are read), a non-zero `spiral` and
/// `except_exact_aligned` (LEF58 `SPIRALEXTENSION`, `EXCEPTEXACTALIGNED`:
/// no public text defines them, and OpenROAD skips or ignores them), and a
/// square `class` whose zones grow differently along and across (a square
/// has no long axis to grow along).
pub fn keepOutZone(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    if (try r.optFlag("same_mask")) return r.fail(error.NeedsMasks, "same_mask");
    if (r.stated("except_exact_aligned")) return r.fail(error.UndefinedCondition, "except_exact_aligned");
    if (r.stated("spiral") and try r.atLeastZero("spiral") != 0) return r.fail(error.UndefinedCondition, "spiral");
    // A class is a size either way round: shorter side first.
    const class = sorted(try r.length("short"), try r.length("long"));
    const to: ?rows.Pair = if (r.stated("to_short")) sorted(try r.length("to_short"), try r.length("to_long")) else null;
    const one_zone = r.stated("extension_side");
    const side: rows.Pair = if (one_zone) .{ try r.atLeastZero("extension_side"), try r.atLeastZero("extension_forward") } else .{ try r.atLeastZero("side_side"), try r.atLeastZero("side_forward") };
    const end: ?rows.Pair = if (one_zone) null else .{ try r.atLeastZero("end_side"), try r.atLeastZero("end_forward") };
    const both = end orelse side;
    if (class[0] == class[1] and (side[0] != side[1] or both[0] != both[1])) return r.fail(error.UndefinedCondition, "class");
    return .{ .keep_out_zone = .{ .layer = layer, .class = class, .to = to, .end = end, .side = side } };
}

// ---- private ----

/// Files `metal` as the layer `cut`'s rows take their nets from, unless
/// `cut` already has sources (the first rule to file them wins).
fn netsFrom(c: Ctx, cut: LayerId, metal: LayerId) Error!void {
    std.debug.assert(cut != metal);
    if (std.mem.indexOfScalar(LayerId, c.rs.net_source_layer.items, cut) != null) return;
    try c.rs.net_source_layer.append(c.gpa, cut);
    _ = try c.rs.net_source_drawn.push(c.gpa, &.{metal});
    std.debug.assert(c.rs.netSources(cut).len == 1);
}

/// Two layers, then an optional third.
fn thirdLayer(r: Reader) Error!?LayerId {
    if (r.spec.layer_len == 2) return null;
    try r.layerCount(3);
    return r.layer(2);
}

fn wrongCount(r: Reader, expected: u32) Error {
    r.diag.* = .{ .rule = r.spec.id, .kind = r.spec.kind, .expected = expected, .found = r.spec.layer_len };
    return error.WrongLayerCount;
}

/// A `metal_width_via` band `[lo, hi]`: from `lo` up to `hi + 1`.
fn band(r: Reader, lo_name: []const u8, hi_name: []const u8) Error!rows.WireBand {
    const lo = try r.length(lo_name);
    const hi = try r.length(hi_name);
    if (lo > hi) return r.nonPositive(hi - lo);
    return .{ .from = lo, .below = hi + 1 };
}

fn sorted(a: Dbu, b: Dbu) rows.Pair {
    return .{ @min(a, b), @max(a, b) };
}
