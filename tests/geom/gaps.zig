//! `derive.gapsInto` against gaps worked by hand: facing sides, corners,
//! corners level with each other, a notch, shapes that touch, the distance
//! itself and one unit to each side of it, and sides at 45 degrees.
//! tests/check/drc/gaps.zig holds the gaps to the spacing rules, and
//! klayout_gaps.zig beside it to KLayout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const fx = @import("fixture.zig");
const gpa = fx.gpa;
const ValidatedLayer = geom.ValidatedLayer;

const Ring = []const [2]i64;
const Box = [4]i64;

// ---- private ----

fn layerOf(boxes: []const Box) !ValidatedLayer {
    var rings: [8][4][2]i64 = undefined;
    var refs: [8]Ring = undefined;
    for (boxes, 0..) |b, i| {
        rings[i] = .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
        refs[i] = &rings[i];
    }
    return fx.layerOf(refs[0..boxes.len], .rectilinear, true);
}

fn expectSame(got: *const ValidatedLayer, want: *const ValidatedLayer) !void {
    for ([2][2]*const ValidatedLayer{ .{ got, want }, .{ want, got } }) |p| {
        var left = try fx.run(.not, p[0], p[1]);
        defer left.deinit(gpa);
        try testing.expectEqual(@as(i128, 0), fx.totalArea(&left));
    }
}

/// The gaps under `d` of `a`, or between `a` and `b`, are `want`.
fn expectGaps(a: []const Box, b: ?[]const Box, d: i64, want: []const Box) !void {
    var one = try layerOf(a);
    defer one.deinit(gpa);
    var other = try layerOf(b orelse &.{});
    defer other.deinit(gpa);
    var out: ValidatedLayer = .empty;
    defer out.deinit(gpa);
    try geom.derive.gapsInto(gpa, &one, if (b == null) null else &other, d, &out);
    var expected = try layerOf(want);
    defer expected.deinit(gpa);
    try expectSame(&out, &expected);
}

// ---- tests ----

test "a gap of the distance itself is none, one unit less is the box between the sides" {
    // Oracle: hand-derived. Two bars 99, 100 and 101 apart under 100: the
    // box between them, then none twice. Where the bars run past each other
    // the box is only as long as the stretch they share.
    const bar: Box = .{ 0, 0, 10, 50 };
    try expectGaps(&.{ bar, .{ 109, 0, 120, 50 } }, null, 100, &.{.{ 10, 0, 109, 50 }});
    try expectGaps(&.{ bar, .{ 110, 0, 120, 50 } }, null, 100, &.{});
    try expectGaps(&.{ bar, .{ 111, 0, 120, 50 } }, null, 100, &.{});
    try expectGaps(&.{ bar, .{ 60, 30, 70, 90 } }, null, 100, &.{.{ 10, 30, 60, 50 }});
    // Between two layers alike, and none within either.
    try expectGaps(&.{ bar, .{ 0, 60, 10, 80 } }, &.{.{ 109, 0, 120, 50 }}, 100, &.{ .{ 10, 0, 109, 50 }, .{ 10, 50, 109, 60 } });
    try expectGaps(&.{bar}, &.{.{ 110, 0, 120, 50 }}, 100, &.{});
}

test "a corner gap is the box its corners span, and one unit to each side when they are level" {
    // Oracle: hand-derived. Corners (10, 10) and (40, 50) are a 30, 40, 50
    // triangle apart: a gap under 51, none under 50. Corners (10, 10) and
    // (10, 30) are level: the line between them, one unit to each side.
    const square: Box = .{ 0, 0, 10, 10 };
    try expectGaps(&.{ square, .{ 40, 50, 60, 70 } }, null, 51, &.{.{ 10, 10, 40, 50 }});
    try expectGaps(&.{ square, .{ 40, 50, 60, 70 } }, null, 50, &.{});
    try expectGaps(&.{ square, .{ 10, 30, 20, 40 } }, null, 21, &.{.{ 9, 10, 11, 30 }});
    try expectGaps(&.{ square, .{ 30, 10, 40, 20 } }, null, 21, &.{.{ 10, 9, 30, 11 }});
}

test "a notch is a gap, and shapes that touch, overlap or nest have none" {
    // Oracle: hand-derived. A U of arms 20 apart, 50 above its base; two
    // squares sharing a side, meeting at a corner and overlapping; and a
    // square inside another, on one layer and on two.
    try expectGaps(&.{ .{ 0, 0, 100, 10 }, .{ 0, 0, 30, 60 }, .{ 50, 0, 100, 60 } }, null, 21, &.{.{ 30, 10, 50, 60 }});
    const square: Box = .{ 0, 0, 10, 10 };
    for ([_]Box{ .{ 10, 0, 20, 10 }, .{ 10, 10, 20, 20 }, .{ 5, 5, 15, 15 }, .{ 2, 2, 8, 8 } }) |other| {
        try expectGaps(&.{ square, other }, null, 100, &.{});
        try expectGaps(&.{square}, &.{other}, 100, &.{});
    }
}

test "a slanted gap is the quadrilateral of the stretches nearer than the distance" {
    // Oracle: hand-derived. The sides x + y = 40 and x + y = 60 are 20/√2,
    // about 14.14, apart: none under 14, a gap under 15. The first side is
    // near the other over its whole length; on the second the last grid
    // points nearer than 15 to the first are (53, 7), whose distance to
    // (40, 0) is √218, and (7, 53); the next, (54, 6), is √232 away.
    var a = try fx.layerOf(&.{ &.{ .{ 0, 0 }, .{ 40, 0 }, .{ 0, 40 } }, &.{ .{ 60, 0 }, .{ 60, 60 }, .{ 0, 60 } } }, .octilinear, true);
    defer a.deinit(gpa);
    var out: ValidatedLayer = .empty;
    defer out.deinit(gpa);
    try geom.derive.gapsInto(gpa, &a, null, 14, &out);
    try testing.expectEqual(@as(u32, 0), out.len());
    try geom.derive.gapsInto(gpa, &a, null, 15, &out);
    var want = try fx.layerOf(&.{&.{ .{ 40, 0 }, .{ 53, 7 }, .{ 7, 53 }, .{ 0, 40 } }}, .any, true);
    defer want.deinit(gpa);
    try expectSame(&out, &want);
}
