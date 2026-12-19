//! The part of a victim in an aggressor's reach (ERC-D5): the victim's
//! rectangles cut by each aggressor rectangle grown by the reach on every
//! side (its Minkowski sum with a square, exact for a union of
//! rectangles), and that part's box, area and point furthest from a tap.
//! In: rectangles of two decomposed layers, the reach, a tap index. Out:
//! the part's rectangles (overlapping), then one `Part`. New in this port.
//!
//! Contents:
//! - `pub const Part = struct { box: Bbox, area: DbuArea, at: Point, worst2: DbuArea }`
//! - `pub fn reachInto(gpa: Allocator, victim: []const Bbox, aggressor: []const Bbox, within: Dbu, out: *std.ArrayList(Bbox)) Allocator.Error!void`
//! - `pub fn measure(gpa: Allocator, part: []const Bbox, index: *TapIndex, floor: DbuArea) Allocator.Error!Part`
//! - `pub fn unionArea(gpa: Allocator, boxes: []const Bbox) Allocator.Error!DbuArea`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const Point = geom.Point;
const TapIndex = @import("../../topology/taps.zig").TapIndex;

/// A victim's part in reach: its bounding box, its area (overlaps counted
/// once), and its point furthest from a tap with that distance squared.
pub const Part = struct { box: Bbox, area: DbuArea, at: Point, worst2: DbuArea };

/// Appends to `out` every non-empty meet (closed: a shared edge is a part
/// of zero area) of a `victim` rectangle with an `aggressor` rectangle
/// grown by `within` on every side. Asserts `within >= 0`.
pub fn reachInto(gpa: Allocator, victim: []const Bbox, aggressor: []const Bbox, within: Dbu, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    assert(within >= 0);
    const before = out.items.len;
    for (aggressor) |a| {
        const grown: Bbox = .{ .xlo = a.xlo - within, .ylo = a.ylo - within, .xhi = a.xhi + within, .yhi = a.yhi + within };
        for (victim) |v| if (v.intersection(grown)) |meet| try out.append(gpa, meet);
    }
    assert(out.items.len - before <= victim.len * aggressor.len);
}

/// The part made of `part`'s rectangles: their box, the area of their
/// union, and their point furthest from `index`'s taps (exact whenever
/// beyond `floor`; the first rectangle's on a tie). Asserts a part.
pub fn measure(gpa: Allocator, part: []const Bbox, index: *TapIndex, floor: DbuArea) Allocator.Error!Part {
    assert(part.len > 0);
    var out: Part = .{ .box = .empty, .area = try unionArea(gpa, part), .at = .{ .x = part[0].xlo, .y = part[0].ylo }, .worst2 = -1 };
    for (part) |b| {
        out.box = out.box.merge(b);
        const xs = [4]Dbu{ b.xlo, b.xhi, b.xhi, b.xlo };
        const ys = [4]Dbu{ b.ylo, b.ylo, b.yhi, b.yhi };
        const found = try index.furthest(gpa, &xs, &ys, b, floor);
        if (found.worst2 > out.worst2) {
            out.worst2 = found.worst2;
            out.at = found.at;
        }
    }
    assert(out.worst2 >= floor);
    assert(out.area <= out.box.area());
    return out;
}

/// The area of the union of `boxes`, overlaps counted once: per vertical
/// slab between consecutive distinct x, the merged y-intervals of the
/// boxes spanning it. `O(n² log n)` for `n` boxes.
pub fn unionArea(gpa: Allocator, boxes: []const Bbox) Allocator.Error!DbuArea {
    if (boxes.len == 0) return 0;
    const xs = try gpa.alloc(Dbu, 2 * boxes.len);
    defer gpa.free(xs);
    for (boxes, 0..) |b, i| {
        xs[2 * i] = b.xlo;
        xs[2 * i + 1] = b.xhi;
    }
    std.mem.sortUnstable(Dbu, xs, {}, std.sort.asc(Dbu));
    const spans = try gpa.alloc([2]Dbu, boxes.len);
    defer gpa.free(spans);
    var total: DbuArea = 0;
    for (xs[0 .. xs.len - 1], xs[1..]) |x0, x1| {
        if (x0 == x1) continue;
        var n: usize = 0;
        for (boxes) |b| if (b.xlo <= x0 and x1 <= b.xhi and b.ylo < b.yhi) {
            spans[n] = .{ b.ylo, b.yhi };
            n += 1;
        };
        std.mem.sortUnstable([2]Dbu, spans[0..n], {}, lessLo);
        var covered: Dbu = 0;
        var top: Dbu = std.math.minInt(Dbu);
        for (spans[0..n]) |s| {
            const from = @max(s[0], top);
            if (s[1] > from) covered += s[1] - from;
            top = @max(top, s[1]);
        }
        total += geom.mulWide(x1 - x0, covered);
    }
    assert(total >= 0);
    return total;
}

// ---- private ----

fn lessLo(_: void, a: [2]Dbu, b: [2]Dbu) bool {
    return a[0] < b[0];
}

// ---- tests ----

test "the union area of overlapping boxes counts each point once" {
    // Oracle: inclusion-exclusion by hand. Two 10 x 10 squares overlapping
    // in a 5 x 5 corner cover 100 + 100 - 25 = 175; a third box inside the
    // first adds nothing; a segment box adds no area; a disjoint 2 x 3 adds 6.
    const gpa = std.testing.allocator;
    const boxes = [_]Bbox{
        .{ .xlo = 0, .ylo = 0, .xhi = 10, .yhi = 10 },
        .{ .xlo = 5, .ylo = 5, .xhi = 15, .yhi = 15 },
        .{ .xlo = 1, .ylo = 1, .xhi = 4, .yhi = 4 },
        .{ .xlo = 20, .ylo = 0, .xhi = 20, .yhi = 9 },
        .{ .xlo = 30, .ylo = 0, .xhi = 32, .yhi = 3 },
    };
    try std.testing.expectEqual(@as(DbuArea, 181), try unionArea(gpa, &boxes));
    try std.testing.expectEqual(@as(DbuArea, 0), try unionArea(gpa, &.{}));
}

test "the reach of an aggressor rectangle cuts the victim on both axes" {
    // Oracle: by hand. An aggressor 0..10 x 0..10 grown by 5 is -5..15 on
    // each axis; a victim 12..40 x 2..8 meets it in 12..15 x 2..8, and a
    // victim 15..20 x 0..1 only along its edge x = 15 (zero area).
    const gpa = std.testing.allocator;
    var out: std.ArrayList(Bbox) = .empty;
    defer out.deinit(gpa);
    const aggressor = [_]Bbox{.{ .xlo = 0, .ylo = 0, .xhi = 10, .yhi = 10 }};
    try reachInto(gpa, &.{.{ .xlo = 12, .ylo = 2, .xhi = 40, .yhi = 8 }}, &aggressor, 5, &out);
    try reachInto(gpa, &.{.{ .xlo = 15, .ylo = 0, .xhi = 20, .yhi = 1 }}, &aggressor, 5, &out);
    try reachInto(gpa, &.{.{ .xlo = 16, .ylo = 0, .xhi = 20, .yhi = 1 }}, &aggressor, 5, &out);
    try std.testing.expectEqualSlices(Bbox, &.{ .{ .xlo = 12, .ylo = 2, .xhi = 15, .yhi = 8 }, .{ .xlo = 15, .ylo = 0, .xhi = 15, .yhi = 1 } }, out.items);
}
