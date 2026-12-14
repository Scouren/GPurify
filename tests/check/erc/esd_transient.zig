//! The ESD transient (`esd_transient`, catalog ERC-C8, reports E13, E14)
//! on esd_window's three-strip pad: a down clamp (pad to VSS) at 2 µm, a
//! rail clamp (VSS to VDD) at 14 µm, `prot` (VSS to pad) and `prot_up`
//! (pad to VDD) at 6 µm. An HBM zap's protected voltages, clamp currents
//! and clamp heating against closed forms, a CDM discharge's peak current
//! against the series RLC closed form with and without bus inductance, and
//! the deck contract.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const ingest = @import("ingest");
const check = @import("check");
const geom = @import("geom");
const fixture = @import("fixture.zig");
const esd_window = @import("esd_window/root.zig");
const gpa = testing.allocator;

/// Device markers (esd_window/root.zig).
const down_at = [2]i64{ 1900, -2100 };
const rail_at = [2]i64{ 13_900, -2100 };
const prot_at = [2]i64{ 5900, -2100 };
const prot_up_at = [2]i64{ 5900, 900 };

/// The path resistances, Ω, from the strips' squares (pad 0.0625, VSS
/// 0.125, VDD 0.0625 Ω/sq, 1 µm wide): the pad from its centre to the
/// down clamp, VSS from the down clamp to its centre, VSS from the down
/// clamp to the rail clamp, VDD from the rail clamp to its centre; and
/// the stretch of pad and VSS between the down clamp and the protected
/// devices.
const pad_ohms: f64 = 8 * 0.0625;
const vss_ohms: f64 = 8 * 0.125;
const vss_rail_ohms: f64 = 12 * 0.125;
const vdd_ohms: f64 = 4 * 0.0625;
const prot_ohms: f64 = 4 * 0.0625 + 4 * 0.125;

/// The JS-001 HBM source, Ω and F, and its first step's share of its time
/// constant (1/600): the tolerance on a value read at the first step.
const hbm_ohms: f64 = 1500;
const hbm_farads: f64 = 100e-12;
const first_step: f64 = 2e-3;

/// The clamps: down then rail.
const trigger = [2]f64{ 5, 6 };
const holding = [2]f64{ 2, 1.5 };
const on_ohms = [2]f64{ 1, 1 };

// ---- private ----

fn rowText(arena: Allocator, id: []const u8, tail: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "rule {s} esd_transient(pad; clamps: [\"down\", \"rail\"], trigger: [5V, 6V], holding: [2V, 1.5V], on_resistance: [1ohm, 1ohm], protected: [\"prot\", \"prot_up\"], {s})\n", .{ id, tail });
}

/// The finding of row `id` at `xy` whose measurement is of `kind`; fails
/// when there is none.
fn found(ran: fixture.Ran, id: []const u8, xy: [2]i64, kind: check.report.Kind) !f64 {
    for (ran.findings) |f| if (std.mem.eql(u8, f.id, id) and f.at[0] == xy[0] and f.at[1] == xy[1] and f.measured.kind == kind) return f.measured.float();
    std.debug.print("no {t} finding of {s} at {any}\n", .{ kind, id, xy });
    return error.TestNoFinding;
}

fn countOf(ran: fixture.Ran, id: []const u8) usize {
    var n: usize = 0;
    for (ran.findings) |f| n += @intFromBool(std.mem.eql(u8, f.id, id));
    return n;
}

/// A clamp's peak temperature rise under an exponentially decaying
/// current `amp0 e^(-t/τ)` through it, voltage `vh + i ron`: the lumped
/// node's closed form `Σ (P_k/C) (e^(-a_k t) − e^(-t/τth)) / (1/τth − a_k)`
/// for `P = vh amp0 e^(-t/τ) + ron amp0² e^(-2t/τ)`, sampled every 0.1 ns
/// over 1 µs.
fn peakRise(amp0: f64, tau: f64, vh: f64, ron: f64, rth: f64, cth: f64) f64 {
    const tth = rth * cth;
    const parts = [2][2]f64{ .{ vh * amp0, 1 / tau }, .{ ron * amp0 * amp0, 2 / tau } };
    var best: f64 = 0;
    for (0..10_000) |k| {
        const t = @as(f64, @floatFromInt(k)) * 1e-10;
        var rise: f64 = 0;
        for (parts) |pa| rise += pa[0] / cth * (@exp(-pa[1] * t) - @exp(-t / tth)) / (1 / tth - pa[1]);
        best = @max(best, rise);
    }
    return best;
}

/// The peak of a series RLC discharge of `v` volts on `c`: `v/(ωL)
/// e^(-αt) sin ωt` at `tan ωt = ω/α`.
fn rlcPeak(v: f64, r: f64, l: f64, c: f64) f64 {
    const alpha = r / (2 * l);
    const omega = @sqrt(1 / (l * c) - alpha * alpha);
    const t = std.math.atan(omega / alpha) / omega;
    return v / (omega * l) * @exp(-alpha * t) * @sin(omega * t);
}

test "HBM: the protected devices see the clamps' triggers, the clamps carry the source's current" {
    // Oracle: closed form. 2 kV on 100 pF through 1500 Ω. Into VSS the
    // down clamp fires as the pad passes 5 V (`prot`, across the same two
    // nets, sees exactly that) and carries (2000 − 2)/(1500 + 0.5 + 1 +
    // 1) A; `prot` then sees 2 + i (1 + 0.75) = 4.33 V, under 5 V. Into
    // VDD, before either clamp fires the 1 GΩ off resistances split the
    // pad's voltage a third across the down clamp and two thirds across
    // the rail clamp, so the rail clamp fires first (competitive
    // triggering), at 6 V, when `prot_up` (across both) reads 9 V; then
    // the down clamp; `prot_up` settles at 3.5 + 4.25 i, 8.8 V. Row `hbm`
    // flags `prot` at 5 V against 4.5 V, `prot_up` at 9 V against 8.5 V
    // and the down clamp's current against 1 A; row `pass` raises every
    // limit past its value and flags nothing.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rows = try std.mem.concat(arena, u8, &.{
        try rowText(arena, "hbm", "pulse: hbm, voltage: 2000V, failure_current: [1A, 2A], failure: [4.5V, 8.5V]"),
        try rowText(arena, "pass", "pulse: hbm, voltage: 2000V, failure_current: [2A, 2A], failure: [5.1V, 9.1V]"),
    });
    const f = try esd_window.window(arena, "erc/esd_transient/hbm", rows, &.{});
    const ran = try fixture.run(arena, &f);
    for (ran.rows) |r| {
        try testing.expectEqual(check.report.Outcome.ran, r.outcome);
        try testing.expectEqual(@as(u64, 2), r.examined);
    }
    try testing.expectApproxEqRel(@as(f64, 5000), try found(ran, "hbm", prot_at, .voltage), 1e-6);
    try testing.expectApproxEqRel(@as(f64, 9000), try found(ran, "hbm", prot_up_at, .voltage), 1e-6);
    const i_vss = (2000 - holding[0]) / (hbm_ohms + pad_ohms + on_ohms[0] + vss_ohms);
    try testing.expectApproxEqRel(i_vss * 1e6, try found(ran, "hbm", down_at, .current), first_step);
    try testing.expectEqual(@as(usize, 3), countOf(ran, "hbm"));
    try testing.expectEqual(@as(usize, 0), countOf(ran, "pass"));
    // The settled values sit under the triggers, as the oracle says.
    try testing.expect(holding[0] + i_vss * (on_ohms[0] + prot_ohms) < trigger[0]);
    const i_vdd = (2000 - holding[0] - holding[1]) / (hbm_ohms + pad_ohms + on_ohms[0] + vss_rail_ohms + on_ohms[1] + vdd_ohms);
    try testing.expect(holding[0] + holding[1] + i_vdd * (4.0 * 0.0625 + on_ohms[0] + vss_rail_ohms + on_ohms[1] + vdd_ohms) < 9);
}

test "HBM self-heating: each clamp's lumped thermal node peaks at its closed form" {
    // Oracle: closed form (`peakRise`). Into VSS the down clamp carries i0
    // e^(-t/τ) with τ = 1502.5 Ω × 100 pF; into VDD the rail clamp carries
    // its own i0 with τ = 1504.25 Ω × 100 pF. 2000 K/W and 100 pJ/K each;
    // a 1 K limit flags both, at their peaks.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rows = try rowText(arena, "hot", "pulse: hbm, voltage: 2000V, failure_current: [100A, 100A], thermal_resistance: [2000K/W, 2000K/W], heat_capacity: [100pJ/K, 100pJ/K], max_temperature_rise: 1K, failure: [100V, 100V]");
    const f = try esd_window.window(arena, "erc/esd_transient/hot", rows, &.{});
    const ran = try fixture.run(arena, &f);
    const r_vss = hbm_ohms + pad_ohms + on_ohms[0] + vss_ohms;
    const r_vdd = hbm_ohms + pad_ohms + on_ohms[0] + vss_rail_ohms + on_ohms[1] + vdd_ohms;
    const down = peakRise((2000 - holding[0]) / r_vss, r_vss * hbm_farads, holding[0], on_ohms[0], 2000, 1e-10);
    const rail = peakRise((2000 - holding[0] - holding[1]) / r_vdd, r_vdd * hbm_farads, holding[1], on_ohms[1], 2000, 1e-10);
    try testing.expectApproxEqRel(down, try found(ran, "hot", down_at, .ratio), 5e-3);
    try testing.expectApproxEqRel(rail, try found(ran, "hot", rail_at, .ratio), 5e-3);
    try testing.expectEqual(@as(usize, 2), countOf(ran, "hot"));
}

test "CDM: the body discharges through the down clamp as a series RLC, bus inductance added in series" {
    // Oracle: closed form (`rlcPeak`). The die at 500 V, 10 pF of body on
    // VSS, the pin to ground through 5 nH and 10 Ω. The down clamp fires
    // at once and the body discharges through it as a series RLC of 500 −
    // 2 V, R = 10 + 0.5 + 1 + 1 Ω, L = 5 nH. With 100 pH/µm of bus
    // inductance, the 8 µm of pad and 8 µm of VSS on the path add 1.6 nH.
    // (Into VDD the rail clamp's path is longer and two holding voltages
    // deep: the down clamp's peak is the VSS discharge's.)
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cdm = "pulse: cdm, voltage: 500V, failure_current: [1A, 1000A], failure: [1000V, 1000V], package_inductance: 5nH, body_capacitance: 10pF, discharge_resistance: 10ohm";
    const rows = try std.mem.concat(arena, u8, &.{
        try rowText(arena, "cdm", cdm),
        try rowText(arena, "bus", try std.fmt.allocPrint(arena, "{s}, bus_inductance: 100pH/um", .{cdm})),
    });
    const f = try esd_window.window(arena, "erc/esd_transient/cdm", rows, &.{});
    const ran = try fixture.run(arena, &f);
    const r = 10 + pad_ohms + on_ohms[0] + vss_ohms;
    const plain = rlcPeak(500 - holding[0], r, 5e-9, 10e-12);
    const bus = rlcPeak(500 - holding[0], r, 6.6e-9, 10e-12);
    try testing.expectApproxEqRel(plain * 1e6, try found(ran, "cdm", down_at, .current), 5e-3);
    try testing.expectApproxEqRel(bus * 1e6, try found(ran, "bus", down_at, .current), 5e-3);
    try testing.expect(bus < plain * 0.95);
    try testing.expectEqual(@as(usize, 1), countOf(ran, "cdm"));
}

test "without intent there is no supply to zap against: skipped" {
    // Oracle: spec (the kind's contract): the supplies are the grounds.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var f = try esd_window.window(arena, "erc/esd_transient/no_intent", try rowText(arena, "z", "pulse: hbm, voltage: 2000V, failure_current: [1A, 2A], failure: [4.5V, 8.5V]"), &.{});
    f.intent = null;
    const ran = try fixture.run(arena, &f);
    try testing.expectEqual(check.report.Outcome{ .skipped = .no_design_intent }, ran.rows[0].outcome);
}

test "an ESD transient row with its values out of step is a deck error" {
    // Oracle: the kind's contract (build_window.zig, validate/window.zig):
    // one value per clamp, the thermal pair together, the CDM values with
    // a CDM pulse only, a trigger at least its holding.
    const bad = [_][2][]const u8{
        .{ "pulse: hbm, voltage: 2000V, failure_current: [1A], failure: [4.5V, 8.5V]", "a trigger, a holding voltage" },
        .{ "pulse: hbm, voltage: 2000V, failure_current: [1A, 2A], thermal_resistance: [1K/W, 1K/W], failure: [4.5V, 8.5V]", "or neither" },
        .{ "pulse: hbm, voltage: 2000V, failure_current: [1A, 2A], max_temperature_rise: 1K, failure: [4.5V, 8.5V]", "temperature-rise limit" },
        .{ "pulse: cdm, voltage: 500V, failure_current: [1A, 2A], failure: [4.5V, 8.5V]", "needs body_capacitance" },
        .{ "pulse: hbm, voltage: 500V, failure_current: [1A, 2A], failure: [4.5V, 8.5V], body_capacitance: 1pF", "belong to a CDM pulse" },
        .{ "pulse: hbm, voltage: 2000V, failure_current: [1A, 2A], failure: [4.5V]", "one failure voltage per protected" },
    };
    for (bad) |case| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const text = try std.mem.concat(arena.allocator(), u8, &.{ esd_window.window_process, try rowText(arena.allocator(), "t", case[0]) });
        var idiag: ingest.deck.Diag = .{};
        const d = try ingest.deck.parseDeck(arena.allocator(), gpa, text, @import("common.zig").manufacturingGrid(), &strings, &idiag);
        var diag: check.drc.params.Diagnostic = .{};
        try testing.expectError(error.BadTable, check.erc.fromDeck(gpa, &d, &strings, &diag));
        if (std.mem.indexOf(u8, diag.why, case[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ case[0], diag.why });
            return error.TestWrongReason;
        }
    }
    // A trigger under its holding voltage, values otherwise in step.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const text = try std.mem.concat(arena.allocator(), u8, &.{ esd_window.window_process, "rule t esd_transient(pad; clamps: [\"down\"], trigger: [1V], holding: [2V], on_resistance: [1ohm], protected: [\"prot\"], failure: [4.5V], pulse: hbm, voltage: 2000V, failure_current: [1A])\n" });
    var idiag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(arena.allocator(), gpa, text, @import("common.zig").manufacturingGrid(), &strings, &idiag);
    var diag: check.drc.params.Diagnostic = .{};
    try testing.expectError(error.BadTable, check.erc.fromDeck(gpa, &d, &strings, &diag));
    try testing.expect(std.mem.indexOf(u8, diag.why, "at least its holding") != null);
}
