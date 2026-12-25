//! The Euclidean enclosures and spacing, the diagonal kinds, the influence
//! table and the defect-size critical area, as exhaustive fixtures: the DRC
//! kinds no fixture of the harness met. No layout can meet the one left,
//! `slot_pattern`: it stands for GF180MCU's MSLOT.4b and MSLOT.6, whose
//! geometry no public source states, so a deck that holds a row is refused
//! when it loads (tests/check/drc/pad_kinds.zig, DRC-075).
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const harness = @import("harness.zig");
const Depth = harness.Depth;
const Finding = harness.Finding;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const c = @import("drc_common.zig");

pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    try enclosureInto(arena, out);
    try separationInto(arena, out);
    try diagonalInto(arena, out);
    try influenceInto(arena, out);
    try defectAreaInto(arena, out);
}

// ---- private ----

/// `n` findings of `v` when it is below `limit`, else none.
fn times(arena: Allocator, v: i64, limit: i64, n: usize) ![]const Finding {
    if (v >= limit) return &.{};
    const values = try arena.alloc(i64, n);
    @memset(values, v);
    return c.lengths(arena, values);
}

/// `enclosure(v, m, euclidean)` (`enclosure_euclidean`, DRC-045), the same on
/// `v`'s edges (`edge_enclosure_euclidean`, DRC-051) and `round`
/// (`edge_enclosure_round`, DRC-051), each >= 40nm.
///
/// Oracle: by hand. A cut 100 square inside `m`, 200 from every side but the
/// left, which is swept. The Euclidean forms pair edges that face: the left
/// sides alone. `round` looks from each edge to the nearest boundary on its
/// outside in every direction, so the top and the bottom edge, whose left
/// ends are as far from it, count too: three findings.
fn enclosureInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const limit: i64 = 40;
    const deck = try c.newDeck(arena, &.{ "v", "m" }, "layer e = v.edges()\nrule shapes enclosure(v, m, euclidean) >= 40nm\n" ++
        "rule edges enclosure(e, m, euclidean) >= 40nm\nrule nearest enclosure(e, m, round) >= 40nm\n");
    var cases: std.ArrayList(Fixture) = .empty;
    for (c.sweep3(limit)) |sw| {
        var l: Layout = .{};
        try l.rect(arena, "v", 0, 0, 100, 100);
        try l.rect(arena, "m", -sw.value, -200, 300, 300);
        try cases.append(arena, try c.fixture(arena, try std.fmt.allocPrint(arena, "enclosure_euclidean/{s}", .{sw.side}), &.{ "DRC-045", "DRC-051" }, deck, l, &.{
            .{ "shapes", try times(arena, sw.value, limit, 1) },
            .{ "edges", try times(arena, sw.value, limit, 1) },
            .{ "nearest", try times(arena, sw.value, limit, 3) },
        }));
    }
    try c.everyPlacementInto(arena, cases.items, out);
}

/// `space(a, b, euclidean) >= 40nm` (`separation_euclidean`, DRC-047).
///
/// Oracle: by hand. Two squares side by side, the gap swept: their facing
/// sides are one pair. `b` drawn over `a`: no outside faces another.
fn separationInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const limit: i64 = 40;
    const deck = try c.newDeck(arena, &.{ "a", "b" }, "rule sep space(a, b, euclidean) >= 40nm\n");
    var cases: std.ArrayList(Fixture) = .empty;
    for (c.sweep3(limit)) |sw| {
        var l: Layout = .{};
        try l.rect(arena, "a", 0, 0, 100, 100);
        try l.rect(arena, "b", 100 + sw.value, 0, 200 + sw.value, 100);
        try cases.append(arena, try c.fixture(arena, try std.fmt.allocPrint(arena, "separation_euclidean/{s}", .{sw.side}), &.{"DRC-047"}, deck, l, &.{.{ "sep", try times(arena, sw.value, limit, 1) }}));
    }
    var over: Layout = .{};
    try over.rect(arena, "a", 0, 0, 100, 100);
    try over.rect(arena, "b", 0, 0, 100, 100);
    try cases.append(arena, try c.fixture(arena, "separation_euclidean/over", &.{"DRC-047"}, deck, over, &.{.{ "sep", &.{} }}));
    try c.everyPlacementInto(arena, cases.items, out);
}

/// `diag_width`, `diag_space` and `diag_edge_length` (DRC-038), each at its
/// value and one above it.
///
/// Oracle: 3-4-5 triangles. A bar along (4, 3) is 500 long and 100 wide, and
/// a second lies 250 along its normal, so 150 from it; the four short sides
/// of the two are 100. Two upright squares 30 apart have no slanted edge, so
/// no row reads them.
fn diagonalInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const deck = try c.newDeck(arena, &.{"m"}, "rule w100 diag_width(m) >= 100nm\nrule w101 diag_width(m) >= 101nm\n" ++
        "rule s150 diag_space(m) >= 150nm\nrule s151 diag_space(m) >= 151nm\n" ++
        "rule e100 diag_edge_length(m) >= 100nm\nrule e101 diag_edge_length(m) >= 101nm\n");
    var l: Layout = .{};
    try l.polygon(arena, "m", &.{ .{ 0, 0 }, .{ 400, 300 }, .{ 340, 380 }, .{ -60, 80 } });
    try l.polygon(arena, "m", &.{ .{ -150, 200 }, .{ 250, 500 }, .{ 190, 580 }, .{ -210, 280 } });
    try l.rect(arena, "m", 2000, 0, 2040, 40);
    try l.rect(arena, "m", 2070, 0, 2110, 40);
    const f = try c.fixture(arena, "diagonal/bars", &.{"DRC-038"}, deck, l, &.{
        .{ "w100", &.{} },
        .{ "w101", try c.lengths(arena, &.{ 100, 100 }) },
        .{ "s150", &.{} },
        .{ "s151", try c.lengths(arena, &.{150}) },
        .{ "e100", &.{} },
        .{ "e101", try c.lengths(arena, &.{ 100, 100, 100, 100 }) },
    });
    try c.everyPlacementInto(arena, &.{f}, out);
}

/// `influence_space` (`influence_spacing`, DRC-028), one row: a part 1500
/// wide holds what lies within 500 of it to 500.
///
/// Oracle: by hand. Two 200 wide stubs rise from a wire, the gap swept: on a
/// 2000 wide wire the box between them lies in its reach; on a 1000 wide one
/// nothing is wide.
fn influenceInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const limit: i64 = 500;
    const deck = try c.newDeck(arena, &.{"m"}, "rule inf influence_space(m; width: [1500nm], within: [500nm], space: [500nm])\n");
    var cases: std.ArrayList(Fixture) = .empty;
    for ([_]i64{ 2000, 1000 }) |wide| for (c.sweep3(limit)) |sw| {
        var l: Layout = .{};
        try l.rect(arena, "m", 0, 0, 10_000, wide);
        try l.rect(arena, "m", 2000, wide, 2200, wide + 1000);
        try l.rect(arena, "m", 2200 + sw.value, wide, 2400 + sw.value, wide + 1000);
        const found = if (wide == 2000) try times(arena, sw.value, limit, 1) else &.{};
        try cases.append(arena, try c.fixture(arena, try std.fmt.allocPrint(arena, "influence_spacing/wire{d}/{s}", .{ wide, sw.side }), &.{"DRC-028"}, deck, l, &.{.{ "inf", found }}));
    };
    try c.everyPlacementInto(arena, cases.items, out);
}

/// `critical_area(m; fault: shorts, ...)` over a range of defect sizes
/// (`defect_area`, DRC-112). Shorts are between nets, so `m` conducts.
///
/// Oracle: Stapper's closed form, by hand. A square defect of side `x` shorts
/// two lines `L` = 1000 long and `s` = 200 apart over `(L + x)(x - s)`. Its
/// mean under `K / x^3` from 100 to 400, `K = 2 / (1/100^2 - 1/400^2)` =
/// 21333.3, is `K (ln(400/s) + (L - s)(1/s - 1/400) - (L s / 2)(1/s^2 -
/// 1/400^2))` = 21333.3 * 0.818147 = 17453.8 nm2. Lines 400 apart are out of
/// every defect's reach.
fn defectAreaInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const row = "critical_area(m; fault: shorts, per: design, sizes: [100nm, 400nm])";
    const deck = try c.newDeck(arena, &.{"m"}, "connect conductors [m]\nrule below " ++ row ++ " <= 17452nm2\nrule above " ++ row ++ " <= 17455nm2\n");
    var cases: std.ArrayList(Fixture) = .empty;
    for ([_]i64{ 200, 400 }) |gap| {
        var l: Layout = .{};
        try l.rect(arena, "m", 0, 0, 1000, 100);
        try l.rect(arena, "m", 0, 100 + gap, 1000, 200 + gap);
        const found: []const Finding = if (gap == 200) try c.areas(arena, &.{17_453}) else &.{};
        try cases.append(arena, try c.fixture(arena, try std.fmt.allocPrint(arena, "defect_area/gap{d}", .{gap}), &.{"DRC-112"}, deck, l, &.{ .{ "below", found }, .{ "above", &.{} } }));
    }
    try c.everyPlacementInto(arena, cases.items, out);
}

test "every fixture of the exact and defect kinds holds" {
    // Oracle: a distance, a mean area or a reach worked out by hand in each
    // generator above, under every symmetry at two translations.
    try c.checkGenerated(fixturesInto);
}
