//! Fix hints of antenna rows whose ratio moves with the diode (ERC-A15):
//! LEF's `ANTENNAGATEPLUSDIFF` and `ANTENNAAREAMINUSDIFF` (GF180MCU's
//! ANT.16). The hint is the least diode area that brings the gate to its
//! limit, and one property per collector layer gives the area a diode needs
//! when a router wires it on that layer, so it joins the net only from that
//! layer's etch stage on. Two oracles: each hint is the LEF/DEF 5.8 PAR
//! formula (p. 140, Appendix C) solved for the diode by hand, and each is
//! drawn back into the layout and the check run again: the hinted area
//! clears the gate, one square nanometre less does not, and a hinted diode
//! on one of two gates clears that gate's finding only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const check = @import("check");
const fixture = @import("fixture.zig");
const pa = @import("ported_antenna/root.zig");
const Measurement = check.report.Measurement;
const Layout = fixture.Layout;
const Found = fixture.Found;

/// Both moving forms on the one node: `plus` reads `ANTENNAGATEPLUSDIFF 1`,
/// `minus` reads `ANTENNAAREAMINUSDIFF 1`, each cumulative over met1 and
/// met2 against 7.
const Form = enum { plus, minus };

/// Where a drawn diode joins the gate's net: on the gate's own met1, or on
/// a met1 island that only met2 joins (a router's diode wired on met2).
const Join = enum { met1, met2 };

/// The gate stub's offset for a second, identical node.
const second: i64 = 30_000;

// ---- private ----

/// The cumulative row "ae" of `form` over met1 and met2, the diode on diff.
fn deck(arena: Allocator, form: Form) ![]const u8 {
    const minus: f64, const plus: f64 = switch (form) {
        .plus => .{ 0, 1 },
        .minus => .{ 1, 0 },
    };
    return pa.antennaDeck(arena, try std.fmt.allocPrint(arena, "rule ae antenna_electrical(gate, met1, met2; max_ratio: 7, sidewall: none, cut_factor: 1, diode: diff, diode_credit: 0, diode_bonus: 0, area_minus_diode: {d}, gate_plus_diode: {d}, diode_reduce: none, diode_max_ratio: none, exempt: none)", .{ minus, plus }));
}

/// A 1 µm² gate whose poly a contact lifts to 4 µm² of met1 (0..4000,
/// 1600..2600), a via1 lifting that to 10 µm² of met2 (3000..13000,
/// 2000..3000), all moved right by `dx`. With no diode: PAR(met1) = 4,
/// PAR(met2) = 10, CAR 14 against 7.
fn node(arena: Allocator, l: *Layout, dx: i64) !void {
    const shapes = [_]struct { []const u8, pa.Rect }{
        .{ "poly", .{ 0, 0, 1000, 2000 } },
        .{ "gate", .{ 0, 0, 1000, 1000 } },
        .{ "cont", .{ 400, 1700, 600, 1900 } },
        .{ "met1", .{ 0, 1600, 4000, 2600 } },
        .{ "via1", .{ 3000, 2000, 3200, 2200 } },
        .{ "met2", .{ 3000, 2000, 13000, 3000 } },
    };
    for (shapes) |s| try pa.rect(arena, l, s[0], .{ s[1][0] + dx, s[1][1], s[1][2] + dx, s[1][3] });
}

/// A diode of exactly `area` nm² on diff, 1000 nm wide (a sliver one nm
/// tall on top carries the remainder), contacted to met1 and joined to the
/// node at `dx` as `join` says.
fn diode(arena: Allocator, l: *Layout, dx: i64, join: Join, area: i64) !void {
    std.debug.assert(area >= 300_000);
    const x: i64 = dx + @as(i64, if (join == .met1) 2000 else 9000);
    const y: i64 = if (join == .met1) 1700 else 2100;
    const tall = @divTrunc(area, 1000);
    const rest = @mod(area, 1000);
    try pa.rect(arena, l, "diff", .{ x, y, x + 1000, y + tall });
    if (rest > 0) try pa.rect(arena, l, "diff", .{ x, y + tall, x + rest, y + tall + 1 });
    try pa.rect(arena, l, "cont", .{ x + 400, y + 100, x + 600, y + 300 });
    if (join == .met1) return;
    try pa.rect(arena, l, "met1", .{ dx + 8000, 2000, dx + 12000, 6000 });
    try pa.rect(arena, l, "via1", .{ dx + 11000, 2200, dx + 11200, 2400 });
}

/// The findings of `form`'s row over `l`.
fn findings(arena: Allocator, form: Form, l: Layout) ![]const Found {
    const f: fixture.Fixture = .{ .name = "erc/antenna_hint", .deck = try deck(arena, form), .layout = l };
    const ran = try fixture.run(arena, &f);
    for (ran.findings) |fd| try testing.expectEqualStrings("ae", fd.id);
    return ran.findings;
}

/// The one gate node with `form`'s hinted diode drawn, then one nm² short
/// of it, joined as `join`: clean at the hint, one finding short of it.
fn redrawn(form: Form, join: Join, hinted: i64) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]i64{ 0, 1 }) |less| {
        var l: Layout = .{};
        try node(arena, &l, 0);
        try diode(arena, &l, 0, join, hinted - less);
        const got = try findings(arena, form, l);
        testing.expectEqual(@as(usize, @intCast(less)), got.len) catch |e| {
            std.debug.print("{t} joined on {t}, diode {d} nm²: {d} findings\n", .{ form, join, hinted - less, got.len });
            return e;
        };
    }
}

// Oracle: LEF/DEF 5.8 p. 140 PAR solved for the diode by hand. `plus`: PAR
// = area / (gate + D), so CAR = 4 / (1 + D) + 10 / (1 + D) <= 7 at D = 1
// µm²; on met2 only, 4 + 10 / (1 + D) <= 7 at D = 7/3 µm², 2333333.3 nm²,
// so 2333334. `minus`: PAR = (area - D) / gate, (4 - D) + (10 - D) <= 7 at
// D = 3.5 µm²; on met2 only, 4 + (10 - D) <= 7 at D = 7 µm².
test "a moving antenna ratio hints the least diode that brings it to its limit and per layer where a router wires it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    try node(arena, &l, 0);
    for ([_]struct { Form, f64, i128, i128 }{
        .{ .plus, 14, 1_000_000, 2_333_334 },
        .{ .minus, 14, 3_500_000, 7_000_000 },
    }) |c| {
        const got = try findings(arena, c[0], l);
        try testing.expectEqual(@as(usize, 1), got.len);
        try testing.expectEqual(c[1], got[0].measured.float());
        try testing.expectEqual(@as(?Measurement, .area(c[2])), got[0].fix);
        try testing.expectEqual(@as(usize, 2), got[0].props.len);
        try testing.expectEqualStrings("met1", got[0].props[0].name);
        try testing.expectEqual(Measurement.area(c[2]), got[0].props[0].value);
        try testing.expectEqualStrings("met2", got[0].props[1].name);
        try testing.expectEqual(Measurement.area(c[3]), got[0].props[1].value);
    }
}

// Oracle: the metamorphic re-run. The hint drawn as a diode in place and
// the check run again: at the hinted area the gate is clean, one nm² less
// and it is not (the areas from the test above, each drawn exactly).
test "an antenna hint drawn as a diode clears the gate and one square nanometre less does not" {
    try redrawn(.plus, .met1, 1_000_000);
    try redrawn(.plus, .met2, 2_333_334);
    try redrawn(.minus, .met1, 3_500_000);
    try redrawn(.minus, .met2, 7_000_000);
}

// Oracle: the metamorphic re-run on two identical, separate nodes: both
// fail with the same hint; the hinted diode on the first leaves exactly the
// second's finding, at the second gate's centre.
test "a hinted diode on one of two gates clears that gate's finding only" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    try node(arena, &l, 0);
    try node(arena, &l, second);
    const both = try findings(arena, .plus, l);
    try testing.expectEqual(@as(usize, 2), both.len);
    for (both) |fd| try testing.expectEqual(@as(?Measurement, .area(1_000_000)), fd.fix);
    try diode(arena, &l, 0, .met1, 1_000_000);
    const left = try findings(arena, .plus, l);
    try testing.expectEqual(@as(usize, 1), left.len);
    try testing.expectEqual([2]i64{ second + 500, 500 }, left[0].at);
}
