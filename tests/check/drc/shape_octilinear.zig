//! Cut size, overlap and gate bends on 45-degree geometry (D01): deck text,
//! polygons on `met1` and `met2`, the DRC rule set. Each irrational or
//! half-unit value sits just under or just over its limit.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const oct = @import("octilinear.zig");
const Measurement = check.report.Measurement;
const Outcome = check.report.Outcome;
const Ring = oct.Ring;
const len = oct.len;
const area = oct.area;
const count = check.report.Measurement.count;

/// A 220 square with one corner cut by a unit step: area `48400 - 1/2`.
const chipped: Ring = .{ .layer = "met1", .points = &.{ .{ 0, 0 }, .{ 220, 0 }, .{ 220, 219 }, .{ 219, 220 }, .{ 0, 220 } } };

/// A diamond whose box is 220 square: area `220²/2 = 24200`.
const diamond: Ring = .{ .layer = "met1", .points = &.{ .{ 1110, 0 }, .{ 1220, 110 }, .{ 1110, 220 }, .{ 1000, 110 } } };

/// An octagon whose box is 220 by 221.
const tall: Ring = .{ .layer = "met1", .points = &.{ .{ 2010, 0 }, .{ 2210, 0 }, .{ 2220, 10 }, .{ 2220, 211 }, .{ 2210, 221 }, .{ 2010, 221 }, .{ 2000, 211 }, .{ 2000, 10 } } };

const square: Ring = .{ .layer = "met1", .points = &.{ .{ 3000, 0 }, .{ 3220, 0 }, .{ 3220, 220 }, .{ 3000, 220 } } };

/// The band between `y = x` and `y = x + 98` (`98/√2 ≈ 69.30` across,
/// twice-squared 9604), cut square by `met1`'s diamond between `x + y =
/// 400` and `x + y = 1600`: their overlap is a rectangle turned 45 degrees.
const band: Ring = .{ .layer = "met2", .points = &.{ .{ 0, 0 }, .{ 1000, 1000 }, .{ 1000, 1098 }, .{ 0, 98 } } };
const cutter: Ring = .{ .layer = "met1", .points = &.{ .{ 450, -50 }, .{ 1050, 550 }, .{ 500, 1100 }, .{ -100, 500 } } };

/// A bar on `met1` bending 45 degrees inside `met2`, and one bending 90
/// degrees inside another `met2` box, its concave corner at (3400, 100).
const bend45: Ring = .{ .layer = "met1", .points = &.{ .{ 0, 0 }, .{ 500, 0 }, .{ 900, 400 }, .{ 900, 500 }, .{ 500, 100 }, .{ 0, 100 } } };
const diff45: Ring = .{ .layer = "met2", .points = &.{ .{ 300, -200 }, .{ 650, -200 }, .{ 650, 400 }, .{ 300, 400 } } };
const bend90: Ring = .{ .layer = "met1", .points = &.{ .{ 3000, 0 }, .{ 3500, 0 }, .{ 3500, 500 }, .{ 3400, 500 }, .{ 3400, 100 }, .{ 3000, 100 } } };
const diff90: Ring = .{ .layer = "met2", .points = &.{ .{ 3300, -200 }, .{ 3650, -200 }, .{ 3650, 400 }, .{ 3300, 400 } } };

// ---- private ----

/// The rule's findings, sorted by measured value.
fn sorted(found: *oct.Found, rule: []const u8) ![]const [2]Measurement {
    const got = try found.of(rule);
    const copy = try found.run.arena.allocator().dupe([2]Measurement, got);
    std.mem.sortUnstable([2]Measurement, copy, {}, struct {
        fn less(_: void, a: [2]Measurement, b: [2]Measurement) bool {
            return a[0].raw < b[0].raw;
        }
    }.less);
    return copy;
}

test "a cut with a 45 degree edge is no rectangle, its area exact" {
    // Oracle: hand-derived. `chipped` has the 220 box but is no rectangle:
    // its area `48400 - 1/2` is reported floored, 48399, against 48400 (a
    // whole-unit reading would pass it); `diamond`'s area is 24200; `tall`'s
    // box is 221 long against 220; the plain square is clean.
    const rings = [_]Ring{ chipped, diamond, tall, square };
    var found = try oct.runOn("rule cs size(met1) == 220nm x 220nm", &rings);
    defer found.deinit();
    try testing.expectEqual(Outcome.ran, found.outcome("cs"));
    try oct.expectFindings(&.{ .{ len(221), len(220) }, .{ area(24200), area(48400) }, .{ area(48399), area(48400) } }, try sorted(&found, "cs"));
    try oct.holdsUnderSymmetries("rule cs size(met1) == 220nm x 220nm", &rings);
}

test "a 45 degree overlap is as wide as its perpendicular" {
    // Oracle: hand-derived. The overlap of `band` and `cutter` is the band
    // between `x + y = 400` and `1600`: `98/√2 ≈ 69.30` across (twice-squared
    // 9604) under 70 (9800), reported floored, 69; over 69 (9522), clean.
    const rings = [_]Ring{ band, cutter };
    var found = try oct.runOn("rule o70 overlap(met1, met2) >= 70nm\nrule o69 overlap(met1, met2) >= 69nm", &rings);
    defer found.deinit();
    try testing.expectEqual(Outcome.ran, found.outcome("o70"));
    try oct.expectFindings(&.{.{ len(69), len(70) }}, try found.of("o70"));
    try oct.expectFindings(&.{}, try found.of("o69"));
    try oct.holdsUnderSymmetries("rule o70 overlap(met1, met2) >= 70nm", &rings);
}

test "a 45 degree bend is no 90 degree bend on the reference" {
    // Oracle: the rule text (gf180mcu PL.6 "90 degree bends on the COMP are
    // not allowed"; the foundry deck reads `corners(90)`): `bend45`'s
    // concave corner turns 45 degrees inside `diff45` and is legal;
    // `bend90`'s turns 90 degrees inside `diff90`: one finding at
    // (3400, 100).
    const rings = [_]Ring{ bend45, diff45, bend90, diff90 };
    var found = try oct.runOn("rule pl6 bend(met1, met2)", &rings);
    defer found.deinit();
    try testing.expectEqual(Outcome.ran, found.outcome("pl6"));
    try oct.expectFindings(&.{.{ count(1), count(0) }}, try found.of("pl6"));
    const row = found.run.row("pl6");
    try testing.expectEqual([2]i64{ 3400, 100 }, row.findings[0].at);
    try oct.holdsUnderSymmetries("rule pl6 bend(met1, met2)", &rings);
}
