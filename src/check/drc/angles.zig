//! How far each DRC kind reads slanted geometry (D02): the one table that
//! says which kinds measure edges at any angle and which refuse a layer
//! past their reach by name. In: a `Kind`. Out: its `Reach`. A kind past
//! its reach returns `refused` from its own kernel (each kernel checks its
//! layers once per rule, never per edge); this table states that reach so
//! the docs, the catalog and tests/check/drc/angle_reach.zig hold every
//! kind to it. New: no Rust original.
//!
//! Contents:
//! - `pub const Reach = enum { rectilinear, octilinear, boxes, any }`
//! - `pub fn reach(k: Kind) Reach`

const std = @import("std");
const Kind = @import("kinds.zig").Kind;

/// The geometry a kind measures. Ordered: each reads what those before
/// it read, but `boxes`.
pub const Reach = enum {
    /// Horizontal and vertical edges; a layer with any other edge refuses.
    rectilinear,
    /// Edges at the eight octilinear directions (D01); a layer with an edge
    /// at any other angle refuses.
    octilinear,
    /// Each shape's bounding box or its centre (cut spacing): runs on any
    /// shape and measures the box, not the slant.
    boxes,
    /// Edges at any angle, exactly: every distance a fraction compared
    /// exactly and reported floored.
    any,
};

/// `k`'s reach. Exhaustive: a new kind is placed here before it compiles.
pub fn reach(k: Kind) Reach {
    return switch (k) {
        .min_width,
        .notch,
        .min_edge_length,
        .min_spacing,
        .min_spacing_diff,
        .min_area,
        .min_enclosed_area,
        .min_enclosure,
        .noncoincident_enclosure,
        .forbidden,
        .must_contain,
        .must_be_inside,
        .off_grid,
        .angle,
        .min_interior_angle,
        .polygon_validity,
        .origin,
        .redundant_via,
        .via_array_spacing,
        .edge_min_length,
        .edge_enclosure_round,
        .diag_width,
        .diag_spacing,
        .diag_min_edge_length,
        .pad_shape,
        => .any,
        .max_cut_spacing,
        .cut_spacing,
        .metal_width_via,
        => .boxes,
        .cut_size,
        .wide_dependent_spacing,
        .asymmetric_enclosure,
        .adjacent_enclosure,
        .gate_corner,
        .overlap,
        .edge_spacing,
        .edge_enclosure,
        .edge_enclosure_euclidean,
        .enclosure_euclidean,
        .separation_euclidean,
        .edge_width,
        .edge_facing_space,
        => .octilinear,
        // An attached wide part refuses at 45 degrees (spacing/wide45.zig).
        .attached_wide_spacing,
        .max_width,
        .projection_spacing,
        .eol_spacing,
        .prl_spacing,
        .corner_to_corner,
        .cheesing,
        .density,
        .global_density,
        .critical_area,
        .mean_critical_area,
        .density_balance,
        .via_redundancy,
        .dfm_score,
        .pattern_match,
        .cut_area_change,
        .cover_density,
        .full_width,
        .max_enclosure,
        .min_extension,
        .max_distance_to_tap,
        .minimum_cut,
        .via_stack,
        .stack_spacing,
        .cut_class_spacing,
        .multi_patterning,
        .anchored_patterning,
        .sadp,
        .sadp_line_end,
        .net_spacing,
        .spacing_table,
        .count,
        .aspect_ratio,
        .total_area,
        .cut_class,
        .region_density,
        .allowed_width,
        .min_step,
        .min_step_adjacent,
        .tip_spacing_table,
        .forbidden_spacing,
        .eol_within_spacing,
        .eol_keep_out,
        .eol_extension_spacing,
        .protrusion_width,
        .keep_out_zone,
        .two_width_spacing_table,
        .span_length,
        .convex_corner_spacing,
        .exact_pitch,
        .influence_spacing,
        .corner_spacing,
        .on_track,
        .max_wire_spacing,
        .width_table,
        .cut_orthogonal_spacing,
        .cut_mask,
        .lele_conflict,
        .defect_area,
        .slot_pattern,
        => .rectilinear,
    };
}

// ---- tests ----

test "the any-angle kinds include the families D02 names first" {
    // Oracle: the brief's list (width, spacing, enclosure, area, notch) and
    // D03's and D04's new kinds, by name; then a count of each class, so a
    // kind moved between classes is a visible change here.
    for ([_]Kind{ .min_width, .notch, .min_spacing, .min_spacing_diff, .min_area, .min_enclosed_area, .min_enclosure, .noncoincident_enclosure, .diag_width, .diag_spacing, .diag_min_edge_length, .edge_enclosure_round }) |k| {
        try std.testing.expectEqual(Reach.any, reach(k));
    }
    var counts: [4]u32 = @splat(0);
    for (std.enums.values(Kind)) |k| counts[@backingInt(reach(k))] += 1;
    try std.testing.expectEqualSlices(u32, &.{ 60, 13, 3, 25 }, &counts);
}
