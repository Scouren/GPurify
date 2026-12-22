//! Which ERC kinds a hierarchical ERC run checks once per cell master, and
//! which on the flat extraction. In: a kind. Out: its route, one line per
//! kind, an exhaustive switch, so a new kind does not compile until it is
//! routed here.
//!
//! A kind is `.cell` only when it has a proven context rule: its verdict
//! on one net, and that net's share of the row's `examined` count, read
//! nothing but the net's own polygons, the devices with a terminal on it
//! (their kind, model, the role of that terminal, width and length) and
//! the label on it; and its findings name the net, at its lowest polygon
//! (`Record.netViolations`). A net no placement joins to anything outside
//! its cell (`part.Class.closed`) is then judged the same in its cell and
//! in the flat layout, at every placement, and the nets that cross a cell
//! boundary are judged once on the nets traced through the placements
//! (`trace.zig`). The hierarchical-against-flat differential
//! (tests/gpurify/hier_erc.zig) holds every `.cell` kind to the flat
//! report, finding something on both sides of the boundary.
//!
//! Every other kind is `.flat`: it runs on the flat extraction, as a flat
//! run does, for the reason its line gives. No kind is refused: the flat
//! extraction answers every kind the cell route does not.
//!
//! Contents:
//! - `pub const Route = enum { cell, flat }`, `pub fn route(kind: Kind) Route`
//! - `pub fn allCell(rs: *const RuleSet) bool`
//! - `pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const erc = @import("check").erc;
const Kind = erc.Kind;
const RuleSet = erc.RuleSet;

/// How a kind is checked under a hierarchical ERC run.
pub const Route = enum {
    /// Once per cell master on the nets no placement joins outward, and
    /// once on the nets traced across cell boundaries.
    cell,
    /// On the flat extraction.
    flat,
};

/// The route of every kind, one line each.
pub fn route(kind: Kind) Route {
    return switch (kind) {
        // A gate net's role mask is the union of its own terminals' roles;
        // `examined` counts nets with a gate (topology/root.zig).
        .floating_gate => .cell,
        // The gates on one net, their summed W·L or per-model weights;
        // `examined` counts nets with a gate. A `gate_area` row refuses
        // when any gate lacks W or L: every part's refusal is the flat one.
        .fanout => .cell,
        // Sums over a net's pieces at each etch stage and the diodes on
        // them: per net, but its findings sit on stage pieces, not the
        // net's lowest polygon, and macro pins bind flat ids.
        .antenna, .antenna_electrical, .antenna_well, .antenna_technology => .flat,
        // A polygon's verdict, counted per polygon of a layer, also on no
        // net: the count reads every drawn shape, not a net's.
        .unconnected_pin => .flat,
        // Wells and taps merged over the whole layer.
        .floating_well, .conditional_tie, .missing_tie, .tie_area, .guard_ring, .guard_ring_bias => .flat,
        // Voltages propagate through device channels from the labelled
        // supplies at the top: a net inside a cell takes its voltage from
        // nets outside it.
        .gate_oxide, .drain_source, .hot_carrier, .hot_carrier_stress, .safe_operating_area, .forward_diode, .reliability => .flat,
        .hv_domain, .hv_tag, .mixed_tag, .voltage_spacing, .dielectric_field, .pocket_spacing, .well_bias, .well_sharing => .flat,
        .domain_crossing, .missing_level_shifter, .missing_isolation, .undriven_gate => .flat,
        // Paths and drivers through channels, which cross cells.
        .multiple_drivers, .net_type, .gate_path, .supply_path, .combinational_loop, .supply_short, .tie_high_low, .floating_supply => .flat,
        // The power intent's cells and supplies, keyed by top labels.
        .power_switch, .retention_supply, .isolation_supply, .always_on_supply, .domain_supply => .flat,
        // Whole-net sums, network solves, simulations and die-wide maps.
        .density_cmp, .electromigration, .em_current_density, .em_rms, .em_peak, .em_thermal, .ir_drop, .dynamic_ir_drop => .flat,
        .p2p_resistance, .sim_dc_path, .sim_floating_gate, .sim_operating, .thermal_map, .substrate_noise => .flat,
        // ESD and latch-up read pads, clamps and paths across the die.
        .esd_cross_domain, .esd_exposed, .esd_ground_coupling, .esd_latchup, .esd_parasitic, .esd_path, .esd_pin_pair => .flat,
        .esd_clamp_resistance, .esd_topological, .esd_window, .esd_bump_p2p, .esd_transient, .esd_stage, .rail_clamp => .flat,
        .pattern_bounds, .latchup_victim, .latchup_margin, .soft_connection => .flat,
        // Device groups under one marker, and LVS's surroundings.
        .matching, .matching_current, .matching_dummies, .matching_surroundings, .matching_well, .matching_symmetry => .flat,
        .matching_alignment, .matching_cluster, .matching_mismatch, .lde_limit => .flat,
    };
}

/// Whether every rule of `rs` routes `.cell` and it has no `measure`
/// rule (those read the flat extraction): a hierarchical ERC run of `rs`
/// then reads no flat layout. True for no rule.
pub fn allCell(rs: *const RuleSet) bool {
    for (rs.order.items) |slot| if (route(slot.kind) == .flat) return false;
    return rs.measures.rule.items.len == 0;
}

/// The table, one line per kind in kind order: `name route`.
pub fn writeTable(w: *std.Io.Writer) std.Io.Writer.Error!void {
    for (std.enums.values(Kind)) |k| try w.print("{s} {s}\n", .{ @tagName(k), @tagName(route(k)) });
}

// ---- tests ----

test "the cell route holds exactly the net-local kinds" {
    // Oracle: the module doc's rule applied by hand to the topology
    // family (topology/root.zig): floating_gate and fanout read one net's
    // terminals alone; unconnected_pin counts polygons; multiple_drivers
    // walks channels.
    var cell: u32 = 0;
    for (std.enums.values(Kind)) |k| cell += @intFromBool(route(k) == .cell);
    try std.testing.expectEqual(2, cell);
    try std.testing.expectEqual(Route.cell, route(.floating_gate));
    try std.testing.expectEqual(Route.cell, route(.fanout));
    try std.testing.expectEqual(Route.flat, route(.unconnected_pin));
    try std.testing.expectEqual(Route.flat, route(.multiple_drivers));
    assert(route(.antenna) == .flat);
}
