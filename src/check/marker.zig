//! The edge pair a distance was measured across (catalog F02). In: the
//! rings of one polygon or of two, and which pairs of their edges count.
//! Out: the qualifying pair of edges nearest each other, as KLayout's edge
//! pair draws it: two directed edges, each clipped to the stretch it faces
//! the other over when the two are parallel and overlap. Cites: KLayout's
//! `EdgePair` (the output of its `width`, `space` and `enclosing` checks).
//!
//! A kind keeps the pair only when its distance is the one the kind
//! measured (`Found.d2`), so a marker never draws a gap the report does not
//! state. Rings are the store's: material lies left of every directed edge
//! (outers counter-clockwise, holes clockwise).
//!
//! Contents:
//! - `pub const Want = enum { nearest, facing, width, notch }`
//! - `pub const Found = struct { d2: DbuArea, points: [4]Point }`
//! - `pub fn edgePair(a: []const Ring, b: []const Ring, want: Want) ?Found`
//! - `pub fn ringInto(gpa: Allocator, ring: Ring, out: *std.ArrayList(Point)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const DbuArea = geom.DbuArea;
const Point = geom.Point;
const Seg = geom.Seg;
const Ring = geom.ops.Ring;
const ops = geom.ops;

/// Which pairs of edges count.
pub const Want = enum {
    /// Every pair, an edge of `a` with one of `b`: two shapes' Euclidean
    /// spacing or enclosure, corners included.
    nearest,
    /// Parallel axis edges overlapping in projection by a positive length,
    /// apart by a positive distance: a projection gap.
    facing,
    /// Facing edges of one polygon with its material between them.
    width,
    /// Facing edges of one polygon with empty space between them.
    notch,
};

/// The nearest qualifying pair: its squared distance, and its edges as
/// points 0 to 1 (from `a`) and 2 to 3 (from `b`).
pub const Found = struct { d2: DbuArea, points: [4]Point };

/// Two parallel axis edges overlapping by `run > 0` and apart: each
/// clipped to the overlap, its direction kept; `left` when `f` lies on
/// `e`'s left, its material side.
const Facing = struct { points: [4]Point, run: i64, left: bool };

/// The qualifying pair of an edge of `a` and an edge of `b` nearest each
/// other, null when no pair qualifies. Among equally near pairs, facing
/// pairs with the longest overlap win, then ring order: the choice depends
/// only on the rings. An edge is never paired with itself. `O(|a| |b|)`
/// in edges, so only a finding pays it.
pub fn edgePair(a: []const Ring, b: []const Ring, want: Want) ?Found {
    var best: ?Found = null;
    var best_run: i64 = -1;
    for (a) |ra| for (0..ra.xs.len) |i| {
        const e = ops.ringEdge(ra.xs, ra.ys, i);
        for (b) |rb| for (0..rb.xs.len) |j| {
            const f = ops.ringEdge(rb.xs, rb.ys, j);
            if (e.a.eql(f.a) and e.b.eql(f.b)) continue;
            const face = facingOf(e, f);
            const fits = switch (want) {
                .nearest => true,
                .facing => face != null,
                .width => if (face) |fc| fc.left else false,
                .notch => if (face) |fc| !fc.left else false,
            };
            if (!fits) continue;
            const d2 = ops.segSegDist2(e, f);
            const run: i64 = if (face) |fc| fc.run else 0;
            if (best) |b_| {
                if (d2 > b_.d2) continue;
                if (d2 == b_.d2 and run <= best_run) continue;
            }
            best_run = run;
            best = .{ .d2 = d2, .points = if (face) |fc| fc.points else .{ e.a, e.b, f.a, f.b } };
        };
    };
    if (best) |found| assert(found.d2 >= 0);
    // Every pair but a nearest one faces its partner over a positive run.
    if (best != null and want != .nearest) assert(best_run > 0);
    return best;
}

/// `ring`'s vertices appended to `out` as points, in ring order.
pub fn ringInto(gpa: Allocator, ring: Ring, out: *std.ArrayList(Point)) Allocator.Error!void {
    assert(ring.xs.len == ring.ys.len);
    const before = out.items.len;
    try out.ensureUnusedCapacity(gpa, ring.xs.len);
    for (ring.xs, ring.ys) |x, y| out.appendAssumeCapacity(.{ .x = x, .y = y });
    assert(out.items.len == before + ring.xs.len);
}

// ---- private ----

fn facingOf(e: Seg, f: Seg) ?Facing {
    const e_vertical = e.a.x == e.b.x;
    const e_horizontal = e.a.y == e.b.y;
    if (e_vertical == e_horizontal) return null; // a point or a diagonal
    if (e_vertical != (f.a.x == f.b.x) or e_horizontal != (f.a.y == f.b.y)) return null;
    const side = ops.cross(e.a, e.b, f.a);
    if (side == 0) return null; // collinear: no gap to face across
    // Along the edges: x for horizontal ones, y for vertical ones.
    const ea, const eb, const fa, const fb = if (e_horizontal)
        .{ e.a.x, e.b.x, f.a.x, f.b.x }
    else
        .{ e.a.y, e.b.y, f.a.y, f.b.y };
    const lo = @max(@min(ea, eb), @min(fa, fb));
    const hi = @min(@max(ea, eb), @max(fa, fb));
    if (hi <= lo) return null;
    const ce = clip(e, e_horizontal, ea < eb, lo, hi);
    const cf = clip(f, e_horizontal, fa < fb, lo, hi);
    return .{ .points = .{ ce.a, ce.b, cf.a, cf.b }, .run = hi - lo, .left = side > 0 };
}

/// `s` cut to `[lo, hi]` along its axis, still pointing the way it did.
fn clip(s: Seg, horizontal: bool, ascending: bool, lo: i64, hi: i64) Seg {
    const from = if (ascending) lo else hi;
    const to = if (ascending) hi else lo;
    return if (horizontal)
        .{ .a = .{ .x = from, .y = s.a.y }, .b = .{ .x = to, .y = s.a.y } }
    else
        .{ .a = .{ .x = s.a.x, .y = from }, .b = .{ .x = s.a.x, .y = to } };
}

// ---- tests ----

test "a rectangle's width pair is its two long sides, its notch pair none" {
    // Oracle: hand-worked. A 100 x 300 box drawn counter-clockwise from
    // (0, 0): its narrowest material is between x = 0 and x = 100, the
    // right side running up and the left side running down; nothing faces
    // across empty space.
    const ring: Ring = .{ .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 300, 300 } };
    const found = edgePair(&.{ring}, &.{ring}, .width).?;
    try std.testing.expectEqual(@as(DbuArea, 100 * 100), found.d2);
    try std.testing.expectEqual([4]Point{ .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 300 }, .{ .x = 0, .y = 300 }, .{ .x = 0, .y = 0 } }, found.points);
    try std.testing.expectEqual(null, edgePair(&.{ring}, &.{ring}, .notch));
}

test "two boxes facing over part of a side pair on the overlap only" {
    // Oracle: hand-worked. A [0,100]x[0,100] and B [150,250]x[50,300]: A's
    // right side (x = 100) faces B's left side (x = 150) over y in [50,100],
    // 50 apart; corners are farther. Clipped, A's side runs up and B's down.
    const a: Ring = .{ .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 100, 100 } };
    const b: Ring = .{ .xs = &.{ 150, 250, 250, 150 }, .ys = &.{ 50, 50, 300, 300 } };
    const found = edgePair(&.{a}, &.{b}, .nearest).?;
    try std.testing.expectEqual(@as(DbuArea, 50 * 50), found.d2);
    try std.testing.expectEqual([4]Point{ .{ .x = 100, .y = 50 }, .{ .x = 100, .y = 100 }, .{ .x = 150, .y = 100 }, .{ .x = 150, .y = 50 } }, found.points);
}

test "diagonal neighbours pair at their nearest corners, and do not face" {
    // Oracle: hand-worked. B sits 30 right and 40 above A's corner
    // (100, 100): the gap is 50 (a 3-4-5 triangle), between edges meeting
    // at the two corners, and no sides overlap in projection.
    const a: Ring = .{ .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 100, 100 } };
    const b: Ring = .{ .xs = &.{ 130, 200, 200, 130 }, .ys = &.{ 140, 140, 200, 200 } };
    const found = edgePair(&.{a}, &.{b}, .nearest).?;
    try std.testing.expectEqual(@as(DbuArea, 2500), found.d2);
    try std.testing.expectEqual(@as(DbuArea, 2500), ops.segSegDist2(.{ .a = found.points[0], .b = found.points[1] }, .{ .a = found.points[2], .b = found.points[3] }));
    try std.testing.expectEqual(null, edgePair(&.{a}, &.{b}, .facing));
}

test "a U's notch pair is its inner sides, its width pair an arm" {
    // Oracle: hand-worked. A U 300 wide, arms 100 wide and 200 tall above a
    // 100-tall base: the slot between the arms is 100 wide (x in [100,200],
    // y in [100,300]); each arm is 100 wide, the base 100 tall.
    const u: Ring = .{ .xs = &.{ 0, 300, 300, 200, 200, 100, 100, 0 }, .ys = &.{ 0, 0, 300, 300, 100, 100, 300, 300 } };
    const notch = edgePair(&.{u}, &.{u}, .notch).?;
    try std.testing.expectEqual(@as(DbuArea, 100 * 100), notch.d2);
    // The slot's walls: x = 200 running down and x = 100 running up.
    try std.testing.expectEqual([4]Point{ .{ .x = 200, .y = 300 }, .{ .x = 200, .y = 100 }, .{ .x = 100, .y = 100 }, .{ .x = 100, .y = 300 } }, notch.points);
    const width = edgePair(&.{u}, &.{u}, .width).?;
    try std.testing.expectEqual(@as(DbuArea, 100 * 100), width.d2);
}
