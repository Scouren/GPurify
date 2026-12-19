//! Statistical electromigration in FIT (thermal/fit.zig and `em_thermal`'s
//! budget, catalog ERC-E13): each wire's lognormal failure probability
//! against the standard normal table, the weakest-link sum over identical
//! wires, the budget's listing by hand, and the sum's independence of the
//! order the wires come in.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const report = check.report;
const el = erc.electrical.tables;
const fit = erc.thermal.fit;

/// Φ⁻¹(0.025) and Φ(-2), from Abramowitz and Stegun Table 26.1 (to the
/// digits the C library's `erfc` gives).
const z_limit = -1.959_963_984_540_054;
const phi_minus_two = 0.022_750_131_948_179_21;

// ---- private ----

/// An `em_thermal` row on layer 0 at its reference temperature, 2000 µA per
/// µm, with the limit at 2.5 % failed and σ set so a wire at half its limit
/// sits at z = −2; no Blech exemption, no chip probability finding; a FIT
/// budget over `lifetime_h` hours.
fn fitTable(id: geom.StrId, lifetime_h: f64, max_fit: f64) !el.EmThermalTable {
    var t: el.EmThermalTable = .{ .head = try common.head(id) };
    try t.layer_start.appendSlice(gpa, &.{ 0, 1 });
    try t.layer.append(gpa, @fromBackingInt(0));
    try t.max_density.append(gpa, .{ .raw = 2_000.0 });
    try t.max_current_per_cut.append(gpa, .{ .raw = 50.0 });
    try t.blech_limit.append(gpa, .{ .raw = 1e-6 });
    try t.reference_temperature.append(gpa, .{ .raw = 378.15 });
    try t.activation_energy_ev.append(gpa, 0.9);
    try t.current_exponent.append(gpa, 2.0);
    try t.thermal_conductivity.append(gpa, 1.0);
    try t.heat_spreading.append(gpa, 0.88);
    // n ln(1/2) / σ = z_wire − z_limit.
    try t.sigma.append(gpa, 2.0 * @log(0.5) / (-2.0 - z_limit));
    try t.limit_failure.append(gpa, 0.025);
    try t.max_failure.append(gpa, 1.0);
    try t.lifetime_h.append(gpa, lifetime_h);
    try t.max_fit.append(gpa, max_fit);
    return t;
}

/// The row over `grid` at 105 °C, no self-heating (no layer heights).
fn runFit(sink: *common.Sink, grid: *const erc.power_grid.PowerGrid, t: *const el.EmThermalTable) !void {
    var solution = try common.solve(grid);
    defer solution.deinit(gpa);
    var intent = try common.declaredSupplies(@fromBackingInt(0), @fromBackingInt(1), 1_800.0);
    defer intent.deinit(gpa);
    try erc.electrical.checkEmThermal(sink.record(), .{ .solved = .{ .grid = grid, .solution = &solution } }, &intent, common.manufacturingGrid(), .{ .raw = 378.15 }, t, &.{}, .none);
}

test "a wire's FIT is its lognormal failure probability over the rated lifetime" {
    // Oracle: the standard normal table. A wire at half its limit, with the
    // limit at the 2.5 % point and σ = 2 ln ½ / (−2 − Φ⁻¹(0.025)), sits at
    // z = −2 and fails within the lifetime with probability Φ(−2); its rate
    // over 10⁵ hours is 10⁹ Φ(−2) / 10⁵ FIT. N such wires in parallel fail
    // N times as often (weakest link, the rates add): the chip's finding
    // measures N times one, against a budget a part in a million under it.
    const one = 1e9 * phi_minus_two / 1e5;
    for ([_]u32{ 1, 2, 5 }) |n| {
        const chip = @as(f64, @floatFromInt(n)) * one;
        var grid = try common.parallelBundle(n, 1.0, 1_800.0, 1_000.0 * @as(f64, @floatFromInt(n)));
        defer grid.deinit(gpa);
        const id = common.rule(61);
        var t = try fitTable(id, 1e5, chip * (1.0 - 1e-6));
        defer erc.rule_set.deinitTable(gpa, &t);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try runFit(&sink, &grid, &t);
        try testing.expectEqual(@as(u64, n), (try common.runOf(sink.runs.items, id)).examined);
        // The chip, nowhere, then every wire: a tie is listed whole.
        try testing.expectEqual(n + 1, sink.out.len());
        var chips: u32 = 0;
        for (0..sink.out.len()) |row| {
            const f = sink.out.get(@intCast(row));
            if (f.layer == report.no_layer) {
                chips += 1;
                try testgen.assertCloseRelative("the chip's FIT", f.measured.float(), chip, 1e-9);
            } else {
                try testgen.assertCloseRelative("a wire's FIT", f.measured.float(), one, 1e-9);
                try testgen.assertCloseRelative("its share", f.limit.float(), chip * (1.0 - 1e-6) / @as(f64, @floatFromInt(n)), 1e-12);
            }
        }
        try testing.expectEqual(@as(u32, 1), chips);
        // A budget a part in a million over the chip's rate: nothing.
        t.max_fit.items[0] = chip * (1.0 + 1e-6);
        var clean: common.Sink = .{};
        defer clean.deinit();
        try runFit(&clean, &grid, &t);
        try testing.expectEqual(@as(u32, 0), clean.out.len());
    }
}

test "the budget lists the wires that spend most of it" {
    // Oracle: hand-worked. Rates 5, 1, 3, 1, 0.5 FIT against a budget of 6:
    // the chip's 10.5 is over it, an even share is 1.2, and the listing
    // takes 5 then 3 (8, over half of 10.5) and stops. Four rates of 2
    // against 4: all four, a tie listed whole. Within budget: none.
    var listed: std.ArrayList(u32) = .empty;
    defer listed.deinit(gpa);
    try testing.expectEqual(@as(f64, 10.5), try fit.budgetInto(gpa, &.{ 5, 1, 3, 1, 0.5 }, 6.0, &listed));
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, listed.items);
    try testing.expectEqual(@as(f64, 8.0), try fit.budgetInto(gpa, &.{ 2, 2, 2, 2 }, 4.0, &listed));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3 }, listed.items);
    try testing.expectEqual(@as(f64, 10.5), try fit.budgetInto(gpa, &.{ 5, 1, 3, 1, 0.5 }, 10.5, &listed));
    try testing.expectEqual(@as(usize, 0), listed.items.len);
    try testing.expectEqual(@as(f64, 1e9 * 0.25 / 2e4), fit.fitOf(0.25, 2e4));
}

test "the chip's FIT and its listing do not depend on the wires' order" {
    // Oracle: a metamorphic law: the sum and the listing are functions of
    // the set of wires, so any permutation of the same rates gives the
    // same total, to the bit, and lists the same wires (mapped back).
    var rng = testgen.Rng.init(7);
    var listed: std.ArrayList(u32) = .empty;
    defer listed.deinit(gpa);
    var again: std.ArrayList(u32) = .empty;
    defer again.deinit(gpa);
    for (0..50) |_| {
        const n = 1 + rng.below(40);
        const rate = try gpa.alloc(f64, n);
        defer gpa.free(rate);
        // Coarse values, so ties occur.
        for (rate) |*v| v.* = @as(f64, @floatFromInt(rng.below(6))) * 0.1 + rng.unit() * @as(f64, @floatFromInt(rng.below(2)));
        const budget = rng.unit() * 3.0;
        const total = try fit.budgetInto(gpa, rate, budget, &listed);
        const order = try gpa.alloc(u32, n);
        defer gpa.free(order);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        for (0..n) |i| std.mem.swap(u32, &order[i], &order[i + rng.below(n - i)]);
        const shuffled = try gpa.alloc(f64, n);
        defer gpa.free(shuffled);
        for (shuffled, order) |*s, o| s.* = rate[o];
        const shuffled_total = try fit.budgetInto(gpa, shuffled, budget, &again);
        try testing.expectEqual(@as(u64, @bitCast(total)), @as(u64, @bitCast(shuffled_total)));
        for (again.items) |*a| a.* = order[a.*];
        std.mem.sortUnstable(u32, listed.items, {}, std.sort.asc(u32));
        std.mem.sortUnstable(u32, again.items, {}, std.sort.asc(u32));
        try testing.expectEqualSlices(u32, listed.items, again.items);
    }
}
