//! The edge pair a distance was measured across (gap report F02). In: the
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
//! `edgePairNear` is the search the kinds run: given a reach no smaller
//! than the measured distance, it skips every pair of edges whose boxes are
//! farther apart than the reach on either axis (the Euclidean distance of
//! two segments is at least the gap between their projections on each
//! axis, so no skipped pair is that near), sweeping the boxes along the
//! axis on which fewer of them overlap. `edgePair`, every pair, is its
//! reference.
//!
//! Contents:
//! - `pub const Want = enum { nearest, facing, width, notch }`
//! - `pub const Found = struct { d2: DbuArea, points: [4]Point }`
//! - `pub const Search = struct`, `Search.deinit(s: *Search, gpa: Allocator) void`
//! - `pub fn edgePair(a: []const Ring, b: []const Ring, want: Want) ?Found`
//! - `pub fn edgePairNear(s: *Search, gpa: Allocator, a: []const Ring, b: []const Ring, want: Want, reach: Dbu) Allocator.Error!?Found`
//! - `pub fn ringInto(gpa: Allocator, ring: Ring, out: *std.ArrayList(Point)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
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

/// Tables `edgePairNear` refills per call, one row per edge of both
/// inputs (`a`'s first); the caller keeps one to reuse their memory.
pub const Search = struct {
    /// Each edge, and its place in its own input's ring order.
    seg: std.ArrayList(Seg) = .empty,
    index: std.ArrayList(u32) = .empty,
    /// Each edge's box, `a`'s grown by the reach: `box[axis]` is lo, hi.
    lo: [2]std.ArrayList(Dbu) = .{ .empty, .empty },
    hi: [2]std.ArrayList(Dbu) = .{ .empty, .empty },
    /// The rows by lo along the sweep axis; then sorted his for counting.
    order: std.ArrayList(u32) = .empty,
    sorted: std.ArrayList(Dbu) = .empty,
    /// Per input, the swept rows whose box may still overlap a later one.
    active: [2]std.ArrayList(u32) = .{ .empty, .empty },

    pub fn deinit(s: *Search, gpa: Allocator) void {
        s.seg.deinit(gpa);
        s.index.deinit(gpa);
        for (&s.lo, &s.hi, &s.active) |*lo, *hi, *active| {
            lo.deinit(gpa);
            hi.deinit(gpa);
            active.deinit(gpa);
        }
        s.order.deinit(gpa);
        s.sorted.deinit(gpa);
    }
};

/// Two parallel axis edges overlapping by `run > 0` and apart: each
/// clipped to the overlap, its direction kept; `left` when `f` lies on
/// `e`'s left, its material side.
const Facing = struct { points: [4]Point, run: i64, left: bool };

/// A qualifying pair: what the choice ranks it by, and what it draws.
const Cand = struct { d2: DbuArea, run: i64, points: [4]Point };

/// The qualifying pair of an edge of `a` and an edge of `b` nearest each
/// other, null when no pair qualifies. Among equally near pairs, facing
/// pairs with the longest overlap win, then ring order: the choice depends
/// only on the rings. An edge is never paired with itself. `O(|a| |b|)`
/// in edges: the reference `edgePairNear` is tested against.
pub fn edgePair(a: []const Ring, b: []const Ring, want: Want) ?Found {
    var best: ?Cand = null;
    for (a) |ra| for (0..ra.xs.len) |i| {
        const e = ops.ringEdge(ra.xs, ra.ys, i);
        for (b) |rb| for (0..rb.xs.len) |j| {
            const c = candidate(e, ops.ringEdge(rb.xs, rb.ys, j), want) orelse continue;
            if (best) |b_| {
                if (c.d2 > b_.d2) continue;
                if (c.d2 == b_.d2 and c.run <= b_.run) continue;
            }
            best = c;
        };
    };
    if (best) |found| assert(found.d2 >= 0);
    // Every pair but a nearest one faces its partner over a positive run.
    if (best != null and want != .nearest) assert(best.?.run > 0);
    return if (best) |c| .{ .d2 = c.d2, .points = c.points } else null;
}

/// `edgePair(a, b, want)` when that pair is at most `reach` apart, and
/// otherwise null: no pair farther than `reach` is examined. Each edge pair
/// whose boxes come within `reach` on both axes is examined once, so the
/// cost is a sort of the `|a| + |b|` edges plus those pairs, counted on the
/// cheaper sweep axis: linear for two combs facing across their gaps.
/// Asserts `reach` is not negative.
pub fn edgePairNear(s: *Search, gpa: Allocator, a: []const Ring, b: []const Ring, want: Want, reach: Dbu) Allocator.Error!?Found {
    assert(reach >= 0);
    const reach2 = @as(DbuArea, reach) * reach;
    inline for (.{ &s.seg, &s.index, &s.lo[0], &s.lo[1], &s.hi[0], &s.hi[1], &s.order, &s.active[0], &s.active[1] }) |list| list.clearRetainingCapacity();
    try fill(s, gpa, a, reach);
    const na: u32 = @intCast(s.seg.items.len);
    try fill(s, gpa, b, 0);
    const n: u32 = @intCast(s.seg.items.len);
    // Sweep along the axis with fewer overlapping box pairs.
    const axis: u1 = if (try overlaps(s, gpa, 1, na) < try overlaps(s, gpa, 0, na)) 1 else 0;
    try s.order.ensureTotalCapacity(gpa, n);
    for (0..n) |k| s.order.appendAssumeCapacity(@intCast(k));
    std.mem.sort(u32, s.order.items, s.lo[axis].items, byLo);
    const lo, const hi = .{ s.lo[axis].items, s.hi[axis].items };
    const lo_x, const hi_x = .{ s.lo[1 - axis].items, s.hi[1 - axis].items };
    var best: ?Cand = null;
    var best_at: [2]u32 = .{ 0, 0 };
    for (s.order.items) |k| {
        const mine: u1 = @intFromBool(k >= na);
        const other = &s.active[1 - mine];
        var kept: usize = 0;
        for (other.items) |t| {
            // Every later row starts at or past `lo[k]`.
            if (hi[t] < lo[k]) continue;
            other.items[kept] = t;
            kept += 1;
            if (hi_x[t] < lo_x[k] or hi_x[k] < lo_x[t]) continue;
            const ra, const rb = if (mine == 0) .{ k, t } else .{ t, k };
            const c = candidate(s.seg.items[ra], s.seg.items[rb], want) orelse continue;
            if (c.d2 > reach2) continue;
            const at: [2]u32 = .{ s.index.items[ra], s.index.items[rb] };
            if (best) |b_| if (!better(c, at, b_, best_at)) continue;
            best = c;
            best_at = at;
        }
        other.shrinkRetainingCapacity(kept);
        try s.active[mine].append(gpa, k);
    }
    if (best) |found| assert(found.d2 <= reach2);
    if (best != null and want != .nearest) assert(best.?.run > 0);
    return if (best) |c| .{ .d2 = c.d2, .points = c.points } else null;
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

/// The pair `e`, `f` if `want` counts it: never an edge with itself.
fn candidate(e: Seg, f: Seg, want: Want) ?Cand {
    if (e.a.eql(f.a) and e.b.eql(f.b)) return null;
    const face = facingOf(e, f);
    const fits = switch (want) {
        .nearest => true,
        .facing => face != null,
        .width => if (face) |fc| fc.left else false,
        .notch => if (face) |fc| !fc.left else false,
    };
    if (!fits) return null;
    const run: i64 = if (face) |fc| fc.run else 0;
    return .{ .d2 = ops.segSegDist2(e, f), .run = run, .points = if (face) |fc| fc.points else .{ e.a, e.b, f.a, f.b } };
}

/// `edgePair`'s order: nearer, then the longer run, then earlier in ring
/// order (`a`'s edge first, then `b`'s).
fn better(c: Cand, at: [2]u32, best: Cand, best_at: [2]u32) bool {
    assert(c.run >= 0);
    assert(best.run >= 0);
    if (c.d2 != best.d2) return c.d2 < best.d2;
    if (c.run != best.run) return c.run > best.run;
    if (at[0] != best_at[0]) return at[0] < best_at[0];
    return at[1] < best_at[1];
}

fn byLo(lo: []const Dbu, i: u32, j: u32) bool {
    return lo[i] < lo[j];
}

/// `rings`' edges appended to `s`, each box grown by `grow`.
fn fill(s: *Search, gpa: Allocator, rings: []const Ring, grow: Dbu) Allocator.Error!void {
    assert(grow >= 0);
    const before = s.seg.items.len;
    var index: u32 = 0;
    for (rings) |ring| for (0..ring.xs.len) |i| {
        const e = ops.ringEdge(ring.xs, ring.ys, i);
        try s.seg.append(gpa, e);
        try s.index.append(gpa, index);
        index += 1;
        try s.lo[0].append(gpa, @min(e.a.x, e.b.x) - grow);
        try s.hi[0].append(gpa, @max(e.a.x, e.b.x) + grow);
        try s.lo[1].append(gpa, @min(e.a.y, e.b.y) - grow);
        try s.hi[1].append(gpa, @max(e.a.y, e.b.y) + grow);
    };
    assert(s.seg.items.len == before + index);
}

/// How many (row of `a`, row of `b`) box pairs overlap along `axis`: all
/// pairs but those where one lies wholly before the other.
fn overlaps(s: *Search, gpa: Allocator, axis: u1, na: u32) Allocator.Error!u64 {
    const lo = s.lo[axis].items;
    const hi = s.hi[axis].items;
    assert(na <= lo.len);
    const nb = lo.len - na;
    var apart: u64 = 0;
    for ([2][2]usize{ .{ 0, na }, .{ na, lo.len } }, [2][2]usize{ .{ na, lo.len }, .{ 0, na } }) |mine, theirs| {
        s.sorted.clearRetainingCapacity();
        try s.sorted.appendSlice(gpa, hi[mine[0]..mine[1]]);
        std.mem.sort(Dbu, s.sorted.items, {}, std.sort.asc(Dbu));
        // A row of `theirs` lies wholly after every sorted hi below its lo.
        for (lo[theirs[0]..theirs[1]]) |l| apart += countBelow(s.sorted.items, l);
    }
    assert(apart <= @as(u64, na) * nb);
    return @as(u64, na) * nb - apart;
}

/// How many of the ascending `sorted` are below `value`.
fn countBelow(sorted: []const Dbu, value: Dbu) usize {
    var lo: usize = 0;
    var hi: usize = sorted.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (sorted[mid] < value) lo = mid + 1 else hi = mid;
    }
    assert(lo == sorted.len or sorted[lo] >= value);
    assert(lo == 0 or sorted[lo - 1] < value);
    return lo;
}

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

test "the bounded search finds the exhaustive pair, or none past its reach" {
    // Oracle: reference implementation. `edgePair`, every pair of edges,
    // on two interleaved combs of up to 40 teeth each (one up, one down;
    // the gaps drawn from a narrow range so ties are common), each case
    // also transposed: for every want and reach, `edgePairNear` returns
    // exactly `edgePair`'s pair when it is within the reach, else null.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(0x6d61726b);
    const random = prng.random();
    var search: Search = .{};
    defer search.deinit(gpa);
    var verts: [2][2]std.ArrayList(Dbu) = .{ .{ .empty, .empty }, .{ .empty, .empty } };
    defer for (&verts) |*ring| for (ring) |*list| list.deinit(gpa);
    var compared: u32 = 0;
    for (0..120) |case| {
        try testCombs(gpa, random, &verts);
        if (case % 2 == 1) for (&verts) |*ring| {
            std.mem.swap(std.ArrayList(Dbu), &ring[0], &ring[1]);
            // A mirror reverses the winding: reverse to keep material left.
            std.mem.reverse(Dbu, ring[0].items);
            std.mem.reverse(Dbu, ring[1].items);
        };
        const up: Ring = .{ .xs = verts[0][0].items, .ys = verts[0][1].items };
        const down: Ring = .{ .xs = verts[1][0].items, .ys = verts[1][1].items };
        const sets = [_][2][]const Ring{ .{ &.{up}, &.{down} }, .{ &.{down}, &.{up} }, .{ &.{up}, &.{up} }, .{ &.{ up, down }, &.{ up, down } } };
        for (sets) |set| for ([_]Want{ .nearest, .facing, .width, .notch }) |want| {
            const ref = edgePair(set[0], set[1], want);
            const d: Dbu = if (ref) |r| ops.isqrt(r.d2) else 0;
            for ([_]Dbu{ d -| 1, d, d + 1, 1 << 20 }) |reach| {
                const got = try edgePairNear(&search, gpa, set[0], set[1], want, @max(reach, 0));
                const want_found = if (ref) |r| r.d2 <= @as(DbuArea, @max(reach, 0)) * @max(reach, 0) else false;
                if (want_found) {
                    try std.testing.expectEqual(ref.?, got.?);
                    compared += 1;
                } else try std.testing.expectEqual(null, got);
            }
        };
    }
    // The cases reached real pairs, not only empty answers.
    try std.testing.expect(compared > 1000);
}

/// Two interleaved combs, counter-clockwise, into `verts` (x then y): one
/// with teeth up from a spine along the bottom, one with teeth down from a
/// spine along the top, each tooth of one between two of the other.
fn testCombs(gpa: Allocator, random: std.Random, verts: *[2][2]std.ArrayList(Dbu)) !void {
    const teeth = random.intRangeAtMost(u32, 1, 40);
    const tall = random.intRangeAtMost(Dbu, 1, 200);
    const spines: [2]Dbu = .{ random.intRangeAtMost(Dbu, 1, 50), random.intRangeAtMost(Dbu, 1, 50) };
    const top = spines[0] + spines[1] + tall + random.intRangeAtMost(Dbu, 1, 60);
    var left: [2][40]Dbu = undefined;
    var wide: [2][40]Dbu = undefined;
    var x = random.intRangeAtMost(Dbu, 1, 20);
    for (0..teeth) |k| for (0..2) |side| {
        left[side][k] = x;
        wide[side][k] = random.intRangeAtMost(Dbu, 1, 40);
        x += wide[side][k] + random.intRangeAtMost(Dbu, 3, 6);
    };
    const width = x + random.intRangeAtMost(Dbu, 1, 20);
    for (verts, 0..) |*ring, side| {
        for (ring) |*list| list.clearRetainingCapacity();
        const xs = &ring[0];
        const ys = &ring[1];
        const spine = spines[side];
        // Built as an up comb; the down comb is the up one turned half a
        // turn, so its teeth are mirrored first.
        try xs.appendSlice(gpa, &.{ 0, width, width });
        try ys.appendSlice(gpa, &.{ 0, 0, spine });
        for (0..teeth) |n| {
            const k = teeth - 1 - n;
            const lo = if (side == 0) left[0][k] else width - left[1][teeth - 1 - k] - wide[1][teeth - 1 - k];
            const w = if (side == 0) wide[0][k] else wide[1][teeth - 1 - k];
            const h = spine + random.intRangeAtMost(Dbu, 1, tall);
            try xs.appendSlice(gpa, &.{ lo + w, lo + w, lo, lo });
            try ys.appendSlice(gpa, &.{ spine, h, h, spine });
        }
        try xs.append(gpa, 0);
        try ys.append(gpa, spine);
        if (side == 1) for (xs.items, ys.items) |*vx, *vy| {
            vx.* = width - vx.*;
            vy.* = top - vy.*;
        };
        assert(xs.items.len == 4 * teeth + 4);
    }
}
