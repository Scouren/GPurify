//! Static device stress (catalog ERC-F4, report E10): `hot_carrier_stress`
//! and `safe_operating_area`, their worst (Vgs, Vds) against a brute-force
//! sampling of every terminal's range, and both rows end to end through a
//! deck on hand-worked circuits.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const stress = check.erc.stress;
const Span = stress.Span;
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const pc = @import("ported_circuit.zig");
const gpa = testing.allocator;

/// VDDH at 5 V (domain io), VDD at 1.8 V and VSS (domain core). nfet A
/// (gate VDD) and B (gate VSS) from VSS to VDDH, pfet C (gate VSS) from
/// VDDH to VSS; every row reads them through the propagated ranges.
const stress_deck = pc.topo_process ++
    \\rule hci.n hot_carrier_stress(; models: ["nfet"], channel: n, max_vds: 3.3V, min_vgs: 0.5V)
    \\rule hci.p hot_carrier_stress(; models: ["pfet"], channel: p, max_vds: 3.3V, min_vgs: 0.5V)
    \\rule hci.loose hot_carrier_stress(; models: ["nfet"], channel: n, max_vds: 5V, min_vgs: 0.5V)
    \\rule soa.n safe_operating_area(; models: ["nfet"], channel: n, vgs: [0V, 1V], vds: [6V, 4V])
    \\
;

// ---- private ----

/// The boundary by a second route: the segment whose ends bracket `x`,
/// found by a linear scan from the top, flat outside.
fn boundary(vgs: []const f64, vds: []const f64, x: f64) f64 {
    var k = vgs.len - 1;
    if (x >= vgs[k]) return vds[k];
    while (k > 0 and x < vgs[k - 1]) k -= 1;
    if (k == 0) return vds[0];
    const w = (vgs[k] - x) / (vgs[k] - vgs[k - 1]);
    return w * vds[k - 1] + (1 - w) * vds[k];
}

/// The largest `Vds - limit(Vgs)` over a grid of `steps + 1` points per
/// terminal range, both orientations.
fn sampledExcess(g: Span, s: Span, d: Span, vgs: []const f64, vds: []const f64, steps: usize) f64 {
    var best = -std.math.inf(f64);
    for (0..steps + 1) |i| for (0..steps + 1) |j| for (0..steps + 1) |k| {
        const at = struct {
            fn v(r: Span, n: usize, m: usize) f64 {
                return r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(m));
            }
        }.v;
        const vg = at(g, i, steps);
        const vs = at(s, j, steps);
        const vd = at(d, k, steps);
        best = @max(best, (vd - vs) - boundary(vgs, vds, vg - vs));
        best = @max(best, (vs - vd) - boundary(vgs, vds, vg - vd));
    };
    return best;
}

fn randomSpan(rng: *testgen.Rng) Span {
    const a: f64 = @floatFromInt(rng.below(6001));
    const b: f64 = @floatFromInt(rng.below(6001));
    return .{ @min(a, b), @max(a, b) };
}

test "the boundary is linear between its knots and flat beyond them" {
    // Oracle: hand-worked. Knots (0 V, 20 V), (5 V, 12 V), (10 V, 12 V):
    // at 2.5 V halfway down, 16 V; at -1 V and 15 V the end values.
    const vgs = [_]f64{ 0, 5000, 10000 };
    const vds = [_]f64{ 20000, 12000, 12000 };
    try testing.expectEqual(@as(f64, 16000), stress.limitAt(&vgs, &vds, 2500));
    try testing.expectEqual(@as(f64, 20000), stress.limitAt(&vgs, &vds, -1000));
    try testing.expectEqual(@as(f64, 12000), stress.limitAt(&vgs, &vds, 7000));
    try testing.expectEqual(@as(f64, 12000), stress.limitAt(&vgs, &vds, 15000));
}

test "the hot-carrier condition takes the source at its lowest, in either orientation" {
    // Oracle: hand-worked. Gate [0, 1.8 V], source [0, 0.5 V], drain
    // [3 V, 5 V], min_vgs 0.5 V: the source at 0 lets the gate reach 1.8 V
    // and the drain sits 5 V above it. Swapped, the drain as source sits at
    // 3 V or more, above any gate: it never conducts that way. With the
    // gate at most 0.4 V neither orientation conducts.
    try testing.expectEqual(@as(?f64, 5000), stress.hciWorst(.{ 0, 1800 }, .{ 0, 500 }, .{ 3000, 5000 }, 500));
    try testing.expectEqual(@as(?f64, 5000), stress.hciWorst(.{ 0, 1800 }, .{ 3000, 5000 }, .{ 0, 500 }, 500));
    try testing.expectEqual(@as(?f64, null), stress.hciWorst(.{ 0, 400 }, .{ 0, 500 }, .{ 3000, 5000 }, 500));
    // A source that can sit high still conducts while it sits low: source
    // [0, 1.5 V], gate at most 1.8 V, min_vgs 0.5 V: at 0 V, 5 V across.
    try testing.expectEqual(@as(?f64, 5000), stress.hciWorst(.{ 0, 1800 }, .{ 0, 1500 }, .{ 3000, 5000 }, 500));
    // The source must stay low enough for the gate: source [1 V, 2 V],
    // gate at most 1.8 V, min_vgs 1 V: no source level conducts.
    try testing.expectEqual(@as(?f64, null), stress.hciWorst(.{ 0, 1800 }, .{ 1000, 2000 }, .{ 3000, 5000 }, 1000));
}

test "the safe-operating-area worst point is the exact maximum over every terminal voltage" {
    // Oracle: reference implementation, a brute-force grid over the three
    // terminal ranges with the boundary interpolated by a second route.
    // The objective is Lipschitz with constant 2 (1 + s) in the sup norm,
    // s the steepest knot slope, so the grid's maximum lies below the
    // exact one by at most h (1 + s), h the grid step; and never above.
    var rng = testgen.Rng.init(0xe10_0001);
    for (0..300) |_| {
        const g = randomSpan(&rng);
        const s = randomSpan(&rng);
        const d = randomSpan(&rng);
        const n: usize = 1 + @as(usize, @intCast(rng.below(4)));
        var vgs: [4]f64 = undefined;
        var vds: [4]f64 = undefined;
        var x: f64 = -2000 + @as(f64, @floatFromInt(rng.below(2000)));
        for (0..n) |k| {
            x += 100 + @as(f64, @floatFromInt(rng.below(2500)));
            vgs[k] = x;
            vds[k] = 500 + @as(f64, @floatFromInt(rng.below(6000)));
        }
        var slope: f64 = 0;
        for (1..n) |k| slope = @max(slope, @abs((vds[k] - vds[k - 1]) / (vgs[k] - vgs[k - 1])));
        const w = stress.soaWorst(g, s, d, vgs[0..n], vds[0..n]);
        const exact = w.vds - w.limit;
        const steps = 24;
        const sampled = sampledExcess(g, s, d, vgs[0..n], vds[0..n], steps);
        const h = @max(g[1] - g[0], @max(s[1] - s[0], d[1] - d[0])) / steps;
        try testing.expect(exact >= sampled - 1e-6);
        try testing.expect(exact <= sampled + h * (1 + slope) + 1e-6);
        // The point it names is reachable and its limit is the boundary's.
        try testgen.assertClose("limit at the worst Vgs, mV", w.limit, boundary(vgs[0..n], vds[0..n], w.vgs), 1e-6);
    }
}

test "the stress rows read the propagated ranges through a deck" {
    // Oracle: hand-worked. A (gate VDD 1.8 V, VSS to VDDH 5 V) conducts
    // with 5 V across: past the 3.3 V hot-carrier voltage, within 5 V;
    // in the safe operating area its Vgs of 1.8 V is past the last knot,
    // so the limit is 4 V and 5 V leaves it. B (gate VSS) never conducts
    // (Vgs 0 < 0.5 V) and at Vgs 0 the limit is 6 V. C, a pfet (gate VSS,
    // VDDH to VSS), has |Vgs| = |Vds| = 5 V.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const labels = [_][]const u8{ "VDDH", "VDD", "VSS" };
    const layout = try pc.circuit(arena, &labels, &.{ pc.dev(.nfet, 1, 2, 0), pc.dev(.nfet, 2, 2, 0), pc.dev(.pfet, 2, 0, 2) }, &.{});
    const intent = try pc.intentText(arena, &.{ .{ .name = "core", .mv = 1800 }, .{ .name = "io", .mv = 5000 } }, &.{ .{ "VDDH", "io", "power" }, .{ "VDD", "core", "power" }, .{ "VSS", "core", "ground" } });
    const f: Fixture = .{ .name = "erc/device_stress/deck", .deck = stress_deck, .layout = layout, .intent = intent, .expect = &.{
        .{ .id = "hci.n", .examined = 2, .findings = &.{pc.millivolts(5000)} },
        .{ .id = "hci.p", .examined = 1, .findings = &.{pc.millivolts(5000)} },
        .{ .id = "hci.loose", .examined = 2 },
        .{ .id = "soa.n", .examined = 2, .findings = &.{pc.millivolts(5000)} },
    } };
    try fixture.checkAll(&.{f});
    // Without intent nothing can be judged: every row skips.
    var bare = f;
    bare.name = "erc/device_stress/no_intent";
    bare.intent = null;
    bare.expect = &.{ .{ .id = "hci.n", .outcome = .skipped }, .{ .id = "hci.p", .outcome = .skipped }, .{ .id = "hci.loose", .outcome = .skipped }, .{ .id = "soa.n", .outcome = .skipped } };
    try fixture.checkAll(&.{bare});
}
