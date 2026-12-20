//! Edge enclosure, round (D04, DRC-051): `enclosure(E, L, round)` reads
//! each edge's outside out to the limit and round past its ends, so a gap
//! opening only diagonally past an end is measured, where the strip
//! reading (`enclosure(E, L)`) looks straight out and passes it. Deck text,
//! polygons, an edge layer derived, the DRC rule set run.
//!
//! Oracles: hand-derived fixtures at the limit's boundary; a brute-force
//! raster reference on seeded random Manhattan layouts (every unit cell of
//! the edge's outer side not covered by `L`, its exact squared distance
//! to the edge, the least floored), another method on the same input; the
//! Pythagorean turn of the same layouts (every distance times 5, every
//! edge at a slant, so the any-angle path answers what the raster did);
//! and the eight grid symmetries.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const common = @import("common.zig");
const oct = @import("octilinear.zig");
const Measurement = check.report.Measurement;
const Outcome = check.report.Outcome;
const Ring = oct.Ring;
const len = oct.len;
const expectFindings = oct.expectFindings;

const square: Ring = .{ .layer = "met1", .points = &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } } };

/// met2 around `square` by 10 on every side, with a hole whose nearest
/// corner (13, 14) is 5 from the square's corner (10, 10), diagonally past
/// the ends of its top and right edges: no strip straight out meets it.
const host_outer: Ring = .{ .layer = "met2", .points = &.{ .{ -10, -10 }, .{ 20, -10 }, .{ 20, 20 }, .{ -10, 20 } } };
const host_hole: Ring = .{ .layer = "met2", .points = &.{ .{ 13, 14 }, .{ 13, 17 }, .{ 16, 17 }, .{ 16, 14 } } };

// ---- private ----

/// The edge layer and the rules every fixture runs.
fn rules(comptime limit: []const u8) []const u8 {
    return "layer e = met1.edges()\nrule r enclosure(e, met2, round) >= " ++ limit ++ "nm\nrule s enclosure(e, met2) >= " ++ limit ++ "nm";
}

fn empty(found: *oct.Found, rule: []const u8) !void {
    try testing.expectEqual(@as(usize, 0), (try found.of(rule)).len);
}

/// The round reading of one rectangle `a`'s four sides against the union
/// of `boxes`, by brute force: every unit cell on a side's outer side
/// within `limit + 1` of it that no box covers, its squared distance to
/// the side exact in integers; the least, floored, for each side read
/// under `limit`.
fn rasterReference(a: [4]i64, boxes: []const [4]i64, limit: i64, out: *std.ArrayList(i64)) !void {
    out.clearRetainingCapacity();
    // Each side: the axis it lies across, its fixed coordinate, its span,
    // and the outward sign.
    const sides = [4]struct { vertical: bool, at: i64, lo: i64, hi: i64, sign: i64 }{
        .{ .vertical = false, .at = a[1], .lo = a[0], .hi = a[2], .sign = -1 },
        .{ .vertical = false, .at = a[3], .lo = a[0], .hi = a[2], .sign = 1 },
        .{ .vertical = true, .at = a[0], .lo = a[1], .hi = a[3], .sign = -1 },
        .{ .vertical = true, .at = a[2], .lo = a[1], .hi = a[3], .sign = 1 },
    };
    for (sides) |s| {
        var best: i64 = limit * limit;
        var across: i64 = 0;
        while (across <= limit) : (across += 1) {
            // The cell row `across` units out: [at + across, at + across + 1]
            // outward (sign 1), or [at - across - 1, at - across].
            const c0 = if (s.sign > 0) s.at + across else s.at - across - 1;
            var along = s.lo - limit - 1;
            while (along <= s.hi + limit) : (along += 1) {
                const cx = if (s.vertical) c0 else along;
                const cy = if (s.vertical) along else c0;
                if (covered(boxes, cx, cy)) continue;
                const gap = @max(0, @max(s.lo - (along + 1), along - s.hi));
                best = @min(best, across * across + gap * gap);
            }
        }
        if (best < limit * limit) try out.append(testing.allocator, common.floorSqrt(best));
    }
    std.mem.sort(i64, out.items, {}, std.sort.asc(i64));
}

fn covered(boxes: []const [4]i64, cx: i64, cy: i64) bool {
    for (boxes) |b| {
        if (b[0] <= cx and cx + 1 <= b[2] and b[1] <= cy and cy + 1 <= b[3]) return true;
    }
    return false;
}

fn ringOf(b: [4]i64) [4][2]i64 {
    return .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
}

fn turn(p: [2]i64) [2]i64 {
    return .{ 3 * p[0] - 4 * p[1], 4 * p[0] + 3 * p[1] };
}

fn sortedValues(found: *oct.Found, rule: []const u8, out: *std.ArrayList(i64)) !void {
    out.clearRetainingCapacity();
    for (try found.of(rule)) |m| try out.append(testing.allocator, @intCast(m[0].raw));
    std.mem.sort(i64, out.items, {}, std.sort.asc(i64));
}

test "a gap diagonally past an edge's end is measured round and missed straight out" {
    // DRC-051, D04.
    // Oracle: hand-derived. The hole's corner (13, 14) is
    // `√(3² + 4²) = 5` from the square's corner (10, 10), past the ends of
    // the top and right edges, and the hole is farther from the other
    // two (its x ≥ 13 is 13 from the left edge, its y ≥ 14 14 above the
    // bottom one) than met2's outer boundary, 10 out. So `round >= 6`
    // flags the top and right edges at 5 and passes at 5, while the strip
    // straight out from every edge is covered 10 deep and passes at 6.
    const layout = [_]Ring{ square, host_outer, host_hole };
    var six = try oct.runOn(rules("6"), &layout);
    defer six.deinit();
    try testing.expectEqual(Outcome.ran, six.outcome("r"));
    try expectFindings(&.{ .{ len(5), len(6) }, .{ len(5), len(6) } }, try six.of("r"));
    try empty(&six, "s");
    var five = try oct.runOn(rules("5"), &layout);
    defer five.deinit();
    try empty(&five, "r");
    try oct.holdsUnderSymmetries(rules("6"), &layout);
}

test "an outer layer ending flush with an edge's end leaves its outside open" {
    // DRC-051, D04.
    // Oracle: hand-derived. met2 spans x from -10 to 10, so
    // its right side runs through the square's corners (10, 0) and (10,
    // 10): just past the right ends of the top and bottom edges their
    // outsides are uncovered (0), and the right edge's whole outside is too
    // (0). The left edge reads 10 round (met2's left side and its top and
    // bottom corners). Straight out, only the right edge is open: the top
    // and bottom strips are covered 10 deep.
    const flush: Ring = .{ .layer = "met2", .points = &.{ .{ -10, -10 }, .{ 10, -10 }, .{ 10, 20 }, .{ -10, 20 } } };
    var found = try oct.runOn(rules("10"), &.{ square, flush });
    defer found.deinit();
    const zero = [2]Measurement{ len(0), len(10) };
    try expectFindings(&.{ zero, zero, zero }, try found.of("r"));
    try expectFindings(&.{.{ len(0), len(10) }}, try found.of("s"));
}

test "the round reading matches a raster reference, and turned matches times five" {
    // DRC-051, DRC-116, D04.
    // Oracle: brute force (`rasterReference`, unit
    // cells and integer squared distances) on 40 seeded layouts of one
    // met1 rectangle among met2 rectangles; then the Pythagorean turn `(3x
    // − 4y, 4x + 3y)` of each layout, which scales every distance by 5
    // exactly, so the turned findings `t = ⌊5d⌋` give `⌊t/5⌋ = ⌊d⌋`.
    var want: std.ArrayList(i64) = .empty;
    defer want.deinit(testing.allocator);
    var got: std.ArrayList(i64) = .empty;
    defer got.deinit(testing.allocator);
    for (0..40) |seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const rnd = prng.random();
        const a = [4]i64{ 20, 20, 20 + rnd.intRangeAtMost(i64, 1, 15), 20 + rnd.intRangeAtMost(i64, 1, 15) };
        var boxes: [6][4]i64 = undefined;
        for (&boxes) |*b| {
            const x = rnd.intRangeAtMost(i64, 0, 40);
            const y = rnd.intRangeAtMost(i64, 0, 40);
            b.* = .{ x, y, x + rnd.intRangeAtMost(i64, 1, 25), y + rnd.intRangeAtMost(i64, 1, 25) };
        }
        try rasterReference(a, &boxes, 8, &want);
        var rings: [7][4][2]i64 = undefined;
        var turned: [7][4][2]i64 = undefined;
        rings[0] = ringOf(a);
        for (rings[1..], boxes) |*r, b| r.* = ringOf(b);
        for (&turned, rings) |*t, r| {
            for (t, r) |*tp, p| tp.* = turn(p);
        }
        var plain: [7]Ring = undefined;
        var slanted: [7]Ring = undefined;
        for (&plain, &slanted, &rings, &turned, 0..) |*p, *s, *r, *t, k| {
            const layer = if (k == 0) "met1" else "met2";
            p.* = .{ .layer = layer, .points = r };
            s.* = .{ .layer = layer, .points = t };
        }
        var base = try oct.runOn("layer e = met1.edges()\nrule r enclosure(e, met2, round) >= 8nm", &plain);
        defer base.deinit();
        try sortedValues(&base, "r", &got);
        try testing.expectEqualSlices(i64, want.items, got.items);
        var five = try oct.runOn("layer e = met1.edges()\nrule r enclosure(e, met2, round) >= 40nm", &slanted);
        defer five.deinit();
        try testing.expectEqual(Outcome.ran, five.outcome("r"));
        try sortedValues(&five, "r", &got);
        for (got.items) |*t| t.* = @divFloor(t.*, 5);
        std.mem.sort(i64, got.items, {}, std.sort.asc(i64));
        try testing.expectEqualSlices(i64, want.items, got.items);
    }
}
