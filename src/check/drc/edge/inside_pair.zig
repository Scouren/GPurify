//! KLayout's Euclidean enclosure between two edges, ported line for line
//! (D01): which parts of an inner edge and an outer edge it pairs closer
//! than a distance, and whether a third edge shields that pair. In: grid
//! segments, our direction (material on the left), coordinates inside
//! KLayout's 32-bit range. Out: the paired parts, in KLayout's direction
//! (material on the right), and a yes/no for shielding. The doubles, the
//! rounding to the grid and the 1e-10 tolerance are KLayout's own, so a
//! distance to a 45-degree line rounds as KLayout rounds it. Cites: KLayout
//! 0.30 `src/db/db/dbEdgePairRelations.cc` (`EdgeRelationFilter::check`,
//! `euclidian_near_part_of_edge`, `include_zero_flag`; relation `Inside`,
//! Euclidian metrics, ignore angle 90, zero distance when touching),
//! `dbRegionCheckUtils.cc` (`shields`), `dbEdgePair.h` (`normalize`),
//! `dbEdge.h` (`intersect`, `intersect_point`, `cut_point`, `contains`,
//! `distance`, `div_exact`).
//!
//! Contents:
//! - `pub const Pair = struct { inner: Seg, outer: Seg }`, `pub fn insidePair(inner: Seg, outer: Seg, d: Dbu) ?Pair`
//! - `pub const Subject = enum { inner, outer }`, `pub fn shields(p: Pair, subject: Subject, q: Seg) bool`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const Seg = geom.Seg;

/// The parts of an inner and an outer edge that KLayout pairs, each in
/// KLayout's direction (the reverse of ours).
pub const Pair = struct { inner: Seg, outer: Seg };

/// Which layer KLayout takes shape by shape: `inner` for
/// `inner.enclosed(outer)`, `outer` for `outer.enclosing(inner)`. It
/// decides the pair's edge order, which `shields` reads.
pub const Subject = enum { inner, outer };

/// KLayout's `db::epsilon`, the tolerance of its parameter tests.
const epsilon: f64 = 1e-10;

/// The parts of `inner` (its shape on the left) and `outer` (the enclosing
/// layer on the left) that KLayout's `enclosed(euclidian)` reports closer
/// than `d`, or null when it reports none: the two run within 90 degrees of
/// the same way, and each part lies on the inner side of the other edge and
/// within `d` of it.
pub fn insidePair(inner: Seg, outer: Seg, d: Dbu) ?Pair {
    assert(d > 0);
    assert(!inner.a.eql(inner.b) and !outer.a.eql(outer.b));
    assert(inRange(inner) and inRange(outer));
    // KLayout's `a` is `inner` and `b` is `outer`, both reversed; relation
    // `Inside` reverses `a` again for the angle test and the parts.
    const b = reversed(outer);
    if (sprodSign(inner, b) >= 0) return null;
    const second = nearPart(d, inner, b) orelse return null;
    const first = nearPart(d, b, inner) orelse return null;
    return .{ .inner = reversed(first), .outer = second };
}

/// Whether `q` (our direction) shields pair `p` in a region check over
/// `subject`'s shapes: it crosses both edges that join the pair's ends.
/// The caller passes every edge but the pair's own two: the edges of the
/// subject shape the pair belongs to and of the other layer, each whose
/// box lies closer than the distance to the box of one of the pair's edges.
pub fn shields(p: Pair, subject: Subject, q: Seg) bool {
    assert(!q.a.eql(q.b));
    const n = normalized(switch (subject) {
        .inner => .{ p.inner, p.outer },
        .outer => .{ p.outer, p.inner },
    });
    const k = reversed(q);
    const pe1: Seg = .{ .a = n[0].a, .b = n[1].b };
    const pe2: Seg = .{ .a = n[1].a, .b = n[0].b };
    const ip1 = intersectPoint(pe1, k) orelse return false;
    const ip2 = intersectPoint(pe2, k) orelse return false;
    return !ip1.eql(ip2) or (sideOf(pe1, k.a) != 0 and sideOf(pe2, k.b) != 0);
}

// ---- private ----

fn inRange(s: Seg) bool {
    const lo = std.math.minInt(i32);
    const hi = std.math.maxInt(i32);
    return s.a.x >= lo and s.a.x <= hi and s.a.y >= lo and s.a.y <= hi and s.b.x >= lo and s.b.x <= hi and s.b.y >= lo and s.b.y <= hi;
}

fn reversed(s: Seg) Seg {
    return .{ .a = s.b, .b = s.a };
}

fn f(v: anytype) f64 {
    return @floatFromInt(v);
}

/// KLayout's `vprod(a, b, c)`: `(a - c) × (b - c)`.
fn vprod(a: Point, b: Point, c: Point) i128 {
    return @as(i128, a.x - c.x) * (b.y - c.y) - @as(i128, a.y - c.y) * (b.x - c.x);
}

/// KLayout's `side_of`: +1 left of `e`, -1 right, 0 on its line.
fn sideOf(e: Seg, p: Point) i2 {
    if (e.a.eql(e.b)) return 0;
    return sign(vprod(e.b, p, e.a));
}

fn sign(v: i128) i2 {
    return if (v > 0) 1 else if (v < 0) -1 else 0;
}

fn sprodSign(e: Seg, g: Seg) i2 {
    return sign(@as(i128, e.b.x - e.a.x) * (g.b.x - g.a.x) + @as(i128, e.b.y - e.a.y) * (g.b.y - g.a.y));
}

fn ortho(e: Seg) bool {
    return e.a.x == e.b.x or e.a.y == e.b.y;
}

fn length(e: Seg) f64 {
    const dx = f(e.b.x - e.a.x);
    const dy = f(e.b.y - e.a.y);
    return @sqrt(dx * dx + dy * dy);
}

fn sqLength(e: Seg) f64 {
    const dx = f(e.b.x - e.a.x);
    const dy = f(e.b.y - e.a.y);
    return dx * dx + dy * dy;
}

fn sqDistance(a: Point, p: Point) f64 {
    const dx = f(p.x) - f(a.x);
    const dy = f(p.y) - f(a.y);
    return dx * dx + dy * dy;
}

/// KLayout's `coord_traits::rounded`: half away from zero.
fn rounded(v: f64) Dbu {
    return @intFromFloat(if (v > 0) v + 0.5 else v - 0.5);
}

/// `std::max`/`std::min` as C++ has them: the first argument unless the
/// second is strictly beyond it, so a NaN second argument loses.
fn cmax(a: f64, b: f64) f64 {
    return if (a < b) b else a;
}

fn cmin(a: f64, b: f64) f64 {
    return if (b < a) b else a;
}

fn boxTouches(e: Seg, g: Seg) bool {
    return @max(e.a.x, e.b.x) >= @min(g.a.x, g.b.x) and @max(g.a.x, g.b.x) >= @min(e.a.x, e.b.x) and
        @max(e.a.y, e.b.y) >= @min(g.a.y, g.b.y) and @max(g.a.y, g.b.y) >= @min(e.a.y, e.b.y);
}

/// KLayout's `contains`: within half a unit of the line, between the ends.
fn contains(e: Seg, p: Point) bool {
    if (e.a.eql(e.b)) return e.a.eql(p);
    const dist = @abs(f(vprod(e.b, p, e.a))) / length(e);
    const along_a = @as(i128, p.x - e.a.x) * (e.b.x - e.a.x) + @as(i128, p.y - e.a.y) * (e.b.y - e.a.y);
    const along_b = @as(i128, p.x - e.b.x) * (e.a.x - e.b.x) + @as(i128, p.y - e.b.y) * (e.a.y - e.b.y);
    return dist + 0.5 < 1.0 and along_a >= 0 and along_b >= 0;
}

/// Whether `q`'s ends lie on both sides of `e`'s line, or one on it.
fn crossedBy(e: Seg, q: Seg) bool {
    const sa = sideOf(e, q.a);
    if (sa == 0) return true;
    const sb = sideOf(e, q.b);
    if (sb == 0) return true;
    return (sa > 0) != (sb > 0);
}

fn intersect(e: Seg, g: Seg) bool {
    if (!boxTouches(e, g)) return false;
    if (ortho(e) and ortho(g)) return true;
    return crossedBy(e, g) and crossedBy(g, e);
}

/// KLayout's `div_exact`: `a·b/d` rounded to nearest, halves toward zero.
fn divExact(a: i128, b: i128, d: i128) i128 {
    assert(b >= 0 and d > 0);
    return if (a < 0) -@divTrunc(-a * b + @divTrunc(d, 2), d) else @divTrunc(a * b + @divTrunc(d - 1, 2), d);
}

/// KLayout's `intersect_point` of `e` with `q`, or null.
fn intersectPoint(e: Seg, q: Seg) ?Point {
    if (e.a.eql(e.b)) return if (contains(q, e.a)) e.a else null;
    if (!boxTouches(e, q)) return null;
    if (ortho(e) and ortho(q)) return .{
        .x = @max(@min(e.a.x, e.b.x), @min(q.a.x, q.b.x)),
        .y = @max(@min(e.a.y, e.b.y), @min(q.a.y, q.b.y)),
    };
    if (!crossedBy(e, q)) return null;
    var res = true;
    var ends_on_edge = false;
    var vxa = vprod(q.b, e.a, q.a);
    if (vxa < 0) res = false else if (vxa == 0) ends_on_edge = true;
    const vb = vprod(q.b, e.b, q.a);
    var vxb = -vb;
    if (vb > 0) res = !res else if (vb == 0) ends_on_edge = true;
    if (ends_on_edge) {
        if (contains(e, q.a)) return q.a;
        if (contains(e, q.b)) return q.b;
        if (contains(q, e.a)) return e.a;
        if (contains(q, e.b)) return e.b;
        return null;
    }
    if (!res) return null;
    vxa = @intCast(@abs(vxa));
    vxb = @intCast(@abs(vxb));
    return .{
        .x = e.a.x + @as(Dbu, @intCast(divExact(e.b.x - e.a.x, vxa, vxa + vxb))),
        .y = e.a.y + @as(Dbu, @intCast(divExact(e.b.y - e.a.y, vxa, vxa + vxb))),
    };
}

/// KLayout's `g.cut_point(e)`: where the lines cross, rounded to the grid.
fn cutPoint(g: Seg, e: Seg) Point {
    const vps = @as(i128, e.b.x - e.a.x) * (g.b.y - g.a.y) - @as(i128, e.b.y - e.a.y) * (g.b.x - g.a.x);
    assert(vps != 0);
    const t = f(vprod(e.a, g.b, g.a)) / f(vps);
    return .{ .x = e.a.x - rounded(f(e.b.x - e.a.x) * t), .y = e.a.y - rounded(f(e.b.y - e.a.y) * t) };
}

/// KLayout's `include_zero_flag` for zero distance when touching.
fn includeZero(e: Seg, g: Seg) bool {
    const s1 = sideOf(e, g.a);
    const s2 = sideOf(e, g.b);
    if (s1 == 0 and s2 == 0) return intersect(e, g);
    if ((s1 == 0 or s2 == 0) and !e.a.eql(g.b) and !e.b.eql(g.a)) return intersect(e, g);
    return false;
}

/// KLayout's `euclidian_near_part_of_edge`: the part of `other` on the
/// inside (right) of `e` and closer than `d` to it, or null.
fn nearPart(d: Dbu, e: Seg, other: Seg) ?Seg {
    var g = other;
    const thr: i2 = if (includeZero(e, g)) 0 else -1;
    const s1 = sideOf(e, g.a);
    const s2 = sideOf(e, g.b);
    if (s1 > thr and s2 > thr) return null;
    if (s2 > thr) g = .{ .a = g.a, .b = cutPoint(g, e) } else if (s1 > thr) g = .{ .a = cutPoint(g, e), .b = g.b };
    const dd = f(d) * f(d);
    if (g.a.eql(g.b)) {
        if (sideOf(e, g.a) > thr) return null;
        const a = sqLength(e);
        const b = f(@as(i128, e.a.x - g.a.x) * (e.b.x - e.a.x) + @as(i128, e.a.y - g.a.y) * (e.b.y - e.a.y)) / a;
        const c = (sqDistance(g.a, e.a) - dd) / a;
        const s = b * b - c;
        if (s < -epsilon) return null;
        return if (cmax(0.0, -b - @sqrt(s)) <= cmin(1.0, -b + @sqrt(s))) g else null;
    }
    var l1: f64 = std.math.floatMax(f64);
    var l2: f64 = -std.math.floatMax(f64);
    const ex = f(e.b.x - e.a.x);
    const ey = f(e.b.y - e.a.y);
    const gx = f(g.b.x - g.a.x);
    const gy = f(g.b.y - g.a.y);
    if (vprod(e.b, .{ .x = e.a.x + g.b.x - g.a.x, .y = e.a.y + g.b.y - g.a.y }, e.a) == 0) {
        // Parallel: KLayout compares the rounded distance of `g`'s start.
        if (@abs(f(rounded(f(vprod(e.b, g.a, e.a)) / length(e)))) >= f(d)) return null;
    } else {
        const ef = 1.0 / length(e);
        const nx = ef * ey;
        const ny = -ef * ex;
        const e1x = f(e.a.x) + nx * f(d);
        const e1y = f(e.a.y) + ny * f(d);
        const det = gx * ey - gy * ex;
        var lp1 = ((e1x - f(g.a.x)) * ey - (e1y - f(g.a.y)) * ex) / det;
        var lp2 = (f(e.a.x - g.a.x) * ey - f(e.a.y - g.a.y) * ex) / det;
        if (lp1 > lp2) std.mem.swap(f64, &lp1, &lp2);
        if (sprodSign(e, g) == 0) {
            if (@as(i4, sideOf(g, e.a)) * sideOf(g, e.b) <= 0) {
                l1 = lp1;
                l2 = lp2;
            }
        } else {
            const det2 = gx * ny - gy * nx;
            var lt1 = (f(e.a.x - g.a.x) * ny - f(e.a.y - g.a.y) * nx) / det2;
            var lt2 = (f(e.b.x - g.a.x) * ny - f(e.b.y - g.a.y) * nx) / det2;
            if (lt1 > lt2) std.mem.swap(f64, &lt1, &lt2);
            const ll1 = cmax(lp1, lt1);
            const ll2 = cmin(lp2, lt2);
            if (ll1 <= ll2) {
                l1 = ll1;
                l2 = ll2;
            }
        }
    }
    for ([2]Point{ e.a, e.b }) |o| {
        const a = sqLength(g);
        const b = f(@as(i128, g.a.x - o.x) * (g.b.x - g.a.x) + @as(i128, g.a.y - o.y) * (g.b.y - g.a.y)) / a;
        const c = (sqDistance(g.a, o) - dd) / a;
        const s = b * b - c;
        if (s >= -epsilon) {
            l1 = cmin(l1, -b - @sqrt(s));
            l2 = cmax(l2, -b + @sqrt(s));
        }
    }
    l1 = cmax(0.0, l1);
    l2 = cmin(1.0, l2);
    if (l1 > l2 - epsilon) return null;
    return .{
        .a = .{ .x = g.a.x + rounded(gx * l1), .y = g.a.y + rounded(gy * l1) },
        .b = .{ .x = g.a.x + rounded(gx * l2), .y = g.a.y + rounded(gy * l2) },
    };
}

/// KLayout's `EdgePair::normalize`: the two edges run opposite ways and
/// close a loop clockwise.
fn normalized(pair: [2]Seg) [2]Seg {
    var first = pair[0];
    var second = pair[1];
    var a1 = cross2(sub(first.b, second.b), sub(first.a, second.a));
    var a2 = cross2(sub(first.a, second.b), sub(first.b, second.a));
    if (@abs(a2) > @abs(a1)) {
        first = reversed(first);
        std.mem.swap(i128, &a1, &a2);
    }
    if (a1 < 0) {
        first = reversed(first);
        second = reversed(second);
    } else if (a1 == 0) {
        if (sprodSign(first, second) > 0) first = reversed(first);
        if (sideOf(first, second.a) > 0 or sideOf(second, first.a) > 0) {
            first = reversed(first);
            second = reversed(second);
        }
    }
    return .{ first, second };
}

fn sub(a: Point, b: Point) [2]i128 {
    return .{ a.x - b.x, a.y - b.y };
}

fn cross2(p: [2]i128, q: [2]i128) i128 {
    return p[0] * q[1] - p[1] * q[0];
}

// ---- tests ----

fn seg(ax: Dbu, ay: Dbu, bx: Dbu, by: Dbu) Seg {
    return .{ .a = .{ .x = ax, .y = ay }, .b = .{ .x = bx, .y = by } };
}

test "insidePair: KLayout's parts on a parallel pair and a 45-degree pair" {
    // Oracle: KLayout 0.30 `Edges#enclosed_check(other, d, false,
    // Euclidian, 90, nil, nil)` run by hand on each pair, its edges in
    // KLayout's direction (ours reversed).
    // A box (0,-20)-(100,10) inside a box reaching y=30, d=30.
    const p = insidePair(seg(100, 10, 0, 10), seg(150, 30, -50, 30), 30).?;
    try std.testing.expectEqual(seg(0, 10, 100, 10), p.inner);
    try std.testing.expectEqual(seg(-22, 30, 122, 30), p.outer);
    // At d=20 the gap of 20 is not under it.
    try std.testing.expectEqual(@as(?Pair, null), insidePair(seg(100, 10, 0, 10), seg(150, 30, -50, 30), 20));
    // An outer edge running the other way pairs nothing.
    try std.testing.expectEqual(@as(?Pair, null), insidePair(seg(100, 10, 0, 10), seg(-50, 0, 150, 0), 30));
    // Two 45-degree edges 12√2 ≈ 16.97 apart: KLayout rounds that to 17,
    // under 18 and not under 17.
    const q = insidePair(seg(10, 0, 0, 10), seg(34, 0, 0, 34), 18).?;
    try std.testing.expectEqual(seg(0, 10, 10, 0), q.inner);
    try std.testing.expectEqual(seg(8, 26, 26, 8), q.outer);
    try std.testing.expectEqual(@as(?Pair, null), insidePair(seg(10, 0, 0, 10), seg(34, 0, 0, 34), 17));
}

test "shields: an edge across the whole gap shields, one across half does not" {
    // Oracle: KLayout 0.30 `Region#enclosed_check` and `#enclosing_check`
    // (d=30, euclidian, shielded and transparent) by hand: the inner box
    // (0,-20)-(100,10), the outer box (-50,-50)-(150,30) less a slot from
    // y=18 to 19. A slot across the box drops the pair with the top edge
    // (shielded by the slot's upper edge); a slot to x=50 keeps it.
    const p = insidePair(seg(100, 10, 0, 10), seg(150, 30, -50, 30), 30).?;
    try std.testing.expect(shields(p, .inner, seg(-50, 19, 150, 19)));
    try std.testing.expect(shields(p, .outer, seg(-50, 19, 150, 19)));
    try std.testing.expect(!shields(p, .inner, seg(-50, 19, 50, 19)));
    try std.testing.expect(!shields(p, .outer, seg(-50, 19, 50, 19)));
    // The slot's end, x=50 from y=18 to 19, lies in the gap and crosses
    // neither joining edge.
    try std.testing.expect(!shields(p, .inner, seg(50, 18, 50, 19)));
}
