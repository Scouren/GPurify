//! Which marker each DRC kind records (gap report F02), and the one pass that
//! marks the pair kinds. In: a rule's kind and the rows it just pushed.
//! Out: each pair finding marked by the edge pair it was measured across,
//! when the two shapes it names have one exactly that far apart. Cites:
//! KLayout's edge pairs (`space`, `separation`, `enclosing` output).
//!
//! The table is a closed switch over every kind, so a new kind cannot be
//! added without saying what its findings draw.
//!
//! Contents:
//! - `pub const Source = union(enum) { pair: marker.Want, own, point }`
//! - `pub fn sourceOf(kind: Kind) Source`
//! - `pub fn markPairs(gpa: Allocator, store: *const GeometryStore, out: *Violations, first: u32, want: marker.Want) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const report = @import("../report.zig");
const Violations = report.Violations;
const marker = @import("../marker.zig");
const Kind = @import("kinds.zig").Kind;

/// Where a kind's markers come from.
pub const Source = union(enum) {
    /// `markPairs` after the rule: the edge pair of the two shapes a
    /// finding names, picked by the `Want`, kept when exactly as far apart
    /// as the finding measured.
    pair: marker.Want,
    /// The kind marks each finding as it pushes it (a box, a ring, a
    /// figure's own facing pair).
    own,
    /// Findings keep their point: what the kind measures is not geometry a
    /// viewer can draw yet (a count, a vertex, an edge-layer relation).
    point,
};

/// What `kind`'s findings draw.
pub fn sourceOf(kind: Kind) Source {
    return switch (kind) {
        // Two shapes, measured boundary to boundary.
        .min_spacing,
        .min_spacing_diff,
        .eol_spacing,
        .prl_spacing,
        .corner_to_corner,
        .wide_dependent_spacing,
        .attached_wide_spacing,
        .net_spacing,
        .stack_spacing,
        .spacing_table,
        .two_width_spacing_table,
        .tip_spacing_table,
        .forbidden_spacing,
        .eol_within_spacing,
        .eol_keep_out,
        .eol_extension_spacing,
        .influence_spacing,
        .corner_spacing,
        .convex_corner_spacing,
        .cut_spacing,
        .cut_class_spacing,
        .cut_orthogonal_spacing,
        .via_array_spacing,
        .min_enclosure,
        .noncoincident_enclosure,
        .asymmetric_enclosure,
        .adjacent_enclosure,
        .min_extension,
        .lele_conflict,
        => .{ .pair = .nearest },
        // KLayout's projection metric: facing sides only.
        .projection_spacing => .{ .pair = .facing },
        .min_width,
        .notch,
        .max_width,
        .cut_size,
        .cut_class,
        .allowed_width,
        .width_table,
        .cut_mask,
        .protrusion_width,
        .min_area,
        .min_enclosed_area,
        .cheesing,
        .aspect_ratio,
        .region_density,
        .count,
        .total_area,
        .global_density,
        .density,
        .density_balance,
        .cover_density,
        .critical_area,
        .mean_critical_area,
        .defect_area,
        .overlap,
        => .own,
        .min_edge_length,
        .min_step,
        .min_step_adjacent,
        .pattern_match,
        .span_length,
        .exact_pitch,
        .on_track,
        .max_wire_spacing,
        .full_width,
        .max_enclosure,
        .gate_corner,
        .max_distance_to_tap,
        .metal_width_via,
        .forbidden,
        .must_contain,
        .must_be_inside,
        .dfm_score,
        .off_grid,
        .angle,
        .min_interior_angle,
        .polygon_validity,
        .origin,
        .edge_min_length,
        .edge_spacing,
        .edge_enclosure,
        .edge_enclosure_euclidean,
        .edge_enclosure_round,
        .diag_width,
        .diag_spacing,
        .diag_min_edge_length,
        .pad_shape,
        .slot_pattern,
        .enclosure_euclidean,
        .separation_euclidean,
        .edge_width,
        .edge_facing_space,
        .max_cut_spacing,
        .redundant_via,
        .keep_out_zone,
        .minimum_cut,
        .via_stack,
        .cut_area_change,
        .via_redundancy,
        .multi_patterning,
        .anchored_patterning,
        .sadp,
        .sadp_line_end,
        => .point,
    };
}

/// Marks each row from `first` on that names two shapes and measures a
/// non-negative length: by the `want` edge pair of the two shapes' rings,
/// when its squared distance floors to the measured length (the kinds
/// report `isqrt` of a squared distance). Asserts no row from `first` on is
/// marked yet. Per finding, a sort of the two shapes' edges plus the edge
/// pairs within the measured length plus one (`marker.edgePairNear`).
pub fn markPairs(gpa: Allocator, store: *const GeometryStore, out: *Violations, first: u32, want: marker.Want) Allocator.Error!void {
    assert(first <= out.len());
    if (out.marker_row.items.len > 0) assert(out.marker_row.items[out.marker_row.items.len - 1] < first);
    var search: marker.Search = .{};
    defer search.deinit(gpa);
    for (first..out.len()) |i| {
        const row: u32 = @intCast(i);
        const a = out.shape_a.items[row];
        const b = out.shape_b.items[row];
        if (a == report.no_shape or b == report.no_shape) continue;
        if (out.kind.items[row] != .length or out.measured.items[row] < 0) continue;
        // A pair whose squared distance floors to `measured` is less than
        // `measured + 1` apart, so that reach drops no pair this keeps.
        const measured = out.measured.items[row];
        const reach = std.math.cast(geom.Dbu, measured + 1) orelse continue;
        const found = try marker.edgePairNear(&search, gpa, &.{store.polyVerts(a)}, &.{store.polyVerts(b)}, want, reach) orelse continue;
        if (geom.ops.isqrt(found.d2) != measured) continue;
        try out.setMarker(gpa, row, .{ .shape = .edge_pair, .points = &found.points });
    }
}

// ---- tests ----

test "every pair kind names a want, and the edge kinds keep their points" {
    // Oracle: spec example, the brief's family list (width, spacing, notch,
    // enclosure and extension give edge pairs; area and density windows a
    // ring or box); edge-layer kinds name edges, not shapes with rings.
    try std.testing.expectEqual(Source{ .pair = .nearest }, sourceOf(.min_spacing));
    try std.testing.expectEqual(Source{ .pair = .nearest }, sourceOf(.min_enclosure));
    try std.testing.expectEqual(Source{ .pair = .facing }, sourceOf(.projection_spacing));
    try std.testing.expectEqual(Source.own, sourceOf(.min_width));
    try std.testing.expectEqual(Source.own, sourceOf(.density));
    try std.testing.expectEqual(Source.point, sourceOf(.edge_spacing));
}
