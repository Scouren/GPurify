//! Exact overlap of two simple polygons on one integer grid: whether their
//! interiors meet, and twice the area they share. In: two rings, vertices
//! within ±`max_abs`, either winding, each enclosing some area. Out: a yes
//! or no, or the doubled shared area as its floor and whether a fraction
//! lies above it. Nothing is rounded: a crossing is a parameter carried as
//! numerator and denominator, and the area sums in a big integer, so two
//! bumps that only touch never share area and two that overlap by one unit
//! always do (catalog LVS-073, gap report L10).
//!
//! Cites the boundary of a regularised intersection: the pieces of each
//! ring's edges strictly inside the other, plus the shared edges both run
//! the same way (counted once); its area by the shoelace formula, where a
//! piece of the edge `a + t·d` from `t0` to `t1` adds `(t1 - t0)·(a × d)`.
//!
//! Contents:
//! - `pub const max_abs: i64`, `pub const Ring = struct { xs, ys }`, `pub const TwiceArea = struct { floor, inexact }`
//! - `pub fn shareArea(scratch: Allocator, p: Ring, q: Ring) Allocator.Error!bool`
//! - `pub fn twiceSharedArea(scratch: Allocator, p: Ring, q: Ring) Allocator.Error!TwiceArea`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Managed = std.math.big.int.Managed;

/// The largest coordinate magnitude a ring may hold: `2^40`, the layout
/// domain, so an edge spans at most `2^41` and every product below fits
/// its integer type.
pub const max_abs: i64 = 1 << 40;

/// One ring, borrowed: vertex `i` is `(xs[i], ys[i])`, the last joined to
/// the first.
pub const Ring = struct { xs: []const i64, ys: []const i64 };

/// Twice an area that may be a fraction of a square unit: its floor, and
/// whether the true value lies above it. Under a whole bound `B`, the true
/// value is below `B` exactly when `floor < B`.
pub const TwiceArea = struct { floor: i128, inexact: bool };

/// A parameter `n / m` along an edge, `m > 0`. A cut lies in `[0, 1]`; a
/// collinear edge's ends may lie outside.
const Param = struct { n: i128, m: i128 };

/// A piece of one ring's edge `a + t·d` from `t0` to `t1` that bounds the
/// shared region.
const Piece = struct { a: [2]i64, d: [2]i64, t0: Param, t1: Param };

/// A stretch of an edge's line that an edge of the other ring runs along:
/// from `lo` to `hi`, the same way when `same`.
const Cover = struct { lo: Param, hi: Param, same: bool };

/// Which ring an edge belongs to: a shared edge run the same way is
/// counted from `p` only.
const Side = enum(u8) { p, q };

/// Integers wide enough for the middle of a piece and a side test on it.
const Wide = i320;

/// Whether the interiors of `p` and `q` meet: some piece of one boundary
/// lies inside the other, or they share an edge run the same way. Touching
/// at an edge or a corner is no overlap. Asserts each ring has three or
/// more vertices, every coordinate within ±`max_abs`, and some area; a
/// ring must not cross itself (not checked). `O(|p|·|q|·log)`, scratch
/// freed before return.
pub fn shareArea(scratch: Allocator, p: Ring, q: Ring) Allocator.Error!bool {
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(scratch);
    try piecesInto(scratch, p, q, &pieces);
    for (pieces.items) |pc| assert(less(pc.t0, pc.t1));
    return pieces.items.len != 0;
}

/// Twice the area `p` and `q` share, exactly. Asserts what `shareArea`
/// asserts. Its floor is above 0 exactly when `shareArea` holds.
pub fn twiceSharedArea(scratch: Allocator, p: Ring, q: Ring) Allocator.Error!TwiceArea {
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(scratch);
    try piecesInto(scratch, p, q, &pieces);
    var num = try Managed.initSet(scratch, 0);
    defer num.deinit();
    var den = try Managed.initSet(scratch, 1);
    defer den.deinit();
    var part = try Managed.init(scratch);
    defer part.deinit();
    var scale = try Managed.init(scratch);
    defer scale.deinit();
    var sum = try Managed.init(scratch);
    defer sum.deinit();
    // Each piece adds `(a × d)·(n1 m0 - n0 m1) / (m0 m1)`: at most 2^82
    // times 2^167 over 2^166, each part within an i256.
    for (pieces.items) |pc| {
        const span = @as(i256, pc.t1.n) * pc.t0.m - @as(i256, pc.t0.n) * pc.t1.m;
        assert(span > 0);
        try part.set(@as(i256, cross(pc.a, pc.d)) * span);
        try scale.set(@as(i256, pc.t0.m) * pc.t1.m);
        // num/den + part/scale = (num·scale + part·den) / (den·scale)
        try sum.mul(&num, &scale);
        try num.mul(&part, &den);
        try num.add(&num, &sum);
        try sum.mul(&den, &scale);
        std.mem.swap(Managed, &den, &sum);
    }
    var floor = try Managed.init(scratch);
    defer floor.deinit();
    var rest = try Managed.init(scratch);
    defer rest.deinit();
    try floor.divFloor(&rest, &num, &den);
    const out: TwiceArea = .{ .floor = floor.toInt(i128) catch unreachable, .inexact = !rest.eqlZero() };
    // A shared area is never negative, and is zero exactly without pieces.
    assert(out.floor >= 0);
    assert((pieces.items.len == 0) == (out.floor == 0 and !out.inexact));
    return out;
}

// ---- private ----

/// The pieces of `p`'s edges and of `q`'s that bound the shared region,
/// each ring walked counter-clockwise.
fn piecesInto(scratch: Allocator, p: Ring, q: Ring, out: *std.ArrayList(Piece)) Allocator.Error!void {
    const cw_p = clockwise(p);
    const cw_q = clockwise(q);
    try edgePiecesInto(scratch, p, cw_p, q, cw_q, .p, out);
    try edgePiecesInto(scratch, q, cw_q, p, cw_p, .q, out);
}

/// Whether a ring winds clockwise. Asserts the ring's shape: three or more
/// vertices, in range, and some area.
fn clockwise(r: Ring) bool {
    assert(r.xs.len == r.ys.len);
    assert(r.xs.len >= 3);
    var twice: i128 = 0;
    for (r.xs, r.ys, 0..) |x, y, i| {
        assert(@abs(x) <= max_abs);
        assert(@abs(y) <= max_abs);
        const j = (i + 1) % r.xs.len;
        twice += @as(i128, x) * r.ys[j] - @as(i128, r.xs[j]) * y;
    }
    assert(twice != 0);
    return twice < 0;
}

/// Vertex `k` of `r` walked counter-clockwise.
fn vertex(r: Ring, reversed: bool, k: usize) [2]i64 {
    const n = r.xs.len;
    const i = if (reversed) n - 1 - (k % n) else k % n;
    return .{ r.xs[i], r.ys[i] };
}

/// Cuts each edge of `own` where `other`'s edges meet it, and appends each
/// piece between two cuts that bounds the shared region: inside `other`,
/// or along an edge of `other` run the same way when `side` is `.p`.
fn edgePiecesInto(scratch: Allocator, own: Ring, own_cw: bool, other: Ring, other_cw: bool, side: Side, out: *std.ArrayList(Piece)) Allocator.Error!void {
    var cuts: std.ArrayList(Param) = .empty;
    defer cuts.deinit(scratch);
    var covers: std.ArrayList(Cover) = .empty;
    defer covers.deinit(scratch);
    for (0..own.xs.len) |k| {
        const a = vertex(own, own_cw, k);
        const b = vertex(own, own_cw, k + 1);
        const d: [2]i64 = .{ b[0] - a[0], b[1] - a[1] };
        if (d[0] == 0 and d[1] == 0) continue;
        cuts.clearRetainingCapacity();
        covers.clearRetainingCapacity();
        try cuts.appendSlice(scratch, &.{ .{ .n = 0, .m = 1 }, .{ .n = 1, .m = 1 } });
        for (0..other.xs.len) |j| {
            const c = vertex(other, other_cw, j);
            const e = vertex(other, other_cw, j + 1);
            const g: [2]i64 = .{ e[0] - c[0], e[1] - c[1] };
            if (g[0] == 0 and g[1] == 0) continue;
            const w: [2]i64 = .{ c[0] - a[0], c[1] - a[1] };
            var den = cross(d, g);
            if (den != 0) {
                // a + t·d = c + u·g: t = (w × g) / (d × g), u = (w × d) / (d × g).
                var tn = cross(w, g);
                var un = cross(w, d);
                if (den < 0) {
                    den = -den;
                    tn = -tn;
                    un = -un;
                }
                if (0 < tn and tn < den and 0 <= un and un <= den) try cuts.append(scratch, .{ .n = tn, .m = den });
            } else if (cross(d, w) == 0) {
                // Collinear: `other`'s edge runs along this one's line.
                const dd = dot(d, d);
                const tc: Param = .{ .n = dot(w, d), .m = dd };
                const te: Param = .{ .n = dot(.{ e[0] - a[0], e[1] - a[1] }, d), .m = dd };
                for ([2]Param{ tc, te }) |t| if (0 < t.n and t.n < dd) try cuts.append(scratch, t);
                const lo, const hi = if (less(tc, te)) .{ tc, te } else .{ te, tc };
                try covers.append(scratch, .{ .lo = lo, .hi = hi, .same = dot(d, g) > 0 });
            }
        }
        std.mem.sort(Param, cuts.items, {}, lessThan);
        var t0 = cuts.items[0];
        for (cuts.items[1..]) |t1| {
            if (!less(t0, t1)) continue; // the same cut twice
            defer t0 = t1;
            const along = for (covers.items) |cv| (if (!less(t0, cv.lo) and !less(cv.hi, t1)) break cv) else null;
            const keep = if (along) |cv| cv.same and side == .p else inside(other, a, d, t0, t1);
            if (keep) try out.append(scratch, .{ .a = a, .d = d, .t0 = t0, .t1 = t1 });
        }
    }
}

/// Whether the middle of `a + t·d` between `t0` and `t1` lies inside `r`,
/// by its winding number. The middle is the rational point `(X, Y) / D`;
/// it is on no edge of `r` (every crossing is a cut and every collinear
/// stretch a cover), so the side tests never see zero on a straddling edge.
fn inside(r: Ring, a: [2]i64, d: [2]i64, t0: Param, t1: Param) bool {
    // τ = (n0 m1 + n1 m0) / (2 m0 m1): both below 2^168.
    const tn = @as(Wide, t0.n) * t1.m + @as(Wide, t1.n) * t0.m;
    const td = 2 * @as(Wide, t0.m) * t1.m;
    const x = @as(Wide, a[0]) * td + tn * d[0];
    const y = @as(Wide, a[1]) * td + tn * d[1];
    var winding: i64 = 0;
    for (0..r.xs.len) |j| {
        const k = (j + 1) % r.xs.len;
        const uy = @as(Wide, r.ys[j]) * td;
        const vy = @as(Wide, r.ys[k]) * td;
        // (v - u) × (P - u), scaled by D: at most 2^41 · 2^211 · 2.
        const side = @as(Wide, r.xs[k] - r.xs[j]) * (y - uy) - @as(Wide, r.ys[k] - r.ys[j]) * (x - @as(Wide, r.xs[j]) * td);
        if (uy <= y) {
            if (vy > y and side > 0) winding += 1;
        } else if (vy <= y and side < 0) winding -= 1;
    }
    return winding != 0;
}

fn cross(u: [2]i64, v: [2]i64) i128 {
    return @as(i128, u[0]) * v[1] - @as(i128, u[1]) * v[0];
}

fn dot(u: [2]i64, v: [2]i64) i128 {
    return @as(i128, u[0]) * v[0] + @as(i128, u[1]) * v[1];
}

/// `a < b` exactly: `m > 0` on both, products below 2^167.
fn less(a: Param, b: Param) bool {
    return @as(i256, a.n) * b.m < @as(i256, b.n) * a.m;
}

fn lessThan(_: void, a: Param, b: Param) bool {
    return less(a, b);
}

// ---- tests ----

test "squares that overlap, touch or sit apart" {
    // Oracle: hand-worked areas of axis squares: [0,10]² and [5,15]² share
    // a 5 x 5 square (twice: 50); shifted to touch along x = 10 or only at
    // the corner (10, 10) they share nothing; overlapping by one unit they
    // share 1 x 10 (twice: 20); one inside the other shares the smaller;
    // equal squares share all of it.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const base = try square(a, 0, 0, 10);
    const cases = [_]struct { Ring, i128 }{
        .{ try square(a, 5, 5, 10), 50 },
        .{ try square(a, 10, 0, 10), 0 },
        .{ try square(a, 10, 10, 10), 0 },
        .{ try square(a, 9, 0, 10), 20 },
        .{ try square(a, 2, 3, 4), 32 },
        .{ try square(a, 0, 0, 10), 200 },
        .{ try square(a, -30, 0, 10), 0 },
    };
    for (cases) |c| {
        try expectArea(a, base, c[0], c[1], false);
        try expectArea(a, c[0], base, c[1], false);
    }
}

test "a diamond and a square share fractions of a unit" {
    // Oracle: hand-worked. The diamond |x| + |y| <= 1 meets [0, 1]² in the
    // triangle (0,0) (1,0) (0,1): area 1/2, twice 1. The diamond
    // |x| + |y| <= 2 meets [0, 3] x [0, 1] under y = 2 - x: the integral of
    // 2 - y over y in [0, 1] is 3/2, twice 3. The line x + y = 3 halves
    // [1, 2]², and the diamond |x| + |y| <= 3 keeps the lower half: twice
    // 1. The thin triangle (0,0) (3,0) (3,1) keeps the part of [0, 1]² under
    // y = x/3: area 1/6, twice 1/3 (floor 0, inexact). A diamond whose
    // corner touches the middle of a square's edge shares nothing.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try expectArea(a, try ring(a, &.{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } }), try square(a, 0, 0, 1), 1, false);
    try expectArea(a, try ring(a, &.{ .{ 2, 0 }, .{ 0, 2 }, .{ -2, 0 }, .{ 0, -2 } }), try rect(a, 0, 0, 3, 1), 3, false);
    try expectArea(a, try ring(a, &.{ .{ 3, 0 }, .{ 0, 3 }, .{ -3, 0 }, .{ 0, -3 } }), try square(a, 1, 1, 1), 1, false);
    try expectArea(a, try ring(a, &.{ .{ 0, 0 }, .{ 3, 0 }, .{ 3, 1 } }), try square(a, 0, 0, 1), 0, true);
    try expectArea(a, try ring(a, &.{ .{ 5, 10 }, .{ 7, 12 }, .{ 5, 14 }, .{ 3, 12 } }), try square(a, 0, 0, 10), 0, false);
}

test "an L meets a square as its two rectangles do" {
    // Oracle: additivity. An L made of the rectangles [0,4] x [0,1] and
    // [0,1] x [1,4] shares with any square what the two rectangles share
    // together (worked from the boxes, never from rings), on a sweep of
    // squares across it; a square in the L's notch shares nothing.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const l = try ring(a, &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 1 }, .{ 1, 1 }, .{ 1, 4 }, .{ 0, 4 } });
    var y: i64 = -2;
    while (y <= 4) : (y += 1) {
        var x: i64 = -2;
        while (x <= 4) : (x += 1) {
            const s = try square(a, x, y, 2);
            const want = 2 * (boxArea(x, y, 2, .{ 0, 0, 4, 1 }) + boxArea(x, y, 2, .{ 0, 1, 1, 4 }));
            try expectArea(a, l, s, want, false);
            try expectArea(a, s, l, want, false);
        }
    }
    try expectArea(a, l, try square(a, 2, 2, 2), 0, false);
}

test "convex polygons agree with clipping in rationals" {
    // Oracle: a reference by another method: Sutherland-Hodgman clipping of
    // one convex polygon by the other's half-planes in exact rationals,
    // then the shoelace formula, on random convex hulls of points on a
    // small grid; and symmetry: p with q equals q with p, and a ring walked
    // the other way gives the same answer.
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var prng: std.Random.DefaultPrng = .init(0x3d0c0);
    const random = prng.random();
    var cases: usize = 0;
    var bonded: usize = 0;
    while (cases < 3000) {
        var hp: [8][2]i64 = undefined;
        var hq: [8][2]i64 = undefined;
        const p = hull(random, &hp) orelse continue;
        const q = hull(random, &hq) orelse continue;
        // Moved by up to 5 either way, so that many pairs meet nowhere.
        const dx = random.intRangeAtMost(i64, -5, 5);
        const dy = random.intRangeAtMost(i64, -5, 5);
        for (hq[0..q.len]) |*v| v.* = .{ v[0] + dx, v[1] + dy };
        cases += 1;
        const want = clipTwiceArea(p, q);
        const rp = try ring(a, p);
        const rq = try ring(a, q);
        const got = try twiceSharedArea(a, rp, rq);
        try std.testing.expectEqual(@divFloor(want.n, want.d), got.floor);
        try std.testing.expectEqual(@mod(want.n, want.d) != 0, got.inexact);
        try std.testing.expectEqual(want.n > 0, try shareArea(a, rp, rq));
        try std.testing.expectEqual(got, try twiceSharedArea(a, rq, rp));
        const back = try a.alloc([2]i64, p.len);
        for (p, 0..) |v, i| back[p.len - 1 - i] = v;
        try std.testing.expectEqual(got, try twiceSharedArea(a, rq, try ring(a, back)));
        bonded += @intFromBool(want.n > 0);
    }
    // Both outcomes are well represented.
    errdefer std.debug.print("{d} of {d} pairs share area\n", .{ bonded, cases });
    try std.testing.expect(bonded > 300 and bonded < 2700);
}

/// Checks `twiceSharedArea` and `shareArea` against a hand-worked value.
fn expectArea(a: Allocator, p: Ring, q: Ring, floor: i128, inexact: bool) !void {
    const got = try twiceSharedArea(a, p, q);
    errdefer std.debug.print("p {any} {any}, q {any} {any}: got {any}\n", .{ p.xs, p.ys, q.xs, q.ys, got });
    try std.testing.expectEqual(TwiceArea{ .floor = floor, .inexact = inexact }, got);
    try std.testing.expectEqual(floor > 0 or inexact, try shareArea(a, p, q));
}

fn ring(a: Allocator, points: []const [2]i64) !Ring {
    const xs = try a.alloc(i64, points.len);
    const ys = try a.alloc(i64, points.len);
    for (points, xs, ys) |pt, *x, *y| {
        x.* = pt[0];
        y.* = pt[1];
    }
    return .{ .xs = xs, .ys = ys };
}

fn rect(a: Allocator, xlo: i64, ylo: i64, xhi: i64, yhi: i64) !Ring {
    return ring(a, &.{ .{ xlo, ylo }, .{ xhi, ylo }, .{ xhi, yhi }, .{ xlo, yhi } });
}

fn square(a: Allocator, x: i64, y: i64, side: i64) !Ring {
    return rect(a, x, y, x + side, y + side);
}

/// The area the square at `(x, y)` of side `side` shares with a box.
fn boxArea(x: i64, y: i64, side: i64, box: [4]i64) i128 {
    const w = @max(0, @min(x + side, box[2]) - @max(x, box[0]));
    const h = @max(0, @min(y + side, box[3]) - @max(y, box[1]));
    return w * h;
}

/// A counter-clockwise convex hull of up to eight random points in
/// [0, 6]², or null when it has no area.
fn hull(random: std.Random, buf: *[8][2]i64) ?[]const [2]i64 {
    var pts: [8][2]i64 = undefined;
    const n = random.intRangeAtMost(usize, 3, 8);
    for (pts[0..n]) |*pt| pt.* = .{ random.intRangeAtMost(i64, 0, 6), random.intRangeAtMost(i64, 0, 6) };
    std.mem.sort([2]i64, pts[0..n], {}, struct {
        fn f(_: void, u: [2]i64, v: [2]i64) bool {
            return u[0] < v[0] or (u[0] == v[0] and u[1] < v[1]);
        }
    }.f);
    // Andrew's monotone chain, dropping collinear points.
    var h: [17][2]i64 = undefined;
    var k: usize = 0;
    for (0..2) |pass| {
        const start = k;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const pt = if (pass == 0) pts[i] else pts[n - 1 - i];
            while (k >= start + 2 and cross(.{ h[k - 1][0] - h[k - 2][0], h[k - 1][1] - h[k - 2][1] }, .{ pt[0] - h[k - 2][0], pt[1] - h[k - 2][1] }) <= 0) k -= 1;
            h[k] = pt;
            k += 1;
        }
        k -= 1;
    }
    if (k < 3) return null;
    @memcpy(buf[0..k], h[0..k]);
    return buf[0..k];
}

/// A fraction `n / d`, `d > 0`, kept in lowest terms.
const Q = struct {
    n: i128,
    d: i128,
    fn of(n: i128, d: i128) Q {
        const s: i128 = if (d < 0) -1 else 1;
        const g: i128 = @intCast(std.math.gcd(@abs(n), @abs(d)));
        return .{ .n = @divExact(s * n, if (g == 0) 1 else g), .d = @divExact(s * d, if (g == 0) 1 else g) };
    }
    fn add(a: Q, b: Q) Q {
        return of(a.n * b.d + b.n * a.d, a.d * b.d);
    }
    fn sub(a: Q, b: Q) Q {
        return of(a.n * b.d - b.n * a.d, a.d * b.d);
    }
    fn mul(a: Q, b: Q) Q {
        return of(a.n * b.n, a.d * b.d);
    }
    fn div(a: Q, b: Q) Q {
        return of(a.n * b.d, a.d * b.n);
    }
};

/// Twice the area of convex `p` clipped by convex `q` (both
/// counter-clockwise), by Sutherland-Hodgman in rationals.
fn clipTwiceArea(p: []const [2]i64, q: []const [2]i64) Q {
    var poly: [64][2]Q = undefined;
    var len: usize = p.len;
    for (p, 0..) |pt, i| poly[i] = .{ Q.of(pt[0], 1), Q.of(pt[1], 1) };
    for (q, 0..) |c, j| {
        const e = q[(j + 1) % q.len];
        // Inside the half-plane left of c -> e: (e - c) × (pt - c) >= 0.
        const side = struct {
            fn f(c_: [2]i64, e_: [2]i64, pt: [2]Q) Q {
                const gx = Q.of(e_[0] - c_[0], 1);
                const gy = Q.of(e_[1] - c_[1], 1);
                return gx.mul(pt[1].sub(Q.of(c_[1], 1))).sub(gy.mul(pt[0].sub(Q.of(c_[0], 1))));
            }
        }.f;
        var next: [64][2]Q = undefined;
        var m: usize = 0;
        for (0..len) |i| {
            const s = poly[i];
            const t = poly[(i + 1) % len];
            const fs = side(c, e, s);
            const ft = side(c, e, t);
            if (fs.n >= 0) {
                next[m] = s;
                m += 1;
            }
            if ((fs.n > 0 and ft.n < 0) or (fs.n < 0 and ft.n > 0)) {
                const k = fs.div(fs.sub(ft));
                next[m] = .{ s[0].add(k.mul(t[0].sub(s[0]))), s[1].add(k.mul(t[1].sub(s[1]))) };
                m += 1;
            }
        }
        poly = next;
        len = m;
        if (len == 0) return Q.of(0, 1);
    }
    var twice = Q.of(0, 1);
    for (0..len) |i| {
        const s = poly[i];
        const t = poly[(i + 1) % len];
        twice = twice.add(s[0].mul(t[1]).sub(t[0].mul(s[1])));
    }
    return twice;
}
