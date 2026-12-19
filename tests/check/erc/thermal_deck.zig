//! The `thermal_map` row from deck text to findings (catalog ERC-E15), and
//! `em_thermal`'s FIT budget read at the map's temperature (ERC-E13): the
//! worked example of docs/src/reference/erc/electromigration.md, one 1 Ω
//! met1 segment in one cell, against Kitchin's closed form by hand.

const std = @import("std");
const testing = std.testing;
const fixture = @import("fixture.zig");
const Layout = fixture.Layout;
const cf = @import("closed_form/root.zig");

/// Boltzmann's constant in eV/K (CODATA 2018).
const k_ev: f64 = 8.617_333_262e-5;

/// Φ⁻¹(0.025), from Abramowitz and Stegun Table 26.1, and Φ(−2).
const z_limit = -1.959_963_984_540_054;
const phi_minus_two = 0.022_750_131_948_179_21;

/// The sink, 85 °C.
const sink_k = 358.15;

/// The example's stack, worked by hand: a 20 µm cell; the substrate 10 µm
/// of 148 W/mK, its cell centre to the sink t / 2kA; met1 at 1376 nm with
/// 360 nm of metal, its slab 1736 nm of 1.4 W/mK, its cell centre to the
/// substrate's the two half slabs in series.
const area = 20e-6 * 20e-6;
const theta_sub = 10e-6 / (2.0 * 148.0 * area);
const theta = theta_sub + 1.736e-6 / (2.0 * 1.4 * area);

// ---- private ----

/// closed_form/root.zig's process with met1 at sky130's height and thickness.
fn process(arena: std.mem.Allocator) ![]const u8 {
    const old = "pex met1 thickness 100nm height 100nm";
    std.debug.assert(std.mem.indexOf(u8, cf.process, old) != null);
    return std.mem.replaceOwned(u8, arena, cf.process, old, "pex met1 thickness 360nm height 1376nm");
}

/// A 20 µm × 1 µm VDD rail fed at its centre, one load 8 µm away: one
/// segment of 8 squares at 0.125 Ω, 1 Ω, carrying the whole 10 mA budget.
fn rail(arena: std.mem.Allocator) !Layout {
    var l: Layout = .{};
    try cf.named(arena, &l, "met1", 0, 0, 20_000, 1_000, "VDD");
    try cf.loadAt(arena, &l, 18_000, 0);
    return l;
}

/// `rules` over the rail at 1.8 V, 10 mA, 85 °C.
fn runRail(arena: std.mem.Allocator, rules: []const u8) !cf.Report {
    const limits = "{\"net\":\"VDD\",\"budget_current_ua\":10000}";
    const intent = try cf.intentOf(arena, 1800.0, &.{.{ "VDD", "power" }}, limits);
    const f: fixture.Fixture = .{
        .name = "thermal_deck",
        .deck = try std.mem.concat(arena, u8, &.{ try process(arena), rules }),
        .layout = try rail(arena),
        .intent = try std.mem.concat(arena, u8, &.{ "{\"temperature_c\":85,", intent[1..] }),
    };
    return .{ .ran = try fixture.run(arena, &f), .arena = arena };
}

/// The example's `thermal_map` row with `max_temperature`.
fn mapRow(arena: std.mem.Allocator, max_temperature: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "rule TH.map thermal_map(met1; cell: 20um, conductivity: [1.4], tcr: [0.0039], substrate_thickness: 10um, substrate_conductivity: 148W/mK, sink_temperature: 85C, ambient_temperature: 85C, film: 0, device_resistance: 0, max_temperature: {s}, tolerance: 0.000001, max_iterations: 50)\n", .{max_temperature});
}

/// The segment's steady temperature: the feed's 18 mW lifts the substrate
/// cell by `theta_sub` per watt whatever the wire's resistance, and the
/// wire's own `I² R₀ (1 + α ΔT)` crosses `theta` (Kitchin 1995).
fn hot() f64 {
    const i = 0.01;
    const a = 0.0039 * i * i * 1.0 * theta;
    return sink_k + (i * 1.8 * theta_sub + i * i * 1.0 * theta) / (1.0 - a);
}

test "the reference page's rail runs hotter than 86 C and not 87 C" {
    // Oracle: the closed form `hot` worked by hand (Kitchin 1995 with the
    // feed's power on the substrate cell), 359.834790 K; the co-solve stops
    // within 1e-6 K, and the solves' residuals add far less.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectApproxEqAbs(359.834_790, hot(), 1e-6);
    const over = try runRail(arena, try mapRow(arena, "86C"));
    try testing.expectEqual(.ran, (try over.run("TH.map")).outcome);
    const found = try over.rows("TH.map");
    try testing.expectEqual(1, found.len);
    try testing.expectApproxEqAbs(hot(), found[0].measured.float(), 1e-5);
    try testing.expectApproxEqAbs(359.15, found[0].limit.?.float(), 1e-9);
    const under = try runRail(arena, try mapRow(arena, "87C"));
    try testing.expectEqual(.ran, (try under.run("TH.map")).outcome);
    try testing.expectEqual(0, (try under.rows("TH.map")).len);
}

test "em_thermal's FIT budget is read at the map's temperature" {
    // Oracle: the standard normal table and Black's equation by hand. At
    // the map's temperature `hot` the 20 mA/µm limit derates by
    // exp(Ea / nk (1/T − 1/T₀)); σ is set so the segment, at u = 10 mA over
    // that limit, sits at z = −2 and fails with probability Φ(−2); over
    // 10⁵ hours that is 10⁹ Φ(−2) / 10⁵ FIT, for the chip (no location)
    // and for the one segment listed against a zero budget.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const limit_ma = 20.0 * @exp(0.7 / (2.0 * k_ev) * (1.0 / hot() - 1.0 / sink_k));
    const sigma = 2.0 * @log(10.0 / limit_ma) / (-2.0 - z_limit);
    const em = try std.fmt.allocPrint(arena, "rule EM.hot em_thermal(met1; max_density: 20mA/um, max_current_per_cut: 1mA, blech_limit: 1nA, reference_temperature: 85C, activation_energy: 0.7eV, current_exponent: 2, thermal_conductivity: 1.4W/mK, spreading: 0.88, sigma: {d}, limit_failure: 2.5%, max_failure: 50%, lifetime: 100000h, max_fit: 0)\n", .{sigma});
    const r = try runRail(arena, try std.mem.concat(arena, u8, &.{ try mapRow(arena, "150C"), em }));
    try testing.expectEqual(.ran, (try r.run("EM.hot")).outcome);
    try testing.expectEqual(0, (try r.rows("TH.map")).len);
    const found = try r.rows("EM.hot");
    try testing.expectEqual(2, found.len);
    const want = 1e9 * phi_minus_two / 1e5;
    for (found) |f| try testing.expectApproxEqRel(want, f.measured.float(), 1e-6);
}
