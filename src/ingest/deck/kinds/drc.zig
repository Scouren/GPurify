//! The DRC kind rows on polygon layers, in the Rust table order. In:
//! nothing (comptime). Out: `rows`, the first part of `kinds` (kinds.zig).
//!
//! Contents:
//! - `pub const rows: [_]Kind`

const root = @import("../kinds.zig");
const Kind = root.Kind;
const Param = root.Param;
const params = @import("params.zig");
const width_table = params.width_table;
const same_mask = params.same_mask;
const parallel_same_mask = params.parallel_same_mask;
const limit = params.limit;
const area = params.area;
const area_except = params.area_except;
const density = params.density;
const density_edge = params.density_edge;
const density_limit = params.density_limit;
const count = params.count;
const dfm_checks = params.dfm_checks;
const defect = params.defect;
const step_corners = params.step_corners;
const wire_width = params.wire_width;
const wire_below = params.wire_below;
const wire = params.wire;
const length = params.length;
const short = params.short;
const enclosure_any = params.enclosure_any;
const enclosure_any_extra = params.enclosure_any_extra;
const adjacent = params.adjacent;
const cut_class_table = params.cut_class_table;
const min_cuts_refused = params.min_cuts_refused;
const keep_out_refused = params.keep_out_refused;
const eol_parallel = params.eol_parallel;
const eol_side_length = params.eol_side_length;
const forbidden_span = params.forbidden_span;
const on_track = params.on_track;
const eol_min_length = params.eol_min_length;
const eol_parallel_more = params.eol_parallel_more;
const eol_end_prl = params.eol_end_prl;
const eol_wrong_dir = params.eol_wrong_dir;
const eol_enclose_cut = params.eol_enclose_cut;
const p = params.p;
const opt = params.opt;
const omitted = params.omitted;
const drc = params.drc;
const over = params.over;
const opposite = params.opposite;
const everySide = params.everySide;
const oppositeQualified = params.oppositeQualified;

/// The rows, in table order (order decides ties); a new row goes at the end.
pub const rows = [_]Kind{
    drc("width", .ge, "min_width", &.{0}, limit, &.{}),
    drc("width", .le, "max_width", &.{0}, limit, &.{}),
    // Exact cut size, `size(licon) == 170nm x 170nm`: every merged figure is
    // exactly that rectangle, either way round.
    drc("size", .eq, "cut_size", &.{0}, p("", "width", .{ .length_pair = "height" }), &.{}),
    drc("edge_length", .ge, "min_edge_length", &.{0}, limit, &.{}),
    // LEF MINSTEP's variants: more than `max_edges` short edges in a row, or a
    // run of short edges at an outside corner, an inside corner or a step,
    // with LENGTHSUM's allowance (`length_sum: none` for none).
    drc("min_step", .ge, "min_step", &.{0}, limit, &.{p("max_edges", "max_edges", .count)}),
    drc("min_step", .ge, "min_step", &.{0}, limit, &.{ p("corner", "corner", .{ .word = step_corners }), opt("length_sum", "length_sum", .length) }),
    // LEF58_MINSTEP's qualifiers as OpenROAD's TritonRoute checks them: a
    // short edge beside a short edge (MINADJACENTLENGTH, with NOADJACENTEOL
    // an end of line too, EXCEPTRECTANGLE), or two short edges either side of
    // a short end of line (NOBETWEENEOL).
    drc("min_step", .ge, "min_step_adjacent", &.{0}, limit, &.{ p("adjacent", "adjacent", .length), p("except_rectangle", "except_rectangle", .bool) }),
    drc("min_step", .ge, "min_step_adjacent", &.{0}, limit, &.{ p("adjacent", "adjacent", .length), p("adjacent_eol", "adjacent_eol", .length), p("except_rectangle", "except_rectangle", .bool) }),
    drc("min_step", .ge, "min_step_adjacent", &.{0}, limit, &.{p("between_eol", "between_eol", .length)}),
    // A set of legal widths, `width(L; allowed: [350nm, 690nm])` (sky130
    // rpm.1b-1f): each merged figure's narrowest width is one of them.
    drc("width", .absent, "allowed_width", &.{0}, null, &.{p("allowed", "width", .length_list)}),
    // The layer's box starts at the origin (sky130 x.19, the seal ring).
    drc("origin", .absent, "origin", &.{0}, null, &.{}),
    // A protrusion narrower than the limit from a wire at least `wide` wide
    // (LEF `PROTRUSIONWIDTH width1 LENGTH length WIDTH width2`, every
    // protrusion held however long: its LENGTH is not read).
    drc("protrusion_width", .ge, "protrusion_width", &.{0}, limit, &.{p("wide", "wide", .length)}),
    // The same with the last width open (LEF58 `WIDTHTABLE`: "all the given
    // widths are exact width values, except for the last one, which is equal
    // to or greater than the value"): `open_last: true`.
    drc("width", .absent, "allowed_width", &.{0}, null, &.{ p("allowed", "width", .length_list), p("open_last", "open_last", .bool) }),
    // LEF58 `WIDTHTABLE` (`[WRONGDIRECTION]`, the wires across the layer's
    // direction) and ASAP7 M4.W.3: each maximal rectangle running that way
    // held by its width across, one of `allowed` (the last open with
    // `open_last: true`) or none of `excluded`:
    // `width(M4, horizontal; excluded: [48nm, 96nm])`.
    over(drc("width", .absent, "width_table", &.{0}, null, &width_table), .{ .modifier = "horizontal", .fixed = &.{.{ "vertical", false }} }),
    over(drc("width", .absent, "width_table", &.{0}, null, &width_table), .{ .modifier = "vertical", .fixed = &.{.{ "vertical", true }} }),
    drc("notch", .ge, "notch", &.{0}, limit, &.{}),
    drc("space", .ge, "min_spacing", &.{0}, limit, &.{}),
    drc("space", .ge, "min_spacing_diff", &.{ 0, 1 }, limit, &.{}),
    // Facing edges only, KLayout's `projection` metric:
    // `space(lvtn, sd, projection) >= 235nm` (sky130 lvtn.3b).
    over(drc("space", .ge, "projection_spacing", &.{ 0, 1 }, limit, &.{}), .{ .modifier = "projection" }),
    drc("eol_space", .ge, "eol_spacing", &.{0}, limit, &.{p("eol_width", "eol_width", .length)}),
    // LEF `SPACING ENDOFLINE`: a keep-out reaching `within` past the end's
    // sides, optionally only beside parallel edges, with its own space
    // between two ends (`LEF58_SPACING ENDOFLINE ... ENDTOEND`).
    drc("eol_space", .ge, "eol_within_spacing", &.{0}, limit, &.{ p("eol_width", "eol_width", .length), p("within", "eol_within", .length), opt("parallel", "", .{ .group = eol_parallel }), opt("end_to_end", "end_to_end", .length) }),
    // With the `LEF58_SPACING ENDOFLINE` qualifiers, each `none` or stated.
    drc("eol_space", .ge, "eol_within_spacing", &.{0}, limit, &.{ p("eol_width", "eol_width", .length), p("within", "eol_within", .length), opt("parallel", "", .{ .group = eol_parallel }), opt("end_to_end", "end_to_end", .length), opt("side_length", "", .{ .group = eol_side_length }), opt("opposite_width", "opposite_width", .length), opt("parallel_more", "", .{ .group = eol_parallel_more }), opt("end_prl", "", .{ .group = eol_end_prl }), opt("wrong_dir", "", .{ .group = eol_wrong_dir }), opt("extension", "eol_extension", .length), opt("enclose_cut", "", .{ .group = eol_enclose_cut }), same_mask, parallel_same_mask }),
    drc("prl_space", .ge, "prl_spacing", &.{0}, limit, &.{p("prl", "prl_threshold", .length)}),
    drc("corner_space", .ge, "corner_to_corner", &.{0}, limit, &.{}),
    // `LEF58_CORNERSPACING CONVEXCORNER`: the larger axis gap between facing
    // convex corners (or Euclidean, `CORNERTOCORNER`), ends of line exempt
    // with `EXCEPTEOL`.
    drc("corner_space", .ge, "convex_corner_spacing", &.{0}, limit, &.{ p("corner_to_corner", "corner_to_corner", .bool), opt("except_eol", "except_eol", .length) }),
    // `LEF58_CORNERSPACING {CONVEXCORNER [SAMEMASK] [CORNERTOCORNER]
    // [EXCEPTEOL eolWidth] | CONCAVECORNER [MINLENGTH minLength]}
    // [EXCEPTSAMENET | EXCEPTSAMEMETAL] {WIDTH width SPACING horizontal
    // [vertical]}...`: one list element per WIDTH row; `space_y` the
    // vertical spacings (`none`: each row's one spacing both ways).
    drc("corner_space", .absent, "corner_spacing", &.{0}, null, &.{ p("corner", "corner", .{ .word = &.{ "convex", "concave" } }), p("width", "width", .length_list), p("space", "space", .length_list), opt("space_y", "space_y", .length_list), p("corner_to_corner", "corner_to_corner", .bool), opt("except_eol", "except_eol", .length), opt("min_length", "min_length", .length), opt("except_same", "except_same", .{ .word = &.{ "net", "metal" } }), same_mask }),
    drc("wide_space", .ge, "wide_dependent_spacing", &.{0}, limit, &.{p("width", "width_threshold", .length)}),
    drc("area", .ge, "min_area", &.{0}, area, &.{}),
    // LEF58_AREA's exceptions (`EXCEPTMINWIDTH`, `EXCEPTEDGELENGTH`,
    // `EXCEPTMINSIZE`, `RECTWIDTH`, `EXCEPTRECTANGLE`), each omittable;
    // `MASK`, `EXCEPTSTEP` and `LAYER trimLayer`, stated, refuse the row.
    drc("area", .ge, "min_area", &.{0}, area, area_except),
    drc("hole_area", .ge, "min_enclosed_area", &.{0}, area, &.{}),
    drc("cheesing", .le, "cheesing", &.{0}, p("", "max_unslotted", .area), &.{}),
    // Windows tile the die: a second layer names the die boundary
    // (`density(met1, prBoundary; ..)`), else the whole layout's extent; the
    // end windows hang `over` its far edge (the default) or end `inside` it.
    over(drc("density", .ge, "density", &.{0}, density_limit, density_edge), .{ .fixed = &.{.{ "maximum", false }}, .more = true }),
    over(drc("density", .le, "density", &.{0}, density_limit, density_edge), .{ .fixed = &.{.{ "maximum", true }}, .more = true }),
    over(drc("global_density", .ge, "global_density", &.{0}, density_limit, &.{}), .{ .fixed = &.{.{ "maximum", false }}, .more = true }),
    over(drc("global_density", .le, "global_density", &.{0}, density_limit, &.{}), .{ .fixed = &.{.{ "maximum", true }}, .more = true }),
    // Coverage of a layer inside each shape of a region layer (sky130 vpp.5a
    // "max pattern density of met3 over capacitor", vpp.11).
    over(drc("region_density", .ge, "region_density", &.{ 0, 1 }, density_limit, &.{}), .{ .fixed = &.{.{ "maximum", false }} }),
    over(drc("region_density", .le, "region_density", &.{ 0, 1 }, density_limit, &.{}), .{ .fixed = &.{.{ "maximum", true }} }),
    // The number of merged shapes on the layer in the whole layout, a minimum
    // or a maximum (IHP npn13G2.bR; one seal ring per chip).
    over(drc("count", .ge, "count", &.{0}, count, &.{}), .{ .fixed = &.{.{ "maximum", false }} }),
    over(drc("count", .le, "count", &.{0}, count, &.{}), .{ .fixed = &.{.{ "maximum", true }} }),
    // Several legal cut sizes, `size(via; allowed: [150nm x 150nm, 230nm x
    // 230nm])` (sky130 via.1b, LEF58_CUTCLASS): each merged figure is one of
    // them, either way round.
    drc("size", .absent, "cut_class", &.{0}, null, &.{p("allowed", "width", .{ .length_pair_list = "height" })}),
    // The area a layer covers in the whole layout (IHP MIM.gR).
    drc("total_area", .le, "total_area", &.{0}, area, &.{}),
    // A shape's bounding box, its longer side over its shorter (sky130 capm.6).
    drc("aspect_ratio", .le, "aspect_ratio", &.{0}, p("", "limit", .scalar), &.{}),
    // Short-circuit critical area for a square defect of half-side `radius`:
    // `critical_area(met1; radius: 100nm) <= 50um2`; with `radii` and
    // `weights`, the mean over a defect-size distribution the deck samples.
    drc("critical_area", .le, "mean_critical_area", &.{0}, area, &.{ p("radii", "radii", .length_list), p("weights", "weights", .fraction_list) }),
    // `critical_area(met1; radius: 100nm) <= 50um2`.
    drc("critical_area", .le, "critical_area", &.{0}, area, &.{p("radius", "radius", .length)}),
    // A square defect of side x between `sizes`, Stapper's 1/x^3 size
    // distribution: the mean area where it shorts two figures or nets, or
    // opens a wire, `critical_area(met1; fault: opens, per: net, sizes:
    // [100nm, 1um]) <= 50um2`; its probability of failure, 1 - exp(-mean /
    // per_defect), `failure_probability(..., per_defect: 1mm2) <= 1%`.
    drc("critical_area", .le, "defect_area", &.{0}, area, defect),
    drc("failure_probability", .le, "defect_area", &.{0}, p("", "failure_limit", .fraction), defect ++ &[_]Param{p("per_defect", "per_defect", .area)}),
    // Two masks' coverage balanced per window, an optional third layer the
    // die: `density_balance(m1_c1, m1_c2; window: 10um, step: 5um) >= 0.8`.
    over(drc("density_balance", .ge, "density_balance", &.{ 0, 1 }, density_limit, density), .{ .more = true }),
    // The redundant-via rate, 1 - dead / vias (Xu et al., ASP-DAC 2005): a
    // single-cut via is dead when no cut fits beside it at `pitch`.
    drc("via_redundancy", .ge, "via_redundancy", &.{ 0, 1, 2 }, density_limit, &.{ p("pitch", "pitch", .length), p("space", "space", .length) }),
    // A DFM score over a recommended rule's findings, each 0 at the required
    // value and 1 at the recommended one, combined with a failure rate:
    // `dfm_score(met1; check: space, required: 180nm, recommended: 220nm,
    // rate: 1%) >= 0.99`. An enclosure takes the outer layer second.
    over(drc("dfm_score", .ge, "dfm_score", &.{0}, density_limit, &.{ p("check", "check", .{ .word = dfm_checks }), p("required", "required", .length), p("recommended", "recommended", .length), p("rate", "rate", .fraction) }), .{ .more = true }),
    // A deck-supplied pattern found wherever the layer matches it, in any of
    // the eight orientations, with don't-care boxes (pattern-matching DRC).
    // Up to four layers, `on` naming each rectangle's; `outer` boxes range
    // the edges; `orientation: true` reports which of the eight matched.
    over(drc("pattern", .absent, "pattern_match", &.{0}, null, &.{ p("window", "window_w", .{ .length_pair = "window_h" }), p("shapes", "shape_x", .{ .length_pair_list = "shape_y" }), opt("ignore", "ignore_x", .{ .length_pair_list = "ignore_y" }), omitted("outer", "outer_x", .{ .length_pair_list = "outer_y" }), omitted("on", "on", .count_list), omitted("orientation", "orientation", .bool) }), .{ .more = true }),
    // A connector's cut area held between two databases drawn as two layers,
    // by its cut count (sky130 ct.irdrop, via.irdrop; every value the deck's).
    drc("cut_area_change", .absent, "cut_area_change", &.{ 0, 1, 2, 3 }, null, &.{ p("cuts", "cuts", .count_list), p("change", "change", .area_list) }),
    // A layer's density per window, held to the band its coverage by a second
    // layer falls in (sky130 m1.- to m4.-, the waffle-drop rule), an optional
    // third layer the die. Every value is the deck's.
    over(drc("cover_density", .absent, "cover_density", &.{ 0, 1 }, null, &.{ p("window", "window", .length), p("step", "step", .length), p("cover", "cover", .fraction_list), p("density", "density", .fraction_list), p("inclusive", "inclusive", .bool) }), .{ .more = true }),
    // The engine takes the outer layer first; the deck writes `enclosure(inner, outer)`.
    // A wire band (`width:`, `below:`, LEF `ENCLOSURE ... WIDTH`) is one more
    // row per combination, the plain row first: a row knowing every given
    // name wins, the first on a tie.
    drc("enclosure", .ge, "min_enclosure", &.{ 1, 0 }, limit, &.{}),
    drc("enclosure", .ge, "min_enclosure", &.{ 1, 0 }, limit, wire_width),
    drc("enclosure", .ge, "min_enclosure", &.{ 1, 0 }, limit, wire_below),
    drc("enclosure", .ge, "min_enclosure", &.{ 1, 0 }, limit, wire),
    everySide(0),
    everySide(1),
    everySide(2),
    everySide(3),
    everySide(4),
    everySide(5),
    everySide(6),
    everySide(7),
    // Coincident edges exempt, `enclosure(lvtn, nwell, noncoincident)`
    // (sky130 lvtn.10).
    over(drc("enclosure", .ge, "noncoincident_enclosure", &.{ 1, 0 }, limit, &.{}), .{ .modifier = "noncoincident" }),
    // The inner spans its host along one axis: `full_width(V1, M2)` (ASAP7
    // V1.M2.AUX.2).
    drc("full_width", .absent, "full_width", &.{ 1, 0 }, null, &.{}),
    // A maximum enclosure, `enclosure(licon, npc) <= 95nm` (sky130 npc.5).
    drc("enclosure", .le, "max_enclosure", &.{ 1, 0 }, limit, &.{}),
    opposite(&.{}),
    opposite(wire_width),
    opposite(wire_below),
    opposite(wire),
    oppositeQualified(0),
    oppositeQualified(1),
    oppositeQualified(2),
    oppositeQualified(3),
    oppositeQualified(4),
    oppositeQualified(5),
    oppositeQualified(6),
    oppositeQualified(7),
    // LEF's several `ENCLOSURE` rows of one band, of which a cut meets one:
    // `enclosure(via1, met1; any: [0nm x 50nm, 10nm x 40nm], below: 300nm)`.
    drc("enclosure", .absent, "asymmetric_enclosure", &.{ 1, 0 }, null, enclosure_any),
    // The rows again for the cuts a `WIDTH ... EXCEPTEXTRACUT` row leaves them.
    over(drc("enclosure", .absent, "asymmetric_enclosure", &.{ 1, 0 }, null, enclosure_any_extra), .{ .fixed = &.{.{ "extra_cut_only", true }} }),
    over(drc("enclosure", .ge, "adjacent_enclosure", &.{ 1, 0 }, p("", "min_one_side", .length), &.{}), .{ .modifier = "adjacent" }),
    drc("extension", .ge, "min_extension", &.{ 0, 1 }, limit, &.{}),
    // A gate's shape: `bend(poly, diff)` (poly turning on diff, sky130
    // poly.11) and `covers_corner(poly, diff)` (poly over an inner corner of
    // diff, poly.10).
    over(drc("bend", .absent, "gate_corner", &.{ 0, 1 }, null, &.{}), .{ .fixed = &.{.{ "of_reference", false }} }),
    over(drc("covers_corner", .absent, "gate_corner", &.{ 0, 1 }, null, &.{}), .{ .fixed = &.{.{ "of_reference", true }} }),
    drc("overlap", .ge, "overlap", &.{ 0, 1 }, limit, &.{}),
    drc("tap_distance", .le, "max_distance_to_tap", &.{ 0, 1 }, limit, &.{}),
    drc("off_grid", .absent, "off_grid", &.{}, null, &.{p("pitch", "pitch", .length)}),
    // One layer's vertices: `off_grid(active; pitch: 2.5nm)` (the FreePDK45
    // Calibre deck's Grid.1, `OFFGRID active 5 5` at 0.5 nm a unit).
    drc("off_grid", .absent, "off_grid", &.{0}, null, &.{p("pitch", "pitch", .length)}),
    drc("angle", .absent, "angle", &.{}, null, &.{p("allowed", "angle", .angle_list)}),
    // One layer's edges: `angle(diff; allowed: [0deg, 90deg])` (sky130 x.2).
    drc("angle", .absent, "angle", &.{0}, null, &.{p("allowed", "angle", .angle_list)}),
    drc("redundant_via", .ge, "redundant_via", &.{0}, p("", "min_count", .count), &.{p("within", "within", .length)}),
    // LEF MINIMUMCUT on the wide layer, the via's far metal third:
    // `min_cuts(via1, met2, met1; width: 1um) >= 2` is MINIMUMCUT 2 WIDTH 1.0
    // FROMBELOW on met2; with `min_cuts_refused`'s options.
    drc("min_cuts", .ge, "minimum_cut", &.{ 0, 1, 2 }, p("", "min_count", .count), &([_]Param{p("width", "width", .length)} ++ min_cuts_refused)),
    drc("min_cuts", .ge, "minimum_cut", &.{ 0, 1, 2 }, p("", "min_count", .count), &([_]Param{ p("width", "width", .length), p("within", "within", .length) } ++ min_cuts_refused)),
    // LEF MINIMUMCUT ... LENGTH length WITHIN distance: the thin wires
    // beside a wide one longer than `length`, with or without `within`.
    drc("min_cuts", .ge, "minimum_cut", &.{ 0, 1, 2 }, p("", "min_count", .count), &.{ p("width", "width", .length), p("length", "length", .length), p("distance", "distance", .length) }),
    drc("min_cuts", .ge, "minimum_cut", &.{ 0, 1, 2 }, p("", "min_count", .count), &.{ p("width", "width", .length), p("within", "within", .length), p("length", "length", .length), p("distance", "distance", .length) }),
    // One `LEF58_METALWIDTHVIAMAP` entry: a cut between a `below` wire and an
    // `above` wire of the given widths must be the mapped via's cut,
    // `via_map(via1, met1, met2; below_min: .., below_max: .., above_min: ..,
    // above_max: .., cut: 50nm x 50nm)`.
    drc("via_map", .absent, "metal_width_via", &.{ 0, 1, 2 }, null, &.{ p("below_min", "below_min", .length), p("below_max", "below_max", .length), p("above_min", "above_min", .length), p("above_max", "above_max", .length), p("cut", "cut_width", .{ .length_pair = "cut_height" }) }),
    // LEF `SPACING cutSpacing [SAMENET] LAYER second STACK`: cuts on two
    // layers spaced unless one net's cuts are stacked (one covering the
    // other), the cuts' nets read off the metal both land on:
    // `stack_space(via2, via1, met2) >= 200nm`, `same_net: true` for
    // `SAMENET`.
    drc("stack_space", .ge, "stack_spacing", &.{ 0, 1, 2 }, limit, &.{}),
    drc("stack_space", .ge, "stack_spacing", &.{ 0, 1, 2 }, limit, &.{p("same_net", "same_net", .bool)}),
    // A cut with no other cut within the limit, centre to centre
    // (`LEF58_MAXSPACING`): `max_space(via1) <= 2um`, or a cut class's cuts
    // against the whole cut layer, `max_space(via1_class, via1) <= 2um`.
    drc("max_space", .le, "max_cut_spacing", &.{0}, limit, &.{}),
    drc("max_space", .le, "max_cut_spacing", &.{ 0, 1 }, limit, &.{}),
    // Every shape of a routing layer with another within the limit:
    // `max_wire_space(met2) <= 5um`. No public rule states one.
    drc("max_wire_space", .le, "max_wire_spacing", &.{0}, limit, &.{}),
    // LEF MAXVIASTACK over the cut layers listed, bottom to top:
    // `via_stack(via1, via2, via3) <= 2`.
    over(drc("via_stack", .le, "via_stack", &.{0}, p("", "max_height", .count), &.{}), .{ .more = true, .fixed = &.{.{ "single", false }} }),
    // Single-cut vias only, the metals between the cuts named so that a
    // via of two or more cuts interrupts the stack (LEF: "A double-cut or
    // larger via interrupts the stack"): `via_stack(m1, via1, m2, via2, m3,
    // single) <= 2`.
    over(drc("via_stack", .le, "via_stack", &.{0}, p("", "max_height", .count), &.{}), .{ .more = true, .modifier = "single", .fixed = &.{.{ "single", true }} }),
    drc("via_array_space", .ge, "via_array_spacing", &.{0}, limit, &.{p("array", "array_threshold", .count)}),
    // LEF cut-layer SPACING: `space(via1, center)` is CENTERTOCENTER, and
    // `adjacent_space(via1; cuts: 3, within: 250nm)` ADJACENTCUTS 3 WITHIN.
    over(drc("space", .ge, "cut_spacing", &.{0}, limit, &.{}), .{ .modifier = "center", .fixed = &.{.{ "center", true }} }),
    over(drc("adjacent_space", .ge, "cut_spacing", &.{0}, limit, adjacent), .{ .fixed = &.{.{ "center", false }} }),
    over(drc("adjacent_space", .ge, "cut_spacing", &.{0}, limit, adjacent), .{ .modifier = "center", .fixed = &.{.{ "center", true }} }),
    // LEF58_SPACINGTABLE on a cut layer, by cut class: `short`/`long` are the
    // classes' sizes, `space` two rows and columns per class (END, SIDE),
    // with `cut_class_table`'s options.
    drc("cut_class_space", .absent, "cut_class_spacing", &.{0}, null, &cut_class_table),
    drc("patterning", .ge, "multi_patterning", &.{0}, p("", "color_spacing", .length), &.{p("colors", "colors", .count)}),
    // A corner whose angle inside its shape is under the limit (IHP 3.1
    // "acute angles <87 degree"); with no layer, every drawn layer.
    drc("interior_angle", .ge, "min_interior_angle", &.{}, p("", "limit", .angle), &.{}),
    drc("interior_angle", .ge, "min_interior_angle", &.{0}, p("", "limit", .angle), &.{}),
    // A drawn polygon that crosses itself or encloses no area (IHP 3.1
    // "self-intersecting polygons must be avoided"); with no layer, every
    // drawn layer.
    drc("valid", .absent, "polygon_validity", &.{}, null, &.{}),
    drc("valid", .absent, "polygon_validity", &.{0}, null, &.{}),
    // Pre-coloured shapes, one anchor layer per mask after the patterned one:
    // `patterning(met1, met1_mask1, met1_mask2; colors: 2) >= 50nm`.
    over(drc("patterning", .ge, "anchored_patterning", &.{ 0, 1 }, p("", "color_spacing", .length), &.{p("colors", "colors", .count)}), .{ .more = true }),
    // Self-aligned double patterning, US 2015/0286764 A1's colour bands and
    // odd-track widths: `sadp(m4; different: 72nm, same: 120nm,
    // track_width: 24nm, track_space: 24nm)`.
    drc("sadp", .absent, "sadp", &.{0}, null, &.{ p("different", "different", .length), p("same", "same", .length), opt("track_width", "track_width", .length), opt("track_space", "track_space", .length) }),
    // Gridded SADP line ends, Xu et al. (TCAD 2015) rules 1-4:
    // `sadp_line_end(m4; adjacent: 24nm, tip: 32nm, overlap: 58nm,
    // corner: 22nm, offset: 44nm)`.
    drc("sadp_line_end", .absent, "sadp_line_end", &.{0}, null, &.{ p("adjacent", "adjacent", .length), p("tip", "tip", .length), p("overlap", "overlap", .length), p("corner", "corner", .length), p("offset", "offset", .length) }),
    // Every shape (or edge) of the layer is a violation: `forbidden(licon and poly and diff)`.
    drc("forbidden", .absent, "forbidden", &.{0}, null, &.{}),
    // Each outer shape holds at least `count` inner shapes entirely: `contains(tap, licon) >= 1`.
    drc("contains", .ge, "must_contain", &.{ 0, 1 }, p("", "min_count", .count), &.{}),
    // At most `count` (sky130 rpm.1g "only 1 licon is allowed in ..."), or
    // exactly `count`.
    drc("contains", .le, "must_contain", &.{ 0, 1 }, p("", "max_count", .count), &.{}),
    drc("contains", .eq, "must_contain", &.{ 0, 1 }, p("", "count", .count), &.{}),
    // Every inner shape lies entirely inside the outer layer: `inside(poly_licon, npc)`.
    drc("inside", .absent, "must_be_inside", &.{ 0, 1 }, null, &.{}),
    // Spacing between shapes on the same net, or on different nets (gf180 NW.2a/2b),
    // on one layer or between two (sky130 nwell.7).
    drc("space", .ge, "net_spacing", &.{0}, limit, &.{p("nets", "same_net", .nets)}),
    drc("space", .ge, "net_spacing", &.{ 0, 1 }, limit, &.{p("nets", "same_net", .nets)}),
    // Spacing by width and parallel run length, a LEF `SPACINGTABLE`.
    drc("space_table", .absent, "spacing_table", &.{0}, null, &.{ p("prl", "prl", .length_list), p("width", "width", .length_list), p("space", "space", .length_rows) }),
    // Wide spacing measured from the wide part and what is attached to it
    // within `attached` (sky130 m1.3a).
    drc("wide_space", .ge, "attached_wide_spacing", &.{0}, limit, &.{ p("width", "width_threshold", .length), p("attached", "attached", .length) }),
    // With LEF `INFLUENCE value RANGE stubMinWidth stubMaxWidth`: only what
    // lies in a maximal rectangle whose narrow side is in the range (both
    // ends included) is held, besides the wide part itself.
    drc("wide_space", .ge, "attached_wide_spacing", &.{0}, limit, &.{ p("width", "width_threshold", .length), p("attached", "attached", .length), p("stub", "", .{ .group = &.{ p("min", "stub_min", .length), p("max", "stub_max", .length) } }) }),
    // Space between facing edges by the length class of each (ASAP7 M1.S.1
    // to M1.S.5): a square, symmetric table of cells, one row and column per
    // class threshold.
    drc("tip_space_table", .absent, "tip_spacing_table", &.{0}, null, &.{ p("length", "length", .length_list), p("space", "space", .length_rows) }),
    // Spacing by the widths of both shapes and, per width, a run: LEF
    // `SPACINGTABLE TWOWIDTHS {WIDTH width [PRL runLength] {spacing}...}`.
    drc("two_width_table", .absent, "two_width_spacing_table", &.{0}, null, &.{ p("width", "width", .length_list), p("prl", "prl", .opt_length_list), p("space", "space", .length_rows), same_mask }),
    // Every span (chord) of a shape is a legal length: one of the list, or at
    // least its last (`LEF58_SPANLENGTHTABLE`).
    drc("span_length", .absent, "span_length", &.{0}, null, &.{ p("x", "x_spans", .length_list), p("y", "y_spans", .length_list) }),
    // With `EXCEPTOTHERSPAN` per list, `none` for a list without one.
    drc("span_length", .absent, "span_length", &.{0}, null, &.{ p("x", "x_spans", .length_list), p("y", "y_spans", .length_list), opt("x_except", "x_except", .length), opt("y_except", "y_except", .length) }),
    // The exact centre-to-centre pitch of neighbouring rectangles along one
    // axis (ASAP7 FIN.S.1, GATE.S.1): `pitch(fin, vertical) == 27nm`.
    over(drc("pitch", .eq, "exact_pitch", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{.{ "vertical", true }} }),
    over(drc("pitch", .eq, "exact_pitch", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{.{ "vertical", false }} }),
    // Routing tracks: LEF `PITCH` and `OFFSET` (or `LEF58_PITCH`), DEF
    // `TRACKS start DO count STEP pitch`; right-way wires on them
    // (`LEF58_RIGHTWAYONGRIDONLY [CHECKMASK]`).
    over(drc("on_track", .absent, "on_track", &.{0}, null, on_track), .{ .modifier = "vertical", .fixed = &.{.{ "vertical", true }} }),
    over(drc("on_track", .absent, "on_track", &.{0}, null, on_track), .{ .modifier = "horizontal", .fixed = &.{.{ "vertical", false }} }),
    // Another shape inside the keep-out box of an end of line
    // (`LEF58_EOLKEEPOUT eolWidth EXTENSION backward side forward`).
    drc("eol_keep_out", .absent, "eol_keep_out", &.{0}, null, &.{ p("eol_width", "eol_width", .length), p("backward", "backward", .length), p("side", "side", .length), p("forward", "forward", .length) }),
    // With `EXCEPTWITHIN withinLow withinHigh` and `CORNERONLY`.
    drc("eol_keep_out", .absent, "eol_keep_out", &.{0}, null, &.{ p("eol_width", "eol_width", .length), p("backward", "backward", .length), p("side", "side", .length), p("forward", "forward", .length), opt("except_within", "", .{ .group = &.{ p("low", "within_low", .length), p("high", "within_high", .length) } }), p("corner_only", "corner_only", .bool) }),
    // Too little space from an end of line extended by its width's row
    // (`LEF58_EOLEXTENSIONSPACING spacing {ENDOFLINE eolWidth EXTENSION
    // extension [ENDTOEND endToEndExtension]} ... [MINLENGTH minLength
    // [TWOSIDES]]`): one list element per row.
    drc("eol_extension_space", .ge, "eol_extension_spacing", &.{0}, limit, &.{ p("eol_width", "eol_width", .length_list), p("extension", "extension", .length_list), p("end_to_end", "end_to_end", .opt_length_list), opt("side_length", "", .{ .group = eol_min_length }) }),
    // `SPACINGTABLE INFLUENCE {WIDTH width WITHIN distance SPACING spacing}...`:
    // `influence_space(L; width: [..], within: [..], space: [..])`.
    drc("influence_space", .absent, "influence_spacing", &.{0}, null, &.{ p("width", "width", .length_list), p("within", "within", .length_list), p("space", "space", .length_list) }),
    // Another cut inside a cut class's keep-out zones (`LEF58_KEEPOUTZONE
    // CUTCLASS c1 [TO c2] ENDEXTENSION .. SIDEEXTENSION ..`), with
    // `keep_out_refused`'s options.
    drc("keep_out_zone", .absent, "keep_out_zone", &.{0}, null, &([_]Param{ p("class", "short", .{ .length_pair = "long" }), opt("to", "to_short", .{ .length_pair = "to_long" }), p("end_side", "end_side", .length), p("end_forward", "end_forward", .length), p("side_side", "side_side", .length), p("side_forward", "side_forward", .length) } ++ keep_out_refused)),
    // A gap in a forbidden range between facing edges that run alongside
    // (`LEF58_TWOWIRESFORBIDDENSPACING`).
    drc("forbidden_space", .absent, "forbidden_spacing", &.{0}, null, &.{ p("min", "min", .length), p("max", "max", .length), p("prl", "prl", .length) }),
    // `LEF58_TWOWIRESFORBIDDENSPACING min max MINSPANLENGTH a
    // [EXACTSPANLENGTH] MAXSPANLENGTH b [EXACTSPANLENGTH] PRL p` on a layer
    // whose preferred direction is `along`.
    drc("forbidden_space", .absent, "forbidden_spacing", &.{0}, null, &.{ p("min", "min", .length), p("max", "max", .length), p("prl", "prl", .length), opt("span", "", .{ .group = forbidden_span }), opt("along", "along", .{ .word = &.{ "horizontal", "vertical" } }) }),
    // D26: `cut_class_space` between two cut layers (`LAYER`): rows for the
    // first layer's cuts, and `no_stack` (`NOSTACK`).
    drc("cut_class_space", .absent, "cut_class_spacing", &.{ 0, 1 }, null, &(cut_class_table ++ [_]Param{omitted("no_stack", "no_stack", .bool)})),
    // D26: LEF `SPACINGTABLE ORTHOGONAL {WITHIN cutWithin SPACING orthoSpacing}...`.
    drc("orthogonal_space", .absent, "cut_orthogonal_spacing", &.{0}, null, &.{ p("within", "within", .length_list), p("space", "space", .length_list) }),
    // D28: LEF58_KEEPOUTZONE's `EXTENSION side forward` form, one zone,
    // with `keep_out_refused`'s options.
    drc("keep_out_zone", .absent, "keep_out_zone", &.{0}, null, &([_]Param{ p("class", "short", .{ .length_pair = "long" }), opt("to", "to_short", .{ .length_pair = "to_long" }), p("side", "extension_side", .length), p("forward", "extension_forward", .length) } ++ keep_out_refused)),
    // Cut-mask rules of SADP, SAQP and SALELE (D42; the Siemens SAMP
    // cut-mask series names the kinds): `cut_width(cut, horizontal) >= 20nm`
    // holds each cut's extent along the horizontal lines it cuts,
    // `cut_length` its extent across them (`>=` or `<=`), `cut_tip`,
    // `cut_side` and `cut_corner` the gap between two cuts end to end, side
    // by side and corner to corner. The modifier names the direction of the
    // lines, not of the cut; each name's rows fix `vertical` and the measure.
    over(drc("cut_width", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "width", true } } }),
    over(drc("cut_width", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "width", true } } }),
    over(drc("cut_length", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "length", true }, .{ "maximum", false } } }),
    over(drc("cut_length", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "length", true }, .{ "maximum", false } } }),
    over(drc("cut_length", .le, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "length", true }, .{ "maximum", true } } }),
    over(drc("cut_length", .le, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "length", true }, .{ "maximum", true } } }),
    over(drc("cut_tip", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "tip", true } } }),
    over(drc("cut_tip", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "tip", true } } }),
    over(drc("cut_side", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "side", true } } }),
    over(drc("cut_side", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "side", true } } }),
    over(drc("cut_corner", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "horizontal", .fixed = &.{ .{ "vertical", false }, .{ "corner", true } } }),
    over(drc("cut_corner", .ge, "cut_mask", &.{0}, limit, &.{}), .{ .modifier = "vertical", .fixed = &.{ .{ "vertical", true }, .{ "corner", true } } }),
    // D43: each odd cycle of the LELE split at the same-mask space.
    drc("lele_conflict", .ge, "lele_conflict", &.{0}, limit, &.{}),
    // D03: LEF 5.8 `DIAGWIDTH`, `DIAGSPACING` and `DIAGMINEDGELENGTH`, the
    // limits a layer states for its diagonal edges apart from the axis ones.
    drc("diag_width", .ge, "diag_width", &.{0}, limit, &.{}),
    drc("diag_space", .ge, "diag_spacing", &.{0}, limit, &.{}),
    drc("diag_edge_length", .ge, "diag_min_edge_length", &.{0}, limit, &.{}),
    // D33: a bump or pillar pad opening's shape (IHP Padb.f, Padc.f): each
    // merged figure of none of the stated classes, `pad_shape(sbump;
    // octagon: true, circle: true)`.
    drc("pad_shape", .absent, "pad_shape", &.{0}, null, &.{ omitted("circle", "circle", .bool), omitted("octagon", "octagon", .bool) }),
    // D29: slot patterns over wide metal that no public source states as
    // geometry (GF180 MSLOT.6 stagger, MSLOT.4b maximum slot space), slots
    // first: the row is refused at load by the parameter's name.
    drc("slot_pattern", .absent, "slot_pattern", &.{ 0, 1 }, null, &.{ omitted("stagger", "stagger", .bool), omitted("max_space", "max_space", .length) }),
};
