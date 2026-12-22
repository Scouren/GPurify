//! Which DRC kinds run per cell, and how far each reaches. In: a kind (or
//! a rule row). Out: its route, one line per kind, and for a per-cell kind
//! its halo: how close two shapes must come before one can change the
//! other's verdict. A kind runs per cell only when its verdict reads
//! geometry within its halo alone, its `examined` count sums over groups of
//! shapes farther apart than the halo, and the hierarchical-against-flat
//! differential (tests/gpurify/hier_drc.zig) covers it. Every other kind
//! runs on the flat store, as without this path.
//!
//! Contents:
//! - `pub const Route = enum`, `pub fn route(kind: Kind) Route`
//! - `pub fn haloOf(rule: Rule) ?Dbu`, `pub fn anyAngle(kind: Kind) bool`, `pub fn pairLocal(kind: Kind) bool`
//! - `pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const drc = @import("check").drc;
const Kind = drc.Kind;
const Rule = drc.Rule;

/// How a kind is checked.
pub const Route = enum {
    /// Per cell; the verdict reads one merged figure and what overlaps it
    /// (shapes that touch are always checked together): halo 0.
    figure,
    /// Per cell; the verdict reaches the rule's own length: halo from the row.
    reach,
    /// Flat: windows or a count over the whole die.
    flat_global,
    /// Flat: reads nets or the extraction.
    flat_nets,
    /// Flat: a local kind not yet held to the flat run by the differential.
    flat_unproven,
};

/// The route of every kind, one line each.
pub fn route(kind: Kind) Route {
    return switch (kind) {
        .min_width => .figure,
        .max_width => .figure,
        .cut_size => .figure,
        .min_edge_length => .flat_unproven,
        .notch => .figure,
        .min_spacing => .reach,
        .min_spacing_diff => .reach,
        .projection_spacing => .flat_unproven,
        .eol_spacing => .flat_unproven,
        .prl_spacing => .flat_unproven,
        // Facing convex corners of two merged figures within the limit;
        // `examined` counts pairs (spacing/ends.zig).
        .corner_to_corner => .reach,
        // Pairs within the limit, each side's wide part read off its own
        // merged figure; `examined` counts pairs (spacing/root.zig).
        .wide_dependent_spacing => .reach,
        .min_area => .figure,
        // Holes of one merged figure, at the hole's box centre; `examined`
        // counts holes, a sum over figures (check/drc/area minEnclosedArea).
        .min_enclosed_area => .figure,
        .cheesing => .flat_unproven,
        .density => .flat_global,
        .global_density => .flat_global,
        .critical_area => .flat_unproven,
        .mean_critical_area => .flat_unproven,
        // Reads nets, and the union over the whole layer (D47).
        .defect_area => .flat_nets,
        .density_balance => .flat_global,
        .via_redundancy => .flat_unproven,
        .dfm_score => .flat_unproven,
        .pattern_match => .flat_unproven,
        .cut_area_change => .flat_unproven,
        .cover_density => .flat_global,
        .min_enclosure => .reach,
        .noncoincident_enclosure => .figure,
        .full_width => .figure,
        .asymmetric_enclosure => .reach,
        .max_enclosure => .flat_unproven,
        .adjacent_enclosure => .figure,
        .min_extension => .reach,
        .gate_corner => .flat_unproven,
        .overlap => .figure,
        .max_distance_to_tap => .flat_nets,
        .off_grid => .flat_unproven,
        // Each edge of each shape, alone; `examined` counts edges
        // (grid.zig). Over every drawn layer (no layer named) it stays
        // flat (`haloOf`).
        .angle => .figure,
        .redundant_via => .flat_unproven,
        .minimum_cut => .flat_unproven,
        .via_stack => .flat_unproven,
        .metal_width_via => .flat_unproven,
        .stack_spacing => .flat_nets,
        .max_cut_spacing => .flat_unproven,
        .via_array_spacing => .flat_unproven,
        .cut_spacing => .flat_unproven,
        .cut_class_spacing => .flat_unproven,
        .cut_orthogonal_spacing => .flat_unproven,
        .multi_patterning => .flat_global,
        .anchored_patterning => .flat_global,
        .sadp => .flat_unproven,
        .sadp_line_end => .flat_unproven,
        .cut_mask => .flat_unproven,
        // A component of any size takes one split.
        .lele_conflict => .flat_global,
        // D03 and D04: not yet proved per cell.
        .diag_width, .diag_spacing, .diag_min_edge_length, .edge_enclosure_round => .flat_unproven,
        // D33 and D29: not yet proved per cell (`slot_pattern` never runs).
        .pad_shape, .slot_pattern => .flat_unproven,
        // Every shape on the layer, alone; `examined` counts shapes and
        // edges (presence.zig).
        .forbidden => .figure,
        .must_contain => .flat_unproven,
        .must_be_inside => .flat_unproven,
        .net_spacing => .flat_nets,
        .spacing_table => .flat_unproven,
        // Wide-dependent spacing whose wide part grows by `attached`
        // within its own figure (spacing/root.zig).
        .attached_wide_spacing => .reach,
        // Edge-layer kinds (edge/root.zig): an edge layer is derived, its
        // edges those of merged figures, computed per frame
        // (`need.localDerived`), and a finding names no shape. A length is
        // one edge's own; the others pair edges, or an edge with a strip,
        // within the limit; `examined` counts edges or pairs within reach.
        .edge_min_length => .figure,
        .edge_spacing => .reach,
        .edge_enclosure => .reach,
        .count => .flat_global,
        .aspect_ratio => .flat_unproven,
        .total_area => .flat_global,
        .cut_class => .flat_unproven,
        .edge_width => .reach,
        .edge_facing_space => .reach,
        .region_density => .flat_global,
        .allowed_width => .flat_unproven,
        .min_interior_angle => .flat_unproven,
        .polygon_validity => .flat_unproven,
        .min_step => .flat_unproven,
        .min_step_adjacent => .flat_unproven,
        .tip_spacing_table => .flat_unproven,
        .forbidden_spacing => .flat_unproven,
        .eol_within_spacing => .flat_unproven,
        .eol_keep_out => .flat_unproven,
        .eol_extension_spacing => .flat_unproven,
        .influence_spacing => .flat_unproven,
        .corner_spacing => .flat_unproven,
        .on_track => .flat_unproven,
        .max_wire_spacing => .flat_unproven,
        .origin => .flat_global,
        .protrusion_width => .flat_unproven,
        .keep_out_zone => .flat_unproven,
        .two_width_spacing_table => .flat_unproven,
        .span_length => .flat_unproven,
        .convex_corner_spacing => .flat_unproven,
        .exact_pitch => .flat_unproven,
        // An edge-layer kind as above: each edge against the outer layer's
        // merged edges within the limit, any figure's (euclidean.zig).
        .edge_enclosure_euclidean => .reach,
        // Pairs of edges within the limit, one merged figure of the subject
        // layer against the other's; shielding edges lie within the limit
        // of the pair's; `examined` counts edge pairs within reach
        // (check/drc/edge/euclidean.zig).
        .enclosure_euclidean, .separation_euclidean => .reach,
        // Each merged figure's maximal rectangles, held one by one;
        // `examined` counts the rectangles held, a sum over figures
        // (check/drc/width widthTable).
        .width_table => .figure,
    };
}

/// The rule's halo, or null for a flat kind or an `angle` row over every
/// drawn layer. `.figure` kinds reach no farther than their figure (0);
/// `.reach` kinds their row's lengths:
/// spacing its limit (the candidate pairs it counts are the boxes within
/// it; wide-dependent and corner spacing alike), enclosure the
/// `EXCEPTEXTRACUT` reach of a neighbouring cut, an extension its limit.
pub fn haloOf(rule: Rule) ?Dbu {
    const h: Dbu = switch (route(std.meta.activeTag(rule))) {
        .figure => switch (rule) {
            .angle => |r| if (r.layer == null) return null else 0,
            else => 0,
        },
        .reach => switch (rule) {
            .min_spacing => |r| r.limit,
            .min_spacing_diff => |r| r.limit,
            .min_enclosure, .asymmetric_enclosure => |r| if (r.wire.extra_cut) |e| e.within else 0,
            .min_extension => |r| r.limit,
            .wide_dependent_spacing => |r| r.limit,
            .attached_wide_spacing => |r| r.limit,
            .corner_to_corner => |r| r.limit,
            .enclosure_euclidean => |r| r.limit,
            .separation_euclidean => |r| r.limit,
            // Edge pairs within the limit (`nearPairsInto`), an edge's strip
            // or the outer figures within the limit of it.
            .edge_spacing => |r| r.limit,
            .edge_width => |r| r.limit,
            .edge_facing_space => |r| r.limit,
            .edge_enclosure, .edge_enclosure_euclidean => |r| r.limit,
            else => unreachable,
        },
        .flat_global, .flat_nets, .flat_unproven => return null,
    };
    assert(h >= 0);
    return h;
}

/// Whether a per-cell kind's kernel measures at any angle with one method
/// for the whole layer, so a cell's verdict on a layer with slanted edges
/// elsewhere is the flat run's. The other kernels choose per layer: min
/// width and notch measure a rectilinear layer by facing pairs and a
/// slanted one by `narrowestPair2`, which report different points; area
/// owns figures by rectangles or by point; enclosure switches to its
/// octilinear form; the rest refuse a slanted layer. A cell that holds
/// no slant would choose otherwise than the flat run (`need.ruleNeed`):
/// the guard is needed exactly where one layer is slanted in some cells
/// and rectilinear in others, because the kernels pick their method per
/// layer. Spacing between two layers marks a slanted crossing at a
/// floored midpoint (`geom.ops.segSegNear2`), which a cell's frame and the
/// die agree on; spacing on one layer never marks a crossing (crossing
/// shapes are one figure); `forbidden` and `angle` mark a vertex. The
/// Euclidean enclosure takes every octilinear layer one way and floors
/// its report point; a layer it refuses (another angle, an invalid ring)
/// refuses in whichever cell holds the offending shape, and a refused
/// cell sends the rule flat.
pub fn anyAngle(kind: Kind) bool {
    assert(route(kind) == .figure or route(kind) == .reach);
    return switch (kind) {
        .min_spacing, .min_spacing_diff, .forbidden, .angle, .enclosure_euclidean, .separation_euclidean => true,
        else => false,
    };
}

/// Whether a per-cell kind's every finding reads two shapes alone (and
/// the figures they belong to), and its `examined` counts every candidate
/// pair within the limit, whatever the figures: then an array whose
/// elements interact but never touch is evaluated by pitch (`stencil`),
/// whose sum of examined pairs needs a count that only grows with the
/// geometry. Wide-dependent and corner spacing count the pairs they judge
/// between merged figures, a count that falls when foreign geometry
/// bridges two of an element's figures, so they expand element by
/// element. Enclosure with an extra cut reads every cut near one, a
/// figure kind its whole figure: neither.
pub fn pairLocal(kind: Kind) bool {
    assert(route(kind) == .figure or route(kind) == .reach);
    return switch (kind) {
        .min_spacing, .min_spacing_diff => true,
        else => false,
    };
}

/// The table, one line per kind in kind order: `name route`.
pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void {
    for (std.enums.values(Kind)) |k| try w.print("{s} {s}\n", .{ k.name(), @tagName(route(k)) });
}
