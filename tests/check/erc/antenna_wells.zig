//! `antenna_well` (ERC-A16): path-based plasma-damage checks over the
//! well/diode graph, on small layouts whose ratios are worked by hand. A
//! 1 µm² gate sits in well W1 (20 µm²); a metal strap joins its poly to a
//! 2 µm² junction in well W2 (25 µm²). Unprotected, the gate reads
//! `imbalance` 25 / 1, `isolated` 20 / 1 and `unintended_diode` 2 / 1. A
//! junction on the gate's net in W1 protects it, and so does a tie that
//! puts W1 and W2 on one net (the connectivity waiver); a second gate on
//! the net in W1 doubles the gate area and halves every ratio.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("fixture.zig");
const pa = @import("ported_antenna/root.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Expect = fixture.Expect;

/// Conductors diff (the junctions), well, poly and met1; `cont` joins diff
/// and poly to met1, `wtie` joins a well to met1; `gate` is the channel,
/// on poly as the mos row names it.
const process =
    \\grid 1nm
    \\layer poly = gds(1, 0)
    \\layer diff = gds(2, 0)
    \\layer well = gds(3, 0)
    \\layer wtie = gds(4, 0)
    \\layer cont = gds(5, 0)
    \\layer met1 = gds(6, 0)
    \\layer gate = gds(7, 0)
    \\connect conductors [diff, well, poly, met1]
    \\connect touch_within_layer
    \\connect via cont [diff, met1]
    \\connect via cont [poly, met1]
    \\connect via wtie [well, met1]
    \\device mos gate model "nfet" terminals [poly, diff, diff]
    \\
;

const measures = [_][]const u8{ "imbalance", "isolated", "unintended_diode" };

/// What a variant of the layout adds to the base.
const Variant = struct {
    /// The gate outside every well (W1 not drawn).
    substrate: bool = false,
    /// A junction on the gate's net inside W1.
    own_junction: bool = false,
    /// W1 and W2 tied to one met1 net.
    tied: bool = false,
    /// A second 1 µm² gate on the net in W1.
    second_gate: bool = false,
    /// A second junction on the gate's net, in a third well W3.
    third_well: bool = false,
};

/// The first gate's centre: the marker of its group.
const centre = [2]i64{ 500, 500 };

// ---- private ----

/// The base layout and `v`'s additions, in nm. The gate (0..1000)² on
/// poly (0..1000, 0..3000), contacted at y 2500..2700 to the met1 strap
/// (300..12500, 2400..2800); W1 (-1500..2500, -1500..3500), 20 µm²; W2
/// (10000..15000, 0..5000), 25 µm², holding the junction (11000..13000,
/// 2000..3000), 2 µm², contacted to the strap.
fn layout(arena: Allocator, v: Variant) !Layout {
    var l: Layout = .{};
    const base = [_]struct { []const u8, pa.Rect }{
        .{ "poly", .{ 0, 0, 1000, 3000 } },
        .{ "gate", .{ 0, 0, 1000, 1000 } },
        .{ "cont", .{ 400, 2500, 600, 2700 } },
        .{ "met1", .{ 300, 2400, 12500, 2800 } },
        .{ "well", .{ 10000, 0, 15000, 5000 } },
        .{ "diff", .{ 11000, 2000, 13000, 3000 } },
        .{ "cont", .{ 11900, 2500, 12100, 2700 } },
    };
    for (base) |s| try pa.rect(arena, &l, s[0], s[1]);
    if (!v.substrate) try pa.rect(arena, &l, "well", .{ -1500, -1500, 2500, 3500 });
    if (v.own_junction) {
        try pa.rect(arena, &l, "diff", .{ 1500, 2300, 2400, 2900 });
        try pa.rect(arena, &l, "cont", .{ 1800, 2500, 2000, 2700 });
    }
    // A tie in each well, both on one met1 net clear of the strap.
    if (v.tied) for ([_][]const u8{ "wtie", "met1", "wtie", "met1", "met1" }, [_]pa.Rect{
        .{ -1000, -1000, -800, -800 },
        .{ -1100, -1100, -700, 4400 },
        .{ 14000, 4000, 14200, 4200 },
        .{ 14000, 4000, 14300, 4400 },
        .{ -1100, 4200, 14300, 4400 },
    }) |layer, r| try pa.rect(arena, &l, layer, r);
    // A second gate (-1000..0, -1000..0) in W1, its poly run up to touch
    // the first's at x = 0.
    if (v.second_gate) for ([_][]const u8{ "poly", "poly", "poly", "gate" }, [_]pa.Rect{
        .{ -1000, -1000, 0, 0 },
        .{ -1000, 0, -800, 3000 },
        .{ -800, 2400, 0, 3000 },
        .{ -1000, -1000, 0, 0 },
    }) |layer, r| try pa.rect(arena, &l, layer, r);
    // W3 (16000..20000, 0..4000), 16 µm², holding a junction (17000..18500,
    // 2000..3000), 1.5 µm², contacted to the strap run on to x 18000.
    if (v.third_well) for ([_][]const u8{ "well", "diff", "met1", "cont" }, [_]pa.Rect{
        .{ 16000, 0, 20000, 4000 },
        .{ 17000, 2000, 18500, 3000 },
        .{ 12500, 2400, 18000, 2800 },
        .{ 17650, 2500, 17850, 2700 },
    }) |layer, r| try pa.rect(arena, &l, layer, r);
    return l;
}

/// The one row `measure`, against `limit`.
fn deck(arena: Allocator, measure: []const u8, limit: f64) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}rule {s} antenna_well(gate, well, diff; measure: {s}, max_ratio: {d})\n", .{ process, measure, measure, limit });
}

/// Each measure's expected ratio on `v`, swept one part in a thousand
/// either side of it (null: the measure does not apply, nothing examined).
fn expectRatios(o: *pa.Out, name: []const u8, v: Variant, ratios: [3]?f64) !void {
    const a = o.arena;
    for (measures, ratios) |m, ratio| {
        const value = ratio orelse {
            try o.add(.{
                .name = try std.fmt.allocPrint(a, "erc/antenna_well/{s}/{s}", .{ name, m }),
                .deck = try deck(a, m, 1.0),
                .layout = try layout(a, v),
                .expect = try a.dupe(Expect, &.{.{ .id = m, .examined = 0 }}),
            });
            continue;
        };
        for (pa.sweep(value)) |limit| try o.add(.{
            .name = try std.fmt.allocPrint(a, "erc/antenna_well/{s}/{s}/{s}", .{ name, m, pa.side(limit, value) }),
            .deck = try deck(a, m, limit),
            .layout = try layout(a, v),
            .expect = try a.dupe(Expect, &.{.{ .id = m, .examined = 1, .findings = try pa.ratioFindings(a, &.{.{ .value = value, .at = centre }}, limit) }}),
        });
    }
}

// Oracle: hand-worked ratios on the drawn path graph (the header's areas):
// gate in W1 joined only to a junction in W2: imbalance 25 / 1, isolated
// 20 / 1, unintended 2 / 1; a second 1 µm² gate halves each; a gate in the
// substrate has no own well to isolate. Each swept below, at and above.
test "a gate whose net discharges only into another well reads that well's area, its own and the junctions' over its gate area" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var o: pa.Out = .{ .arena = arena_state.allocator() };
    try expectRatios(&o, "unprotected", .{}, .{ 25, 20, 2 });
    try expectRatios(&o, "two_gates", .{ .second_gate = true }, .{ 12.5, 10, 1 });
    try expectRatios(&o, "substrate", .{ .substrate = true }, .{ 25, null, 2 });
    try fixture.checkAll(o.list.items);
}

// Oracle: hand-worked areas (the header's): the gate's net reaches a 2 µm²
// junction in W2 (25 µm²) and a 1.5 µm² junction in W3 (16 µm²), none in
// its own W1 (20 µm²): unintended_diode sums them, (2 + 1.5) / 1 = 3.5;
// imbalance takes the larger well, 25 / 1; isolated W1, 20 / 1. Swept
// below, at and above: just below 3.5 the summed junctions violate where
// the larger junction alone (2) would not.
test "an unprotected gate's unintended diodes are the sum of its net's junctions in other wells" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var o: pa.Out = .{ .arena = arena_state.allocator() };
    try expectRatios(&o, "two_wells", .{ .third_well = true }, .{ 25, 20, 3.5 });
    try fixture.checkAll(o.list.items);
}

// Oracle: the waivers, by construction: a junction on the net inside the
// gate's own well, or a tie putting both wells on one net, leaves no
// unprotected group, so nothing is examined and nothing found.
test "a junction in the gate's own well or a tie between the wells waives every well measure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var o: pa.Out = .{ .arena = arena_state.allocator() };
    try expectRatios(&o, "own_junction", .{ .own_junction = true }, .{ null, null, null });
    try expectRatios(&o, "tied", .{ .tied = true }, .{ null, null, null });
    try fixture.checkAll(o.list.items);
}

// Oracle: the kind's contract: a well that is no deck conductor has no net
// to tie, so the row is refused, never run on a guess.
test "an antenna well row whose well is not a conductor is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var rules: std.ArrayList(u8) = .empty;
    for (measures) |m| try rules.appendSlice(a, (try deck(a, m, 10))[process.len..]);
    const text = try std.mem.replaceOwned(u8, a, try std.mem.concat(a, u8, &.{ process, rules.items }), "connect conductors [diff, well, poly, met1]", "connect conductors [diff, poly, met1]");
    const no_tie = try std.mem.replaceOwned(u8, a, text, "connect via wtie [well, met1]\n", "");
    var expect: [3]Expect = undefined;
    for (&expect, measures) |*e, m| e.* = .{ .id = m, .outcome = .refused };
    try fixture.checkAll(&.{.{ .name = "erc/antenna_well/refused", .deck = no_tie, .layout = try layout(a, .{}), .expect = &expect }});
}
