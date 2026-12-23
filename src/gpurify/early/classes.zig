//! The early subset's class table (gap report S13): every DRC, edge and
//! ERC rule kind, every `measure` source and every derived-layer operation,
//! by how far one finding reads. In: a kind, a source or an operation. Out:
//! its `Class`. Exhaustive switches, so the compiler lists every new kind.
//!
//! - `local`: a finding reads the shapes within a bounded reach of the
//!   shapes it names (their merged figures, the rule's lengths), and no
//!   net: adding shapes farther than the reach from every shape leaves it
//!   unchanged, and so does any change of the deck's connectivity.
//! - `connectivity`: a finding reads the nets of the shapes it names.
//! - `global`: a finding reads the whole layout or a whole net: density
//!   windows over the die, counts and totals, the die's extent, colouring
//!   of a component of any size, antenna and IR-drop sums, solves.
//!
//! A kind is classed local only where that holds of every row it can
//! compile from; doubt classes it wider, which leaves it out of the early
//! subset and never changes a finding. tests/gpurify/early/classes.zig
//! holds every local kind to the two relations above on seeded layouts.
//! The table is per kind; TILE's per-kind reach (src/gpurify/tile/) can
//! fold it in as one more column.
//!
//! Contents:
//! - `pub const Class = enum(u8) { local, connectivity, global }`, `Class.widest(a: Class, b: Class) Class`
//! - `pub fn drcClass(kind: DrcKind) Class`, `pub fn ercClass(kind: ErcKind) Class`
//! - `pub fn measureClass(source: Source) Class`, `pub fn layerClass(op: DerivedOp) Class`

const std = @import("std");
const assert = std.debug.assert;
const check = @import("check");
const DrcKind = check.drc.Kind;
const ErcKind = check.erc.Kind;
const ingest = @import("ingest");
const Source = ingest.deck.measure.Source;
const DerivedOp = ingest.deck.DerivedOp;

/// How far one finding of a rule reads (module doc), narrowest first.
pub const Class = enum(u8) {
    local,
    connectivity,
    global,

    /// The wider of two classes: a rule reading a layer derived from the
    /// nets is no narrower than `connectivity`, whatever its kind.
    pub fn widest(a: Class, b: Class) Class {
        const out: Class = @fromBackingInt(@intCast(@max(@backingInt(a), @backingInt(b))));
        assert(@backingInt(out) >= @backingInt(a));
        assert(@backingInt(out) >= @backingInt(b));
        return out;
    }
};

/// The class of a DRC kind, polygon and edge alike.
pub fn drcClass(kind: DrcKind) Class {
    return switch (kind) {
        // One merged figure, or the figures and shapes within the rule's
        // own lengths of it (hier_drc's `.figure` and `.reach` routes).
        .min_width, .max_width, .cut_size, .notch, .min_spacing, .min_spacing_diff, .corner_to_corner, .wide_dependent_spacing => .local,
        .min_area, .min_enclosed_area, .min_enclosure, .noncoincident_enclosure, .full_width, .asymmetric_enclosure, .adjacent_enclosure => .local,
        .min_extension, .overlap, .angle, .forbidden, .attached_wide_spacing, .width_table => .local,
        .edge_min_length, .edge_spacing, .edge_enclosure, .edge_width, .edge_facing_space, .edge_enclosure_euclidean, .enclosure_euclidean, .separation_euclidean => .local,
        // Local by the same reading, not yet held per cell by hier_drc's
        // differential: edges, ends, steps, tables and cuts near one shape.
        .min_edge_length, .projection_spacing, .eol_spacing, .prl_spacing, .cheesing, .max_enclosure, .gate_corner, .off_grid => .local,
        .redundant_via, .minimum_cut, .via_stack, .metal_width_via, .max_cut_spacing, .via_array_spacing, .cut_spacing, .cut_class_spacing => .local,
        .cut_orthogonal_spacing, .must_contain, .must_be_inside, .spacing_table, .aspect_ratio, .cut_class, .allowed_width => .local,
        .min_interior_angle, .polygon_validity, .min_step, .min_step_adjacent, .tip_spacing_table, .forbidden_spacing => .local,
        .eol_within_spacing, .eol_keep_out, .eol_extension_spacing, .protrusion_width, .keep_out_zone, .two_width_spacing_table => .local,
        .span_length, .convex_corner_spacing, .influence_spacing, .corner_spacing, .on_track, .max_wire_spacing => .local,
        .diag_width, .diag_spacing, .diag_min_edge_length, .edge_enclosure_round => .local,
        .pad_shape => .local,
        // Read the nets.
        .max_distance_to_tap, .stack_spacing, .net_spacing, .defect_area => .connectivity,
        // Windows over the die, totals and scores, the die's extent,
        // colouring of components of any size, pattern windows placed over
        // the whole layer, a second database.
        .density, .global_density, .density_balance, .cover_density, .region_density, .count, .total_area, .origin => .global,
        // A rectangle's pitch is to its nearest neighbour, however far.
        .exact_pitch => .global,
        // Never runs: compile refuses every row; global is the safe class.
        .slot_pattern => .global,
        .critical_area, .mean_critical_area, .via_redundancy, .dfm_score, .pattern_match, .cut_area_change => .global,
        .multi_patterning, .anchored_patterning, .sadp, .sadp_line_end, .cut_mask, .lele_conflict => .global,
    };
}

/// The class of an ERC kind: every one reads the extracted nets, and the
/// whole-net sums, solves and die-wide maps read more.
pub fn ercClass(kind: ErcKind) Class {
    return switch (kind) {
        .conditional_tie, .dielectric_field, .domain_crossing, .drain_source, .electromigration, .em_current_density, .em_rms, .em_peak => .connectivity,
        .esd_cross_domain, .esd_exposed, .esd_ground_coupling, .esd_latchup, .esd_parasitic, .esd_topological, .fanout, .floating_gate => .connectivity,
        .floating_well, .power_switch, .matching, .floating_supply, .forward_diode, .gate_oxide, .gate_path, .guard_ring, .guard_ring_bias => .connectivity,
        .hot_carrier, .hv_domain, .hv_tag, .latchup_victim, .missing_isolation, .missing_level_shifter, .missing_tie, .mixed_tag => .connectivity,
        .multiple_drivers, .net_type, .reliability, .soft_connection, .supply_short, .supply_path, .tie_area, .tie_high_low => .connectivity,
        .unconnected_pin, .undriven_gate, .voltage_spacing, .well_bias, .well_sharing, .retention_supply, .isolation_supply => .connectivity,
        .always_on_supply, .domain_supply, .esd_stage, .rail_clamp, .pattern_bounds, .hot_carrier_stress, .safe_operating_area => .connectivity,
        .esd_window, .pocket_spacing, .matching_current, .matching_dummies, .matching_surroundings, .matching_well => .connectivity,
        .matching_symmetry, .matching_alignment, .matching_cluster, .matching_mismatch, .lde_limit => .connectivity,
        // Whole-net sums, network solves, simulations and die-wide maps.
        .antenna, .antenna_electrical, .antenna_well, .antenna_technology, .density_cmp, .ir_drop, .dynamic_ir_drop, .em_thermal => .global,
        .p2p_resistance, .esd_path, .esd_pin_pair, .esd_clamp_resistance, .esd_bump_p2p, .esd_transient, .combinational_loop => .global,
        .sim_dc_path, .sim_floating_gate, .sim_operating, .latchup_margin, .thermal_map, .substrate_noise => .global,
    };
}

/// The class of a `measure` rule by its source: figures, holes, pairs
/// within their `within` and boundary runs are local; nets and devices
/// read the connectivity; windows over the die and the whole layer read
/// the whole layout.
pub fn measureClass(source: Source) Class {
    return switch (source) {
        .figures, .holes, .pairs, .edges => .local,
        .nets, .devices => .connectivity,
        .windows, .layer => .global,
    };
}

/// The class a derived layer's operation gives every rule reading it: a
/// layer selected by net reads the nets; the layout's extent, the
/// placements' boxes and a mask split (whole components) read the whole
/// layout; every other operation
/// reads its operands' shapes within its own lengths.
pub fn layerClass(op: DerivedOp) Class {
    return switch (op) {
        .@"and", .@"or", .not, .sized, .gaps, .interacting, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners => .local,
        .with_area, .with_width, .with_bbox, .with_holes, .with_rect, .rectangles, .edges, .part, .with_length, .oriented => .local,
        .with_text, .texts_outside, .extended, .in_cells => .local,
        .nets, .nets_touching, .supply_nets => .connectivity,
        // A placement's box spans its whole cell.
        .extent, .placements, .decompose => .global,
    };
}

// ---- tests ----

test "the widest of two classes is the later one" {
    // Oracle: the class order by hand: local, connectivity, global.
    try std.testing.expectEqual(Class.global, Class.widest(.local, .global));
    try std.testing.expectEqual(Class.connectivity, Class.widest(.connectivity, .local));
    try std.testing.expectEqual(Class.local, Class.widest(.local, .local));
}
