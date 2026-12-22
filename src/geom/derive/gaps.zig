//! The gaps of a layer, or between two layers, as polygons: the empty
//! stretch between two boundary parts that face each other closer than a
//! distance. In: merged `ValidatedLayer`s. Out: one merged layer of the
//! gaps. KLayout's `space(d).polygons` and `sep(b, d).polygons`, each gap
//! drawn as the box between its sides.
//!
//! The pairs are those the `space`, `notch` and edge spacing rules measure:
//! candidates from the spatial index (`geom.index`), then KLayout's edge
//! relation (`relation.pairThresholdAny`, `space`), exact at any angle. Two
//! edges are a pair when they run at more than 90 degrees to each other,
//! each has a stretch on the other's empty side, and the nearest points of
//! those stretches are closer than `d`, Euclidean. What lies between them,
//! a third shape among it, does not matter, as in `space`.
//!
//! - Facing sides give the box between the stretches that face.
//! - Sides past each other's ends give the box the two nearest corners span;
//!   corners level with each other span no box, and give the line between
//!   them one unit wide to each side.
//! - A pair with a slanted side gives the quadrilateral of the two stretches
//!   nearer than `d` to the other side, rounded to the grid.
//! - Shapes that touch, overlap or meet at a corner have no gap there, but
//!   for the wedge of two sides that meet or cross under 90 degrees apart.
//!
//! Contents:
//! - `pub fn gapsInto(gpa: Allocator, a: *const ValidatedLayer, b: ?*const ValidatedLayer, distance: Dbu, out: *ValidatedLayer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("../dbu.zig");
const Dbu = dbu.Dbu;
const Bbox = @import("../bbox.zig").Bbox;
const ops = @import("../ops.zig");
const Point = ops.Point;
const Seg = ops.Seg;
const Twice = ops.Twice;
const GeometryStoreBuilder = @import("../store.zig").GeometryStoreBuilder;
const LayerId = @import("../ids.zig").LayerId;
const ValidatedLayer = @import("../view.zig").ValidatedLayer;
const relation = @import("../relation.zig");
const relate = @import("relate.zig");
const size = @import("size.zig");
const width = @import("../width.zig");
const Error = size.Error;

/// The gaps under `distance` between the shapes of merged `a`, one shape's
/// own notches among them, or with `b` those between a shape of `a` and one
/// of merged `b`; merged, into `out`. A gap of exactly `distance` is none.
/// Asserts `distance > 0`.
pub fn gapsInto(gpa: Allocator, a: *const ValidatedLayer, b: ?*const ValidatedLayer, distance: Dbu, out: *ValidatedLayer) Error!void {
    assert(distance > 0);
    out.clear();
    var sides_a: std.ArrayList(Seg) = .empty;
    defer sides_a.deinit(gpa);
    var sides_b: std.ArrayList(Seg) = .empty;
    defer sides_b.deinit(gpa);
    try sidesInto(gpa, a, &sides_a);
    if (b) |other| try sidesInto(gpa, other, &sides_b);
    const theirs = if (b == null) sides_a.items else sides_b.items;

    const near = try gpa.alloc(Bbox, sides_a.items.len);
    defer gpa.free(near);
    for (near, sides_a.items) |*n, e| n.* = outward(e, distance);
    const boxes = try gpa.alloc(Bbox, theirs.len);
    defer gpa.free(boxes);
    for (boxes, theirs) |*n, f| n.* = boxOf(f.a, f.b);
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    try relate.boxPairs(gpa, near, boxes, &pairs);

    var found: GeometryStoreBuilder = .empty;
    defer found.deinit(gpa);
    var count: usize = 0;
    const bound: Twice = .whole(2 * dbu.mulWide(distance, distance));
    for (pairs.items) |p| {
        // One layer meets each pair from both of its sides.
        if (b == null and p[1] <= p[0]) continue;
        const e = sides_a.items[p[0]];
        const f = theirs[p[1]];
        const d2 = relation.pairThresholdAny(.space, .never, reversed(e), reversed(f)) orelse continue;
        if (!d2.lessThan(bound)) continue;
        count += 1;
        if (isAxis(e) and isAxis(f)) try pushBox(gpa, &found, between(e, f)) else try pushStretches(gpa, &found, e, f, distance);
    }
    if (count == 0) return;
    try size.mergedInto(gpa, &found, out);
    // Every gap drawn covers some area.
    assert(out.len() > 0);
}

// ---- private ----

/// Every side of every polygon, in ring order. Sides that go straight on
/// past a corner where the polygon touches itself stay two, as in KLayout.
fn sidesInto(gpa: Allocator, a: *const ValidatedLayer, out: *std.ArrayList(Seg)) Allocator.Error!void {
    for (0..a.len()) |i| {
        var it = width.polyEdges(a.get(@intCast(i)));
        while (it.next()) |s| try out.append(gpa, s);
    }
}

/// `relation` reads an edge with its material on the right of travel.
fn reversed(s: Seg) Seg {
    return .{ .a = s.b, .b = s.a };
}

fn isAxis(s: Seg) bool {
    return s.a.x == s.b.x or s.a.y == s.b.y;
}

fn boxOf(p: Point, q: Point) Bbox {
    return .{ .xlo = @min(p.x, q.x), .ylo = @min(p.y, q.y), .xhi = @max(p.x, q.x), .yhi = @max(p.y, q.y) };
}

/// Every place within `d` of `s` that is not wholly on its material side:
/// `s`'s box grown by `d`, but for an axis edge not into its material.
/// Clamped to the coordinate domain.
fn outward(s: Seg, d: Dbu) Bbox {
    const box = boxOf(s.a, s.b);
    const axis = isAxis(s);
    const dx = s.b.x - s.a.x;
    const dy = s.b.y - s.a.y;
    // Material lies left of travel: above an edge going +x, left of one going +y.
    return .{
        .xlo = clamped(if (axis and dy > 0) box.xlo else box.xlo - d),
        .xhi = clamped(if (axis and dy < 0) box.xhi else box.xhi + d),
        .ylo = clamped(if (axis and dx < 0) box.ylo else box.ylo - d),
        .yhi = clamped(if (axis and dx > 0) box.yhi else box.yhi + d),
    };
}

fn clamped(v: i64) Dbu {
    return std.math.clamp(v, -dbu.max_abs_dbu, dbu.max_abs_dbu);
}

/// The box between two parallel axis edges apart: across, from one to the
/// other; along, the stretch they share, else the one between their nearest
/// ends, else (ends level) one unit to each side.
fn between(e: Seg, f: Seg) Bbox {
    const p = boxOf(e.a, e.b);
    const q = boxOf(f.a, f.b);
    const vertical = e.a.x == e.b.x;
    assert(vertical == (f.a.x == f.b.x));
    var box: Bbox = .{
        .xlo = @min(@max(p.xlo, q.xlo), @min(p.xhi, q.xhi)),
        .xhi = @max(@max(p.xlo, q.xlo), @min(p.xhi, q.xhi)),
        .ylo = @min(@max(p.ylo, q.ylo), @min(p.yhi, q.yhi)),
        .yhi = @max(@max(p.ylo, q.ylo), @min(p.yhi, q.yhi)),
    };
    if (vertical and box.ylo == box.yhi) {
        box.ylo -= 1;
        box.yhi += 1;
    } else if (!vertical and box.xlo == box.xhi) {
        box.xlo -= 1;
        box.xhi += 1;
    }
    assert(box.xlo < box.xhi and box.ylo < box.yhi);
    return box;
}

fn pushBox(gpa: Allocator, out: *GeometryStoreBuilder, box: Bbox) Error!void {
    if (!dbu.inDomain(box.xlo) or !dbu.inDomain(box.ylo) or !dbu.inDomain(box.xhi) or !dbu.inDomain(box.yhi)) return error.OutOfRange;
    try size.pushRect(gpa, out, box);
}

/// The quadrilateral of the stretches of `e` and `f` nearer than `d` to the
/// other, counter-clockwise; where it has no area (two corners), the box of
/// its points, one unit to each side where they are level.
fn pushStretches(gpa: Allocator, out: *GeometryStoreBuilder, e: Seg, f: Seg, d: Dbu) Error!void {
    const p = stretch(e, f, d);
    const q = stretch(f, e, d);
    // Each stretch lies on one side of the other, so the two are opposite
    // sides of a convex quadrilateral; rounding may leave a corner inside.
    var ring: [8]Point = undefined;
    const corners = hullOf(.{ p[0], p[1], q[0], q[1] }, &ring);
    if (corners.len >= 3) {
        var xs: [4]Dbu = undefined;
        var ys: [4]Dbu = undefined;
        for (corners, 0..) |c, i| {
            xs[i] = c.x;
            ys[i] = c.y;
        }
        const layer: LayerId = @fromBackingInt(0);
        _ = try out.push(gpa, layer, xs[0..corners.len], ys[0..corners.len]);
        return;
    }
    var box = Bbox.empty;
    for (p ++ q) |c| box = box.merge(boxOf(c, c));
    if (box.xlo == box.xhi) {
        box.xlo -= 1;
        box.xhi += 1;
    }
    if (box.ylo == box.yhi) {
        box.ylo -= 1;
        box.yhi += 1;
    }
    try pushBox(gpa, out, box);
}

/// The corners of the points' convex hull, counter-clockwise, in `ring`:
/// under three when they lie on one line. A. M. Andrew, "Another efficient
/// algorithm for convex hulls in two dimensions", IPL 9 (1979) 216-219.
fn hullOf(points: [4]Point, ring: *[8]Point) []const Point {
    var by_x = points;
    std.mem.sortUnstable(Point, &by_x, {}, struct {
        fn lessThan(_: void, p: Point, q: Point) bool {
            return if (p.x != q.x) p.x < q.x else p.y < q.y;
        }
    }.lessThan);
    var n: usize = 0;
    var from: usize = 0;
    for (0..2) |_| {
        for (by_x) |p| {
            while (n >= from + 2 and ops.cross(ring[n - 2], ring[n - 1], p) <= 0) n -= 1;
            ring[n] = p;
            n += 1;
        }
        // The chain back starts at the last point, which it repeats.
        n -= 1;
        from = n;
        std.mem.reverse(Point, &by_x);
    }
    assert(n <= 4);
    return ring[0..n];
}

/// The ends of the stretch of `s` on `other`'s empty side and nearer than
/// `d` to it: of the grid points nearest `s` at each step along its longer
/// axis, the outermost, or the two about the nearest place when neither is
/// near enough.
fn stretch(s: Seg, other: Seg, d: Dbu) [2]Point {
    const steps: i64 = @intCast(@max(@abs(s.b.x - s.a.x), @abs(s.b.y - s.a.y)));
    assert(steps > 0);
    // The empty side holds one end run of the steps: `lo` to `hi`.
    var lo: i64 = 0;
    var hi = steps;
    const from_a = onEmptySide(other, pointAt(s, steps, 0));
    if (from_a != onEmptySide(other, pointAt(s, steps, steps))) {
        while (hi - lo > 1) {
            const mid = lo + @divTrunc(hi - lo, 2);
            if (onEmptySide(other, pointAt(s, steps, mid)) == from_a) lo = mid else hi = mid;
        }
        if (from_a) {
            hi = lo;
            lo = 0;
        } else {
            lo = hi;
            hi = steps;
        }
    }
    assert(0 <= lo and lo <= hi and hi <= steps);

    // The steps about its place nearest `other`, in half units along the axis.
    const part: Seg = .{ .a = pointAt(s, steps, lo), .b = pointAt(s, steps, hi) };
    const near = if (lo == hi) Point{ .x = 2 * part.a.x, .y = 2 * part.a.y } else ops.segSegNear2(part, other).on_p2;
    const along = if (@abs(s.b.x - s.a.x) == steps) @abs(near.x - 2 * s.a.x) else @abs(near.y - 2 * s.a.y);
    const below = std.math.clamp(@as(i64, @intCast(along / 2)), lo, hi);
    const above = std.math.clamp(@as(i64, @intCast(along - along / 2)), lo, hi);
    const starts: [2]i64 = if (!holds(s, steps, below, other, d)) .{ above, above } else if (!holds(s, steps, above, other, d)) .{ below, below } else .{ below, above };
    if (!holds(s, steps, starts[0], other, d)) return .{ pointAt(s, steps, below), pointAt(s, steps, above) };

    var ends: [2]Point = undefined;
    for (&ends, starts, [2]i64{ lo, hi }) |*end, start, limit| {
        // The nearer steps are one run, so halving finds its end.
        var good = start;
        var bad = limit;
        if (holds(s, steps, limit, other, d)) good = limit;
        while (@abs(bad - good) > 1) {
            const mid = @divTrunc(good + bad, 2);
            if (holds(s, steps, mid, other, d)) good = mid else bad = mid;
        }
        end.* = pointAt(s, steps, good);
    }
    return ends;
}

/// The grid point nearest `s` at step `i` of `steps`.
fn pointAt(s: Seg, steps: i64, i: i64) Point {
    const dx: i128 = s.b.x - s.a.x;
    const dy: i128 = s.b.y - s.a.y;
    return .{
        .x = s.a.x + @as(i64, @intCast(@divFloor(2 * dx * i + steps, 2 * @as(i128, steps)))),
        .y = s.a.y + @as(i64, @intCast(@divFloor(2 * dy * i + steps, 2 * @as(i128, steps)))),
    };
}

/// Whether `p` is on `s`'s line or to the right of it, where its material is
/// not.
fn onEmptySide(s: Seg, p: Point) bool {
    return ops.cross(s.a, s.b, p) <= 0;
}

/// Whether step `i` of `s` is nearer than `d` to `other`.
fn holds(s: Seg, steps: i64, i: i64, other: Seg, d: Dbu) bool {
    return ops.pointSegTwice2(pointAt(s, steps, i), other).lessThan(.whole(2 * dbu.mulWide(d, d)));
}
