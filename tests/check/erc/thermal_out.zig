//! What a `thermal_map` row leaves for the report and takes from a caller
//! (thermal/out.zig, catalog ERC-E15): the wire table against the row's
//! own findings, the cells against the map's heat balance, and a caller's
//! heat against the closed form of the wire it warms.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const thermal = erc.thermal;
const ThermalMapTable = thermal.tables.ThermalMapTable;
const ThermalOut = thermal.out.ThermalOut;
const Heat = thermal.out.Heat;
const PowerGrid = erc.power_grid.PowerGrid;

const sink_k = 358.15;
/// thermal_rule.zig's stack: a 1 µm cell, a 1 µm substrate of 100 W/mK
/// under layer 0's 1 µm slab of 0.4 W/mK; series halves t / 2kA by hand.
const area = 1e-12;
const r_sink = 1e-6 / (2.0 * 100.0 * area);
const r_wire = r_sink + 1e-6 / (2.0 * 0.4 * area);

// ---- private ----

/// One `thermal_map` row on layer 0 with `tcr` and `max_k`.
fn mapTable(id: geom.StrId, tcr: f64, max_k: f64) !ThermalMapTable {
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
    try t.max_iterations.append(gpa, 200);
    return t;
}

/// The row over `grid` on a die `width` nm wide, with `heat`, its map
/// copied into `out`.
fn runMap(sink: *common.Sink, grid: *const PowerGrid, t: *const ThermalMapTable, width: i64, heat: Heat, out: *ThermalOut) !std.meta.Tag(thermal.check.MapRead) {
    var solution = try common.solve(grid);
    defer solution.deinit(gpa);
    var intent = try common.declaredSupplies(@fromBackingInt(0), @fromBackingInt(1), 1_800.0);
    defer intent.deinit(gpa);
    var height = [_]f64{0.0};
    var thickness = [_]f64{1_000.0};
    const stack: ingest.deck.ProcessStack = .{ .height_nm = &height, .thickness_nm = &thickness };
    const connectivity: ingest.deck.Connectivity = .{};
    const process: erc.power_grid.Process = .{ .grid = common.manufacturingGrid(), .stack = &stack, .connectivity = &connectivity };
    const power: erc.power_grid.Power = .{ .solved = .{ .grid = grid, .solution = &solution } };
    var coupled: thermal.couple.Coupled = .{};
    defer coupled.deinit(gpa);
    const die: geom.Bbox = .{ .xlo = 0, .ylo = 0, .xhi = width, .yhi = 1_000 };
    return try thermal.check.checkThermalMap(sink.record(), power, &intent, process, die, t, heat, &coupled, out);
}

/// A chain of `n` 1 Ω wires along x from a pad at 1800 mV, node `k` at
/// `500 + 1000 k` nm drawing `100 k` µA: wires one per cell, at unequal
/// temperatures, all warming each other.
fn chain(n: u32) !PowerGrid {
    var b: common.GridBuilder = .{};
    errdefer b.grid.deinit(gpa);
    for (0..n + 1) |k| _ = try b.node(500 + 1_000 * @as(i64, @intCast(k)), 1_800.0, 100.0 * @as(f64, @floatFromInt(k)));
    try b.pad(0, 1_800.0);
    for (0..n) |k| try b.edge(@intCast(k), @intCast(k + 1), 1.0);
    return b.grid;
}

test "the wire table holds exactly the temperatures the row's findings measure" {
    // Oracle: the row's own findings, a second reading of the same
    // co-solve: with the limit midway between the coolest and the hottest
    // wire, every wire over it is a finding, in wire order, at the wire's
    // first node, measuring the very temperature its table row holds (the
    // same f64), and no other wire is. Each finding's own value was proven
    // against the closed form in thermal_rule.zig.
    var grid = try chain(6);
    defer grid.deinit(gpa);
    const id = common.rule(91);
    var limit: f64 = 1e6;
    for (0..2) |pass| {
        var t = try mapTable(id, 0.0039, limit);
        defer erc.rule_set.deinitTable(gpa, &t);
        var sink: common.Sink = .{};
        defer sink.deinit();
        var out: ThermalOut = .{};
        defer out.deinit(gpa);
        try testing.expect(try runMap(&sink, &grid, &t, 7_000, .{}, &out) == .ready);
        try testing.expect(out.solved);
        try testing.expectEqual(id, out.rule);
        try testing.expectEqual(grid.edgeCount(), out.wireCount());
        if (pass == 0) {
            try testing.expectEqual(0, sink.out.len());
            const lo = std.mem.min(f64, out.wire_k.items);
            const hi = std.mem.max(f64, out.wire_k.items);
            try testing.expect(hi - lo > 1e-3);
            limit = (lo + hi) / 2.0;
            continue;
        }
        var found: u32 = 0;
        for (out.wire_k.items, out.wire_from.items) |kelvin, from| {
            if (!(kelvin > limit)) continue;
            try testing.expect(found < sink.out.len());
            const f = sink.out.get(found);
            try testing.expectEqual(kelvin, f.measured.float());
            try testing.expectEqual(from, f.at);
            found += 1;
        }
        try testing.expect(found > 0 and found < out.wireCount());
        try testing.expectEqual(sink.out.len(), found);
    }
}

test "the copied map's cells carry away exactly the heat put into them" {
    // Oracle: conservation of energy on the copied cells alone, worked from
    // the copied stack by hand: every substrate cell loses (T − T_sink) over
    // t / 2kA to the sink, the top is adiabatic, so their sum is the total
    // of the copied cell powers, within the solve's residual (1e-10 of the
    // power, by the conjugate gradient's stop).
    var grid = try chain(6);
    defer grid.deinit(gpa);
    const id = common.rule(92);
    var t = try mapTable(id, 0.0039, 1e6);
    defer erc.rule_set.deinitTable(gpa, &t);
    var sink: common.Sink = .{};
    defer sink.deinit();
    var out: ThermalOut = .{};
    defer out.deinit(gpa);
    try testing.expect(try runMap(&sink, &grid, &t, 7_000, .{ .at = &.{.{ .x = 2_500, .y = 500 }}, .watts = &.{0.002} }, &out) == .ready);
    const per_slab = out.nx * out.ny;
    try testing.expectEqual(@as(usize, 2 * per_slab), out.cell_k.items.len);
    const a = 1e-6;
    const g_sink = a * a / (out.thickness_m.items[0] / (2.0 * out.conductivity.items[0]));
    var leaving: f64 = 0.0;
    for (out.cell_k.items[0..per_slab]) |kelvin| leaving += g_sink * (kelvin - out.sink_k);
    var put: f64 = 0.0;
    for (out.cell_w.items) |w| put += w;
    try testing.expect(put > 0.002);
    try testgen.assertClose("heat out", leaving, put, 1e-8 * put);
}

test "a caller's heat under a wire lifts it by its power over the sink path" {
    // Oracle: superposition on thermal_couple.zig's closed form with no
    // temperature coefficient (the network is then linear in its sources):
    // P watts in the substrate cell under the wire add P · t / 2kA to the
    // substrate cell, and so to the wire above it.
    const i = 7e-3;
    const base = i * 1.8 * r_sink + i * i * 1.0 * r_wire;
    for ([_]f64{ 0.0, 0.001, 0.004 }) |p| {
        var b: common.GridBuilder = .{};
        defer b.grid.deinit(gpa);
        _ = try b.node(200, 1_800.0, 0.0);
        _ = try b.node(800, 1_800.0, 7_000.0);
        try b.pad(0, 1_800.0);
        try b.edge(0, 1, 1.0);
        const id = common.rule(93);
        var t = try mapTable(id, 0.0, 1e6);
        defer erc.rule_set.deinitTable(gpa, &t);
        var sink: common.Sink = .{};
        defer sink.deinit();
        var out: ThermalOut = .{};
        defer out.deinit(gpa);
        try testing.expect(try runMap(&sink, &b.grid, &t, 1_000, .{ .at = &.{.{ .x = 400, .y = 300 }}, .watts = &.{p} }, &out) == .ready);
        const want = base + p * r_sink;
        try testgen.assertClose("the wire", out.wire_k.items[0] - sink_k, want, 1e-8 * want);
    }
}
