//! The parameters several kind rows share and the constructors every row
//! is written with (`p`, `opt`, `omitted`, `drc`, `erc`, `over` and the
//! enclosure shorthands). In: nothing (comptime values). Out: the names the
//! row files (drc.zig, edge.zig, erc.zig) read.
//!
//! Contents:
//! - the shared parameters: `width_table`, `same_mask`, `parallel_same_mask`, `oxide`, `limit`,
//!   `area`, `area_except`, `density`, `density_edge`, `density_limit`, `count`, `dfm_checks`, `defect`, `step_corners`,
//!   `esd_values`, `channels`, `voltage_space`, `em_narrow`, `em_density`, `em_ac`, `esd_path`,
//!   `wire_width`, `wire_below`, `wire`, `except_extra`, `except_extra_below`, `only_extra`,
//!   `only_extra_below`, `length`, `length_below`, `short`, `short_below`, `qualified`,
//!   `enclosure_any`, `enclosure_any_extra`, `adjacent`, `cut_class_table`,
//!   `min_cuts_refused`, `keep_out_refused`, `eol_parallel`, `eol_side_length`,
//!   `forbidden_span`, `on_track`, `eol_min_length`, `eol_parallel_more`, `eol_end_prl`,
//!   `eol_wrong_dir`, `eol_enclose_cut`, `cmp_model`
//! - `pub fn p`, `opt`, `omitted`, `drc`, `erc`, `over`, `everySide`, `oppositeQualified`, `opposite`

const root = @import("../kinds.zig");
const Param = root.Param;
const Kind = root.Kind;
const Cmp = root.Cmp;
const Fixed = root.Fixed;
const Dim = root.Dim;

/// LEF `SAMEMASK` and `LEF58_SPACING ENDOFLINE ... PARALLELSAMEMASK`:
/// conditions on mask colours, which the spacing-table and end-of-line kinds
/// do not read. Omittable; stated `true`, the row is refused by name at load.
pub const same_mask: Param = .{ .name = "same_mask", .engine = "same_mask", .dim = .bool, .none = true, .omit = true };
pub const parallel_same_mask: Param = .{ .name = "parallel_same_mask", .engine = "parallel_same_mask", .dim = .bool, .none = true, .omit = true };
/// `width_table`'s parameters: the `allowed` or the `excluded` widths
/// (exactly one list), and `open_last`, read only with `allowed`.
pub const width_table = [3]Param{ omitted("allowed", "width", .length_list), omitted("excluded", "excluded", .length_list), omitted("open_last", "open_last", .bool) };

/// An antenna row's gate oxide model (LEF `ANTENNAMODEL`): which of a
/// pin's per-model gate areas and ratios the row counts; left out, OXIDE1.
pub const oxide: Param = .{ .name = "oxide", .engine = "oxide", .dim = .{ .word = &.{ "oxide1", "oxide2", "oxide3", "oxide4" } }, .none = true, .omit = true };

pub const limit: ?Param = p("", "limit", .length);
pub const area: ?Param = p("", "limit", .area);
/// LEF58_AREA's qualifiers, each omittable: the five exceptions the kind
/// reads, and the three it refuses by name when stated (`mask`,
/// `except_step`, `trim_layer`).
pub const area_except: []const Param = &.{
    omitted("except_min_width", "except_min_width", .length),
    omitted("except_edge_length", "except_edge_length", .length),
    omitted("except_edge_length_max", "except_edge_length_max", .length),
    omitted("except_min_size", "except_min_size", .{ .length_pair_list = "except_min_size_long" }),
    omitted("rect_width", "rect_width", .length),
    omitted("except_rectangle", "except_rectangle", .bool),
    omitted("mask", "mask", .count),
    omitted("except_step", "except_step", .{ .length_pair = "except_step_second" }),
    omitted("trim_layer", "trim_layer", .layer),
};
pub const density: []const Param = &.{ p("window", "window", .length), p("step", "step", .length) };
/// `density`'s own: where the end windows lie at the die's far edge.
pub const density_edge: []const Param = density ++ &[_]Param{omitted("edge", "edge", .{ .word = &.{ "over", "inside" } })};
pub const density_limit: ?Param = p("", "limit", .fraction);
pub const count: ?Param = p("", "limit", .count);
/// The checks a DFM score reads, in the order of the engine's index.
pub const dfm_checks: []const []const u8 = &.{ "space", "width", "enclosure", "notch", "corner" };
pub const defect: []const Param = &.{ p("fault", "fault", .{ .word = &.{ "shorts", "opens" } }), p("per", "per", .{ .word = &.{ "design", "net" } }), p("sizes", "sizes", .length_list) };
/// MINSTEP's corner kinds, in the order of the engine's index.
pub const step_corners: []const []const u8 = &.{ "outside", "inside", "step" };
/// `esd_window`'s values, each of which a row may leave out: a row
/// without them is refused when it runs, since no public source states
/// one.
pub const esd_values = [4]Param{ .{ .name = "holding", .engine = "holding", .dim = .voltage_list, .none = true, .omit = true }, .{ .name = "trigger", .engine = "trigger", .dim = .voltage_list, .none = true, .omit = true }, .{ .name = "protected", .engine = "protected", .dim = .models, .none = true, .omit = true }, .{ .name = "failure", .engine = "failure", .dim = .voltage_list, .none = true, .omit = true } };
/// A transistor's polarity: `hot_carrier_stress` and `safe_operating_area`.
pub const channels: []const []const u8 = &.{ "n", "p" };

/// A voltage-dependent spacing table: the step voltages and the spacing from
/// each one up.
pub const voltage_space: []const Param = &.{ p("voltage", "voltage", .voltage_list), p("space", "space", .length_list) };
/// A narrow-line current band: a metal line at most `width` wide may carry
/// `current` (IHP SG13G2 §2.15's IMAX beside JMAX).
pub const em_narrow: []const Param = &.{ p("width", "narrow_width", .length), p("current", "narrow_current", .current) };
/// The current-density limits of `em_current_density`, `em_rms` and `em_peak`.
pub const em_density: []const Param = &.{ p("max_density", "max_density", .current_per_width), p("max_current_per_cut", "max_current_per_cut", .current), opt("narrow", "", .{ .group = em_narrow }) };
/// The AC current-density table of `em_rms` and `em_peak`: LEF's
/// `ACCURRENTDENSITY {PEAK | RMS} FREQUENCY .. WIDTH .. TABLEENTRIES ..`,
/// one row of densities per frequency, one cell per width.
pub const em_ac: []const Param = &.{
    p("frequency", "frequency", .frequency_list),
    p("width", "width", .length_list),
    p("density", "density", .current_per_width_rows),
    p("max_current_per_cut", "max_current_per_cut", .current),
};
/// `esd_path`'s parameters, the same with a source layer or without.
pub const esd_path: []const Param = &.{
    opt("clamps", "clamp", .models),
    p("current", "current", .current),
    p("clamp_resistance", "clamp_resistance", .resistance),
    opt("max_resistance", "max_resistance", .resistance),
    opt("clamp_it2", "clamp_it2", .current_per_width),
    opt("max_density", "max_density", .current_per_width),
    opt("max_current_per_cut", "max_current_per_cut", .current),
    opt("max_voltage", "max_voltage", .voltage),
    opt("min_width", "min_width", .length),
    opt("clamp_voltage", "clamp_voltage", .voltage),
};
/// An enclosure's wire band: the wire widths the rule holds.
pub const wire_width: []const Param = &.{p("width", "wire_width", .length)};
pub const wire_below: []const Param = &.{p("below", "wire_below", .length)};
pub const wire: []const Param = &.{ p("width", "wire_width", .length), p("below", "wire_below", .length) };
/// LEF `ENCLOSURE ... WIDTH minWidth EXCEPTEXTRACUT cutWithin`, the metal on
/// the cuts' far side named: `except_extra_cut:` on the `WIDTH` row, which
/// then holds no cut with a redundant one, and `extra_cut:` on the
/// minimum-width rows written again for the excepted band, which then hold
/// only such cuts (`extra_cut_only`).
pub const except_extra: []const Param = &.{ p("width", "wire_width", .length), p("except_extra_cut", "extra_cut_within", .length), p("other", "extra_cut_other", .layer) };
pub const except_extra_below: []const Param = &.{ p("width", "wire_width", .length), p("below", "wire_below", .length), p("except_extra_cut", "extra_cut_within", .length), p("other", "extra_cut_other", .layer) };
pub const only_extra: []const Param = &.{ p("width", "wire_width", .length), p("extra_cut", "extra_cut_within", .length), p("other", "extra_cut_other", .layer) };
pub const only_extra_below: []const Param = &.{ p("width", "wire_width", .length), p("below", "wire_below", .length), p("extra_cut", "extra_cut_within", .length), p("other", "extra_cut_other", .layer) };
/// LEF `ENCLOSURE ... LENGTH minLength` (`length:`), and the vias whose
/// overhang length falls short of it (`length_below:`), with or without a
/// wire band's `below:`.
pub const length: []const Param = &.{p("length", "length_from", .length)};
pub const length_below: []const Param = &.{ p("length", "length_from", .length), p("below", "wire_below", .length) };
pub const short: []const Param = &.{p("length_below", "length_below", .length)};
pub const short_below: []const Param = &.{ p("length_below", "length_below", .length), p("below", "wire_below", .length) };
/// The enclosure rows beyond the plain wire bands: `(params, fixed flags)`.
pub const qualified = [8]struct { []const Param, []const Fixed }{
    .{ except_extra, &.{.{ "extra_cut_only", false }} },
    .{ except_extra_below, &.{.{ "extra_cut_only", false }} },
    .{ only_extra, &.{.{ "extra_cut_only", true }} },
    .{ only_extra_below, &.{.{ "extra_cut_only", true }} },
    .{ length, &.{} },
    .{ length_below, &.{} },
    .{ short, &.{} },
    .{ short_below, &.{} },
};
/// Overhang pairs a cut meets one of, under an optional wire band.
pub const enclosure_any: []const Param = &.{ p("any", "any_short", .{ .length_pair_list = "any_long" }), omitted("width", "wire_width", .length), omitted("below", "wire_below", .length) };
pub const enclosure_any_extra: []const Param = enclosure_any ++ &[_]Param{ p("extra_cut", "extra_cut_within", .length), p("other", "extra_cut_other", .layer) };
/// `ADJACENTCUTS n WITHIN w [EXCEPTSAMEPGNET]`; LEF58 `EXACTALIGNED k` is
/// refused by name when stated.
pub const adjacent: []const Param = &.{ p("cuts", "adjacent", .count), p("within", "within", .length), omitted("except_same_pg_net", "except_pg", .layer), omitted("exact_aligned", "exact_aligned", .count) };
/// LEF58_SPACINGTABLE's cut-class table, then its options, each
/// omittable: the second values and the run they need (`PRL`), class index
/// pairs measured centre to centre (`CENTERTOCENTER`) or centre and edge
/// (`CENTERANDEDGE`), flattened `[i, j, ..]`, a space per class for exactly
/// aligned cuts and the alignment it reads (`EXACTALIGNEDSPACING
/// [HORIZONTAL | VERTICAL]`), `SAMENET` (`nets`, a cut's net read from
/// `net_metal`), `SAMEMETAL` on a named
/// metal or its exception, and `SAMEMASK`, refused by name.
pub const cut_class_table = [_]Param{ p("short", "class_short", .length_list), p("long", "class_long", .length_list), p("space", "space", .length_rows), omitted("prl_space", "prl_space", .length_rows), omitted("prl", "prl", .length), omitted("center_to_center", "center_pairs", .count_list), omitted("center_and_edge", "center_edge_pairs", .count_list), omitted("exact_aligned", "exact_aligned", .opt_length_list), omitted("exact_axis", "exact_axis", .{ .word = &.{ "horizontal", "vertical" } }), omitted("nets", "same_net", .nets), omitted("net_metal", "net_metal", .layer), omitted("same_metal", "same_metal", .layer), omitted("except_same_metal", "except_same_metal", .layer), same_mask };
/// LEF58_MINIMUMCUT's `AREA area`, `SAMEMETALOVERLAP` and `FULLYENCLOSED`:
/// no public text defines them, so a row stating one is refused by name.
pub const min_cuts_refused = [_]Param{ omitted("area", "area", .area), omitted("same_metal_overlap", "same_metal_overlap", .bool), omitted("fully_enclosed", "fully_enclosed", .bool) };
/// LEF58_KEEPOUTZONE's qualifiers a `keep_out_zone` row refuses by name
/// when stated: `SPIRALEXTENSION` (but 0), `EXCEPTEXACTALIGNED` and
/// `SAMEMASK`.
pub const keep_out_refused = [_]Param{ omitted("spiral", "spiral", .length), omitted("except_exact_aligned", "except_exact_aligned", .length), same_mask };
/// LEF `PARALLELEDGE parSpace WITHIN parWithin [TWOEDGES]`.
pub const eol_parallel: []const Param = &.{ p("space", "par_space", .length), p("within", "par_within", .length), p("two_edges", "two_edges", .bool) };
/// `LEF58_SPACING ENDOFLINE`'s `MINLENGTH [TWOSIDES]` / `MAXLENGTH`.
pub const eol_side_length: []const Param = &.{ p("length", "side_length", .length), p("maximum", "side_length_maximum", .bool), p("two_sides", "side_length_two_sides", .bool) };
/// `LEF58_EOLEXTENSIONSPACING`'s `MINLENGTH minLength [TWOSIDES]`.
/// `forbidden_space`'s wire spans: `MINSPANLENGTH` and `MAXSPANLENGTH`,
/// each exact or a bound.
pub const forbidden_span: []const Param = &.{ p("min", "min_span", .length), p("min_exact", "min_span_exact", .bool), p("max", "max_span", .length), p("max_exact", "max_span_exact", .bool) };
/// `on_track`'s lattice; `check_mask` (`CHECKMASK`) is refused by name.
pub const on_track: []const Param = &.{ p("pitch", "pitch", .length), p("offset", "offset", .length), opt("count", "count", .count), .{ .name = "check_mask", .engine = "check_mask", .dim = .bool, .none = true, .omit = true } };
pub const eol_min_length: []const Param = &.{ p("length", "side_length", .length), p("two_sides", "side_length_two_sides", .bool) };
/// `PARALLELEDGE [SUBTRACTEOLWIDTH] .. [MINLENGTH minLength]`.
pub const eol_parallel_more: []const Param = &.{ p("subtract_eol_width", "par_subtract_eol_width", .bool), opt("min_length", "par_min_length", .length) };
/// `ENDPRLSPACING endPrlSpace PRL endPrl`.
pub const eol_end_prl: []const Param = &.{ p("space", "end_prl_space", .length), p("prl", "end_prl", .length) };
/// `WRONGDIRSPACING wrongDirSpace`, with the layer's preferred direction.
pub const eol_wrong_dir: []const Param = &.{ p("space", "wrong_dir_space", .length), p("horizontal", "wrong_dir_horizontal", .bool) };
/// `ENCLOSECUT [BELOW | ABOVE] encloseDist CUTSPACING cutToMetalSpace
/// [ALLCUTS]`, the cut layer named.
pub const eol_enclose_cut: []const Param = &.{ p("cut", "enclose_cut_layer", .layer), p("within", "enclose_cut_within", .length), p("space", "enclose_cut_space", .length), p("all_cuts", "enclose_cut_all", .bool) };
pub const cmp_model: []const Param = &.{ p("target", "cmp_target_density", .fraction), p("sensitivity", "cmp_thickness_sensitivity", .length), p("max_delta", "cmp_max_abs_thickness_delta", .length), omitted("planarisation", "cmp_planarisation_length", .length), omitted("kernel", "cmp_kernel", .{ .word = &.{ "elliptic", "gaussian" } }), omitted("max_step", "cmp_max_step", .length), omitted("max_gradient", "cmp_max_gradient", .scalar) };

pub fn p(name: []const u8, engine: []const u8, dim: Dim) Param {
    return .{ .name = name, .engine = engine, .dim = dim };
}

pub fn opt(name: []const u8, engine: []const u8, dim: Dim) Param {
    return .{ .name = name, .engine = engine, .dim = dim, .none = true };
}

/// A parameter a row may leave out or write `none`.
pub fn omitted(name: []const u8, engine: []const u8, dim: Dim) Param {
    return .{ .name = name, .engine = engine, .dim = dim, .none = true, .omit = true };
}

/// A DRC row: one comparison.
pub fn drc(name: []const u8, cmp: Cmp, engine: []const u8, layers: []const u8, lim: ?Param, params: []const Param) Kind {
    return .{ .name = name, .cmp = cmp, .engine = engine, .layers = layers, .limit = lim, .params = params };
}

/// An ERC row: named arguments only.
pub fn erc(name: []const u8, layers: []const u8, more: bool, params: []const Param) Kind {
    return .{ .name = name, .cmp = .absent, .engine = name, .layers = layers, .more = more, .params = params };
}

/// `k` with the fields Rust's struct update (`Kind { .., ..k }`) sets.
pub fn over(k: Kind, m: struct { modifier: ?[]const u8 = null, fixed: []const Fixed = &.{}, more: bool = false, engine: ?[]const u8 = null }) Kind {
    var out = k;
    if (m.modifier) |word| out.modifier = word;
    if (m.fixed.len > 0) out.fixed = m.fixed;
    if (m.more) out.more = true;
    if (m.engine) |engine| out.engine = engine;
    return out;
}

/// `enclosure(inner, outer) >= len` with the `n`th `qualified` row.
pub fn everySide(n: usize) Kind {
    return over(drc("enclosure", .ge, "min_enclosure", &.{ 1, 0 }, limit, qualified[n][0]), .{ .fixed = qualified[n][1] });
}

/// `enclosure(inner, outer, opposite) >= len` with the `n`th `qualified` row.
pub fn oppositeQualified(n: usize) Kind {
    return over(opposite(qualified[n][0]), .{ .fixed = qualified[n][1] });
}

/// `enclosure(inner, outer, opposite) >= len` with `params`.
pub fn opposite(params: []const Param) Kind {
    return over(drc("enclosure", .ge, "asymmetric_enclosure", &.{ 1, 0 }, p("", "min_one_side", .length), params), .{ .modifier = "opposite" });
}
