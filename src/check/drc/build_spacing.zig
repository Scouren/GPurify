//! The deck builders of the spacing, facing and patterning kinds that need
//! more than a line (`anchored_patterning`, `sadp`, `net_spacing`, the
//! spacing, tip, two-width and span tables, `forbidden_spacing`,
//! `eol_within_spacing`, `eol_keep_out`, `eol_extension_spacing`,
//! `influence_spacing`, `corner_spacing`, `on_track`, `cut_mask`). In: one
//! row's `Ctx`. Out: its `Rule`, side tables filed into the set. Ported from
//! the matching arms of crates/check/src/drc/ruleset.rs `RuleSet::from_deck`.
//!
//! Contents:
//! - `pub fn anchoredPatterning(c: Ctx) Error!Rule`, `sadp`, `netSpacing`, `spacingTable`,
//!   `tipSpacingTable`, `twoWidthSpacingTable`, `spanLength`, `forbiddenSpacing`,
//!   `eolWithinSpacing`, `eolKeepOut`, `eolExtensionSpacing`, `influenceSpacing`, `cornerSpacing`, `onTrack`,
//!   `cutMask`
//! - `pub fn fileNetSources(c: Ctx, read: LayerId) Error!void`, `pub fn optLengths(r: Reader, param: []const u8) Error![]?Dbu`

const std = @import("std");
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const rows = @import("rows.zig");
const Rule = rows.Rule;
const params = @import("params.zig");
const Error = params.Error;
const Reader = params.Reader;
const Ctx = @import("compile.zig").Ctx;

pub fn anchoredPatterning(c: Ctx) Error!Rule {
    const r = c.r;
    const all = r.table.layersOf(r.spec);
    const colors = try r.count("colors", std.math.maxInt(u8));
    const most = @min(colors, 4);
    if (all.len < 2 or all.len > 1 + most) {
        r.diag.* = .{ .rule = r.spec.id, .kind = r.spec.kind, .expected = 1 + most, .found = r.spec.layer_len };
        return error.WrongLayerCount;
    }
    var anchors: [4]?LayerId = @splat(null);
    for (all[1..], 0..) |a, i| anchors[i] = a;
    return .{ .anchored_patterning = .{ .layer = all[0], .anchors = anchors, .colors = @intCast(colors), .color_spacing = try r.length("color_spacing") } };
}

pub fn sadp(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const different = try r.length("different");
    const same = try r.length("same");
    const width = try r.optLength("track_width");
    const space = try r.optLength("track_space");
    if (width == null and space != null) return r.fail(error.MissingParam, "track_width");
    if (width != null and space == null) return r.fail(error.MissingParam, "track_space");
    return .{ .sadp = .{ .layer = layer, .different = different, .same = same, .track = if (width) |w| .{ w, space.? } else null } };
}

/// `cut_width`, `cut_length`, `cut_tip`, `cut_side` or `cut_corner`
/// (D42): the deck row fixes the lines' direction and the one measure it
/// holds, as a flag named for it; `maximum` only on a length.
pub fn cutMask(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    var measure: ?rows.CutMeasure = null;
    inline for (comptime std.enums.values(rows.CutMeasure)) |m| if (try r.optFlag(@tagName(m))) {
        if (measure != null) return r.fail(error.WrongParamType, @tagName(m));
        measure = m;
    };
    const held = measure orelse return r.fail(error.MissingParam, "width");
    const maximum = try r.optFlag("maximum");
    if (maximum and held != .length) return r.fail(error.WrongParamType, "maximum");
    return .{ .cut_mask = .{ .layer = layer, .vertical = try r.flag("vertical"), .measure = held, .limit = try r.length("limit"), .maximum = maximum } };
}

/// Files, per derived layer read, its net sources: a shape of it on no net
/// of its own takes the net of the source shapes it overlaps
/// (`fileNetSources`).
pub fn netSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const l = try r.bounded();
    const same_net = try r.flag("same_net");
    // Across two layers one net's shapes overlap where a cut joins them:
    // only different nets are spaced.
    if (same_net and l.other != null) return r.fail(error.WrongParamType, "same_net");
    for ([2]?LayerId{ l.layer, l.other }) |maybe| if (maybe) |read| try fileNetSources(c, read);
    return .{ .net_spacing = .{ .layer = l.layer, .other = l.other, .same_net = same_net, .limit = try r.length("limit") } };
}

/// Filed unchecked: `validate` refuses a table that is not complete and
/// monotone.
pub fn spacingTable(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const index = try c.rs.addSpacingTable(c.gpa, .{ .prl = try r.list(.length, "prl"), .width = try r.list(.length, "width"), .space = try r.list(.length, "space") });
    return .{ .spacing_table = .{ .layer = layer, .table = index } };
}

pub fn tipSpacingTable(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const t: @import("tables.zig").ClassTable = .{ .class = try r.list(.length, "length"), .prl = &.{}, .space = try r.list(.length, "space") };
    if (!t.isValidTips()) return r.badTable();
    return .{ .tip_spacing_table = .{ .layer = layer, .table = try c.rs.addClassTable(c.gpa, t) } };
}

pub fn twoWidthSpacingTable(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    try refuseMasks(r, "same_mask");
    const t: @import("tables.zig").ClassTable = .{ .class = try r.list(.length, "width"), .prl = try optLengths(r, "prl"), .space = try r.list(.length, "space") };
    if (!t.isValidTwoWidths()) return r.badTable();
    return .{ .two_width_spacing_table = .{ .layer = layer, .table = try c.rs.addClassTable(c.gpa, t) } };
}

pub fn spanLength(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const t: @import("tables.zig").SpanTable = .{
        .x = try r.list(.length, "x_spans"),
        .y = try r.list(.length, "y_spans"),
        .x_except = try r.optLength("x_except"),
        .y_except = try r.optLength("y_except"),
    };
    if (!t.isValid()) return r.badTable();
    return .{ .span_length = .{ .layer = layer, .table = try c.rs.addSpanTable(c.gpa, t) } };
}

pub fn forbiddenSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const min = try r.length("min");
    const max = try r.length("max");
    const prl = try r.atLeastZero("prl");
    if (min > max) return r.badTable();
    const span: ?rows.SpanPair = if (try r.optLength("min_span")) |lo| .{
        .min = lo,
        .min_exact = try r.flag("min_span_exact"),
        .max = try r.length("max_span"),
        .max_exact = try r.flag("max_span_exact"),
    } else null;
    if (span) |sp| if (sp.min <= 0 or sp.max <= 0) return r.badTable();
    const along: rows.Along = if (r.stated("along")) switch (try r.count("along", 1)) {
        0 => .horizontal,
        else => .vertical,
    } else .both;
    return .{ .forbidden_spacing = .{ .layer = layer, .min = min, .max = max, .prl = prl, .span = span, .along = along } };
}

pub fn eolWithinSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    try refuseMasks(r, "same_mask");
    // LEF58 `PARALLELSAMEMASK`: no public text defines it (D37, DRC-102).
    if (try r.optFlag("parallel_same_mask")) return r.fail(error.UndefinedCondition, "parallel_same_mask");
    const eol_width = try r.length("eol_width");
    const within = try r.atLeastZero("eol_within");
    const parallel: ?rows.EolParallel = if (r.stated("par_space")) .{
        .space = try r.length("par_space"),
        .within = try r.atLeastZero("par_within"),
        .two_edges = try r.flag("two_edges"),
    } else null;
    const end_to_end = try r.optLength("end_to_end");
    var lef58: rows.Eol58 = .none;
    if (r.stated("side_length")) lef58.side_length = .{
        .length = try r.length("side_length"),
        .maximum = try r.flag("side_length_maximum"),
        .two_sides = try r.flag("side_length_two_sides"),
    };
    if (r.stated("end_prl_space")) lef58.end_prl = .{ try r.length("end_prl_space"), try r.length("end_prl") };
    if (r.stated("wrong_dir_space")) lef58.wrong_dir = .{ .space = try r.length("wrong_dir_space"), .horizontal = try r.flag("wrong_dir_horizontal") };
    lef58.extension = try r.optLength("eol_extension");
    if (r.optional("enclose_cut_layer")) |v| {
        if (v != .layer) return r.fail(error.WrongParamType, "enclose_cut_layer");
        lef58.enclose_cut = .{
            .cut = v.layer,
            .within = try r.length("enclose_cut_within"),
            .space = try r.length("enclose_cut_space"),
            .all = try r.flag("enclose_cut_all"),
        };
    }
    const limit = try r.length("limit");
    lef58.opposite_width = try r.optLength("opposite_width");
    lef58.subtract_eol_width = if (r.optional("par_subtract_eol_width")) |v| v == .flag and v.flag else false;
    lef58.parallel_min_length = try r.optLength("par_min_length");
    return .{ .eol_within_spacing = .{ .layer = layer, .eol_width = eol_width, .within = within, .parallel = parallel, .end_to_end = end_to_end, .limit = limit, .lef58 = lef58 } };
}

pub fn eolKeepOut(c: Ctx) Error!Rule {
    const r = c.r;
    return .{ .eol_keep_out = .{
        .layer = try r.one(),
        .eol_width = try r.length("eol_width"),
        .backward = try r.atLeastZero("backward"),
        .side = try r.atLeastZero("side"),
        .forward = try r.length("forward"),
        .except_within = if (r.stated("within_low")) .{ try r.atLeastZero("within_low"), try r.length("within_high") } else null,
        .corner_only = if (r.optional("corner_only")) |v| v == .flag and v.flag else false,
    } };
}

pub fn eolExtensionSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const widths = try r.list(.length, "eol_width");
    const extensions = try r.list(.length, "extension");
    const end_to_end = try optLengths(r, "end_to_end");
    if (widths.len > 3 or extensions.len != widths.len or end_to_end.len != widths.len) return r.badTable();
    var table: [3]?rows.EolExtension = @splat(null);
    for (widths, extensions, end_to_end, 0..) |w, e, t, i| table[i] = .{ .eol_width = w, .extension = e, .end_to_end = t };
    const side_length: ?rows.SideLengthTwo = if (r.stated("side_length")) .{
        .length = try r.length("side_length"),
        .two_sides = try r.flag("side_length_two_sides"),
    } else null;
    return .{ .eol_extension_spacing = .{ .layer = layer, .rows = table, .side_length = side_length, .limit = try r.length("limit") } };
}

pub fn influenceSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    const widths = try r.list(.length, "width");
    const within = try r.list(.length, "within");
    const space = try r.list(.length, "space");
    if (widths.len > 4 or within.len != widths.len or space.len != widths.len) return r.badTable();
    for (widths[0..widths.len -| 1], widths[@min(1, widths.len)..]) |a, b| if (!(a < b)) return r.badTable();
    var table: [4]?rows.InfluenceRow = @splat(null);
    for (widths, within, space, 0..) |w, d, s, i| table[i] = .{ .width = w, .within = d, .space = s };
    return .{ .influence_spacing = .{ .layer = layer, .rows = table } };
}

/// `corner_space(L; corner: .., width: [..], space: [..], ..)`: one to
/// four rows, widths rising; `space_y` `none` repeats `space`. SAMEMASK
/// stated true is refused by name.
pub fn cornerSpacing(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    try refuseMasks(r, "same_mask");
    const widths = try r.list(.length, "width");
    const xs = try r.list(.length, "space");
    const ys = if (r.stated("space_y")) try r.list(.length, "space_y") else xs;
    if (widths.len > 4 or xs.len != widths.len or ys.len != widths.len) return r.badTable();
    var table: [4]?rows.CornerRow = @splat(null);
    for (widths, xs, ys, 0..) |w, x, y, i| table[i] = .{ .width = w, .x = x, .y = y };
    const except_same: rows.ExceptSame = if (r.stated("except_same")) switch (try r.count("except_same", 1)) {
        0 => .net,
        else => .metal,
    } else .none;
    return .{ .corner_spacing = .{
        .layer = layer,
        .concave = try r.count("corner", 1) == 1,
        .corner_to_corner = try r.flag("corner_to_corner"),
        .except_eol = try r.optLength("except_eol"),
        .min_length = try r.optLength("min_length"),
        .except_same = except_same,
        .rows = table,
    } };
}

/// `on_track`: the lattice; `check_mask: true` (`CHECKMASK`) needs mask
/// colours and is refused by name.
pub fn onTrack(c: Ctx) Error!Rule {
    const r = c.r;
    const layer = try r.one();
    try refuseMasks(r, "check_mask");
    const count: ?u32 = if (r.stated("count")) try r.count("count", std.math.maxInt(u32)) else null;
    return .{ .on_track = .{ .layer = layer, .vertical = try r.flag("vertical"), .pitch = try r.length("pitch"), .offset = try r.length("offset"), .count = count } };
}

/// Files a derived layer `read`'s net sources (`RuleSet.netSources`), once
/// per layer: the conductors it is computed from and, down every other
/// operand, the drawn layers. A shape of it on no net of its own takes the
/// net of the source shapes it overlaps. A layer picked out of a conductor
/// by another layer reads the conductor alone: the other lies over the shape
/// without being on its net. A drawn layer or a conductor needs none.
pub fn fileNetSources(c: Ctx, read: LayerId) Error!void {
    if (!c.layers.isDerived(read) or isConductor(c, read)) return;
    if (std.mem.indexOfScalar(LayerId, c.rs.net_source_layer.items, read) != null) return;
    var drawn: std.ArrayList(LayerId) = .empty;
    var todo: std.ArrayList(LayerId) = .empty;
    try todo.append(c.r.scratch, pickedConductor(c, read) orelse read);
    while (todo.pop()) |next| {
        if (c.layers.isDerived(next) and !isConductor(c, next)) {
            try todo.appendSlice(c.r.scratch, c.layers.operands(next));
        } else if (std.mem.indexOfScalar(LayerId, drawn.items, next) == null) {
            try drawn.append(c.r.scratch, next);
        }
    }
    std.mem.sortUnstable(LayerId, drawn.items, {}, lessLayer);
    try c.rs.net_source_layer.append(c.gpa, read);
    _ = try c.rs.net_source_drawn.push(c.gpa, drawn.items);
}

/// A list of lengths where `none` (the flag false) leaves an entry empty.
pub fn optLengths(r: Reader, param: []const u8) Error![]?Dbu {
    var out: std.ArrayList(?Dbu) = .empty;
    const name = r.strings.get(param) orelse return out.items;
    for (r.table.paramsOf(r.spec)) |p| {
        if (p.name != name) continue;
        const v: ?Dbu = switch (p.value) {
            .length => |l| l,
            .flag => |set| if (set) return r.fail(error.WrongParamType, param) else null,
            .ratio, .count, .area, .layer, .model => return r.fail(error.WrongParamType, param),
        };
        try out.append(r.scratch, v);
    }
    return out.items;
}

// ---- private ----

/// A same-mask condition stated true (LEF `SAMEMASK`, `PARALLELSAMEMASK`)
/// needs mask colours, which these kinds do not read: the row is refused
/// by the parameter's name, never read as if the condition were absent.
fn refuseMasks(r: Reader, param: []const u8) Error!void {
    std.debug.assert(param.len > 0);
    if (try r.optFlag(param)) return r.fail(error.NeedsMasks, param);
}

fn isConductor(c: Ctx, layer: LayerId) bool {
    return std.mem.indexOfScalar(LayerId, c.conductors, layer) != null;
}

/// The conductor `layer`'s shapes are picked or cut out of, if they are.
fn pickedConductor(c: Ctx, layer: LayerId) ?LayerId {
    var at = layer;
    while (!isConductor(c, at)) : (at = c.layers.operands(at)[0]) switch (c.layers.op(at) orelse return null) {
        .not, .interacting, .touching, .inside, .outside, .overlapping, .covering => {},
        else => return null,
    };
    return at;
}

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
