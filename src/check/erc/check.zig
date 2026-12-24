//! The ERC spine: classifyNets → intent → netTypes → propagateVoltage (and per
//! power state) → networks → powerGrid → solveIrDrop (and the AC grids, and
//! with simulated terminal currents the grids they load) → rules. In: a
//! `RuleSet` and the extracted design (`Inputs`). Out: violations and exactly
//! one `RuleRun` per rule row, appended. A network that could not be built (a
//! conductor with no stated sheet resistance) or a failed solve refuses only
//! the rows that read it; rows that need intent record themselves skipped when
//! the intent is absent or names nothing this layout has. Nothing refuses the
//! whole run. Ported from crates/check/src/erc/mod.rs (`check`, `Inputs`).
//!
//! Contents:
//! - `pub const Inputs = struct`
//! - `pub fn check(work: Allocator, gpa: Allocator, rs: *const RuleSet, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`
//! - `pub const boltzmann_ev_per_k: f64`, `pub const budget_unused_id: []const u8`, `pub const Unresolved = struct`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const DesignIntent = @import("ingest").intent.DesignIntent;
const report = @import("../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const NetId = @import("../topology/net.zig").NetId;
const PortTable = @import("../topology/port.zig").PortTable;
const Design = @import("head.zig").Design;
const facts = @import("facts.zig");
const IntentMap = facts.IntentMap;
const power_intent_ = @import("power/root.zig").intent;
const PowerIntent = power_intent_.PowerIntent;
const voltage = @import("voltage.zig");
const NetVoltage = voltage.NetVoltage;
const grid_ = @import("power/root.zig").grid;
const PowerGrid = grid_.PowerGrid;
const PowerSolution = grid_.PowerSolution;
const PowerDiag = grid_.PowerDiag;
const Power = grid_.Power;
const Process = grid_.Process;
const NetNetworks = grid_.NetNetworks;
const TerminalCurrents = grid_.TerminalCurrents;
const Loads = grid_.Loads;
const power_extract = @import("power/root.zig").extract;
const power_nets = @import("power/root.zig").nets;
const power_solve = @import("power/root.zig").solve;
const Kelvin = @import("electrical/root.zig").tables.Kelvin;
const MacroPinAntenna = @import("antenna/root.zig").tables.MacroPinAntenna;
const RuleSet = @import("rule_set.zig").RuleSet;
const RuleHead = @import("head.zig").RuleHead;
const Kind = @import("kinds.zig").Kind;
const Scratch = @import("scratch.zig").Scratch;
const run_ = @import("run.zig");
const thermal_out = @import("thermal/out.zig");

/// Boltzmann's constant in eV/K: activation energies are stated in eV.
pub const boltzmann_ev_per_k = @import("electrical/root.zig").tables.boltzmann_ev_per_k;

/// The warning row of a net whose budget simulated currents replaced
/// (catalog ERC-E14); a caller passing `Inputs.currents` interns it.
pub const budget_unused_id = "erc.budget_unused";

/// A refused rule and a net of `Process.bridged` behind it.
pub const Unresolved = struct {
    rule: StrId,
    net: NetId,
    /// False for a rule over paths of its own, which may have been refused
    /// for another cause.
    certain: bool,
};

/// What one ERC run reads.
pub const Inputs = struct {
    design: Design,
    /// Net names from layout labels: they key the intent's supplies and
    /// limits, and `floating_gate` may read a labelled net as a port.
    ports: *const PortTable,
    /// Null skips the intent rules.
    intent: ?*const DesignIntent,
    /// The deck's grid, stack and connectivity.
    process: Process,
    /// The die boundary: the denominator of every density.
    die: Bbox,
    /// The applied sign-off temperature, absolute (the intent's or the
    /// deck's); null refuses the rows that derate to it.
    temperature: ?Kelvin,
    /// The placed macro pins' LEF antenna data; empty for a GDS layout.
    antenna_pins: []const MacroPinAntenna = &.{},
    /// Label text, which the intent's net types match by name.
    strings: *const StrTable,
    /// A simulator's terminal currents on the layout (`--currents`, catalog
    /// ERC-E14): they load `ir_drop`'s grid (`avg`), the DC EM rules'
    /// (`em`), `em_rms`'s and `em_peak`'s, each net they reach in place of
    /// its budget. Null: the budgets alone.
    currents: ?*const TerminalCurrents = null,
    /// What a circuit simulator answered for the simulated kinds (catalog
    /// ERC-H5); null refuses their rows.
    simulated: ?*const @import("sim/root.zig").Simulated = null,
    /// Where a rule refused over a net with no known resistance is named,
    /// in `gpa` memory the caller frees; null: nowhere.
    unresolved: ?*std.ArrayList(Unresolved) = null,
    /// Where a `floating_gate` row names the nets it took as ports by label
    /// alone, in `gpa` memory the caller frees; null: nowhere.
    spared: ?*std.ArrayList(report.Spared) = null,
    /// Heat a caller places on the die (`--power`, catalog ERC-E15), each
    /// source in the substrate cell under its point.
    heat: thermal_out.Heat = .{},
    /// Where a converged `thermal_map` row copies its map, in `gpa`
    /// memory the caller frees (`ThermalOut.deinit`); null: nowhere.
    thermal: ?*thermal_out.ThermalOut = null,
    /// The deck's `lvs lde` rows and LVS's distances, which `lde_limit`
    /// compares (lde.zig); nothing measured refuses its rows.
    lde: @import("lde.zig").Inputs = .{},
    /// Each `substrate_noise` row's victims' noise as the caller solved it
    /// (substrate_noise.zig); nothing solved refuses its rows.
    substrate_noise: @import("substrate_noise.zig").Inputs = .{},
    /// Timing windows or a value change dump on the simulated instances
    /// (catalog ERC-E11): `dynamic_ir_drop` places its loads' pulses by
    /// them. Null: vectorless.
    activity: ?*const @import("power/root.zig").switching.Activity = null,
    /// Where the first walked RLC `dynamic_ir_drop` row copies its report
    /// (loads, feeds and, if `want_waves`, probe waves), in `gpa` memory
    /// the caller frees (`DynamicOut.deinit`); null: nowhere.
    dynamic: ?*@import("power/root.zig").drops.DynamicOut = null,
};

/// The kinds that read a solved supply grid.
const grid_kinds = [_]Kind{ .ir_drop, .em_current_density, .em_rms, .em_peak, .electromigration, .dynamic_ir_drop, .thermal_map, .em_thermal, .reliability };

/// The kinds that build a network of their own over a path's nets, and
/// refuse the row when one has no known resistance.
const path_kinds = [_]Kind{ .esd_path, .esd_window, .esd_bump_p2p, .esd_transient, .esd_pin_pair, .esd_clamp_resistance, .esd_cross_domain };

/// Runs every row of `rs` over one extracted design, appending to `out`
/// and exactly one `RuleRun` per row to `runs`. Every shared table is built
/// once and freed on return: the supply networks, like the antenna rows'
/// rectangles, in `work`, which must give back what is freed in it (they
/// hold the layout's metal over again for each row or conductor); the rest
/// and the findings in `gpa`, which may be an arena.
pub fn check(work: Allocator, gpa: Allocator, rs: *const RuleSet, in: Inputs, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const d = in.design;
    const first_run = runs.items.len;
    var net_facts: facts.NetFacts = .{};
    defer net_facts.deinit(gpa);
    try facts.classifyNetsInto(gpa, d.nets, d.devices, &net_facts);
    var intent: IntentMap = .{};
    defer intent.deinit(gpa);
    try facts.resolveIntentInto(gpa, in.intent, in.ports, d.nets, &intent);
    var net_types: facts.NetTypes = .{};
    defer net_types.deinit(gpa);
    try facts.resolveNetTypesInto(gpa, in.intent, in.ports, d.nets, d.devices, &intent, in.strings, &net_types);
    var derived: voltage.DerivedSupplies = .{};
    defer derived.deinit(gpa);
    try voltage.resolveDerivedInto(gpa, rs.derived_supplies, in.ports, &intent, &derived);
    var reach: NetVoltage = .{};
    defer reach.deinit(gpa);
    try voltage.propagateDerivedInto(gpa, d.nets, d.devices, &intent, &derived, &reach);

    // One propagation per declared power state, its supplies off and its
    // inputs held.
    var states: std.ArrayList(facts.StateMap) = .empty;
    defer {
        for (states.items) |*s| s.deinit(gpa);
        states.deinit(gpa);
    }
    try facts.resolveStatesInto(gpa, in.intent, in.ports, d.nets, &states);
    var power_intent: PowerIntent = .{};
    defer power_intent.deinit(gpa);
    try power_intent_.resolvePowerIntentInto(gpa, in.intent, in.ports, d.nets, d.devices, in.strings, &power_intent);
    var switched: std.ArrayList(NetId) = .empty;
    defer switched.deinit(gpa);
    for (states.items) |s| try switched.appendSlice(gpa, s.off.items);
    try switched.appendSlice(gpa, power_intent.switch_output.items);
    std.mem.sortUnstable(NetId, switched.items, {}, lessNet);
    switched.shrinkRetainingCapacity(dedup(switched.items));
    const state_reach = try gpa.alloc(NetVoltage, states.items.len);
    @memset(state_reach, .{});
    defer {
        for (state_reach) |*v| v.deinit(gpa);
        gpa.free(state_reach);
    }
    for (states.items, state_reach) |*s, *v| {
        var supplies = try intent.inState(gpa, s);
        defer supplies.deinit(gpa);
        try voltage.resolveDerivedInto(gpa, rs.derived_supplies, in.ports, &supplies, &derived);
        try voltage.propagateDerivedInto(gpa, d.nets, d.devices, &supplies, &derived, v);
    }

    var diag: PowerDiag = .{};
    var networks: NetNetworks = .{};
    defer networks.deinit(work);
    const built = if (power_nets.extractNetsInto(work, d.store, d.nets, d.devices, in.process, &networks, &diag)) true else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => false,
    };
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    var grid: PowerGrid = .{};
    defer grid.deinit(work);
    var solution: PowerSolution = .{};
    defer solution.deinit(gpa);
    // No declared supply: no grid, and the electrical rules skip.
    const power = try buildAndSolve(work, gpa, d, &intent, .{}, in.process, &scratch, &grid, &solution);

    // The AC current rules' grids: the supply grid again, each net loaded
    // with its RMS, then its peak, current in place of its budget; built
    // only for rows that read them, and only when some net states one or
    // simulated currents load it. With those, the same for the DC grids of
    // `ir_drop` (average) and the EM rules (EM average).
    var rms_intent = try intent.withBudget(gpa, .rms_current_ua);
    defer rms_intent.deinit(gpa);
    var peak_intent = try intent.withBudget(gpa, .peak_current_ua);
    defer peak_intent.deinit(gpa);
    var more_grid: [4]PowerGrid = @splat(.{});
    var more_solution: [4]PowerSolution = @splat(.{});
    defer for (&more_grid, &more_solution) |*g, *s| {
        g.deinit(work);
        s.deinit(gpa);
    };
    const picks = [4]grid_.Pick{ .rms, .peak, .avg, .em };
    const more_intent = [4]*const IntentMap{ &rms_intent, &peak_intent, &intent, &intent };
    const simulated = in.currents != null;
    const wanted = [4]bool{
        rs.tables.em_rms.head.len() > 0 and (rms_intent.limit_net.items.len > 0 or simulated),
        rs.tables.em_peak.head.len() > 0 and (peak_intent.limit_net.items.len > 0 or simulated),
        simulated,
        simulated,
    };
    var more: [4]Power = @splat(.no_supply);
    for (0..4) |k| if (wanted[k]) {
        const loads: Loads = if (in.currents) |c| c.loads(picks[k]) else .{};
        more[k] = try buildAndSolve(work, gpa, d, more_intent[k], loads, in.process, &scratch, &more_grid[k], &more_solution[k]);
    };

    try run_.run(work, gpa, rs, .{
        .design = d,
        .facts = &net_facts,
        .ports = in.ports,
        .intent = &intent,
        .net_types = &net_types,
        .voltage = &reach,
        .states = state_reach,
        .switched = switched.items,
        .power_intent = &power_intent,
        .networks = if (built) &networks else null,
        .power = power,
        .ir = if (simulated) more[2] else null,
        .em = if (simulated) more[3] else null,
        .rms_intent = &rms_intent,
        .rms = more[0],
        .peak_intent = &peak_intent,
        .peak = more[1],
        .die = in.die,
        .process = in.process,
        .temperature = in.temperature,
        .antenna_pins = in.antenna_pins,
        .simulated = in.simulated,
        .heat = in.heat,
        .thermal = in.thermal,
        .lde = in.lde,
        .substrate_noise = in.substrate_noise,
        .activity = in.activity,
        .dynamic = in.dynamic,
        .spared = in.spared,
    }, &scratch, out, runs);
    // Rows over a network that left a net out for its unknown resistance
    // keep what they found on the rest, and have not run.
    var left_out: ?NetId = if (grid.bridged_net.items.len != 0) grid.bridged_net.items[0] else null;
    for (&more_grid) |*g| if (left_out == null and g.bridged_net.items.len != 0) {
        left_out = g.bridged_net.items[0];
    };
    const new = runs.items[first_run..];
    if (left_out) |net| for (grid_kinds) |k| try refuseRows(gpa, rs.head(k), net, new, in.unresolved);
    if (networks.bridged_net.items.len != 0) try refuseRows(gpa, rs.head(.p2p_resistance), networks.bridged_net.items[0], new, in.unresolved);
    if (in.unresolved) |list| if (in.process.bridged.len != 0) for (path_kinds) |k| for (rs.head(k).rule.items) |id| for (new) |run| {
        if (run.rule == id and run.outcome == .refused) try list.append(gpa, .{ .rule = id, .net = in.process.bridged[0].net, .certain = false });
    };
    if (in.currents) |c| try recordBudgetsUnused(gpa, d, c, &intent, in.strings, out, runs);
}

// ---- private ----

/// Turns the runs of `head`'s rules from ran to refused over `net`.
fn refuseRows(gpa: Allocator, head: *const RuleHead, net: NetId, runs: []RuleRun, unresolved: ?*std.ArrayList(Unresolved)) Allocator.Error!void {
    for (head.rule.items) |id| for (runs) |*run| {
        if (run.rule != id or run.outcome != .ran) continue;
        run.outcome = .refused;
        if (unresolved) |list| try list.append(gpa, .{ .rule = id, .net = net, .certain = true });
    };
}

/// One `erc.budget_unused` warning per net whose budget the simulated
/// currents replaced, at the net's lowest polygon: measured the net's
/// simulated draw (its average loads' sum, by magnitude), limit the budget
/// no rule read. Its run examines every net the currents reach.
fn recordBudgetsUnused(gpa: Allocator, d: Design, c: *const TerminalCurrents, intent: *const IntentMap, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const rule = report.ruleId(strings, budget_unused_id);
    const r: @import("head.zig").Record = .{ .gpa = gpa, .out = out, .runs = runs, .spared = null };
    const before = out.len();
    var examined: u64 = 0;
    var i: usize = 0;
    while (i < c.net.len) {
        const net = c.net[i];
        var drawn: f64 = 0.0;
        while (i < c.net.len and c.net[i] == net) : (i += 1) drawn += c.avg[i];
        examined += 1;
        const budget = intent.limitsOf(net).budget_current_ua orelse continue;
        try r.netViolations(d, &.{@backingInt(net)}, rule, .warning, .current(.{ .raw = @abs(drawn) }), .current(.{ .raw = budget }));
    }
    try r.run(rule, before, .ran, examined);
}

/// One supply grid built from `intent` and `loads` and solved: what its
/// rules read. The grid is in `work`, its solve in `gpa`.
fn buildAndSolve(work: Allocator, gpa: Allocator, d: Design, intent: *const IntentMap, loads: Loads, process: Process, scratch: *Scratch, grid: *PowerGrid, solution: *PowerSolution) Allocator.Error!Power {
    var diag: PowerDiag = .{};
    power_extract.extractInto(work, d.store, d.nets, d.devices, intent, loads, process, grid, &diag) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => |pe| .{ .failed = pe },
    };
    // Every piece floating, or of an unknown resistance, still has findings
    // to report; nothing at all has none.
    if (grid.isEmpty()) {
        solution.feed_current.clearRetainingCapacity();
        return if (grid.floating_net.items.len + grid.bridged_net.items.len == 0) .no_supply else .{ .solved = .{ .grid = grid, .solution = solution } };
    }
    power_solve.solveInto(gpa, grid, &scratch.solve, solution, &diag) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => |pe| .{ .failed = pe },
    };
    return .{ .solved = .{ .grid = grid, .solution = solution } };
}

fn lessNet(_: void, a: NetId, b: NetId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn dedup(items: []NetId) usize {
    var kept: usize = 0;
    for (items) |n| if (kept == 0 or items[kept - 1] != n) {
        items[kept] = n;
        kept += 1;
    };
    return kept;
}
