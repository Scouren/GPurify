//! Every ERC rule kind, once, by the name a deck row resolves to, in Rust's
//! order: what the deck compiler checks a row against and the rule set
//! files rows under. In: nothing (a comptime table). Out: `Kind` and its
//! names. Ported from crates/check/src/deck/rules.rs (`ERC_KINDS`).
//!
//! Contents:
//! - `pub const Kind = enum(u8)`, `pub const names: [count][]const u8`, `pub const count: u32`
//! - `pub fn byName(name: []const u8) ?Kind`, `pub fn isKind(name: []const u8) bool`

const std = @import("std");

/// One ERC kind, in Rust's `ERC_KINDS` order, then this port's own.
/// Disjoint from `drc/kinds.zig`'s.
pub const Kind = enum(u8) {
    antenna,
    antenna_electrical,
    conditional_tie,
    density_cmp,
    dielectric_field,
    domain_crossing,
    drain_source,
    dynamic_ir_drop,
    electromigration,
    em_current_density,
    em_rms,
    em_peak,
    em_thermal,
    esd_cross_domain,
    esd_exposed,
    esd_ground_coupling,
    esd_latchup,
    esd_parasitic,
    esd_path,
    esd_pin_pair,
    esd_clamp_resistance,
    esd_topological,
    fanout,
    floating_gate,
    floating_well,
    power_switch,
    matching,
    floating_supply,
    forward_diode,
    combinational_loop,
    gate_oxide,
    gate_path,
    guard_ring,
    guard_ring_bias,
    hot_carrier,
    hv_domain,
    hv_tag,
    ir_drop,
    latchup_victim,
    missing_isolation,
    missing_level_shifter,
    missing_tie,
    mixed_tag,
    multiple_drivers,
    net_type,
    p2p_resistance,
    reliability,
    soft_connection,
    supply_short,
    supply_path,
    tie_area,
    tie_high_low,
    unconnected_pin,
    undriven_gate,
    voltage_spacing,
    well_bias,
    well_sharing,
    // New in this port (catalog ERC-F14), after Rust's 57.
    retention_supply,
    isolation_supply,
    always_on_supply,
    domain_supply,
    // New in this port (catalog ERC-C1): circuit patterns.
    esd_stage,
    rail_clamp,
    pattern_bounds,
    // New in this port (catalog ERC-A16): path-based plasma damage.
    antenna_well,
    // New in this port (catalog ERC-A18): deck-valued technology antenna.
    antenna_technology,
    // New in this port (catalog ERC-F4): static hot-carrier and safe-operating-area stress.
    hot_carrier_stress,
    safe_operating_area,
    // New in this port (catalog ERC-C8): the ESD design window.
    esd_window,
    // New in this port (catalog ERC-H5): checks a circuit simulator answers.
    sim_dc_path,
    sim_floating_gate,
    sim_operating,
    // New in this port (catalog ERC-C7, report E15): bump-to-bump P2P and current density.
    esd_bump_p2p,
    // New in this port (catalog ERC-C7 to ERC-C9, reports E13, E14): the ESD pulse in time.
    esd_transient,
    // New in this port (catalog ERC-D5, ERC-D6): the substrate-current
    // margin and pocket-to-pocket spacing.
    latchup_margin,
    pocket_spacing,
    // New in this port (catalog ERC-H2): the analog matching constraints.
    matching_current,
    matching_dummies,
    matching_surroundings,
    matching_well,
    matching_symmetry,
    matching_alignment,
    matching_cluster,
    matching_mismatch,
    // New in this port (catalog ERC-E15): the die's thermal map.
    thermal_map,
    // New in this port (catalog LVS-074, report D52): LVS's LDE distances held to deck limits.
    lde_limit,
    // New in this port (reports E30, P31): substrate noise held to deck limits.
    substrate_noise,
};

/// Every ERC kind's name, in `Kind` order.
pub const names = blk: {
    const fields = @typeInfo(Kind).@"enum".field_names;
    var out: [fields.len][]const u8 = undefined;
    for (fields, 0..) |f, i| out[i] = f;
    break :blk out;
};

/// How many kinds there are.
pub const count: u32 = names.len;

/// The kind a deck row's resolved name names, or null for none of ERC's.
pub fn byName(name: []const u8) ?Kind {
    return std.meta.stringToEnum(Kind, name);
}

pub fn isKind(name: []const u8) bool {
    return byName(name) != null;
}

// ---- tests ----

test "the ERC name table is Rust's 57 kinds, the four power-intent kinds, the three pattern kinds, the two antenna kinds, the two stress kinds, the ESD window, the three simulated kinds, the two ESD kinds after them, the two latch-up kinds, the eight matching constraints the thermal map, the LDE limit and the substrate noise limit" {
    // Oracle: crates/check/src/deck/rules.rs `ERC_KINDS`: first, last, length;
    // then the four ERC-F14 kinds and the three ERC-C1 pattern kinds this
    // port adds, then ERC-A16's antenna_well and ERC-A18's
    // antenna_technology, then ERC-F4's two stress kinds, then ERC-C8's
    // esd_window, then ERC-H5's three simulated kinds, then ERC-C7's
    // esd_bump_p2p (E15) and the ESD transient (E13, E14), then ERC-D5's
    // latchup_margin and ERC-D6's pocket_spacing, then ERC-H2's eight
    // matching constraints, then ERC-E15's thermal_map, then D52's
    // lde_limit, then E30's substrate_noise, last.
    try std.testing.expectEqual(@as(usize, 57 + 4 + 3 + 2 + 2 + 1 + 3 + 2 + 2 + 8 + 1 + 1 + 1), names.len);
    try std.testing.expectEqualStrings("antenna_well", names[names.len - 23]);
    try std.testing.expectEqualStrings("antenna_technology", names[names.len - 22]);
    try std.testing.expectEqualStrings("hot_carrier_stress", names[names.len - 21]);
    try std.testing.expectEqualStrings("safe_operating_area", names[names.len - 20]);
    try std.testing.expectEqualStrings("esd_window", names[names.len - 19]);
    try std.testing.expectEqualStrings("sim_dc_path", names[names.len - 18]);
    try std.testing.expectEqualStrings("sim_floating_gate", names[names.len - 17]);
    try std.testing.expectEqualStrings("sim_operating", names[names.len - 16]);
    try std.testing.expectEqualStrings("esd_bump_p2p", names[names.len - 15]);
    try std.testing.expectEqualStrings("esd_transient", names[names.len - 14]);
    try std.testing.expectEqualStrings("latchup_margin", names[names.len - 13]);
    try std.testing.expectEqualStrings("pocket_spacing", names[names.len - 12]);
    try std.testing.expectEqualStrings("matching_current", names[names.len - 11]);
    try std.testing.expectEqualStrings("matching_dummies", names[names.len - 10]);
    try std.testing.expectEqualStrings("matching_surroundings", names[names.len - 9]);
    try std.testing.expectEqualStrings("matching_well", names[names.len - 8]);
    try std.testing.expectEqualStrings("matching_symmetry", names[names.len - 7]);
    try std.testing.expectEqualStrings("matching_alignment", names[names.len - 6]);
    try std.testing.expectEqualStrings("matching_cluster", names[names.len - 5]);
    try std.testing.expectEqualStrings("matching_mismatch", names[names.len - 4]);
    try std.testing.expectEqualStrings("thermal_map", names[names.len - 3]);
    try std.testing.expectEqualStrings("lde_limit", names[names.len - 2]);
    try std.testing.expectEqualStrings("substrate_noise", names[names.len - 1]);
    try std.testing.expect(isKind("esd_stage") and isKind("rail_clamp") and isKind("pattern_bounds"));
    try std.testing.expectEqualStrings("well_sharing", names[56]);
    try std.testing.expect(isKind("antenna") and isKind("well_sharing") and isKind("domain_supply"));
    try std.testing.expect(!isKind("min_width"));
}
