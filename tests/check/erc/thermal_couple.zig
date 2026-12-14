//! The electro-thermal co-solve (thermal/couple.zig, catalog ERC-E15)
//! against the closed form of a resistor heating itself under a constant
//! current (Kitchin 1995), its runaway, the conservation of the power the
//! feeds deliver, superposition of two wires' heat, and a device's own
//! thermal resistance.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const assertClose = testgen.assertClose;
const thermal = check.erc.thermal;
const Stack = thermal.map.Stack;
const Coupled = thermal.couple.Coupled;
const Coupling = thermal.couple.Coupling;
const Verdict = thermal.couple.Verdict;
const PowerGrid = check.erc.power_grid.PowerGrid;
const PowerDiag = check.erc.power_grid.PowerDiag;

/// The two-slab stack every case here uses: a 1 µm cell, a 1 µm substrate
/// of 100 W/mK under a 1 µm wire slab of 0.4 W/mK, the sink at 85 °C.
const thickness = [_]f64{ 1e-6, 1e-6 };
const conductivity = [_]f64{ 100.0, 0.4 };
const area = 1e-12;
const sink_k = 358.15;
/// The substrate cell to the sink, and the wire slab's cell to the
/// substrate's, K/W: series halves of each slab, t / 2kA.
const r_sink = thickness[0] / (2.0 * conductivity[0] * area);
const r_wire = thickness[0] / (2.0 * conductivity[0] * area) + thickness[1] / (2.0 * conductivity[1] * area);

// ---- private ----

fn stackOf(nx: u32) Stack {
    return .{ .grid = common.manufacturingGrid(), .origin = .{ .x = 0, .y = 0 }, .cell = 1_000, .nx = nx, .ny = 1, .thickness_m = &thickness, .conductivity = &conductivity, .sink_k = sink_k, .film = 0.0, .ambient_k = sink_k };
}

/// One wire of `ohm` Ω in one cell, from a pad at `pad_mv` to a node
/// drawing `load_ua`: a constant current.
fn oneWire(ohm: f64, pad_mv: f64, load_ua: f64) !PowerGrid {
    var b: common.GridBuilder = .{};
    errdefer b.grid.deinit(gpa);
    _ = try b.node(200, pad_mv, 0.0);
    _ = try b.node(800, pad_mv, load_ua);
    try b.pad(0, pad_mv);
    try b.edge(0, 1, ohm);
    return b.grid;
}

/// The co-solve of `grid` on `s`, the wire layer 0 in slab 1.
fn coupled(grid: *const PowerGrid, s: Stack, tcr: f64, device_k_per_w: f64, tolerance_k: f64, max_iterations: u32, out: *Coupled) !Verdict {
    var diag: PowerDiag = .{};
    const c: Coupling = .{ .slab_of_layer = &.{1}, .tcr = &.{tcr}, .device_k_per_w = device_k_per_w, .tolerance_k = tolerance_k, .max_iterations = max_iterations };
    return thermal.couple.coupleInto(gpa, grid, s, c, out, &diag);
}

/// The rise of a wire carrying `i` µA from a pad at `v` mV through `r0` Ω
/// with coefficient `alpha`, worked by hand: the wire's heat `I² R` crosses
/// `r_wire` then `r_sink`, and the device at its end, whose power is
/// `I (V − I R)`, crosses `r_sink`; so the substrate cell rises by
/// `I V r_sink` whatever R is, and
/// `θ = (I V r_sink + I² R₀ r_wire) / (1 − α I² R₀ r_wire)`.
fn closedForm(i_ua: f64, v_mv: f64, r0: f64, alpha: f64) struct { rise: f64, a: f64 } {
    const i = i_ua * 1e-6;
    const v = v_mv * 1e-3;
    const a = alpha * i * i * r0 * r_wire;
    return .{ .rise = (i * v * r_sink + i * i * r0 * r_wire) / (1.0 - a), .a = a };
}

test "a wire heating itself under constant current meets its closed form" {
    // Oracle: the steady temperature of a resistor heating itself under a
    // constant current, T = T₀ + I² R₀ θ / (1 − α I² R₀ θ) (Kitchin 1995),
    // with the device term of `closedForm`; at a 0 V pad the device makes
    // no net heat and the form is Kitchin's exactly. Picard's iterates
    // approach it geometrically with ratio a, so the last is within
    // tolerance · a / (1 − a) of the fixed point.
    const tolerance_k = 1e-6;
    for ([_][2]f64{ .{ 1_800.0, 0.004 }, .{ 0.0, 0.004 }, .{ 1_800.0, -0.002 }, .{ 900.0, 0.0 } }) |c| {
        var grid = try oneWire(1.0, c[0], 7_000.0);
        defer grid.deinit(gpa);
        var out: Coupled = .{};
        defer out.deinit(gpa);
        const verdict = try coupled(&grid, stackOf(1), c[1], 0.0, tolerance_k, 200, &out);
        try testing.expect(verdict == .converged);
        const want = closedForm(7_000.0, c[0], 1.0, c[1]);
        try testing.expect(want.a < 1.0);
        try assertClose("the wire", out.edge_k.items[0] - sink_k, want.rise, tolerance_k * @abs(want.a) / (1.0 - @abs(want.a)) + 1e-9 * want.rise);
        try assertClose("its resistance", out.resistance.items[0].raw, 1.0 + c[1] * (out.edge_k.items[0] - sink_k), 1e-6);
    }
}

test "a wire past its runaway point is reported, never solved" {
    // Oracle: the same closed form's denominator, 1 − α I² R₀ θ ≤ 0: no
    // steady state exists, and the iterates' changes grow by the ratio a
    // each pass (the iteration is linear in the rise), so the second pass's
    // change over the first's is a.
    for ([_]f64{ 0.0, 1_800.0 }) |pad_mv| for ([_]f64{ 1.0, 1.5 }) |target| {
        const alpha = target / (7e-3 * 7e-3 * r_wire);
        var grid = try oneWire(1.0, pad_mv, 7_000.0);
        defer grid.deinit(gpa);
        var out: Coupled = .{};
        defer out.deinit(gpa);
        const verdict = try coupled(&grid, stackOf(1), alpha, 0.0, 1e-6, 200, &out);
        try testing.expect(verdict == .runaway);
        try assertClose("the growth", verdict.runaway, target, 1e-9 * target);
    };
}

test "a co-solve stopped at its cap says so with its last change" {
    // Oracle: the iterates of the linear recurrence θₖ = c + a θₖ₋₁ from
    // θ₀ = 0, worked by hand: the k-th change is c aᵏ⁻¹, so a cap of three
    // passes ends on c a².
    var grid = try oneWire(1.0, 1_800.0, 7_000.0);
    defer grid.deinit(gpa);
    var out: Coupled = .{};
    defer out.deinit(gpa);
    const alpha = 0.004;
    const want = closedForm(7_000.0, 1_800.0, 1.0, alpha);
    const first = want.rise * (1.0 - want.a);
    const verdict = try coupled(&grid, stackOf(1), alpha, 0.0, 1e-6, 3, &out);
    try testing.expect(verdict == .capped);
    try assertClose("the last change", verdict.capped, first * want.a * want.a, 1e-9 * first);
}

test "the heat the map carries away is the power the pads deliver" {
    // Oracle: Tellegen's theorem and conservation of energy, summed here
    // from the solved pad voltages and the branch currents at the pads on
    // one side, and from the solved cell temperatures and the sink's
    // conductances on the other; the solves' residuals bound the gap.
    for (1..9) |seed| {
        var grid = try common.randomGrid(seed, 24, 12);
        defer grid.deinit(gpa);
        var out: Coupled = .{};
        defer out.deinit(gpa);
        const verdict = try coupled(&grid, stackOf(8), 0.0039, 0.0, 1e-6, 100, &out);
        try testing.expect(verdict == .converged);
        var delivered: f64 = 0.0;
        for (grid.source_node.items, grid.source_voltage.items) |pad, v| {
            var leaving = grid.node_load.items[pad].raw;
            for (grid.edge_from.items, grid.edge_to.items, out.solution.branch_current.items) |from, to, i| {
                if (from == pad) leaving += i.raw;
                if (to == pad) leaving -= i.raw;
            }
            delivered += v.raw * leaving * 1e-9;
        }
        var carried: f64 = 0.0;
        for (out.cell_k.items[0..8]) |t| carried += (t - sink_k) / r_sink;
        try testgen.assertCloseRelative("energy", carried, delivered, 1e-8);
    }
}

test "two wires' heat adds, so a neighbour's current warms a wire" {
    // Oracle: superposition. With α = 0 the map is linear in its sources,
    // and each wire's current is fixed by its own load: every cell's rise
    // with both wires carrying current is its rise with only the first
    // plus its rise with only the second. The second's part in the first
    // wire's cell is positive (heat spreads to the next cell), so the first
    // wire runs hotter beside a loaded neighbour.
    const loads = [_][2]f64{ .{ 6_000.0, 0.0 }, .{ 0.0, 9_000.0 }, .{ 6_000.0, 9_000.0 } };
    var rises: [3][4]f64 = undefined;
    var wire: [3]f64 = undefined;
    for (loads, &rises, &wire) |l, *rise, *w| {
        var b: common.GridBuilder = .{};
        defer b.grid.deinit(gpa);
        _ = try b.node(100, 1_800.0, 0.0);
        _ = try b.node(900, 1_800.0, l[0]);
        _ = try b.node(1_100, 1_800.0, 0.0);
        _ = try b.node(1_900, 1_800.0, l[1]);
        try b.pad(0, 1_800.0);
        try b.pad(2, 1_800.0);
        try b.edge(0, 1, 2.0);
        try b.edge(2, 3, 2.0);
        var out: Coupled = .{};
        defer out.deinit(gpa);
        try testing.expect(try coupled(&b.grid, stackOf(2), 0.0, 0.0, 1e-9, 10, &out) == .converged);
        for (rise, out.cell_k.items) |*r, t| r.* = t - sink_k;
        w.* = out.edge_k.items[0];
    }
    for (rises[2], rises[0], rises[1]) |both, first, second| try assertClose("superposed", both, first + second, 1e-9 * both);
    // Slab 1, cell 0: the first wire's cell.
    try testing.expect(rises[1][2] > 0.0);
    try testing.expect(wire[2] > wire[0]);
}

test "a device's own thermal resistance raises the wires on its node" {
    // Oracle: closed form by hand. The device's power I (V − I R) sits in
    // the substrate cell, which rises by I V r_sink (as in `closedForm`);
    // the device runs θ_dev = P_dev K/W above that, and the wire on its
    // node at the device's temperature when that is the hotter.
    const k_per_w = 1e4;
    var grid = try oneWire(1.0, 1_800.0, 1_000.0);
    defer grid.deinit(gpa);
    var out: Coupled = .{};
    defer out.deinit(gpa);
    try testing.expect(try coupled(&grid, stackOf(1), 0.0, k_per_w, 1e-9, 10, &out) == .converged);
    const i = 1e-3;
    const device = i * (1.8 - i * 1.0);
    try assertClose("the device", out.edge_k.items[0] - sink_k, i * 1.8 * r_sink + device * k_per_w, 1e-9 * device * k_per_w);
}

test "an edge on a layer the map holds no slab for refuses" {
    // Oracle: the contract. A current on a layer with no slab is heat with
    // nowhere to go; the co-solve names the edge.
    var b: common.GridBuilder = .{};
    defer b.grid.deinit(gpa);
    _ = try b.node(0, 1_800.0, 0.0);
    _ = try b.node(500, 1_800.0, 10.0);
    try b.pad(0, 1_800.0);
    try b.edgeOn(@fromBackingInt(1), 0, 1, 1.0);
    var out: Coupled = .{};
    defer out.deinit(gpa);
    var diag: PowerDiag = .{};
    const c: Coupling = .{ .slab_of_layer = &.{ 1, thermal.map.no_slab }, .tcr = &.{ 0.0, 0.0 }, .device_k_per_w = 0.0, .tolerance_k = 1e-6, .max_iterations = 10 };
    try testing.expectError(error.NoSlab, thermal.couple.coupleInto(gpa, &b.grid, stackOf(1), c, &out, &diag));
    try testing.expectEqual(@as(u32, 0), diag.at);
}
