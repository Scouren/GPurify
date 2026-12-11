//! Supply nets fed at several declared points (catalog ERC-E8), through
//! the engine's whole path (fixture.zig): drawn met1 rails, an intent whose
//! supply lists its feeds, `erc.check`. Each fixture's numbers are worked
//! out by hand below it: a strap fed at both ends (the parabola), a
//! current divider through a feed's series resistance, a pad at its own
//! voltage driving current back into another, a feed over two layers; the
//! feed-current limit, a floating piece, and the two refusals.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const pc = @import("ported_circuit.zig");
const millivolts = pc.millivolts;
const cf = @import("closed_form/root.zig");
const rails = @import("exhaustive_rails.zig");
const at = rails.at;
const microamps = rails.microamps;
const claim = rails.claim;

const gpa = testing.allocator;

/// A density limit of 1 mA per µm of width, every segment mortal (Blech
/// 1 nA), rated at the 85 °C sign-off: a 1 µm rail breaks above 1000 µA.
const em_rule = "rule em electromigration(met1; max_density: 1mA/um, max_current_per_cut: 1000uA, blech_limit: 1nA, reference_temperature: 85C, activation_energy: 0.9eV, current_exponent: 2)";

// ---- private ----

fn multiFeed(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const deck = try rails.railDeck(arena, "rule ir ir_drop()\nrule fs floating_supply()\n" ++ em_rule);
    const ends = "{\"name\":\"west\",\"x_um\":0,\"y_um\":0.5,\"max_current_ua\":3000},{\"name\":\"east\",\"x_um\":32,\"y_um\":0.5,\"max_current_ua\":3000}";

    // The strap: 32 µm × 1 µm of met1 (4 µm is 4 squares, 0.5 Ω), fed at
    // both ends, seven 1 mA loads at 4, 8, …, 28 µm. By symmetry each end
    // feeds 3.5 mA; the segment k (from the nearer end) carries
    // 3500 − 1000 k µA, and the drop at load k is the uniform-load parabola
    // 0.5 Ω × 1 mA × k (8 − k) / 2 = 0.25 k (8 − k) mV: 1.75, 3, 3.75, 4,
    // 3.75, 3, 1.75, the maximum at the middle.
    var strap: Layout = .{};
    try rails.rail(&strap, arena, "VDD", 32_000, 0, 1000, &.{ 4000, 8000, 12_000, 16_000, 20_000, 24_000, 28_000 });
    const strap_limits = "{\"net\":\"VDD\",\"max_drop_mv\":3.5,\"budget_current_ua\":7000}";
    var strap_ir: std.ArrayList(Finding) = .empty;
    for ([_]i64{ 3, 4, 5 }) |k| {
        const drop = 0.25 * @as(f64, @floatFromInt(k * (8 - k)));
        try strap_ir.append(arena, at(millivolts(drop), k * 4000, 500));
    }
    // Both feeds carry 3.5 mA, over their 3 mA limit, at their taps.
    try strap_ir.append(arena, at(microamps(3500.0), 0, 500));
    try strap_ir.append(arena, at(microamps(3500.0), 32_000, 500));
    try out.append(arena, .{
        .name = "erc/multi_feed/strap/ir",
        .deck = deck,
        .layout = strap,
        .intent = try feedIntent(arena, ends, strap_limits),
        .expect = try claim(arena, "ir", strap_ir.items),
    });
    // Over 1000 µA: the three outer segments at each end.
    var strap_em: std.ArrayList(Finding) = .empty;
    for ([_]f64{ 3500.0, 2500.0, 1500.0 }) |i| for (0..2) |_| try strap_em.append(arena, microamps(i));
    try out.append(arena, .{
        .name = "erc/multi_feed/strap/em",
        .deck = deck,
        .layout = strap,
        .intent = try feedIntent(arena, ends, strap_limits),
        .expect = try claim(arena, "em", strap_em.items),
    });

    // The divider: a 20 µm rail, one 3 mA load at 10 µm (1.25 Ω from either
    // end); `a` ideal at 0 µm, `b` at 20 µm behind 1 Ω, both at 1.8 V. The
    // load splits inversely to the paths, 1.25 Ω and 2.25 Ω: a carries
    // 3000 × 2.25 / 3.5 = 1928.571… µA, b 3000 × 1.25 / 3.5 = 1071.428… µA.
    // Drops: the load 1.25 Ω × a = 2.410714… mV, b's tap 1 Ω × b =
    // 1.071428… mV, a's tap none.
    var divider: Layout = .{};
    try rails.rail(&divider, arena, "VDD", 20_000, 0, 1000, &.{10_000});
    const ia = 3000.0 * 2.25 / 3.5;
    const ib = 3000.0 * 1.25 / 3.5;
    try out.append(arena, .{
        .name = "erc/multi_feed/divider/equal_voltage",
        .deck = deck,
        .layout = divider,
        .intent = try feedIntent(arena, "{\"name\":\"a\",\"x_um\":0,\"y_um\":0.5,\"max_current_ua\":2000},{\"name\":\"b\",\"x_um\":20,\"y_um\":0.5,\"resistance_ohm\":1,\"max_current_ua\":1000}", "{\"net\":\"VDD\",\"max_drop_mv\":1.0,\"budget_current_ua\":3000}"),
        .expect = try arena.dupe(fixture.Expect, &.{.{ .id = "ir", .examined = 5, .findings = try arena.dupe(Finding, &.{
            at(millivolts(1.25 * ia / 1000.0), 10_000, 500),
            at(millivolts(1.0 * ib / 1000.0), 20_000, 500),
            at(microamps(ib), 20_000, 500),
        }) }}),
    });
    // The same divider with b's source at 1790 mV. Superposed by hand: the
    // 10 mV between the sources drives 10 mV / 3.5 Ω = 2857.142… µA from a
    // into b; the load splits as above. a carries 2857.14 + 1928.57 =
    // 33500/7 µA, b −1785.71… = −12500/7 µA (it sinks). Drops: the load
    // 1.25 Ω × 33500/7 µA = 335/56 mV, b's tap 1790 mV plus 1 Ω × 12500/7
    // µA below the 1.8 V nominal, 115/14 mV.
    try out.append(arena, .{
        .name = "erc/multi_feed/divider/own_voltage",
        .deck = deck,
        .layout = divider,
        .intent = try feedIntent(arena, "{\"name\":\"a\",\"x_um\":0,\"y_um\":0.5,\"max_current_ua\":4000},{\"name\":\"b\",\"x_um\":20,\"y_um\":0.5,\"resistance_ohm\":1,\"voltage_mv\":1790,\"max_current_ua\":2000}", "{\"net\":\"VDD\",\"max_drop_mv\":6.0,\"budget_current_ua\":3000}"),
        .expect = try claim(arena, "ir", &.{
            at(millivolts(115.0 / 14.0), 20_000, 500),
            at(microamps(33500.0 / 7.0), 0, 500),
        }),
    });

    // A feed point over both layers lands on the higher, met2: a 2 µm met2
    // cap over the rail's west end, one cut at 1.9 µm. Fed at 0.5 µm, the
    // 3 mA load at 10 µm sees met2 1.4 squares (0.0875 Ω), the cut
    // 0.0625 Ω and met1 8.1 squares (1.0125 Ω): 1.1625 Ω, 3.4875 mV. On
    // met1 alone it would be 9.5 squares, 1.1875 Ω, 3.5625 mV.
    var stack: Layout = .{};
    try rails.rail(&stack, arena, "VDD", 20_000, 0, 1000, &.{10_000});
    try stack.rect(arena, "met2", 0, 0, 2000, 1000);
    try stack.rect(arena, "via1", 1800, 400, 2000, 600);
    try out.append(arena, .{
        .name = "erc/multi_feed/two_layers",
        .deck = deck,
        .layout = stack,
        .intent = try feedIntent(arena, "{\"name\":\"top\",\"x_um\":0.5,\"y_um\":0.5}", "{\"net\":\"VDD\",\"max_drop_mv\":3.0,\"budget_current_ua\":3000}"),
        .expect = try claim(arena, "ir", &.{at(millivolts(3.4875), 10_000, 500)}),
    });

    // A second VDD rail, 40 µm (wider than the strap, so the default feed
    // point would be on it), no feed reaching it: a floating piece, one
    // finding at its first vertex (0, 3 µm) on every grid rule, measured 0
    // feeds against 1; the fed rail's numbers stand. `floating_supply`
    // flags that piece, not the strap the feeds hold. With a feed of its
    // own at its east end it is fed: no piece floats, and the strap's
    // numbers stand.
    var floating = strap;
    floating.shapes = try strap.shapes.clone(arena);
    floating.labels = try strap.labels.clone(arena);
    try floating.rect(arena, "met1", 0, 3000, 40_000, 4000);
    try floating.label(arena, "met1_text", 4000, 3500, "VDD");
    const piece: Finding = .{ .measured = .count(0), .at = .{ 0, 3000 } };
    try out.append(arena, .{
        .name = "erc/multi_feed/floating_piece/floating_supply",
        .deck = deck,
        .layout = floating,
        .intent = try feedIntent(arena, ends, strap_limits),
        .expect = try claim(arena, "fs", &.{piece}),
    });
    // Fed, the piece needs a load for its budget to reach (each labelled
    // piece is a net with the whole budget, else the current rules refuse):
    // one at its feed's tap, which no segment carries.
    var two_fed = floating;
    two_fed.shapes = try floating.shapes.clone(arena);
    two_fed.labels = try floating.labels.clone(arena);
    try cf.loadAt(arena, &two_fed, 40_000, 3000);
    const both = try std.mem.concat(arena, u8, &.{ ends, ",{\"name\":\"far\",\"x_um\":40,\"y_um\":3.5}" });
    try out.append(arena, .{
        .name = "erc/multi_feed/two_fed_pieces",
        .deck = deck,
        .layout = two_fed,
        .intent = try feedIntent(arena, both, strap_limits),
        .expect = try arena.dupe(fixture.Expect, &.{ .{ .id = "fs" }, .{ .id = "ir", .findings = strap_ir.items }, .{ .id = "em", .findings = strap_em.items } }),
    });
    try out.append(arena, .{
        .name = "erc/multi_feed/floating_piece/ir",
        .deck = deck,
        .layout = floating,
        .intent = try feedIntent(arena, ends, strap_limits),
        .expect = try claim(arena, "ir", try std.mem.concat(arena, Finding, &.{ strap_ir.items, &.{piece} })),
    });
    try out.append(arena, .{
        .name = "erc/multi_feed/floating_piece/em",
        .deck = deck,
        .layout = floating,
        .intent = try feedIntent(arena, ends, strap_limits),
        .expect = try claim(arena, "em", try std.mem.concat(arena, Finding, &.{ strap_em.items, &.{piece} })),
    });

    // Refusals: a feed off every VDD shape, and two ideal feeds on one tap
    // (two pads would fix one node at two voltages).
    for ([_][2][]const u8{
        .{ "off_net", "{\"name\":\"far\",\"x_um\":50,\"y_um\":50}" },
        .{ "coincident", "{\"name\":\"p\",\"x_um\":0,\"y_um\":0.5},{\"name\":\"q\",\"x_um\":0,\"y_um\":0.5,\"voltage_mv\":1700}" },
    }) |case| try out.append(arena, .{
        .name = try std.fmt.allocPrint(arena, "erc/multi_feed/refused/{s}", .{case[0]}),
        .deck = deck,
        .layout = strap,
        .intent = try feedIntent(arena, case[1], strap_limits),
        .expect = try arena.dupe(fixture.Expect, &.{ .{ .id = "ir", .outcome = .refused }, .{ .id = "em", .outcome = .refused } }),
    });
}

/// A 1.8 V VDD supply at the 85 °C sign-off whose `feeds` array is
/// `feeds` (JSON objects), `limits` inside the limits array.
fn feedIntent(arena: Allocator, feeds: []const u8, limits: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{{\"temperature_c\":85,\"domains\":{{\"core\":{{\"voltage_mv\":1800}}}},\"supplies\":[{{\"net\":\"VDD\",\"domain\":\"core\",\"role\":\"power\",\"feeds\":[{s}]}}],\"limits\":[{s}]}}", .{ feeds, limits });
}

test "multi-feed rails report the hand-worked drops, segment and feed currents" {
    // Oracle: closed forms worked by hand beside each fixture in
    // `multiFeed` (the uniform-load parabola, current dividers, Ohm's law
    // through a stack), never the engine's ladder.
    try rails.checkGroup(multiFeed);
}

test "a single ideal feed at the default feed point changes nothing" {
    // Oracle: metamorphic. A supply that declares no feed is fed at its
    // anchor shape's centre; declaring one ideal feed at exactly that
    // point at the nominal is the same network, so every row and finding
    // is the same (exhaustive_ir.zig's 20 µm ladder, fed at 10 µm).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const deck = try rails.railDeck(arena, "rule ir ir_drop()\n" ++ em_rule);
    var l: Layout = .{};
    try rails.rail(&l, arena, "VDD", 20_000, 0, 1000, &.{ 12_000, 14_000, 18_000 });
    const limits = "{\"net\":\"VDD\",\"max_drop_mv\":0.5,\"budget_current_ua\":3000}";
    const plain = try fixture.run(arena, &.{ .name = "plain", .deck = deck, .layout = l, .intent = try rails.intent(arena, &.{.{ "VDD", "power" }}, limits) });
    const fed = try fixture.run(arena, &.{ .name = "fed", .deck = deck, .layout = l, .intent = try feedIntent(arena, "{\"name\":\"centre\",\"x_um\":10,\"y_um\":0.5}", limits) });
    try testing.expectEqual(plain.rows.len, fed.rows.len);
    for (plain.rows, fed.rows) |a, b| {
        try testing.expectEqualStrings(a.id, b.id);
        try testing.expectEqual(a.outcome, b.outcome);
        try testing.expectEqual(a.examined, b.examined);
    }
    try testing.expect(plain.findings.len >= 4);
    try testing.expectEqual(plain.findings.len, fed.findings.len);
    for (plain.findings, fed.findings) |a, b| {
        try testing.expectEqualStrings(a.id, b.id);
        try testing.expect(fixture.same(a.measured, b.measured));
        try testing.expectEqual(a.at, b.at);
    }
}

test "a multi-feed run reports the same bits every time" {
    // Oracle: determinism. The ERC stage takes no thread count (its folds
    // are fixed-order), so the same inputs give the same rows and the same
    // measured bits, run after run: the strap with a floating piece, run
    // three times.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try multiFeed(arena, &all);
    const f = for (all.items) |x| {
        if (std.mem.eql(u8, x.name, "erc/multi_feed/floating_piece/em")) break x;
    } else return error.NoFixture;
    const first = try fixture.run(arena, &f);
    try testing.expect(first.findings.len > 0);
    for (0..2) |_| {
        const again = try fixture.run(arena, &f);
        try testing.expectEqual(first.rows.len, again.rows.len);
        for (first.rows, again.rows) |a, b| try testing.expect(std.mem.eql(u8, a.id, b.id) and std.meta.eql(a.outcome, b.outcome) and a.examined == b.examined);
        try testing.expectEqual(first.findings.len, again.findings.len);
        for (first.findings, again.findings) |a, b| {
            try testing.expectEqualStrings(a.id, b.id);
            try testing.expectEqual(a.measured.raw, b.measured.raw);
            try testing.expectEqual(a.at, b.at);
        }
    }
}
