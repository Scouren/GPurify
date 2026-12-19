//! The cut-class table's cells beyond SIDE/END (DRC-063, issue #6) and
//! `orthogonal_space`, through deck text: the second (run-length) value,
//! `CENTERTOCENTER` and `CENTERANDEDGE` cells, `SAMENET` and `SAMEMETAL`
//! tables, `LAYER` tables between two cut layers, `EXACTALIGNEDSPACING`, and
//! LEF `SPACINGTABLE ORTHOGONAL`. Each case is drawn by hand and its
//! findings worked by hand from the LEF 5.8 text's definition; each runs
//! under the eight symmetries of the square (or the four that keep an axis)
//! at two translations. `cut_class_brute.zig` holds the same cells to a
//! brute-force reference over random layouts.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const common = @import("common.zig");
const F = common.Finding;
const Layout = common.Layout;
const gpa = common.gpa;

/// Cut layers `v1` and `v2` between metals `m1`, `m2` and `m3`, each its
/// own GDS layer, the metals conductors joined by the cuts.
const head =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer m2 = gds(3, 0)
    \\layer v2 = gds(4, 0)
    \\layer m3 = gds(5, 0)
    \\connect conductors [m1, m2, m3]
    \\connect touch_within_layer
    \\connect via v1 [m1, m2]
    \\connect via v2 [m2, m3]
    \\
;

const none: []const F = &.{};

// ---- private ----

/// One class, a 100 nm square, all four cells `s` (a square faces END).
fn table(comptime s: []const u8) []const u8 {
    return "short: [100nm], long: [100nm], space: [[" ++ s ++ ", " ++ s ++ "], [" ++ s ++ ", " ++ s ++ "]]";
}

/// The same, as second values.
fn second(comptime s: []const u8) []const u8 {
    return "prl_space: [[" ++ s ++ ", " ++ s ++ "], [" ++ s ++ ", " ++ s ++ "]]";
}

/// A 100 nm square cut with its lower left corner at `(x, y)`.
fn sq(x: i64, y: i64) [4]i64 {
    return .{ x, y, x + 100, y + 100 };
}

/// `rules` over `boxes` (each on its named layer): each id's findings,
/// under every symmetry (`axes`: only those keeping the axes).
fn expect(rules: []const u8, boxes: []const struct { []const u8, [4]i64 }, claims: []const common.Claim, axes: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.mem.concat(arena.allocator(), u8, &.{ head, rules, "\n" });
    var l: Layout = .{};
    defer l.deinit();
    for (boxes) |b| try l.rect(b[0], b[1][0], b[1][1], b[1][2], b[1][3]);
    if (axes) try common.checkAxes(rules, text, &l, claims) else try common.checkEverywhere(rules, text, &l, claims);
}

/// One gap finding with its limit.
fn gap(comptime measured: i64, comptime limit: i64) []const F {
    return comptime &[_]F{F.length(measured).limitOf(.length(limit))};
}

/// Compiles `rule`; the error and the parameter its diagnostic names, or
/// null for a deck that loads.
fn load(a: Allocator, rule: []const u8) !?struct { anyerror, []const u8 } {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: check.deck.compile.Diag = .{};
    var deck = check.deck.compile.compile(gpa, a, try std.mem.concat(a, u8, &.{ head, rule, "\n" }), try geom.Grid.init(1000), &strings, &diag) catch |err| {
        return .{ err, try a.dupe(u8, diag.rule.param) };
    };
    deck.deinit(gpa);
    return null;
}

// ---- tests ----

test "a pair whose run exceeds PRL reads the second value" {
    // Oracle: LEF 5.8 LEF58_SPACINGTABLE CUTCLASS: a cell's second value
    // holds a pair whose parallel run exceeds the PRL value, the first any
    // other; by hand, squares 100 tall offset 70 run 30 (first value),
    // offset 69 run 31 (second); diagonal squares run below 0.
    const d = comptime ("rule t cut_class_space(v1; " ++ table("100nm") ++ ", " ++ second("150nm") ++ ", prl: 30nm)");
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(220, 0) } }, &.{.{ .id = "t", .findings = gap(120, 150) }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{.{ .id = "t", .findings = none }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(220, 70) } }, &.{.{ .id = "t", .findings = none }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(199, 70) } }, &.{.{ .id = "t", .findings = gap(99, 100) }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(249, 69) } }, &.{.{ .id = "t", .findings = gap(149, 150) }}, false);
    // Apart (50, 50): floor(sqrt(5000)) = 70, held to the first value.
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(150, 150) } }, &.{.{ .id = "t", .findings = gap(70, 100) }}, false);
}

test "a CENTERTOCENTER cell measures centre to centre" {
    // Oracle: LEF 5.8 CENTERTOCENTER: the class pair's spacing is from
    // centre to centre. By hand: squares 99 apart have centres 199 apart;
    // 100 apart, 200; squares apart (50, 50) have centres 212 apart, and
    // the edge-to-edge row holds them at floor(sqrt(5000)) = 70.
    const c2c = comptime ("rule c cut_class_space(v1; " ++ table("200nm") ++ ", center_to_center: [0, 0])\nrule e cut_class_space(v1; " ++ table("200nm") ++ ")");
    try expect(c2c, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(199, 0) } }, &.{ .{ .id = "c", .findings = gap(199, 200) }, .{ .id = "e", .findings = gap(99, 200) } }, false);
    try expect(c2c, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(200, 0) } }, &.{ .{ .id = "c", .findings = none }, .{ .id = "e", .findings = gap(100, 200) } }, false);
    try expect(c2c, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(150, 150) } }, &.{ .{ .id = "c", .findings = none }, .{ .id = "e", .findings = gap(70, 200) } }, false);
}

test "a CENTERANDEDGE cell measures centres past the run and edges short of it" {
    // Oracle: LEF 5.8 CENTERANDEDGE: the second value, read past the PRL,
    // is centre to centre, the first edge to edge. By hand: side by side 99
    // apart, centres 199 (held to 200); 100 apart, 200; squares apart
    // (50, 50) run below 0, their edges 70 apart (held to 100); apart
    // (80, 80), 113.
    const d = comptime ("rule t cut_class_space(v1; " ++ table("100nm") ++ ", " ++ second("200nm") ++ ", center_and_edge: [0, 0])");
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(199, 0) } }, &.{.{ .id = "t", .findings = gap(199, 200) }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(200, 0) } }, &.{.{ .id = "t", .findings = none }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(150, 150) } }, &.{.{ .id = "t", .findings = gap(70, 100) }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(180, 180) } }, &.{.{ .id = "t", .findings = none }}, false);
}

test "SAMENET holds pairs on one net, the plain table different nets" {
    // Oracle: LEF 5.8 SAMENET: the table holds only cuts on one net; the
    // deck states the plain table's exemption of those pairs as `nets:
    // different`. Two cuts on one m1 strip share a net; on two pads, not
    // (150 or 90 apart: held by the plain table only).
    const d = comptime ("rule s cut_class_space(v1; " ++ table("100nm") ++ ", nets: same, net_metal: m1)\nrule x cut_class_space(v1; " ++ table("200nm") ++ ", nets: different, net_metal: m1)");
    const strip = [4]i64{ -50, -50, 450, 150 };
    // Each cut has an m2 pad its own size, so the via joins its two metals.
    try expect(d, &.{ .{ "m1", strip }, .{ "m2", sq(0, 0) }, .{ "m2", sq(250, 0) }, .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = none } }, false);
    try expect(d, &.{ .{ "m1", strip }, .{ "m2", sq(0, 0) }, .{ "m2", sq(190, 0) }, .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 0) } }, &.{ .{ .id = "s", .findings = gap(90, 100) }, .{ .id = "x", .findings = none } }, false);
    try expect(d, &.{ .{ "m1", sq(0, 0) }, .{ "m1", sq(250, 0) }, .{ "m2", sq(0, 0) }, .{ "m2", sq(250, 0) }, .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = gap(150, 200) } }, false);
    try expect(d, &.{ .{ "m1", sq(0, 0) }, .{ "m1", sq(190, 0) }, .{ "m2", sq(0, 0) }, .{ "m2", sq(190, 0) }, .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = gap(90, 200) } }, false);
}

test "a net table without nets is refused" {
    // Oracle: the kind's contract (docs/src/reference/drc/cut.md, DRC-063):
    // a row reading nets refuses a layout whose cuts carry none.
    const d = comptime ("rule s cut_class_space(v1; " ++ table("100nm") ++ ", nets: same)");
    const no_nets = "grid 1nm\nlayer v1 = gds(2, 0)\n" ++ d ++ "\n";
    var l: Layout = .{};
    defer l.deinit();
    try l.rects("v1", &.{ sq(0, 0), sq(190, 0) });
    var r = try common.run(no_nets, &l);
    defer r.deinit();
    try testing.expectEqual(check.report.Outcome.refused, r.row("s").outcome);
}

test "SAMEMETAL holds cuts sharing a figure of the named metal" {
    // Oracle: LEF 5.8 SAMEMETAL: the table holds cuts on one metal shape,
    // here m1's merged figures; `except_same_metal` the other pairs. Two
    // cuts on one strip, or on two abutting rectangles of m1 (one figure),
    // share it; two m1 pads joined only by an m2 strip, or 90 apart, do
    // not.
    const d = comptime ("rule s cut_class_space(v1; " ++ table("100nm") ++ ", same_metal: m1)\nrule x cut_class_space(v1; " ++ table("200nm") ++ ", except_same_metal: m1)");
    const strip = [4]i64{ -50, -50, 450, 150 };
    try expect(d, &.{ .{ "m1", strip }, .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = none } }, false);
    try expect(d, &.{ .{ "m1", strip }, .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 0) } }, &.{ .{ .id = "s", .findings = gap(90, 100) }, .{ .id = "x", .findings = none } }, false);
    try expect(d, &.{ .{ "m1", .{ -50, -50, 175, 150 } }, .{ "m1", .{ 175, -50, 450, 150 } }, .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = none } }, false);
    try expect(d, &.{ .{ "m1", sq(0, 0) }, .{ "m1", sq(250, 0) }, .{ "m2", strip }, .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = gap(150, 200) } }, false);
    try expect(d, &.{ .{ "m1", sq(0, 0) }, .{ "m1", sq(190, 0) }, .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 0) } }, &.{ .{ .id = "s", .findings = none }, .{ .id = "x", .findings = gap(90, 200) } }, false);
}

test "a LAYER table holds cuts on two layers, stacked ones with no_stack" {
    // Oracle: LEF 5.8 LAYER secondLayerName [NOSTACK]: the table holds a
    // cut against the second layer's cuts; a stacked pair is allowed
    // unless NOSTACK. By hand: 120 apart; one exactly over the other
    // (gap 0); half over it (gap 0, not stacked).
    const d = comptime ("rule x cut_class_space(v2, v1; " ++ table("150nm") ++ ")\nrule n cut_class_space(v2, v1; " ++ table("150nm") ++ ", no_stack: true)");
    try expect(d, &.{ .{ "v2", sq(0, 0) }, .{ "v1", sq(220, 0) } }, &.{ .{ .id = "x", .findings = gap(120, 150) }, .{ .id = "n", .findings = gap(120, 150) } }, false);
    try expect(d, &.{ .{ "v2", sq(0, 0) }, .{ "v1", sq(0, 0) } }, &.{ .{ .id = "x", .findings = none }, .{ .id = "n", .findings = gap(0, 150) } }, false);
    try expect(d, &.{ .{ "v2", sq(0, 0) }, .{ "v1", sq(50, 0) } }, &.{ .{ .id = "x", .findings = gap(0, 150) }, .{ .id = "n", .findings = gap(0, 150) } }, false);
    // Two cuts on v2 alone are no pair of the table.
    try expect(d, &.{ .{ "v2", sq(0, 0) }, .{ "v2", sq(120, 0) } }, &.{ .{ .id = "x", .findings = none }, .{ .id = "n", .findings = none } }, false);
}

test "EXACTALIGNEDSPACING holds exactly aligned cuts of the class" {
    // Oracle: LEF 5.8 EXACTALIGNEDSPACING [HORIZONTAL | VERTICAL]: two
    // cuts of the class whose spans across the axis are equal take the
    // exact-aligned space in place of the cell. By hand: side by side 90
    // apart, aligned, clean under 80; offset 10, held to 100; one above the
    // other, aligned only under VERTICAL (or no axis).
    const h = comptime ("rule h cut_class_space(v1; " ++ table("100nm") ++ ", exact_aligned: [80nm], exact_axis: horizontal)");
    try expect(h, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 0) } }, &.{.{ .id = "h", .findings = none }}, true);
    try expect(h, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(170, 0) } }, &.{.{ .id = "h", .findings = gap(70, 80) }}, true);
    try expect(h, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 10) } }, &.{.{ .id = "h", .findings = gap(90, 100) }}, true);
    try expect(h, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(0, 190) } }, &.{.{ .id = "h", .findings = gap(90, 100) }}, true);
    const both = comptime ("rule b cut_class_space(v1; " ++ table("100nm") ++ ", exact_aligned: [80nm])");
    try expect(both, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(0, 190) } }, &.{.{ .id = "b", .findings = none }}, false);
    try expect(both, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(190, 10) } }, &.{.{ .id = "b", .findings = gap(90, 100) }}, false);
}

test "SPACINGTABLE ORTHOGONAL holds a third cut off the run between two" {
    // Oracle: LEF 5.8 SPACINGTABLE ORTHOGONAL WITHIN cutWithin SPACING
    // orthoSpacing: two cuts closer than cutWithin, sharing a run, need
    // orthoSpacing from any other cut across that run. By hand: squares
    // 100 apart, region x 100..200, y 0..100; a cut above at y 200 is 100
    // across (under 120); at 220, 120; a cut beside the region is not
    // across it; squares 150 apart have no region.
    const d = "rule o orthogonal_space(v1; within: [150nm], space: [120nm])";
    const pair = [_]struct { []const u8, [4]i64 }{ .{ "v1", sq(0, 0) }, .{ "v1", sq(200, 0) } };
    try expect(d, &(pair ++ .{.{ "v1", .{ 110, 200, 190, 300 } }}), &.{.{ .id = "o", .findings = &.{F.length(100).limitOf(.length(120)).atPoint(150, 150)} }}, false);
    try expect(d, &(pair ++ .{.{ "v1", .{ 110, 220, 190, 320 } }}), &.{.{ .id = "o", .findings = none }}, false);
    try expect(d, &(pair ++ .{.{ "v1", .{ -90, 150, -10, 250 } }}), &.{.{ .id = "o", .findings = none }}, false);
    try expect(d, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(250, 0) }, .{ "v1", .{ 110, 150, 190, 250 } } }, &.{.{ .id = "o", .findings = none }}, false);
    // Two rows: a gap of 100 is under both (130 wins), 130 only the first.
    const two = "rule o orthogonal_space(v1; within: [150nm, 120nm], space: [100nm, 130nm])";
    try expect(two, &(pair ++ .{.{ "v1", .{ 110, 220, 190, 320 } }}), &.{.{ .id = "o", .findings = gap(120, 130) }}, false);
    try expect(two, &.{ .{ "v1", sq(0, 0) }, .{ "v1", sq(230, 0) }, .{ "v1", .{ 110, 220, 190, 320 } } }, &.{.{ .id = "o", .findings = none }}, false);
}

test "a SAMEMASK cut-class table is refused by name; bad options are refused" {
    // Oracle: the kind's contract (docs/src/reference/drc/cut.md, DRC-063):
    // mask colours are not read, so SAMEMASK cannot load as if absent;
    // SAMEMETAL with its exception, or a CENTERTOCENTER pair outside the
    // classes, is a malformed table.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const base = comptime ("rule t cut_class_space(v1; " ++ table("100nm"));
    const masked = (try load(a, base ++ ", same_mask: true)")) orelse return error.TestExpectedRefusal;
    try testing.expectEqual(error.NeedsMasks, masked[0]);
    try testing.expectEqualStrings("same_mask", masked[1]);
    try testing.expect(try load(a, base ++ ", same_metal: m1, except_same_metal: m1)") != null);
    try testing.expect(try load(a, base ++ ", center_to_center: [0, 1])") != null);
    try testing.expect(try load(a, base ++ ", center_to_center: [0])") != null);
    try testing.expectEqual(null, try load(a, base ++ ", same_mask: false)"));
    try testing.expectEqual(null, try load(a, "rule o orthogonal_space(v1; within: [150nm], space: [120nm])"));
    try testing.expect(try load(a, "rule o orthogonal_space(v1; within: [120nm, 150nm], space: [100nm, 130nm])") != null);
}

test "LEF58 forms with no public definition are refused by name" {
    // Oracle: the kinds' contract (docs/src/reference/drc/cut.md, DRC-066,
    // and overlay.md, DRC-053): LEF58_MINIMUMCUT's AREA, SAMEMETALOVERLAP
    // and FULLYENCLOSED and LEF58_SPACING's ADJACENTCUTS ... EXACTALIGNED
    // are defined by no public text, so a row stating one must not load as
    // if it were absent; each names its parameter.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const mc = "rule t min_cuts(v1, m2, m1; width: 1000nm";
    const adj = "rule t adjacent_space(v1; cuts: 3, within: 250nm";
    for ([_][3][]const u8{
        .{ mc, ", area: 100000nm2) >= 2", "area" },
        .{ mc, ", same_metal_overlap: true) >= 2", "same_metal_overlap" },
        .{ mc, ", within: 300nm, fully_enclosed: true) >= 2", "fully_enclosed" },
        .{ adj, ", exact_aligned: 2) >= 180nm", "exact_aligned" },
    }) |cs| {
        const got = (try load(a, try std.mem.concat(a, u8, &.{ cs[0], cs[1] }))) orelse return error.TestExpectedRefusal;
        try testing.expectEqual(error.UndefinedCondition, got[0]);
        try testing.expectEqualStrings(cs[2], got[1]);
    }
    try testing.expectEqual(null, try load(a, mc ++ ", same_metal_overlap: false, fully_enclosed: false) >= 2"));
    try testing.expectEqual(null, try load(a, adj ++ ") >= 180nm"));
}

test "two rules naming different net metals for one cut layer each read their own" {
    // Oracle: each row's own `net_metal` (docs/src/reference/drc/cut.md,
    // DRC-063), by hand: two cuts 90 apart on one m1 strip are on one net
    // through m1 (row `a` holds them: 90 under 100); over two separate pads
    // of `m0`, a conductor no via joins, they are on two nets through m0,
    // so row `b` (SAMENET) holds no pair, whichever row comes first.
    const rows_ab = comptime ("rule a cut_class_space(v1; " ++ table("100nm") ++ ", nets: same, net_metal: m1)\nrule b cut_class_space(v1; " ++ table("100nm") ++ ", nets: same, net_metal: m0)\n");
    const rows_ba = comptime ("rule b cut_class_space(v1; " ++ table("100nm") ++ ", nets: same, net_metal: m0)\nrule a cut_class_space(v1; " ++ table("100nm") ++ ", nets: same, net_metal: m1)\n");
    const deck_head = "grid 1nm\nlayer m0 = gds(9, 0)\nlayer m1 = gds(1, 0)\nlayer v1 = gds(2, 0)\nlayer m2 = gds(3, 0)\nconnect conductors [m0, m1, m2]\nconnect touch_within_layer\nconnect via v1 [m1, m2]\n";
    var l: Layout = .{};
    defer l.deinit();
    try l.rect("m1", -50, -50, 340, 150);
    for ([_]i64{ 0, 190 }) |x| {
        try l.rect("m0", x, 0, x + 100, 100);
        try l.rect("m2", x, 0, x + 100, 100);
        try l.rect("v1", x, 0, x + 100, 100);
    }
    for ([_][]const u8{ deck_head ++ rows_ab, deck_head ++ rows_ba }) |text| {
        var r = try common.run(text, &l);
        defer r.deinit();
        try testing.expectEqual(check.report.Outcome.ran, r.row("a").outcome);
        try testing.expectEqual(check.report.Outcome.ran, r.row("b").outcome);
        try testing.expectEqual(@as(usize, 1), r.row("a").findings.len);
        try testing.expectEqual(@as(usize, 0), r.row("b").findings.len);
    }
}
