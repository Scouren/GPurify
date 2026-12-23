//! Whether an open coordinate run crosses itself. In: one run (`xs`, `ys`).
//! Out: true when two non-adjacent edges share a point, touching included;
//! with pinches allowed, a vertex the run passes twice as parts of one
//! figure meeting at a point is not such a touch. Ported from
//! crates/geom/src/ops.rs (`self_intersects*`, `pinches_are_corners`).
//!
//! Contents:
//! - `pub const Pinches = enum { cross, allowed }`
//! - `pub fn selfIntersects(gpa: Allocator, xs: []const Dbu, ys: []const Dbu, pinches: Pinches) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dbu = @import("dbu.zig").Dbu;
const leaves = @import("leaves.zig");
const ops = @import("ops.zig");
const Point = ops.Point;
const Seg = ops.Seg;

/// How a touch at a twice-visited vertex reads: as a crossing (`cross`), or
/// as a pinch when the edges out of it alternate (`allowed`, what
/// validation admits).
pub const Pinches = enum { cross, allowed };

/// One edge of a run, with the x-interval the sweep orders it on; ids
/// differing by 1 or `n - 1` are adjacent.
const SweptEdge = struct {
    xlo: Dbu,
    xhi: Dbu,
    seg: Seg,
    id: u32,

    fn lessThan(_: void, a: SweptEdge, b: SweptEdge) bool {
        return a.xlo < b.xlo;
    }
};

/// A run of up to this many edges is swept by x, longer ones filed.
const swept_edges = 64;

/// What the compared pairs of non-adjacent edges came to.
const Meetings = struct {
    pinches: Pinches,
    /// The run's last edge, adjacent to edge 0.
    last: u32,
    crossed: bool = false,
    touched: bool = false,

    fn compare(m: *Meetings, p: Seg, p_id: u32, q: Seg, q_id: u32) void {
        const apart = @max(p_id, q_id) - @min(p_id, q_id);
        if (apart == 1 or apart == m.last) return;
        assert(apart != 0);
        if (!ops.segmentsIntersect(p, q)) return;
        const touch = m.pinches == .allowed and meetOnlyAtAnEnd(p, q);
        m.crossed = m.crossed or !touch;
        m.touched = m.touched or touch;
    }
};

/// One ray out of a twice-visited point, and whether it is a way on.
const Ray = struct {
    dir: [2]i64,
    on: bool,

    fn lessThan(_: void, a: Ray, b: Ray) bool {
        return ops.angleCmp(a.dir, b.dir) == .lt;
    }
};

const Visit = struct {
    x: Dbu,
    y: Dbu,
    i: u32,

    fn lessThan(_: void, a: Visit, b: Visit) bool {
        if (a.x != b.x) return a.x < b.x;
        if (a.y != b.y) return a.y < b.y;
        return a.i < b.i;
    }
};

/// Whether two non-adjacent edges of the run share a point; a run of fewer
/// than four vertices never does. With `.allowed`, a touch where edges meet
/// end to end is no crossing when every such point is a pinch: the edges out
/// of it point in distinct directions and, taken counter-clockwise round it,
/// alternate between a way back and a way on (no point near the vertex is
/// covered twice). Edges at any angle are read exactly.
///
/// A short run is swept by x, at the cost of the pairs whose x-intervals
/// overlap; a longer one compares the edges filed under one leaf of a plane
/// split (`leaves.zig`), expected `O(n log n)`.
pub fn selfIntersects(gpa: Allocator, xs: []const Dbu, ys: []const Dbu, pinches: Pinches) Allocator.Error!bool {
    assert(xs.len == ys.len);
    const n = xs.len;
    // Under four edges, every pair shares a vertex.
    if (n < 4) return false;
    const last: u32 = @intCast(n - 1);

    var met: Meetings = .{ .pinches = pinches, .last = last };
    if (n <= swept_edges) {
        var edges: [swept_edges]SweptEdge = undefined;
        for (edges[0..n], 0..) |*e, i| e.* = swept(ops.ringEdge(xs, ys, i), @intCast(i));
        std.mem.sortUnstable(SweptEdge, edges[0..n], {}, SweptEdge.lessThan);
        for (edges[0..n], 0..) |e, i| {
            const rest = edges[i + 1 .. n];
            const window = std.sort.partitionPoint(SweptEdge, rest, e.xhi, startsBy);
            for (rest[0..window]) |o| met.compare(e.seg, e.id, o.seg, o.id);
        }
    } else {
        const segs = try gpa.alloc([2]leaves.P, n);
        defer gpa.free(segs);
        for (segs, 0..) |*s, i| {
            const next = if (i == last) 0 else i + 1;
            s.* = .{ .{ xs[i], ys[i] }, .{ xs[next], ys[next] } };
        }
        var filed: leaves.Leaves = .{};
        defer filed.deinit(gpa);
        try leaves.leavesInto(gpa, segs, null, &filed);
        for (0..filed.count()) |k| {
            const ids = filed.segments(k);
            for (ids, 0..) |a, i| for (ids[i + 1 ..]) |b| {
                met.compare(ops.ringEdge(xs, ys, a), a, ops.ringEdge(xs, ys, b), b);
            };
            if (met.crossed) return true;
        }
    }
    // Edges meeting end to end put one point at two places in the run.
    if (met.crossed) return true;
    if (!met.touched) return false;
    return !try pinchesAreCorners(gpa, xs, ys);
}

// ---- private ----

fn swept(seg: Seg, id: u32) SweptEdge {
    return .{ .xlo = @min(seg.a.x, seg.b.x), .xhi = @max(seg.a.x, seg.b.x), .seg = seg, .id = id };
}

fn startsBy(xhi: Dbu, o: SweptEdge) bool {
    return o.xlo <= xhi;
}

/// Whether two segments share one endpoint of each and no other point: the
/// shared end, and no stretch of a common line out of it.
fn meetOnlyAtAnEnd(p: Seg, q: Seg) bool {
    var shared: u32 = 0;
    var overlap = false;
    for ([2][2]Point{ .{ p.a, p.b }, .{ p.b, p.a } }) |pe| {
        for ([2][2]Point{ .{ q.a, q.b }, .{ q.b, q.a } }) |qe| {
            const end = pe[0];
            if (!end.eql(qe[0])) continue;
            shared += 1;
            const along = @as(i128, pe[1].x - end.x) * (qe[1].x - end.x) + @as(i128, pe[1].y - end.y) * (qe[1].y - end.y);
            overlap = overlap or (ops.cross(end, pe[1], qe[1]) == 0 and along > 0);
        }
    }
    return shared == 1 and !overlap;
}

/// Whether every point the run visits more than once is a pinch. Material
/// lies left of travel, so going round the point it starts after each way on
/// and ends after each way back: alternation is exactly "no point near the
/// vertex is covered twice". A straight pass through a touch, turns that
/// differ, or a crossing put two ways back, or two ways on, side by side.
fn pinchesAreCorners(gpa: Allocator, xs: []const Dbu, ys: []const Dbu) Allocator.Error!bool {
    const n = xs.len;
    const visits = try gpa.alloc(Visit, n);
    defer gpa.free(visits);
    for (visits, 0..) |*v, i| v.* = .{ .x = xs[i], .y = ys[i], .i = @intCast(i) };
    std.mem.sortUnstable(Visit, visits, {}, Visit.lessThan);
    var rays: std.ArrayList(Ray) = .empty;
    defer rays.deinit(gpa);

    var lo: usize = 0;
    while (lo < n) {
        var hi = lo + 1;
        while (hi < n and visits[hi].x == visits[lo].x and visits[hi].y == visits[lo].y) hi += 1;
        defer lo = hi;
        if (hi - lo < 2) continue;
        rays.clearRetainingCapacity();
        for (visits[lo..hi]) |v| {
            try rays.append(gpa, .{ .dir = toward(xs, ys, v.i, (v.i + n - 1) % n), .on = false });
            try rays.append(gpa, .{ .dir = toward(xs, ys, v.i, (v.i + 1) % n), .on = true });
        }
        std.mem.sort(Ray, rays.items, {}, Ray.lessThan);
        const r = rays.items;
        for (r, 0..) |here, k| {
            const next = r[(k + 1) % r.len];
            if (ops.angleCmp(here.dir, next.dir) == .eq or here.on == next.on) return false;
        }
    }
    return true;
}

fn toward(xs: []const Dbu, ys: []const Dbu, from: usize, to: usize) [2]i64 {
    return .{ xs[to] - xs[from], ys[to] - ys[from] };
}

// ---- tests ----

test "filed and swept edges give the scan of all pairs' verdict" {
    // Oracle: the scan of all pairs of non-adjacent edges. Random closed
    // staircases of up to 400 vertices on a grid coarse enough to touch and
    // cross, and the same rings with one vertex moved off its line.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    var verdicts: [2]u32 = .{ 0, 0 };
    for (0..600) |round| {
        // Teeth on a comb: simple unless a tooth reaches past its room.
        const teeth = random.intRangeAtMost(usize, 1, 99);
        const reach: Dbu = if (round % 2 == 0) 20 else 21;
        var xs: std.ArrayList(Dbu) = .empty;
        defer xs.deinit(gpa);
        var ys: std.ArrayList(Dbu) = .empty;
        defer ys.deinit(gpa);
        try xs.appendSlice(gpa, &.{ 0, 0 });
        try ys.appendSlice(gpa, &.{ 30, -30 });
        try xs.append(gpa, @intCast(teeth * 10 + 5));
        try ys.append(gpa, -30);
        var i = teeth;
        while (i > 0) : (i -= 1) {
            const x: Dbu = @intCast(i * 10);
            const deep: Dbu = if (random.uintLessThan(usize, 40) == 0) -10 - reach else -random.intRangeAtMost(Dbu, 1, 19);
            try xs.appendSlice(gpa, &.{ x + 5, x, x, x - 5 });
            try ys.appendSlice(gpa, &.{ 30, 30, deep, deep });
        }
        try xs.append(gpa, 5);
        try ys.append(gpa, 30);
        if (round % 3 == 0) xs.items[random.uintLessThan(usize, xs.items.len)] += ([_]Dbu{ -12, -7, -3, 3, 7, 12 })[random.uintLessThan(usize, 6)];
        // Any edge may be the run's last, the one that closes it.
        const turn = random.uintLessThan(usize, xs.items.len);
        std.mem.rotate(Dbu, xs.items, turn);
        std.mem.rotate(Dbu, ys.items, turn);
        for ([_]Pinches{ .cross, .allowed }) |pinches| {
            var want: Meetings = .{ .pinches = pinches, .last = @intCast(xs.items.len - 1) };
            for (0..xs.items.len) |a| for (a + 1..xs.items.len) |b| {
                want.compare(ops.ringEdge(xs.items, ys.items, a), @intCast(a), ops.ringEdge(xs.items, ys.items, b), @intCast(b));
            };
            const bad = want.crossed or (want.touched and !try pinchesAreCorners(gpa, xs.items, ys.items));
            verdicts[@intFromBool(bad)] += 1;
            try std.testing.expectEqual(bad, try selfIntersects(gpa, xs.items, ys.items, pinches));
        }
    }
    try std.testing.expect(verdicts[0] > 50 and verdicts[1] > 50);
}
