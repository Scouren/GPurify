//! The rule dispatch: every table of a `RuleSet` run once, in Rust's family
//! order, each recording exactly one `RuleRun` per row (none for an empty
//! table). In: the rule set and everything one run reads (`RunInputs`).
//! Out: violations and runs appended; the deck's `measure` rules over nets
//! and devices run last (deck_rules/). The rows that derate to the sign-off
//! temperature are refused (or skipped without intent) when the run has
//! none. Ported from crates/check/src/erc/ruleset.rs (`RuleSet::run`,
//! `RunInputs`).
//!
//! Contents:
//! - `pub const RunInputs = struct`
//! - `pub fn run(work: Allocator, gpa: Allocator, rs: *const RuleSet, in: RunInputs, scratch: *Scratch, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const report = @import("../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const NetId = @import("../topology/net.zig").NetId;
const PortTable = @import("../topology/port.zig").PortTable;
const head_ = @import("head.zig");
const Design = head_.Design;
const Record = head_.Record;
const facts_ = @import("facts.zig");
const NetFacts = facts_.NetFacts;
const IntentMap = facts_.IntentMap;
const NetTypes = facts_.NetTypes;
const NetVoltage = @import("voltage.zig").NetVoltage;
const power_ = @import("power/root.zig");
const PowerIntent = power_.intent.PowerIntent;
const Activity = power_.switching.Activity;
const grid_ = power_.grid;
const NetNetworks = grid_.NetNetworks;
const Power = grid_.Power;
const Process = grid_.Process;
const Kelvin = @import("electrical/root.zig").tables.Kelvin;
const MacroPinAntenna = @import("antenna/root.zig").tables.MacroPinAntenna;
const RuleSet = @import("rule_set.zig").RuleSet;
const Scratch = @import("scratch.zig").Scratch;
const topology = @import("topology/root.zig");
const matching = @import("matching/root.zig");
const domain = @import("domain/root.zig");
const domain_devices = @import("domain/root.zig");
const supply = @import("supply/root.zig");
const antenna = @import("antenna/root.zig");
const electrical = @import("electrical/root.zig");
const thermal = @import("thermal/root.zig");
const reliability = @import("reliability.zig");
const stress = @import("stress.zig");
const esd_window = @import("esd/window.zig");
const esd_bumps = @import("esd/bumps.zig");
const esd_transient = @import("esd/transient/root.zig");
const esd = @import("esd/root.zig");
const sim = @import("sim/root.zig");
const latchup = @import("latchup/root.zig");
const lde = @import("lde.zig");
const substrate_noise = @import("substrate_noise.zig");
const pattern = @import("pattern/root.zig");
const deck_rules = @import("deck_rules/root.zig");

/// Everything one run reads.
pub const RunInputs = struct {
    design: Design,
    /// Terminal roles per net, over the same nets.
    facts: *const NetFacts,
    /// Labelled nets: driven from outside the cell.
    ports: *const PortTable,
    /// The intent keyed by net; `isUsable` decides which rows skip.
    intent: *const IntentMap,
    net_types: *const NetTypes,
    /// What each net can reach from the declared supplies.
    voltage: *const NetVoltage,
    /// Each declared power state's reach, in the intent's order.
    states: []const NetVoltage = &.{},
    /// The declared supplies some state switches off and the switches'
    /// outputs, ascending.
    switched: []const NetId = &.{},
    /// The intent's power domains, strategies and cell roles over this
    /// layout; empty reads as none stated.
    power_intent: *const PowerIntent = &no_power_intent,
    /// The per-net networks, or null when they could not be built.
    networks: ?*const NetNetworks,
    /// The solved supply grid, loaded with the intent's budgets.
    power: Power,
    /// The grid `ir_drop` reads, and the grid the DC EM rules read
    /// (`em_current_density`, `electromigration`, `em_thermal`): loaded with
    /// simulated terminal currents, average and EM average, where the run has
    /// them; null reads `power`.
    ir: ?Power = null,
    em: ?Power = null,
    /// The supply grid loaded with each net's RMS current and the intent
    /// whose budgets are those currents; `.no_supply` when no `em_rms` row
    /// or no net states one.
    rms_intent: *const IntentMap,
    rms: Power = .no_supply,
    /// As `rms`, for the peak current and the `em_peak` rows.
    peak_intent: *const IntentMap,
    peak: Power = .no_supply,
    /// The die: the denominator of every density.
    die: Bbox,
    process: Process,
    /// The applied sign-off temperature; null refuses the rows that derate.
    temperature: ?Kelvin,
    /// The placed macro pins' LEF antenna data; empty for a GDS layout.
    antenna_pins: []const MacroPinAntenna = &.{},
    /// Switching activity on the simulated instances (timing windows or a
    /// value change dump): `dynamic_ir_drop` then walks every row on the
    /// RLC walk over `ir`. Null: vectorless.
    activity: ?*const Activity = null,
    /// Where the first walked RLC `dynamic_ir_drop` row leaves its report
    /// (power/drops.zig), in `gpa` memory the caller frees; null: nowhere.
    dynamic: ?*power_.drops.DynamicOut = null,
    /// Where a `floating_gate` row names the nets it took as ports by label
    /// alone, in `gpa` memory the caller frees; null: nowhere.
    spared: ?*std.ArrayList(report.Spared) = null,
    /// What a circuit simulator answered for the simulated kinds' benches
    /// (sim/bench.zig); null refuses those rows (skipped without intent).
    simulated: ?*const sim.Simulated = null,
    /// Heat a caller places on the die (`--power`, catalog ERC-E15), which
    /// `thermal_map` adds to the grid's.
    heat: thermal.out.Heat = .{},
    /// Where a converged `thermal_map` row copies its map for the report;
    /// null: nowhere.
    thermal: ?*thermal.out.ThermalOut = null,
    /// The deck's `lvs lde` rows and the distances `lde_limit` compares.
    lde: lde.Inputs = .{},
    /// Each `substrate_noise` row's victims' noise as the caller solved it.
    substrate_noise: substrate_noise.Inputs = .{},
};

/// What `RunInputs.power_intent` reads when a caller states none.
const no_power_intent: PowerIntent = .{};

/// Runs every table once, appending to `out` and `runs`. Asserts each
/// table keeps its row invariants (one assembled by hand can break them).
pub fn run(work: Allocator, gpa: Allocator, rs: *const RuleSet, in: RunInputs, scratch: *Scratch, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const r: Record = .{ .gpa = gpa, .out = out, .runs = runs, .spared = in.spared };
    const t = &rs.tables;
    const d = in.design;
    const grid = in.process.grid;
    try topology.checkFloatingGate(r, d, in.facts, in.ports, &t.floating_gate);
    try topology.checkFloatingWell(r, d, &t.floating_well, scratch);
    try topology.checkMultipleDrivers(r, d, in.intent, &t.multiple_drivers, scratch);
    try topology.checkUnconnectedPin(r, d, in.facts, &t.unconnected_pin);
    try topology.checkFanout(r, d, &t.fanout);
    try topology.checkSupplyPath(r, d, in.facts, in.ports, in.intent, &t.supply_path);
    try topology.checkGatePath(r, d, in.intent, &t.gate_path);
    try topology.checkNetType(r, d, in.facts, in.net_types, &t.net_type);
    try topology.checkCombinationalLoop(r, d, in.intent, &t.combinational_loop);
    try matching.checkMatching(r, d, &t.matching);
    try matching.checkCurrent(r, d, &t.matching_current);
    try matching.checkDummies(r, d, in.intent, in.ports, &t.matching_dummies);
    try matching.checkSurroundings(r, d, &t.matching_surroundings);
    try matching.checkWell(r, d, &t.matching_well);
    try matching.checkSymmetry(r, d, &t.matching_symmetry);
    try matching.checkAlignment(r, d, &t.matching_alignment);
    try matching.checkCluster(r, d, &t.matching_cluster);
    try matching.checkMismatch(r, d, grid, rs.coefficients, &t.matching_mismatch);
    try domain_devices.checkPowerSwitch(r, d, in.intent, in.power_intent, in.switched, in.states, &t.power_switch);
    try domain_devices.checkHotCarrier(r, d, in.intent, &t.hot_carrier);
    try domain_devices.checkWellSharing(r, d, &t.well_sharing);
    try stress.checkHotCarrierStress(r, d, in.intent, in.voltage, &t.hot_carrier_stress);
    try stress.checkSafeOperatingArea(r, d, in.intent, in.voltage, &t.safe_operating_area);

    try supply.checkSupplyShort(r, d, &t.supply_short, scratch);
    try supply.checkSoftConnection(r, d, &t.soft_connection, &rs.connectivity, scratch);
    try supply.checkMissingTie(r, d, &t.missing_tie, scratch);
    try supply.checkTieHighLow(r, d, in.facts, in.intent, &t.tie_high_low);
    try supply.checkEsdTopological(r, d, in.intent, &t.esd_topological);
    try supply.checkFloatingSupply(r, d, in.ports, in.intent, in.process, &t.floating_supply);
    try supply.checkMixedTag(r, d, &t.mixed_tag);

    {
        // The rows hold the layout's metal between them, so they work in
        // memory that is given back, all of it before the grids are read.
        var held: antenna.Held = .init(work, d, rs.stack());
        defer held.deinit();
        try antenna.checkAntenna(r, &held, in.antenna_pins, &t.antenna);
        try antenna.checkAntennaElectrical(r, &held, in.antenna_pins, grid, &t.antenna_electrical);
        try antenna.checkDensityCmp(r, d, in.die, &t.density_cmp, scratch);
        try antenna.checkAntennaWell(r, &held, &t.antenna_well);
        try antenna.checkAntennaTechnology(r, &held, &t.antenna_technology);
    }

    try electrical.checkP2pResistance(r, d, in.networks, &t.p2p_resistance, scratch);
    const ir = in.ir orelse in.power;
    const em = in.em orelse in.power;
    try electrical.checkIrDrop(r, ir, in.intent, &t.ir_drop);
    try electrical.checkEmCurrentDensity(r, em, in.intent, grid, &t.em_current_density);
    try electrical.checkEmAc(r, in.rms, in.rms_intent, grid, &t.em_rms);
    try electrical.checkEmAc(r, in.peak, in.peak_intent, grid, &t.em_peak);
    const usable = in.intent.isUsable();
    if (in.temperature) |temp| {
        try electrical.checkElectromigration(r, em, in.intent, grid, temp, &t.electromigration);
    } else try r.noTemperature(usable, &t.electromigration.head);
    try electrical.checkDynamicIrDropWith(r, in.power, in.ir, in.intent, in.activity, grid, &t.dynamic_ir_drop, scratch, in.dynamic);
    // The thermal map over the DC EM grid, which `em_thermal` reads.
    var coupled: thermal.couple.Coupled = .{};
    defer coupled.deinit(gpa);
    const mapped = try thermal.check.checkThermalMap(r, em, in.intent, in.process, in.die, &t.thermal_map, in.heat, &coupled, in.thermal);
    if (in.temperature) |temp| {
        try electrical.checkEmThermal(r, em, in.intent, grid, temp, &t.em_thermal, rs.height_nm, mapped);
        try reliability.checkReliability(r, in.power, in.intent, temp, &t.reliability);
    } else {
        try r.noTemperature(usable, &t.em_thermal.head);
        try r.noTemperature(usable, &t.reliability.head);
    }
    try reliability.checkHvDomain(r, d, in.intent, in.voltage, &t.hv_domain);
    try reliability.checkEsdLatchup(r, d, in.intent, &t.esd_latchup, scratch);

    try esd.checkEsdPath(r, d, in.intent, in.process, &t.esd_path, scratch);
    try esd_window.checkEsdWindow(r, d, in.intent, in.voltage, in.process, &t.esd_window, scratch);
    try sim.checkSimDcPath(r, d, in.intent, in.simulated, &t.sim_dc_path);
    try sim.checkSimFloatingGate(r, d, in.intent, in.simulated, &t.sim_floating_gate);
    try sim.checkSimOperating(r, d, in.intent, in.simulated, &t.sim_operating);
    try esd_bumps.checkEsdBumpP2p(r, d, in.ports, in.process, &t.esd_bump_p2p);
    try esd_transient.checkEsdTransient(r, d, in.intent, in.process, &t.esd_transient);
    try esd.checkEsdPinPair(r, d, in.intent, in.process, &t.esd_pin_pair, scratch);
    try esd.checkEsdClampResistance(r, d, in.process, &t.esd_clamp_resistance, scratch);
    try esd.checkEsdGroundCoupling(r, d, in.intent, &t.esd_ground_coupling);
    try esd.checkEsdCrossDomain(r, d, in.intent, in.voltage, in.process, &t.esd_cross_domain, scratch);
    try esd.checkEsdParasitic(r, d, &t.esd_parasitic);
    try esd.checkEsdExposed(r, d, in.intent, &t.esd_exposed);

    try latchup.checkGuardRingBias(r, d, in.intent, &t.guard_ring_bias);
    try latchup.checkTieArea(r, d, &t.tie_area, scratch);
    try latchup.checkGuardRing(r, d, &t.guard_ring, scratch);
    try latchup.checkForwardDiode(r, d, in.intent, in.voltage, &t.forward_diode);
    try latchup.checkConditionalTie(r, d, &t.conditional_tie, scratch);
    try latchup.checkLatchupVictim(r, d, in.intent, in.voltage, rs.layer_names, &t.latchup_victim, scratch);
    try latchup.checkLatchupMargin(r, d, in.intent, in.voltage, rs.layer_names, grid, &t.latchup_margin, scratch);
    try latchup.checkPocketSpacing(r, d, in.intent, in.voltage, &t.pocket_spacing, scratch);

    try domain.checkGateOxide(r, d, in.intent, in.voltage, &t.gate_oxide);
    try domain.checkDrainSource(r, d, in.intent, in.voltage, &t.drain_source);
    try domain.checkWellBias(r, d, in.intent, in.voltage, &t.well_bias);
    try domain.checkMissingLevelShifter(r, d, in.intent, in.power_intent, in.voltage, &t.missing_level_shifter);
    try domain.checkDomainCrossing(r, d, in.intent, in.voltage, &t.domain_crossing);
    try domain.checkVoltageSpacing(r, d, in.intent, in.voltage, &t.voltage_spacing);
    try domain.checkHvTag(r, d, in.intent, in.voltage, &t.hv_tag);
    try domain.checkDielectricField(r, d, in.intent, in.voltage, grid, &t.dielectric_field);
    try domain.checkUndrivenGate(r, d, in.intent, in.voltage, in.states, &t.undriven_gate);
    try domain.checkMissingIsolation(r, d, in.intent, in.power_intent, in.voltage, in.states, &t.missing_isolation);
    try domain.checkRetentionSupply(r, d, in.intent, in.power_intent, in.states, &t.retention_supply);
    try domain.checkIsolationSupply(r, d, in.intent, in.power_intent, in.states, &t.isolation_supply);
    try domain.checkAlwaysOnSupply(r, d, in.intent, in.power_intent, in.switched, &t.always_on_supply);
    try domain.checkDomainSupply(r, d, in.intent, in.power_intent, &t.domain_supply);
    try pattern.checkPatterns(r, d, in.intent, in.power_intent, &rs.patterns, &t.esd_stage, &t.rail_clamp, &t.pattern_bounds);
    try lde.checkLdeLimit(r, d, in.lde, &t.lde_limit);
    try substrate_noise.checkSubstrateNoise(r, d, in.substrate_noise, &t.substrate_noise);
    try deck_rules.run(r, d, .{ .ports = in.ports, .intent = in.intent, .voltage = in.voltage }, &rs.measures);
}

// ---- private ----
