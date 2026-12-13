//! The edge family's measures at the eight octilinear directions (D01): a
//! segment's direction class, the gap and run of two parallel edges, and how
//! deep a layer covers the strip straight out from an edge. In: segments
//! whose ends are grid points and whose direction is horizontal, vertical or
//! at 45 degrees. Out: every length as twice its square, exact (a 45-degree
//! gap of `k/√2` is `k²`), which root.zig compares against twice the squared
//! limit and reports floored (`isqrt(twice / 2)`), the one rounding rule of
//! the 45-degree kinds. On an axis edge each measure is the rectilinear
//! path's own value. Cites: KLayout's edge checks (`with_length` reads the
//! Euclidean length, `width`/`space` with `projection` the gap square to two
//! parallel edges over their common run); the rule's own definition for
//! enclosure ("straight out from the edge across its length").
//!
//! Contents:
//! - `pub const Class = enum { x, y, rise, fall }`, `pub fn classOf(e: Seg) ?Class`, `pub fn perpendicular(a: Class, b: Class) bool`
//! - `pub fn facingNear(e: Seg, f: Seg) ?SegNear`, `pub fn enclosedNear(e: Seg, f: Seg) ?SegNear`
//! - `pub const Angles = enum { axis, octilinear, other }`, `pub fn anglesOf(edges: []const Seg) Angles`
//! - `pub fn length2(e: Seg) DbuArea`
//! - `pub fn runsPast(e: Seg, f: Seg, prl: Dbu) bool`
//! - `pub const Facing = struct { twice: i128, at: Point }`, `pub fn facing(e: Seg, f: Seg, inside: bool) ?Facing`
//! - `pub fn uncoveredTwice(figures: *const ValidatedLayer, e: Seg, limit: Dbu) ?i128`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Point = geom.Point;
const Seg = geom.Seg;
const SegNear = geom.ops.SegNear;
const Polygon = geom.Polygon;
const ValidatedLayer = geom.ValidatedLayer;
const rects = @import("../../rects.zig");

/// The line a segment runs along, up to direction: horizontal, vertical,
/// rising at 45 degrees (`(1, 1)`) or falling (`(1, -1)`).
pub const Class = enum { x, y, rise, fall };

/// What a layer's edges need: the rectilinear path, the octilinear one, or a
/// refusal (an edge at any other angle is D02's).
pub const Angles = enum { axis, octilinear, other };

/// Two parallel edges facing each other: the gap square to them as twice
/// its square, and the middle of the gap over the run they share (floored
/// to the grid).
pub const Facing = struct { twice: i128, at: Point };

/// The part of an edge on one side of a point of its line, and which way
/// the ray from that point runs along it: +1 with the class's unit step.
const Half = struct { seg: Seg, sign: i2 };

/// A point with every coordinate doubled (a half-grid point).
const Point2 = struct { x: i128, y: i128 };

/// The strip outside one edge, in doubled coordinates: `along` runs from 0
/// at the edge's start to `top2` at its end, `out` grows away from its
/// shape; both are scaled by `|s|`.
const Frame = struct {
    s: [2]i64,
    a2: Point2,
    top2: i128,

    fn along2(f: Frame, p: Point2) i128 {
        return f.s[0] * (p.x - f.a2.x) + f.s[1] * (p.y - f.a2.y);
    }

    fn out2(f: Frame, p: Point2) i128 {
        return f.s[1] * (p.x - f.a2.x) - f.s[0] * (p.y - f.a2.y);
    }

    /// The least `out2` over the closure of the part of `g` strictly inside
    /// the strip (`0 < along < top`, `out > 0`), or null when no part is.
    /// Every place `g` enters or leaves the strip is a half-grid point:
    /// two octilinear lines through grid points meet on the half grid.
    fn nearest(f: Frame, g: Seg) ?i128 {
        const p: Point2 = .{ .x = 2 * @as(i128, g.a.x), .y = 2 * @as(i128, g.a.y) };
        const q: Point2 = .{ .x = 2 * @as(i128, g.b.x), .y = 2 * @as(i128, g.b.y) };
        var cuts: [5]Point2 = undefined;
        var n: usize = 0;
        cuts[n] = p;
        n += 1;
        cuts[n] = q;
        n += 1;
        // Where `g` crosses the strip's three sides strictly between its ends.
        for ([3]struct { v: [2]i128, k: i128 }{
            .{ .v = .{ f.along2(p), f.along2(q) }, .k = 0 },
            .{ .v = .{ f.along2(p), f.along2(q) }, .k = f.top2 },
            .{ .v = .{ f.out2(p), f.out2(q) }, .k = 0 },
        }) |side| {
            const below = side.v[0] < side.k;
            const crosses = side.v[0] != side.k and side.v[1] != side.k and below != (side.v[1] < side.k);
            if (!crosses) continue;
            const num = side.k - side.v[0];
            const den = side.v[1] - side.v[0];
            cuts[n] = .{ .x = p.x + @divExact(num * (q.x - p.x), den), .y = p.y + @divExact(num * (q.y - p.y), den) };
            n += 1;
        }
        const dir: Point2 = .{ .x = q.x - p.x, .y = q.y - p.y };
        const Key = struct {
            fn less(d: Point2, x: Point2, y: Point2) bool {
                return d.x * x.x + d.y * x.y < d.x * y.x + d.y * y.y;
            }
        };
        std.mem.sortUnstable(Point2, cuts[0..n], dir, Key.less);
        var least: ?i128 = null;
        for (cuts[0 .. n - 1], cuts[1..n]) |u, w| {
            if (u.x == w.x and u.y == w.y) continue;
            // The piece's middle, doubled once more: inside the open strip?
            const mid: Point2 = .{ .x = u.x + w.x, .y = u.y + w.y };
            const twice_a: Point2 = .{ .x = 2 * f.a2.x, .y = 2 * f.a2.y };
            const doubled: Frame = .{ .s = f.s, .a2 = twice_a, .top2 = 2 * f.top2 };
            const along_mid = doubled.along2(mid);
            if (along_mid <= 0 or along_mid >= doubled.top2 or doubled.out2(mid) <= 0) continue;
            const here = @min(f.out2(u), f.out2(w));
            assert(here >= 0);
            least = if (least) |l| @min(l, here) else here;
        }
        return least;
    }
};

/// `e`'s class; a point is horizontal (as the rectilinear path reads it);
/// null at any other angle.
pub fn classOf(e: Seg) ?Class {
    const dx = e.b.x - e.a.x;
    const dy = e.b.y - e.a.y;
    if (dy == 0) return .x;
    if (dx == 0) return .y;
    if (dx == dy) return .rise;
    if (dx == -dy) return .fall;
    return null;
}

/// Whether two classes' lines meet at 90 degrees: horizontal and vertical,
/// or rising and falling.
pub fn perpendicular(a: Class, b: Class) bool {
    return switch (a) {
        .x => b == .y,
        .y => b == .x,
        .rise => b == .fall,
        .fall => b == .rise,
    };
}

/// The nearest points of two edges whose lines meet at 45 degrees, over
/// the parts that face each other across that angle; null when none do.
/// Each edge is cut where the lines cross (a grid point: one line is
/// horizontal or vertical), and a half of one pairs with a half of the
/// other when their rays from there run within 90 degrees of each other.
/// Two edges whose nearest ends turn away from each other, across the
/// 135-degree angle, have no such parts: KLayout's edge `space` does not
/// pair them either.
pub fn facingNear(e: Seg, f: Seg) ?SegNear {
    const ce = classOf(e).?;
    const cf = classOf(f).?;
    assert(ce != cf);
    assert(!perpendicular(ce, cf));
    const x = crossing(e, ce, f, cf);
    const ue = unit(ce);
    const uf = unit(cf);
    // The unit steps of an axis class and a diagonal one are 45 degrees
    // apart (+1) or 135 (-1).
    const same: i2 = @intCast(ue[0] * uf[0] + ue[1] * uf[1]);
    var best: ?SegNear = null;
    for (halves(e, ue, x)) |half_e| {
        const he = half_e orelse continue;
        for (halves(f, uf, x)) |half_f| {
            const hf = half_f orelse continue;
            if (@as(i8, he.sign) * hf.sign * same < 0) continue;
            const near = geom.ops.segSegNear2(he.seg, hf.seg);
            if (best == null or near.d2 < best.?.d2) best = near;
        }
    }
    return best;
}

/// KLayout's Euclidean `enclosed` relation between an edge `e` (its shape on
/// the left) and an edge `f` of the enclosing layer (that layer on the
/// left): their nearest points when it pairs them, null when it does not.
/// The two run within 90 degrees of the same way. Touching, they pair at 0
/// when they share a stretch of one line, cross, one ends inside the other
/// or runs on into it; otherwise they pair over the part of `e` strictly
/// inside `f` (on its left) and the part of `f` strictly outside `e` (on
/// its right), measured between those parts. Agrees with KLayout 0.30's
/// `Edges#enclosed_check` (euclidian, ignore angle 90) on 400 000 random
/// pairs at the eight directions but where KLayout rounds a distance to a
/// 45-degree line to the unit.
pub fn enclosedNear(e: Seg, f: Seg) ?SegNear {
    if (perpendicular(classOf(e).?, classOf(f).?)) return null;
    const dot = @as(i128, e.b.x - e.a.x) * (f.b.x - f.a.x) + @as(i128, e.b.y - e.a.y) * (f.b.y - f.a.y);
    if (dot <= 0) return null;
    const whole = geom.ops.segSegNear2(e, f);
    if (whole.d2 == 0 and touchPairs(e, f)) return whole;
    const inner = openSide(e, f, 1) orelse return null;
    const outer = openSide(f, e, -1) orelse return null;
    return geom.ops.segSegNear2(inner, outer);
}

/// `.axis` when every edge is horizontal or vertical, `.octilinear` when
/// every edge is and one is diagonal, `.other` otherwise.
pub fn anglesOf(edges: []const Seg) Angles {
    var diagonal = false;
    for (edges) |e| switch (classOf(e) orelse return .other) {
        .x, .y => {},
        .rise, .fall => diagonal = true,
    };
    return if (diagonal) .octilinear else .axis;
}

/// The squared Euclidean length of `e`, exact (`2k²` on a diagonal of `k`
/// steps).
pub fn length2(e: Seg) DbuArea {
    const dx: DbuArea = e.b.x - e.a.x;
    const dy: DbuArea = e.b.y - e.a.y;
    return dx * dx + dy * dy;
}

/// Whether two parallel octilinear edges share more than `prl` of their
/// line (the run along it, Euclidean). Asserts both are of one class.
pub fn runsPast(e: Seg, f: Seg, prl: Dbu) bool {
    const class = classOf(e).?;
    assert(class == classOf(f).?);
    assert(prl >= 0);
    const s = unit(class);
    const run = runOf(s, e, f);
    return run > 0 and run * run > geom.mulWide(prl, prl) * (s[0] * s[0] + s[1] * s[1]);
}

/// Two parallel octilinear edges apart from each other that overlap along
/// their line by a positive length and face back to back (`inside`: each
/// one's shape, on its left, lies toward the other) or face to face; null
/// otherwise. Asserts both are octilinear.
pub fn facing(e: Seg, f: Seg, inside: bool) ?Facing {
    const ce = classOf(e).?;
    const cf = classOf(f).?;
    if (ce != cf) return null;
    const s = unit(ce);
    const n2: i128 = s[0] * s[0] + s[1] * s[1];
    // Along the line (`s·p`) and across it (`s × p`), both scaled by |s|.
    const lo = @max(@min(along(s, e.a), along(s, e.b)), @min(along(s, f.a), along(s, f.b)));
    const hi = lo + runOf(s, e, f);
    const gap = across(s, f.a) - across(s, e.a);
    if (hi - lo <= 0 or gap == 0) return null;
    // Each edge's shape is on its left: toward the other edge or away.
    const e_toward = geom.ops.cross(e.a, e.b, f.a) > 0;
    const f_toward = geom.ops.cross(f.a, f.b, e.a) > 0;
    const ok = if (inside) e_toward and f_toward else !e_toward and !f_toward;
    if (!ok) return null;
    // The middle of the gap over the run, from (along, across) doubled.
    const mid_along = lo + hi;
    const mid_across = across(s, e.a) + across(s, f.a);
    const x2 = mid_along * s[0] - mid_across * s[1];
    const y2 = mid_along * s[1] + mid_across * s[0];
    const at: Point = .{ .x = @intCast(@divFloor(x2, 2 * n2)), .y = @intCast(@divFloor(y2, 2 * n2)) };
    return .{ .twice = @divExact(2 * gap * gap, n2), .at = at };
}

/// How deep the merged `figures` cover the strip straight out from `e` (on
/// its right, away from its shape) across its whole length: twice the square
/// of the least depth at which a point of the strip lies outside every
/// figure, or null when the strip is covered at least `limit` deep. A point
/// edge is null. Asserts `e` and every figure are octilinear.
pub fn uncoveredTwice(figures: *const ValidatedLayer, e: Seg, limit: Dbu) ?i128 {
    assert(limit >= 0);
    assert(classOf(e) != null);
    if (e.a.eql(e.b)) return null;
    // `s`: the unit step along `e`, so the strip lies where `along` is
    // between 0 and `top` and `out` is positive.
    const s: [2]i64 = .{ std.math.sign(e.b.x - e.a.x), std.math.sign(e.b.y - e.a.y) };
    const n2: i128 = s[0] * s[0] + s[1] * s[1];
    const frame: Frame = .{ .s = s, .a2 = .{ .x = 2 * @as(i128, e.a.x), .y = 2 * @as(i128, e.a.y) }, .top2 = 2 * (s[0] * @as(i128, e.b.x - e.a.x) + s[1] * @as(i128, e.b.y - e.a.y)) };
    assert(frame.top2 > 0);
    // Only boundary within `limit` of the edge can be nearer than `limit`.
    const near = rects.segBbox(e);
    var least: ?i128 = null;
    for (figures.bboxes(), 0..) |box, k| {
        if (!box.within(near, limit)) continue;
        const poly = figures.get(@intCast(k));
        for (0..poly.ringCount()) |r| {
            const ring = poly.ring(@intCast(r));
            for (0..ring.xs.len) |i| {
                const f = geom.ops.ringEdge(ring.xs, ring.ys, i);
                if (!rects.segBbox(f).within(near, limit)) continue;
                if (frame.nearest(f)) |out2| least = if (least) |l| @min(l, out2) else out2;
            }
        }
    }
    // No boundary nearer than `least` inside the strip: a point just off
    // the edge's middle is in a figure exactly when the strip is covered.
    const out_of_figures = least != 0 and !insideNear(figures, e, s);
    if (out_of_figures) return 0;
    const out2 = least orelse return null;
    // Twice the square of `out2 / (2|s|)`.
    const twice = @divExact(out2 * out2, 2 * n2);
    return if (twice < 2 * geom.mulWide(limit, limit)) twice else null;
}

// ---- private ----

/// The canonical unit step of a class.
fn unit(c: Class) [2]i64 {
    return switch (c) {
        .x => .{ 1, 0 },
        .y => .{ 0, 1 },
        .rise => .{ 1, 1 },
        .fall => .{ 1, -1 },
    };
}

/// Whether two touching edges that run the same way pair at 0 whatever
/// their sides: unless the only point they share is both starts or both
/// ends, with no stretch of one line in common.
fn touchPairs(e: Seg, f: Seg) bool {
    if (e.b.eql(f.a) or f.b.eql(e.a)) return true;
    if (!e.a.eql(f.a) and !e.b.eql(f.b)) return true;
    const ops = geom.ops;
    if (ops.cross(e.a, e.b, f.a) != 0 or ops.cross(e.a, e.b, f.b) != 0) return false;
    // On one line, the same way: a common stretch past the shared end.
    const s: [2]i64 = .{ e.b.x - e.a.x, e.b.y - e.a.y };
    const lo = @max(along(s, e.a), along(s, f.a));
    const hi = @min(along(s, e.b), along(s, f.b));
    return hi > lo;
}

/// The part of `s` strictly on `l`'s left (`side` 1) or right (-1), or
/// null when none is. Two octilinear lines that are not parallel cross on
/// the grid when one is an axis line; two diagonals cross only at right
/// angles, and the caller has refused those.
fn openSide(s: Seg, l: Seg, side: i2) ?Seg {
    const ca = side * geom.ops.cross(l.a, l.b, s.a);
    const cb = side * geom.ops.cross(l.a, l.b, s.b);
    if (ca > 0 and cb > 0) return s;
    if (ca <= 0 and cb <= 0) return null;
    const den = ca - cb;
    const x: Point = .{
        .x = s.a.x + @as(Dbu, @intCast(@divExact(ca * (s.b.x - s.a.x), den))),
        .y = s.a.y + @as(Dbu, @intCast(@divExact(ca * (s.b.y - s.a.y), den))),
    };
    return if (ca > 0) .{ .a = s.a, .b = x } else .{ .a = x, .b = s.b };
}

/// Where the lines of an axis edge and a diagonal edge cross, either way
/// round: a grid point.
fn crossing(e: Seg, ce: Class, f: Seg, cf: Class) Point {
    const axis_first = ce == .x or ce == .y;
    const a = if (axis_first) e else f;
    const ca = if (axis_first) ce else cf;
    const d = if (axis_first) f else e;
    const cd = if (axis_first) cf else ce;
    assert(cd == .rise or cd == .fall);
    // The diagonal is `x - y = c` rising, `x + y = c` falling.
    const c = if (cd == .rise) d.a.x - d.a.y else d.a.x + d.a.y;
    return switch (ca) {
        .x => .{ .x = if (cd == .rise) c + a.a.y else c - a.a.y, .y = a.a.y },
        .y => .{ .x = a.a.x, .y = if (cd == .rise) a.a.x - c else c - a.a.x },
        .rise, .fall => unreachable,
    };
}

/// The parts of `s` on each side of `x`, a point of its line: the one
/// ahead along `u` first, either null when `s` has no length there.
fn halves(s: Seg, u: [2]i64, x: Point) [2]?Half {
    const ta = along(u, s.a) - along(u, x);
    const tb = along(u, s.b) - along(u, x);
    assert(ta != tb);
    var out: [2]?Half = .{ null, null };
    if (@max(ta, tb) > 0) out[0] = .{ .sign = 1, .seg = .{ .a = if (ta > 0) s.a else x, .b = if (tb > 0) s.b else x } };
    if (@min(ta, tb) < 0) out[1] = .{ .sign = -1, .seg = .{ .a = if (ta < 0) s.a else x, .b = if (tb < 0) s.b else x } };
    return out;
}

/// How far `e` and `f` overlap along `s` (scaled by `|s|`); negative when
/// apart.
fn runOf(s: [2]i64, e: Seg, f: Seg) i128 {
    const lo = @max(@min(along(s, e.a), along(s, e.b)), @min(along(s, f.a), along(s, f.b)));
    const hi = @min(@max(along(s, e.a), along(s, e.b)), @max(along(s, f.a), along(s, f.b)));
    return hi - lo;
}

fn along(s: [2]i64, p: Point) i128 {
    return @as(i128, s[0]) * p.x + @as(i128, s[1]) * p.y;
}

fn across(s: [2]i64, p: Point) i128 {
    return @as(i128, s[0]) * p.y - @as(i128, s[1]) * p.x;
}

/// Whether a point just off `e`'s middle, on its outer side, lies in one of
/// `figures`: the middle moved `1/8` of a step along the outward normal, so
/// nearer than any boundary the strip holds. Tested with every coordinate
/// times 8, never on a boundary.
fn insideNear(figures: *const ValidatedLayer, e: Seg, s: [2]i64) bool {
    const px: i128 = 4 * (@as(i128, e.a.x) + e.b.x) + s[1];
    const py: i128 = 4 * (@as(i128, e.a.y) + e.b.y) - s[0];
    // Within a step of the edge's box: every figure that can hold the point.
    const near = rects.segBbox(e);
    for (figures.bboxes(), 0..) |box, k| {
        if (!box.within(near, 1)) continue;
        if (insideScaled(figures.get(@intCast(k)), px, py)) return true;
    }
    return false;
}

/// Ray parity of the point `(px, py) / 8` over every ring of `poly`: holes
/// cancel their outer. The point is on no ring.
fn insideScaled(poly: Polygon, px: i128, py: i128) bool {
    var inside = false;
    for (0..poly.ringCount()) |r| {
        const ring = poly.ring(@intCast(r));
        const n = ring.xs.len;
        for (0..n) |i| {
            const j = if (i + 1 == n) 0 else i + 1;
            const xi: i128 = 8 * @as(i128, ring.xs[i]);
            const yi: i128 = 8 * @as(i128, ring.ys[i]);
            const xj: i128 = 8 * @as(i128, ring.xs[j]);
            const yj: i128 = 8 * @as(i128, ring.ys[j]);
            if ((yi > py) == (yj > py)) continue;
            // The edge crosses the horizontal through p: left of p there?
            const lhs = (px - xi) * (yj - yi);
            const rhs = (py - yi) * (xj - xi);
            if (if (yj > yi) lhs < rhs else lhs > rhs) inside = !inside;
        }
    }
    return inside;
}
