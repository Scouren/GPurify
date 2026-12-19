//! The substrate-current model (`latchup_margin`, catalog ERC-D5): the
//! voltage a first-order lateral injection raises at a victim's far end,
//! against a hand value, a resistor ladder solved by Kirchhoff's current
//! law, and two metamorphic relations (a victim moved away, a tap added:
//! the voltage never rises).
//!
//! Contents:
//! - `pub fn ladder(sheet: f64, injection: f64, decay: f64, d: f64, g: f64, n: u32) f64`
//! - `pub fn strip(arena: Allocator, d: i64, w: i64, g: i64, decay: []const u8, trigger: []const u8) !Fixture`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const fixture = @import("../fixture.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const pc = @import("../ported_circuit.zig");
const reach = @import("root.zig");
const gpa = testing.allocator;

const process =
    \\grid 1nm
    \\layer agg = gds(1, 0)
    \\layer victim = gds(2, 0)
    \\layer tap = gds(3, 0)
    \\
;

/// The far-end voltage (mV) of a strip `d` long (metres) tied to 0 V at
/// its near end, of sheet resistance `sheet` (Ω/sq), unit width, as a
/// ladder of `n` equal resistors with a current source at each node: the
/// current an aggressor `g` past the far end injects (`injection` A/m,
/// decaying over `decay`) collected over that node's cell (trapezoid
/// weights). Solved by Kirchhoff's current law: each resistor carries the
/// sources beyond it.
pub fn ladder(sheet: f64, injection: f64, decay: f64, d: f64, g: f64, n: u32) f64 {
    assert(n > 0 and d > 0 and decay > 0);
    assert(sheet > 0 and injection > 0 and g >= 0);
    const h = d / @as(f64, @floatFromInt(n));
    var beyond: f64 = 0;
    var v: f64 = 0;
    var k: u32 = n;
    while (k > 0) : (k -= 1) {
        const x = @as(f64, @floatFromInt(k)) * h;
        const weight: f64 = if (k == n) 0.5 else 1.0;
        beyond += weight * injection * h / decay * @exp(-(g + d - x) / decay);
        v += sheet * h * beyond;
    }
    return 1000.0 * v;
}

/// A `latchup_margin` row over a victim strip `d` by `w` (nm) tapped along
/// its near edge (x = 0), an aggressor 1 µm square `g` past its far end;
/// sheet 1 kΩ, injection 1 µA/µm, reach 100 µm.
pub fn strip(arena: Allocator, d: i64, w: i64, g: i64, decay: []const u8, trigger: []const u8) !Fixture {
    assert(d > 0 and w > 0 and g > 0);
    var l: Layout = .{};
    try l.rect(arena, "victim", 0, 0, d, w);
    try l.rect(arena, "tap", -500, 0, 0, w);
    try l.rect(arena, "agg", d + g, 0, d + g + 1000, 1000);
    return .{
        .name = try std.fmt.allocPrint(arena, "erc/latchup_margin/strip/{d}_{d}_{d}_{s}_{s}", .{ d, w, g, decay, trigger }),
        .deck = try std.fmt.allocPrint(arena, "{s}rule lm latchup_margin(agg, victim, tap; within: 100um, injection: 1uA/um, decay: {s}, sheet: 1kohm, trigger: {s})\n", .{ process, decay, trigger }),
        .layout = l,
    };
}

// ---- private ----

/// A strip as `strip` draws it, moved `away` (nm) from the aggressor with
/// its tap, the aggressor at height `ay`, a second tap 200 nm wide across
/// it at `tap_x` when stated.
fn board(arena: Allocator, trial: usize, d: i64, w: i64, g: i64, within: i64, ay: i64, decay: i64, away: i64, tap_x: ?i64) !Fixture {
    assert(away >= 0 and d > 200);
    var l: Layout = .{};
    try l.rect(arena, "victim", -away, 0, d - away, w);
    try l.rect(arena, "tap", -away - 500, 0, -away, w);
    if (tap_x) |x| try l.rect(arena, "tap", x - away, 0, x - away + 200, w);
    try l.rect(arena, "agg", d + g, ay, d + g + 1000, ay + 1000);
    return .{
        .name = try std.fmt.allocPrint(arena, "erc/latchup_margin/metamorphic/{d}", .{trial}),
        .deck = try std.fmt.allocPrint(arena, "{s}rule lm latchup_margin(agg, victim, tap; within: {d}nm, injection: 1uA/um, decay: {d}um, sheet: 1kohm, trigger: 0.000001mV)\n", .{ process, within, decay }),
        .layout = l,
    };
}

/// The far-end voltage (mV) a fixture's one row reports, 0 when clean.
fn raised(arena: Allocator, f: *const Fixture) !f64 {
    const found = try reach.runMarked(arena, f);
    assert(found.len <= 1);
    return if (found.len == 1) found[0].measured.float() else 0;
}

// ---- tests ----

test "the strip's raised voltage matches the hand value and a resistor ladder" {
    // Oracle: hand arithmetic and a Kirchhoff ladder. Sheet 1 kΩ,
    // injection 1 A/m, decay 10 µm, strip 20 µm, aggressor 5 µm past it:
    // V = 1000 · 1 · e^-0.5 · (20 - 10 + 10 e^-2) µm = 6.88616 mV (e^-0.5
    // = 0.606531, e^-2 = 0.135335). The ladder converges to the integral
    // as h² (trapezoid weights): at N and 2N cells its answer moves by
    // more than its remaining error, the tolerance. The trigger just
    // either side of the value flags and clears it, each placed three ways.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const f = try strip(arena, 20_000, 1000, 5000, "10um", "0.001mV");
    const found = try reach.runMarked(arena, &f);
    try testing.expectEqual(@as(usize, 1), found.len);
    const v = found[0].measured.float();
    try testing.expectApproxEqRel(@as(f64, 6.88616), v, 2e-6);
    // The finding sits at the far end, the part being the whole strip.
    try testing.expectEqual(@as(i64, 20_000), found[0].at[0]);
    try testing.expectEqual([4]i64{ 0, 0, 20_000, 1000 }, found[0].box.?);
    const Geometry = struct { d: f64, g: f64, l: f64, decay: []const u8, nm: [2]i64 };
    for ([_]Geometry{
        .{ .d = 20e-6, .g = 5e-6, .l = 10e-6, .decay = "10um", .nm = .{ 20_000, 5000 } },
        .{ .d = 3e-6, .g = 1e-6, .l = 30e-6, .decay = "30um", .nm = .{ 3000, 1000 } },
        .{ .d = 40e-6, .g = 12e-6, .l = 4e-6, .decay = "4um", .nm = .{ 40_000, 12_000 } },
    }) |geo| {
        const coarse = ladder(1000, 1, geo.l, geo.d, geo.g, 400);
        const fine = ladder(1000, 1, geo.l, geo.d, geo.g, 800);
        const got = try reach.runMarked(arena, &try strip(arena, geo.nm[0], 700, geo.nm[1], geo.decay, "0.000001mV"));
        try testing.expectEqual(@as(usize, 1), got.len);
        try testing.expect(@abs(got[0].measured.float() - fine) <= @abs(coarse - fine));
    }
    var fixtures: std.ArrayList(Fixture) = .empty;
    for ([_]struct { trigger: []const u8, flagged: bool }{ .{ .trigger = "6.88mV", .flagged = true }, .{ .trigger = "6.89mV", .flagged = false } }) |cs| {
        var g = try strip(arena, 20_000, 1000, 5000, "10um", cs.trigger);
        g.expect = try arena.dupe(Expect, &.{.{ .id = "lm", .findings = if (cs.flagged) &.{.{}} else &.{}, .examined = 1 }});
        try pc.everyPlacement(arena, &fixtures, g);
    }
    try fixture.checkAll(fixtures.items);
}

test "moving the victim away or adding a tap never raises the voltage" {
    // Oracle: metamorphic relations of the model. Moving the victim and
    // its tap away from the aggressor shrinks its part in reach and
    // widens the gap; an added tap shortens every point's path to a tap:
    // neither may raise the far end's voltage (a victim no longer flagged
    // reads 0). Random strips, aggressors and reaches, fixed seed.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(0xe19_0005);
    const rand = prng.random();
    for (0..24) |trial| {
        const d = rand.intRangeAtMost(i64, 2000, 40_000);
        const w = rand.intRangeAtMost(i64, 500, 5000);
        const g = rand.intRangeAtMost(i64, 500, 10_000);
        const ay = rand.intRangeAtMost(i64, -3000, w + 3000);
        // The aggressor's distance to the unmoved victim, rounded up.
        const dy = @max(0, ay - w, -ay - 1000);
        const dist: i64 = @intFromFloat(@ceil(@sqrt(@as(f64, @floatFromInt(g * g + dy * dy)))));
        const within = rand.intRangeAtMost(i64, dist + 100, dist + d + 5000);
        const decay = rand.intRangeAtMost(i64, 2, 30);
        const away = rand.intRangeAtMost(i64, 1, 8000);
        const tap_x = rand.intRangeAtMost(i64, 0, d - 200);
        const base = try board(arena, trial, d, w, g, within, ay, decay, 0, null);
        const moved = try board(arena, trial, d, w, g, within, ay, decay, away, null);
        const tapped = try board(arena, trial, d, w, g, within, ay, decay, 0, tap_x);
        const v0 = try raised(arena, &base);
        try testing.expect(v0 > 0);
        try testing.expect(try raised(arena, &moved) <= v0);
        try testing.expect(try raised(arena, &tapped) <= v0);
    }
}
