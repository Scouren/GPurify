//! The `thermal_map` rule and `em_thermal` reading its map (catalog
//! ERC-E15, ERC-E13, ERC-E26 of the gap report), on tables built by hand:
//! a hot wire against the closed form of a resistor heating itself, the
//! runaway and pass-cap findings, `em_thermal` derated at the map's
//! temperature by Black's equation, and the rows that fail closed.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const report = check.report;
const el = erc.electrical.tables;
const thermal = erc.thermal;
const ThermalMapTable = thermal.tables.ThermalMapTable;
const PowerGrid = erc.power_grid.PowerGrid;

/// Boltzmann's constant in eV/K (CODATA 2018).
const k_ev: f64 = 8.617_333_262e-5;
const sink_k = 358.15;
/// The stack of every case: a 1 µm substrate of 100 W/mK, then layer 0
/// from the substrate's top to 1 µm, of 0.4 W/mK; a 1 µm cell. Its wire
/// slab's cell sits `r_wire` K/W over the substrate's, which sits `r_sink`
/// over the sink (series halves t / 2kA, by hand).
const area = 1e-12;
const r_sink = 1e-6 / (2.0 * 100.0 * area);
const r_wire = r_sink + 1e-6 / (2.0 * 0.4 * area);

// ---- private ----

/// One `thermal_map` row on layer 0.
fn mapTable(id: geom.StrId, tcr: f64, max_k: f64, max_iterations: u32) !ThermalMapTable {
    var t: ThermalMapTable = .{ .head = try common.head(id) };
    try t.layer_start.appendSlice(gpa, &.{ 0, 1 });
    try t.layer.append(gpa, @fromBackingInt(0));
    try t.conductivity.append(gpa, 0.4);
    try t.tcr.append(gpa, tcr);
    try t.cell.append(gpa, 1_000);
    try t.substrate_thickness.append(gpa, 1_000);
    try t.substrate_conductivity.append(gpa, 100.0);
    try t.sink_temperature.append(gpa, .{ .raw = sink_k });
    try t.ambient_temperature.append(gpa, .{ .raw = sink_k });
    try t.film_coefficient.append(gpa, 0.0);
    try t.device_thermal_resistance.append(gpa, 0.0);
    try t.max_temperature.append(gpa, .{ .raw = max_k });
    try t.tolerance.append(gpa, 1e-6);
    try t.max_iterations.append(gpa, max_iterations);
    return t;
}

/// One wire of 1 Ω from a pad at 1800 mV to a load of `load_ua`, in the
/// die's one cell.
fn oneWire(load_ua: f64) !PowerGrid {
    var b: common.GridBuilder = .{};
    errdefer b.grid.deinit(gpa);
    _ = try b.node(200, 1_800.0, 0.0);
    _ = try b.node(800, 1_800.0, load_ua);
    try b.pad(0, 1_800.0);
    try b.edge(0, 1, 1.0);
    return b.grid;
}

/// The closed form of `thermal_couple.zig`'s `closedForm`: the wire's rise
/// with the device's power I (V − I R) under it.
fn wireRise(i_ua: f64, alpha: f64) f64 {
    const i = i_ua * 1e-6;
    return (i * 1.8 * r_sink + i * i * r_wire) / (1.0 - alpha * i * i * r_wire);
}

/// The map over `grid` and then `em_thermal` (when `em` is given) reading
/// it, both into `sink`; returns what the map gave.
fn runBoth(sink: *common.Sink, grid: *const PowerGrid, t: *const ThermalMapTable, em: ?*const el.EmThermalTable, height_nm: []const f64, thickness_nm: []const f64) !std.meta.Tag(thermal.check.MapRead) {
    var solution = try common.solve(grid);
    defer solution.deinit(gpa);
    var intent = try common.declaredSupplies(@fromBackingInt(0), @fromBackingInt(1), 1_800.0);
    defer intent.deinit(gpa);
    const stack: ingest.deck.ProcessStack = .{ .height_nm = @constCast(height_nm), .thickness_nm = @constCast(thickness_nm) };
    const connectivity: ingest.deck.Connectivity = .{};
    const process: erc.power_grid.Process = .{ .grid = common.manufacturingGrid(), .stack = &stack, .connectivity = &connectivity };
    const power: erc.power_grid.Power = .{ .solved = .{ .grid = grid, .solution = &solution } };
    var coupled: thermal.couple.Coupled = .{};
    defer coupled.deinit(gpa);
    const die: geom.Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 1_000, .yhi = 1_000 };
    const mapped = try thermal.check.checkThermalMap(sink.record(), power, &intent, process, die, t, .{}, &coupled, null);
    if (em) |e| try erc.electrical.checkEmThermal(sink.record(), power, &intent, common.manufacturingGrid(), .{ .raw = sink_k }, e, height_nm, mapped);
    return mapped;
}

/// An `em_thermal` row on layer 0 rated at 85 °C, Ea 0.9 eV, n 2, with
/// `density_am` A/m; no Blech exemption, no chip or FIT finding.
fn emTable(id: geom.StrId, density_am: f64) !el.EmThermalTable {
    var t: el.EmThermalTable = .{ .head = try common.head(id) };
    try t.layer_start.appendSlice(gpa, &.{ 0, 1 });
    try t.layer.append(gpa, @fromBackingInt(0));
    try t.max_density.append(gpa, .{ .raw = density_am });
    try t.max_current_per_cut.append(gpa, .{ .raw = 50.0 });
    try t.blech_limit.append(gpa, .{ .raw = 1e-6 });
    try t.reference_temperature.append(gpa, .{ .raw = sink_k });
    try t.activation_energy_ev.append(gpa, 0.9);
    try t.current_exponent.append(gpa, 2.0);
    try t.thermal_conductivity.append(gpa, 1.0);
    try t.heat_spreading.append(gpa, 0.88);
    try t.sigma.append(gpa, 0.5);
    try t.limit_failure.append(gpa, 0.001);
    try t.max_failure.append(gpa, 1.0);
    try t.lifetime_h.append(gpa, null);
    try t.max_fit.append(gpa, null);
    return t;
}

test "a wire hotter than the map's limit is found at its closed-form temperature" {
    // Oracle: the closed form of a resistor heating itself under constant
    // current with its device's power under it (thermal_couple.zig's
    // `closedForm`, by hand): a limit a millikelvin under it flags the wire
    // once, measured at that temperature; a millikelvin over, nothing.
    const alpha = 0.004;
    const hot = sink_k + wireRise(7_000.0, alpha);
    for ([_]struct { f64, u32 }{ .{ hot - 1e-3, 1 }, .{ hot + 1e-3, 0 } }) |c| {
        var grid = try oneWire(7_000.0);
        defer grid.deinit(gpa);
        const id = common.rule(71);
        var t = try mapTable(id, alpha, c[0], 200);
        defer erc.rule_set.deinitTable(gpa, &t);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try testing.expect(try runBoth(&sink, &grid, &t, null, &.{0.0}, &.{1_000.0}) == .ready);
        const run = try common.runOf(sink.runs.items, id);
        try testing.expectEqual(report.Outcome.ran, run.outcome);
        try testing.expectEqual(@as(u64, 1), run.examined);
        try testing.expectEqual(c[1], sink.out.len());
        if (c[1] == 1) try testgen.assertClose("the wire", sink.out.get(0).measured.float(), hot, 1e-5);
    }
}

test "a map that runs away or stops at its cap is a finding and em_thermal refuses" {
    // Oracle: the closed form's denominator and the recurrence by hand
    // (thermal_couple.zig): past 1 − α I² R₀ θ = 0 the changes grow by
    // a = α I² R₀ θ a pass; three passes of a converging case end on a
    // change c a². Either way the map is no temperature to derate at, so
    // the `em_thermal` row reading it refuses.
    const i = 7e-3;
    const a_run = 1.5;
    const a_cap = 0.004 * i * i * r_wire;
    const c = (i * 1.8 * r_sink + i * i * r_wire);
    for ([_]struct { f64, u32, f64, f64 }{ .{ a_run / (i * i * r_wire), 200, a_run, 1.0 }, .{ 0.004, 3, c * a_cap * a_cap, 1e-6 } }) |case| {
        var grid = try oneWire(7_000.0);
        defer grid.deinit(gpa);
        const id = common.rule(72);
        var t = try mapTable(id, case[0], 1e9, case[1]);
        defer erc.rule_set.deinitTable(gpa, &t);
        const em_id = common.rule(73);
        var em = try emTable(em_id, 1e9);
        defer erc.rule_set.deinitTable(gpa, &em);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try testing.expect(try runBoth(&sink, &grid, &t, &em, &.{0.0}, &.{1_000.0}) == .failed);
        try testing.expectEqual(@as(u32, 1), sink.out.len());
        const f = sink.out.get(0);
        try testgen.assertCloseRelative("the finding", f.measured.float(), case[2], 1e-6);
        try testing.expectEqual(case[3], f.limit.float());
        try testing.expectEqual(report.Outcome.refused, (try common.runOf(sink.runs.items, em_id)).outcome);
    }
}

test "em_thermal derates each wire to its temperature in the map" {
    // Oracle: Black's equation by hand, J(T) = J(T_ref) exp(Eₐ/(n k)
    // (1/T − 1/T_ref)), at the closed-form temperature of the wire: the
    // finding's limit is the 1 µm wire's rated current at that temperature,
    // and the wire, rated for 8 mA at 85 °C, fails at it carrying 7 mA.
    const alpha = 0.004;
    const hot = sink_k + wireRise(7_000.0, alpha);
    var grid = try oneWire(7_000.0);
    defer grid.deinit(gpa);
    var t = try mapTable(common.rule(74), alpha, 1e9, 200);
    defer erc.rule_set.deinitTable(gpa, &t);
    const em_id = common.rule(75);
    var em = try emTable(em_id, 8_000.0);
    defer erc.rule_set.deinitTable(gpa, &em);
    var sink: common.Sink = .{};
    defer sink.deinit();
    try testing.expect(try runBoth(&sink, &grid, &t, &em, &.{0.0}, &.{1_000.0}) == .ready);
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    const f = sink.out.get(0);
    const derate = @exp(0.9 / (2.0 * k_ev) * (1.0 / hot - 1.0 / sink_k));
    try testgen.assertCloseRelative("the derated limit", f.limit.float(), 8_000.0 * derate, 1e-6);
    try testgen.assertCloseRelative("the current", f.measured.float(), 7_000.0, 1e-9);
}

test "a map without a slab for every current refuses, and so does em_thermal" {
    // Oracle: the contract (fail closed). A wire on a layer the row does
    // not list has heat with nowhere to go; a listed layer with no stated
    // thickness has no slab. Each refuses the row and the map, and the
    // `em_thermal` row reading the map refuses with it.
    for ([_]struct { geom.LayerId, f64 }{ .{ @fromBackingInt(1), 1_000.0 }, .{ @fromBackingInt(0), 0.0 } }) |c| {
        var b: common.GridBuilder = .{};
        defer b.grid.deinit(gpa);
        _ = try b.node(200, 1_800.0, 0.0);
        _ = try b.node(800, 1_800.0, 100.0);
        try b.pad(0, 1_800.0);
        try b.edgeOn(c[0], 0, 1, 1.0);
        const id = common.rule(76);
        var t = try mapTable(id, 0.0, 1e9, 10);
        defer erc.rule_set.deinitTable(gpa, &t);
        const em_id = common.rule(77);
        var em = try emTable(em_id, 1e9);
        defer erc.rule_set.deinitTable(gpa, &em);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try testing.expect(try runBoth(&sink, &b.grid, &t, &em, &.{ 0.0, 0.0 }, &.{ c[1], 1_000.0 }) == .failed);
        try testing.expectEqual(report.Outcome.refused, (try common.runOf(sink.runs.items, id)).outcome);
        try testing.expectEqual(report.Outcome.refused, (try common.runOf(sink.runs.items, em_id)).outcome);
        try testing.expectEqual(@as(u32, 0), sink.out.len());
    }
}
