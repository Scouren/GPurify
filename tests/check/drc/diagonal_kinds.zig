//! The LEF 5.8 diagonal limits as rule kinds (D03, DRC-038):
//! `diag_width`, `diag_space` and `diag_edge_length` read only diagonal
//! edges, at any angle, exactly; and `edge_length` on an edge layer at any
//! angle (D02). Deck text, polygons, the DRC rule set run.
//!
//! Oracles: hand-derived values on 3-4-5 shapes, whose diagonal distances
//! are whole, each rule passing at its value and failing one unit above;
//! the eight grid symmetries; and the Pythagorean turn `(x, y) → (3x − 4y,
//! 4x + 3y)` of seeded random Manhattan layouts, which makes every edge
//! diagonal and every distance five times longer, so the turned layout's
//! diagonal findings floored and divided by five are the Manhattan
//! `width` and `space` findings, computed there by the rectilinear sweeps
//! (another method on other coordinates).

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const oct = @import("octilinear.zig");
const Measurement = check.report.Measurement;
const Outcome = check.report.Outcome;
const Ring = oct.Ring;
const len = oct.len;
const expectFindings = oct.expectFindings;

/// A bar along (4, 3), 50 long and 10 wide: every edge diagonal, the long
/// sides 10 apart, the short sides 10 long.
const bar = [_][2]i64{ .{ 0, 0 }, .{ 40, 30 }, .{ 34, 38 }, .{ -6, 8 } };

/// `bar` moved 25 along its normal (-3, 4)/5: 15 from `bar`, edge to edge.
const bar_beside = [_][2]i64{ .{ -15, 20 }, .{ 25, 50 }, .{ 19, 58 }, .{ -21, 28 } };

/// Two Manhattan squares 3 apart, 4 wide: no diagonal edge to read.
const squares = [_][]const [2]i64{ &.{ .{ 200, 0 }, .{ 204, 0 }, .{ 204, 4 }, .{ 200, 4 } }, &.{ .{ 207, 0 }, .{ 211, 0 }, .{ 211, 4 }, .{ 207, 4 } } };

// ---- private ----

fn empty(found: *oct.Found, rule: []const u8) !void {
    try testing.expectEqual(@as(usize, 0), (try found.of(rule)).len);
}

/// Each finding's measured length, sorted.
fn sortedValues(found: *oct.Found, rule: []const u8, out: *std.ArrayList(i64)) !void {
    out.clearRetainingCapacity();
    for (try found.of(rule)) |m| try out.append(testing.allocator, @intCast(m[0].raw));
    std.mem.sort(i64, out.items, {}, std.sort.asc(i64));
}

/// `n` rectangles on met1, seeded, inside 0..200, each side 1 to 30.
fn randomRects(seed: u64, buf: [][4][2]i64) void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const r = prng.random();
    for (buf) |*q| {
        const x = r.intRangeAtMost(i64, 0, 200);
        const y = r.intRangeAtMost(i64, 0, 200);
        const w = r.intRangeAtMost(i64, 1, 30);
        const h = r.intRangeAtMost(i64, 1, 30);
        q.* = .{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } };
    }
}

fn turn(p: [2]i64) [2]i64 {
    return .{ 3 * p[0] - 4 * p[1], 4 * p[0] + 3 * p[1] };
}

test "diagonal width, space and edge length are exact at their limits" {
    // DRC-038: LEF DIAGWIDTH, DIAGSPACING, DIAGMINEDGELENGTH.
    // Oracle: hand-derived. `bar`'s long sides run along (4, 3), 10 apart
    // (its normal (-6, 8) is 10 long); its short sides are 10 long; the long
    // sides are 50. `bar_beside` lies 25 along the normal from `bar`, so the
    // facing long sides are 15 apart. The Manhattan squares are 4 wide and 3
    // apart but have no diagonal edge, so no diagonal rule reads them.
    const rules =
        \\rule w10 diag_width(met1) >= 10nm
        \\rule w11 diag_width(met1) >= 11nm
        \\rule s15 diag_space(met1) >= 15nm
        \\rule s16 diag_space(met1) >= 16nm
        \\rule e10 diag_edge_length(met1) >= 10nm
        \\rule e11 diag_edge_length(met1) >= 11nm
    ;
    var found = try oct.run(rules, &.{ &bar, &bar_beside, squares[0], squares[1] });
    defer found.deinit();
    try testing.expectEqual(Outcome.ran, found.outcome("w11"));
    try empty(&found, "w10");
    try expectFindings(&.{ .{ len(10), len(11) }, .{ len(10), len(11) } }, try found.of("w11"));
    try empty(&found, "s15");
    try expectFindings(&.{.{ len(15), len(16) }}, try found.of("s16"));
    try empty(&found, "e10");
    const e = [2]Measurement{ len(10), len(11) };
    try expectFindings(&.{ e, e, e, e }, try found.of("e11"));
}

test "the diagonal kinds are invariant under the symmetries of the grid" {
    // DRC-038.
    // Oracle: metamorphic, the symmetry law: a mirror or a quarter
    // turn maps diagonal edges to diagonal edges and keeps every distance.
    const rules = "rule w diag_width(met1) >= 11nm\nrule s diag_space(met1) >= 16nm\nrule e diag_edge_length(met1) >= 11nm";
    try oct.holdsUnderSymmetries(rules, &.{
        .{ .layer = "met1", .points = &bar },
        .{ .layer = "met1", .points = &bar_beside },
        .{ .layer = "met1", .points = &.{ .{ 100, 0 }, .{ 130, 10 }, .{ 100, 25 } } },
    });
}

test "a turned random manhattan layout reads its width and space five times over" {
    // DRC-038, DRC-116.
    // Oracle: metamorphic, the Pythagorean turn: `(3x −
    // 4y, 4x + 3y)` scales every distance by 5 and makes every edge
    // diagonal, so on the turned layout `diag_width` and `diag_space`
    // measure exactly what `width` and `space` measure on the Manhattan one,
    // times 5. A finding `t = ⌊5d⌋` gives `⌊t/5⌋ = ⌊d⌋`, the Manhattan
    // report, and the two flag the same pairs at limits `L` and `5L`.
    var got: std.ArrayList(i64) = .empty;
    defer got.deinit(testing.allocator);
    var want: std.ArrayList(i64) = .empty;
    defer want.deinit(testing.allocator);
    for (0..12) |seed| {
        var boxes: [14][4][2]i64 = undefined;
        randomRects(seed, &boxes);
        var turned: [14][4][2]i64 = undefined;
        for (&turned, boxes) |*t, b| {
            for (t, b) |*tp, p| tp.* = turn(p);
        }
        var plain: [14][]const [2]i64 = undefined;
        var slanted: [14][]const [2]i64 = undefined;
        for (&plain, &slanted, &boxes, &turned) |*p, *s, *b, *t| {
            p.* = b;
            s.* = t;
        }
        var base = try oct.run("rule w width(met1) >= 9nm\nrule s space(met1) >= 9nm", &plain);
        defer base.deinit();
        var five = try oct.run("rule w diag_width(met1) >= 45nm\nrule s diag_space(met1) >= 45nm", &slanted);
        defer five.deinit();
        for ([_][]const u8{ "w", "s" }) |rule| {
            try sortedValues(&base, rule, &want);
            try sortedValues(&five, rule, &got);
            for (got.items) |*t| t.* = @divFloor(t.*, 5);
            std.mem.sort(i64, got.items, {}, std.sort.asc(i64));
            try testing.expectEqualSlices(i64, want.items, got.items);
        }
    }
}

test "an edge at any angle has its euclidean length" {
    // DRC-116, D02.
    // Oracle: hand-derived. The edges of the 3-4-5 bar are
    // 50 and 10 long, whole; an edge layer of its boundary at `length >=
    // 11nm` flags the two short sides at 10 and passes at 10.
    var found = try oct.run("layer e = met1.edges()\nrule e11 length(e) >= 11nm\nrule e10 length(e) >= 10nm", &.{&bar});
    defer found.deinit();
    try testing.expectEqual(Outcome.ran, found.outcome("e11"));
    try expectFindings(&.{ .{ len(10), len(11) }, .{ len(10), len(11) } }, try found.of("e11"));
    try empty(&found, "e10");
}
