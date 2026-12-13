//! The voltage propagation's threshold drop, body effect and derived
//! supplies (catalog ERC-F1, report E04) on hand-worked circuits: each drop
//! worked by hand, the body effect against a bisection of its defining
//! equation, and two metamorphic relations on random circuits (raising a
//! supply never lowers a propagated maximum; a pass device inserted after a
//! net lowers its maximum to the gate less the threshold and changes
//! nothing else). The deck statements (`vth`, `gamma`, `phi`,
//! `derived_supply`) are held end to end through `drain_source` rows.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const check = @import("check");
const testgen = @import("testgen");
const DeviceValue = ingest.deck.DeviceValue;
const erc = check.erc;
const NetVoltage = erc.voltage.NetVoltage;
const circuit = @import("../circuit.zig");
const Circuit = circuit.Circuit;
const Supply = circuit.Supply;
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const pc = @import("../ported_circuit.zig");
const gpa = testing.allocator;

/// `pc.topo_process` with its `mknb` transistor restated as `nfet_t`, a
/// 0.5 V threshold with the body effect (on from 0.5 V), and a pump: VPUMP held at 4.5 to 5 V, made from VDD; and two
/// `drain_source` rows that read the propagated ranges.
const drop_deck = pc.topo_process ++
    \\device mos mknb model "nfet_t" terminals [poly, diff, diff, well] on_gate_min 0.5V vth 0.5V gamma 0.4 phi 0.7V
    \\derived_supply "VPUMP" min 4.5V max 5V from "VDD"
    \\rule ds.n drain_source(; models: ["nfet_t"], max: 0.001V)
    \\rule ds.c drain_source(; models: ["clamp"], max: 0.001V)
    \\
;

// ---- private ----

/// An n-channel's stated values: conducts from 0.5 V on its gate, drops
/// `vth` mV, with the body effect when `gamma` is not null (`phi` 700 mV).
fn nValue(vth: f64, gamma: ?f64) DeviceValue {
    return .{ .on_gate_min_mv = 500, .vth_mv = vth, .body_gamma = gamma, .body_phi_mv = if (gamma != null) 700 else null };
}

/// A p-channel's: conducts up to 2.8 V on its gate (of a 3.3 V supply).
fn pValue(vth: f64, gamma: ?f64) DeviceValue {
    return .{ .on_gate_max_mv = 2800, .vth_mv = vth, .body_gamma = gamma, .body_phi_mv = if (gamma != null) 700 else null };
}

/// Device `device`'s stated values, as its deck row would give them.
fn setValue(c: *Circuit, device: usize, v: DeviceValue) !void {
    while (c.devices.value.items.len < c.devices.len()) try c.devices.value.append(gpa, .{});
    c.devices.value.items[device] = v;
}

/// Net `n`'s `[lo, hi]`, mV; null when no supply reaches it.
fn span(c: *const Circuit, v: *const NetVoltage, n: usize) ?[2]f64 {
    const net = c.net(n);
    if (!v.known(net)) return null;
    return .{ v.lo.items[@backingInt(net)], v.hi.items[@backingInt(net)] };
}

fn expectSpan(c: *const Circuit, v: *const NetVoltage, n: usize, lo: f64, hi: f64) !void {
    const got = span(c, v, n) orelse return error.TestNetUnreached;
    try testgen.assertClose("propagated low end, mV", got[0], lo, 1e-9);
    try testgen.assertClose("propagated high end, mV", got[1], hi, 1e-9);
}

/// The n-channel's highest output, V, by bisection on the threshold's
/// definition `V = Vg - (vth + gamma (sqrt(phi + V - Vb) - sqrt(phi)))`:
/// its right side less `V` falls as `V` rises, so the root is bracketed
/// by `Vb` and `Vg - vth`.
fn bisectPassHigh(vg: f64, vth: f64, gamma: f64, phi: f64, vb: f64) f64 {
    const f = struct {
        fn at(v: f64, g: f64, t: f64, gm: f64, ph: f64, b: f64) f64 {
            return g - (t + gm * (@sqrt(ph + v - b) - @sqrt(ph))) - v;
        }
    }.at;
    var lo = vb;
    var hi = vg - vth;
    for (0..200) |_| {
        const mid = 0.5 * (lo + hi);
        if (f(mid, vg, vth, gamma, phi, vb) > 0) lo = mid else hi = mid;
    }
    return 0.5 * (lo + hi);
}

test "an n-channel passes its gate less its threshold, and a chain drops once" {
    // Oracle: hand-worked. Nets VDD 3.3 V, VSS 0, VG 1.8 V (its own
    // domain), A, B, C. M0 (gate VG) from VDD to A: A reaches 1.8 - 0.5 =
    // 1.3 V, and only that (it charges up to where Vgs is the threshold).
    // M1, M2 (gates VDD, vth 0.7) in series from VDD: B = 3.3 - 0.7 = 2.6
    // V, C = min(2.6, 3.3 - 0.7) = 2.6 V: a series chain whose gates sit
    // at the supply drops one threshold, not two.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c = try circuit.build(6, &.{
        try circuit.mos(arena, "n", 2, 0, 3, 1),
        try circuit.mos(arena, "n", 0, 0, 4, 1),
        try circuit.mos(arena, "n", 0, 4, 5, 1),
    });
    defer c.deinit();
    try setValue(&c, 0, nValue(500, null));
    try setValue(&c, 1, nValue(700, null));
    try setValue(&c, 2, nValue(700, null));
    var m = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 0, .mv = 3300 }, .{ .net = 1, .role = .ground, .domain = 0, .mv = 3300 }, .{ .net = 2, .role = .power, .domain = 1, .mv = 1800 } });
    defer m.deinit(gpa);
    var v = try c.voltage(&m);
    defer v.deinit(gpa);
    try expectSpan(&c, &v, 3, 1300, 1300);
    try expectSpan(&c, &v, 4, 2600, 2600);
    try expectSpan(&c, &v, 5, 2600, 2600);
}

test "a pass device gated by a dropped node drops again, and a p-channel passes its gate plus its threshold" {
    // Oracle: hand-worked. M0 (gate VDD 3.3 V, vth 0.7) from VDD to B: 2.6
    // V; M1 (gate B, vth 0.7) from VDD to C: 2.6 - 0.7 = 1.9 V. P-channels
    // (vth 0.6, gate VSS): from VSS to D passes no lower than 0 + 0.6 =
    // 0.6 V; from VDD to E passes the high level whole, 3.3 V.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c = try circuit.build(6, &.{
        try circuit.mos(arena, "n", 0, 0, 2, 1),
        try circuit.mos(arena, "n", 2, 0, 3, 1),
        try circuit.mos(arena, "p", 1, 1, 4, 0),
        try circuit.mos(arena, "p", 1, 0, 5, 0),
    });
    defer c.deinit();
    try setValue(&c, 0, nValue(700, null));
    try setValue(&c, 1, nValue(700, null));
    try setValue(&c, 2, pValue(600, null));
    try setValue(&c, 3, pValue(600, null));
    var m = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 0, .mv = 3300 }, .{ .net = 1, .role = .ground, .domain = 0, .mv = 3300 } });
    defer m.deinit(gpa);
    var v = try c.voltage(&m);
    defer v.deinit(gpa);
    try expectSpan(&c, &v, 2, 2600, 2600);
    try expectSpan(&c, &v, 3, 1900, 1900);
    try expectSpan(&c, &v, 4, 600, 600);
    try expectSpan(&c, &v, 5, 3300, 3300);
}

test "the body effect raises the threshold as the source rises above the bulk" {
    // Oracle: a bisection of the threshold's defining equation (the
    // engine solves the quadratic in sqrt(phi + V - Vb) in closed form),
    // and the hand-worked value it lands on: an n-channel, gate 3.3 V, vth
    // 0.5 V, gamma 0.4 sqrt(V), phi 0.7 V, bulk 0 V, passes about 2.4273
    // V (at 2.4273 V the threshold is 0.5 + 0.4 (1.76846 - 0.83666) =
    // 0.87272 V). The p-channel mirror (gate 0, bulk 3.3 V) passes 3.3 V
    // less the same. Without a bulk terminal there is no body effect.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const want = bisectPassHigh(3.3, 0.5, 0.4, 0.7, 0.0);
    try testing.expectApproxEqAbs(@as(f64, 2.4273), want, 1e-4);
    var c = try circuit.build(4, &.{
        try circuit.mos(arena, "n", 0, 0, 2, 1),
        try circuit.mos(arena, "p", 1, 1, 3, 0),
    });
    defer c.deinit();
    try setValue(&c, 0, nValue(500, 0.4));
    try setValue(&c, 1, pValue(500, 0.4));
    var m = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 0, .mv = 3300 }, .{ .net = 1, .role = .ground, .domain = 0, .mv = 3300 } });
    defer m.deinit(gpa);
    var v = try c.voltage(&m);
    defer v.deinit(gpa);
    const got = span(&c, &v, 2).?;
    try testgen.assertClose("n-channel output, mV", got[1], 1000 * want, 1e-6);
    const low = span(&c, &v, 3).?;
    try testgen.assertClose("p-channel output, mV", low[0], 3300 - 1000 * want, 1e-6);
    // The closed form against the bisection over a sweep of its inputs.
    for ([_]f64{ 0.1, 0.4, 1.2 }) |gamma| for ([_]f64{ 0.3, 0.7, 1.0 }) |phi| for ([_]f64{ 1.0, 3.3, 5.0 }) |vg| {
        const closed = erc.voltage.passHigh(vg, 0.5, gamma, phi, 0.0);
        try testgen.assertClose("passHigh, V", closed, bisectPassHigh(vg, 0.5, gamma, phi, 0.0), 1e-9);
    };
}

test "raising a supply never lowers a propagated maximum" {
    // Oracle: metamorphic. Every channel here is an n-channel gated from a
    // supply, or a resistor: each passes more as a supply rises, so no
    // net's maximum falls. (A p-channel turns off as its gate rises, and a
    // floating gate that becomes driven starts to drop, so neither belongs
    // to this relation.)
    var rng = testgen.Rng.init(0xe04_0001);
    for (0..24) |_| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const nets: u32 = 7;
        var specs: std.ArrayList(circuit.DeviceSpec) = .empty;
        for (0..6) |_| {
            const gate: u32 = if (rng.below(2) == 0) 0 else 2;
            const a: u32 = @intCast(rng.below(nets));
            const b: u32 = @intCast(rng.below(nets));
            if (a == b) continue;
            if (rng.below(4) == 0) {
                try specs.append(arena, try circuit.twoPin(arena, .resistor, "r", a, b));
            } else try specs.append(arena, try circuit.mos(arena, "n", gate, a, b, 1));
        }
        if (specs.items.len == 0) continue;
        var c = try circuit.build(nets, specs.items);
        defer c.deinit();
        for (specs.items, 0..) |s, d| if (s.kind == .mos) try setValue(&c, d, nValue(@floatFromInt(300 + 100 * rng.below(6)), if (rng.below(2) == 0) 0.4 else null));
        var before: ?NetVoltage = null;
        defer if (before) |*b| b.deinit(gpa);
        for ([_]f64{ 2500, 3300, 5000 }) |vddh| {
            var m = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 0, .mv = 1800 }, .{ .net = 1, .role = .ground, .domain = 0, .mv = 1800 }, .{ .net = 2, .role = .power, .domain = 1, .mv = vddh } });
            defer m.deinit(gpa);
            var v = try c.voltage(&m);
            if (before) |*b| {
                for (0..nets) |n| if (span(&c, b, n)) |old| {
                    const new = span(&c, &v, n) orelse return error.TestNetLost;
                    try testing.expect(new[1] >= old[1]);
                };
                b.deinit(gpa);
            }
            before = v;
        }
    }
}

test "a pass device inserted after a net lowers its maximum to the gate less the threshold and changes nothing else" {
    // Oracle: metamorphic. Net X, reached at [lo, hi], gains an n-channel
    // (gate VDD at 3.3 V, vth 0.6) to a new net Y on nothing else: Y
    // reaches [min(lo, 2.7 V), min(hi, 2.7 V)], and every other net keeps
    // its range (what Y passes back lies inside X's).
    var rng = testgen.Rng.init(0xe04_0002);
    for (0..16) |_| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const nets: u32 = 6;
        var specs: std.ArrayList(circuit.DeviceSpec) = .empty;
        for (0..5) |_| {
            const a: u32 = @intCast(rng.below(nets));
            const b: u32 = @intCast(rng.below(nets));
            if (a == b) continue;
            try specs.append(arena, try circuit.mos(arena, "n", @intCast(rng.below(3)), a, b, 1));
        }
        const x: u32 = @intCast(rng.below(nets));
        const supplies = [_]Supply{ .{ .net = 0, .role = .power, .domain = 0, .mv = 3300 }, .{ .net = 1, .role = .ground, .domain = 0, .mv = 3300 }, .{ .net = 2, .role = .power, .domain = 1, .mv = 1800 } };
        const vths = try arena.alloc(f64, specs.items.len);
        for (vths) |*t| t.* = @floatFromInt(300 + 100 * rng.below(6));
        // Without, then with, the inserted device on a new last net.
        var base = try circuit.build(nets, specs.items);
        defer base.deinit();
        for (vths, 0..) |t, d| try setValue(&base, d, nValue(t, null));
        var m0 = try base.intent(&supplies);
        defer m0.deinit(gpa);
        var v0 = try base.voltage(&m0);
        defer v0.deinit(gpa);
        try specs.append(arena, try circuit.mos(arena, "n", 0, x, nets, 1));
        var more = try circuit.build(nets + 1, specs.items);
        defer more.deinit();
        for (vths, 0..) |t, d| try setValue(&more, d, nValue(t, null));
        try setValue(&more, specs.items.len - 1, nValue(600, null));
        var m1 = try more.intent(&supplies);
        defer m1.deinit(gpa);
        var v1 = try more.voltage(&m1);
        defer v1.deinit(gpa);
        for (0..nets) |n| try testing.expectEqual(span(&base, &v0, n), span(&more, &v1, n));
        if (span(&base, &v0, x)) |r| {
            try expectSpan(&more, &v1, nets, @min(r[0], 2700), @min(r[1], 2700));
        } else try testing.expectEqual(@as(?[2]f64, null), span(&more, &v1, nets));
    }
}

test "the deck's vth, gamma, phi and derived_supply reach the propagation every voltage row reads" {
    // Oracle: hand-worked, through `drain_source` (the worst drain-source
    // difference, mV, against a 1 mV limit so each examined device is a
    // finding). nfet_t (gate VDD 1.8 V, bulk VSS, vth 0.5 V, gamma 0.4,
    // phi 0.7 V) from VDD to X: X reaches the bisected 1.8 V pass level,
    // so the device sees 1800 - that. clamp (no threshold) from VPUMP to Y:
    // Y reaches 4.5 to 5 V, and the clamp sees 5000 - 4500 = 500 mV.
    // Without the `derived_supply` line, or with it made from a supply
    // the intent does not declare, VPUMP and Y are reached by no supply
    // and the clamp is not examined.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const labels = [_][]const u8{ "VDD", "VSS", "VPUMP", "X", "Y" };
    const layout = try pc.circuit(arena, &labels, &.{ .{ .model = .nfet_b, .g = 0, .s = 0, .d = 3, .b = 1 }, pc.dev(.clamp, 1, 2, 4) }, &.{});
    const intent = try pc.intentText(arena, &.{.{ .name = "core", .mv = 1800 }}, &.{ .{ "VDD", "core", "power" }, .{ "VSS", "core", "ground" } });
    // The `nfet_b` marker is claimed by `nfet_t` too: retarget the drawn
    // transistor to it by its own marker layer.
    const deck = try std.mem.replaceOwned(u8, arena, drop_deck, "device mos mknb model \"nfet_b\" terminals [poly, diff, diff, well]\n", "");
    const pass = 1000.0 * (1.8 - bisectPassHigh(1.8, 0.5, 0.4, 0.7, 0.0));
    const f: Fixture = .{ .name = "erc/voltage_drop/deck", .deck = deck, .layout = layout, .intent = intent, .expect = &.{
        .{ .id = "ds.n", .examined = 1, .findings = &.{.{ .measured = .voltage(.{ .raw = pass }) }} },
        .{ .id = "ds.c", .examined = 1, .findings = &.{.{ .measured = .voltage(.{ .raw = 500 }) }} },
    } };
    try fixture.checkAll(&.{f});
    var bare = f;
    bare.name = "erc/voltage_drop/no_derived_supply";
    bare.deck = try std.mem.replaceOwned(u8, arena, deck, "derived_supply \"VPUMP\" min 4.5V max 5V from \"VDD\"\n", "");
    bare.expect = &.{ .{ .id = "ds.n", .examined = 1, .findings = &.{.{ .measured = .voltage(.{ .raw = pass }) }} }, .{ .id = "ds.c", .examined = 0 } };
    try fixture.checkAll(&.{bare});
    // Made from a supply the run does not have: not held.
    var orphan = bare;
    orphan.name = "erc/voltage_drop/from_absent_supply";
    orphan.deck = try std.mem.replaceOwned(u8, arena, deck, "from \"VDD\"", "from \"VDDX\"");
    try fixture.checkAll(&.{orphan});
}
