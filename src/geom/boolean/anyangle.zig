//! The boolean of operands with an edge at any angle, by snap rounding. In:
//! flat rings on the grid. Out: the result's rings on the grid, outers
//! counter-clockwise, holes clockwise, in the connected corner model
//! (`boolean.unionInto`). Ported from crates/geom/src/boolean/anyangle.rs.
//!
//! Two edges at arbitrary angles cross at a rational point the result cannot
//! keep. `snapRound` rounds every crossing to its nearest grid point and
//! bends every edge passing that point's pixel through it (snap rounding:
//! J. D. Hobby, "Practical segment intersection with finite precision
//! output", Computational Geometry 13 (1999) 199-214; L. Guibas and D.
//! Marimont, "Rounding arrangements dynamically", IJCGA 8 (1998) 157-176), so
//! rounded edges meet only at grid points and no crossing is created. An
//! edge no rounded crossing bends keeps its shape; a vertex near it becomes
//! a point it passes only once the edge is bent anyway, as KLayout's edge
//! processor makes such a vertex a weak attractor (`dbEdgeProcessor.cc`,
//! `is_point_on_fuzzy`, `add_attractor`). The rounded arrangement is then
//! swept (`arrangement.zig`). Every predicate is exact in `i128` over the
//! whole domain.
//!
//! Contents:
//! - `pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const flat = @import("../flat_rings.zig");
const Rings = flat.Rings;
const Op = flat.Op;
const leaves_mod = @import("../leaves.zig");
const Leaves = leaves_mod.Leaves;
const P = leaves_mod.P;
const arrangement = @import("arrangement.zig");
const Frag = arrangement.Frag;
const less = arrangement.less;
const eql = arrangement.eql;
const cross = arrangement.cross;
const onSegment = arrangement.onSegment;
const trace = @import("trace.zig");

/// The directed ring edges of both operands: the left one's come first.
const Edges = struct {
    ends: std.ArrayList([2]P) = .empty,
    /// The first of the right operand's edges.
    right: usize = 0,
};

/// A bound on an edge's parameter `t`: `num / den` (`den > 0`), and whether
/// `t` may equal it.
const Bound = struct {
    num: i128,
    den: i128,
    closed: bool,

    fn order(a: Bound, b: Bound) std.math.Order {
        return std.math.order(a.num * b.den, b.num * a.den);
    }
};

/// A point that may route edges: an edge end, a rounded crossing, or both.
/// A hot point bends every edge whose pixel span holds it; otherwise only an
/// edge it lies on exactly is cut there.
const Hot = struct {
    at: P,
    hot: bool,

    /// By point, hot first.
    fn lessThan(_: void, a: Hot, b: Hot) bool {
        if (!eql(a.at, b.at)) return less(a.at, b.at);
        return a.hot and !b.hot;
    }
};

/// A point in whose pixel an edge lies, and whether the edge passes the
/// point itself.
const Near = struct {
    edge: u32,
    point: packed struct(u32) { row: u31, on: bool },

    comptime {
        assert(@sizeOf(Near) == 8);
    }
};

/// One routing point of an edge and the parameter at which it enters its
/// pixel.
const Stop = struct {
    enter: Bound,
    at: P,

    fn lessThan(_: void, a: Stop, b: Stop) bool {
        return switch (a.enter.order(b.enter)) {
            .lt => true,
            .gt => false,
            .eq => a.enter.closed and !b.enter.closed,
        };
    }
};

/// The rings of `op(a, b)` into `out` (cleared and refilled). Work:
/// `O(n log n + k)` expected for `n` edges and `k` crossings.
pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void {
    var frags: std.ArrayList(Frag) = .empty;
    defer frags.deinit(gpa);
    {
        var edges: Edges = .{};
        defer edges.ends.deinit(gpa);
        for ([2]*const Rings{ a, b }) |rings| {
            edges.right = edges.ends.items.len;
            for (0..rings.count()) |k| {
                const lo, const hi = rings.range(k);
                for (lo..hi) |s| {
                    const t = if (s + 1 == hi) lo else s + 1;
                    try edges.ends.append(gpa, .{ .{ rings.xs.items[s], rings.ys.items[s] }, .{ rings.xs.items[t], rings.ys.items[t] } });
                }
            }
        }
        try snapRound(gpa, &edges, &frags);
    }
    var pieces: std.ArrayList(trace.Piece) = .empty;
    defer pieces.deinit(gpa);
    try arrangement.piecesInto(gpa, frags.items, op, &pieces);
    frags.clearAndFree(gpa);
    try trace.link(gpa, pieces.items, &.{}, out);
}

// ---- private ----

/// `n / d` to the nearest integer, a half away from zero, as KLayout rounds
/// a coordinate (`coord_traits::rounded`).
fn roundDiv(n0: i128, d0: i128) i64 {
    const n = if (d0 < 0) -n0 else n0;
    const d = if (d0 < 0) -d0 else d0;
    const q = @divTrunc(2 * @as(i128, @intCast(@abs(n))) + d, 2 * d);
    return @intCast(if (n < 0) -q else q);
}

/// Where two edges cross at a point inside both, rounded to the grid; null
/// when they do not, or only touch (an end on the other, a shared stretch).
fn crossing(s: [2]P, e: [2]P) ?P {
    const d1 = std.math.sign(cross(e[0], e[1], s[0]));
    const d2 = std.math.sign(cross(e[0], e[1], s[1]));
    const d3 = std.math.sign(cross(s[0], s[1], e[0]));
    const d4 = std.math.sign(cross(s[0], s[1], e[1]));
    if (d1 * d2 >= 0 or d3 * d4 >= 0) return null;
    const dx: i128 = s[1][0] - s[0][0];
    const dy: i128 = s[1][1] - s[0][1];
    const fx: i128 = e[1][0] - e[0][0];
    const fy: i128 = e[1][1] - e[0][1];
    const wx: i128 = e[0][0] - s[0][0];
    const wy: i128 = e[0][1] - s[0][1];
    // The start of `s` plus t·d, on `e`: t = (w × f) / (d × f), both under 2^84 in magnitude.
    const den = dx * fy - dy * fx;
    const num = wx * fy - wy * fx;
    return .{ roundDiv(@as(i128, s[0][0]) * den + dx * num, den), roundDiv(@as(i128, s[0][1]) * den + dy * num, den) };
}

/// The parameters at which the edge `a`-`b` lies in the pixel of the grid
/// point `h`, as `[enter, leave]`, or null when it misses it. The pixel of
/// `h` is the set of points rounding to it (half away from zero): `[c - ½,
/// c + ½)` across each axis for `c > 0`, `(c - ½, c + ½]` for `c < 0`,
/// `(-½, ½)` for `c = 0`, so pixels tile the plane and are symmetric under
/// the grid's eight symmetries.
fn pixelSpan(a: P, b: P, h: P) ?[2]Bound {
    var lo: Bound = .{ .num = 0, .den = 1, .closed = true };
    var hi: Bound = .{ .num = 1, .den = 1, .closed = true };
    for ([2]usize{ 0, 1 }) |axis| {
        const c = h[axis];
        // Doubled: the pixel spans 2c - 1 .. 2c + 1.
        const low: i128 = 2 * c - 1;
        const high: i128 = 2 * c + 1;
        const low_closed = c > 0;
        const high_closed = c < 0;
        const start: i128 = 2 * a[axis];
        const delta: i128 = 2 * (b[axis] - a[axis]);
        if (delta == 0) {
            const above = start > low or (start == low and low_closed);
            const below = start < high or (start == high and high_closed);
            if (!(above and below)) return null;
            continue;
        }
        const enter = boundAt(if (delta > 0) low else high, if (delta > 0) low_closed else high_closed, start, delta);
        const leave = boundAt(if (delta > 0) high else low, if (delta > 0) high_closed else low_closed, start, delta);
        switch (enter.order(lo)) {
            .gt => lo = enter,
            .eq => lo.closed = lo.closed and enter.closed,
            .lt => {},
        }
        switch (leave.order(hi)) {
            .lt => hi = leave,
            .eq => hi.closed = hi.closed and leave.closed,
            .gt => {},
        }
    }
    return switch (lo.order(hi)) {
        .lt => .{ lo, hi },
        .eq => if (lo.closed and hi.closed) .{ lo, hi } else null,
        .gt => null,
    };
}

fn boundAt(edge: i128, closed: bool, start: i128, delta: i128) Bound {
    const num = edge - start;
    return if (delta < 0) .{ .num = -num, .den = -delta, .closed = closed } else .{ .num = num, .den = delta, .closed = closed };
}

/// The snap-rounded arrangement of every edge, into `out`: each edge cut at,
/// or bent through, its routing points, as fragments meeting only at their
/// ends; coincident fragments are one, windings summed, and one whose
/// windings cancel is dropped. A rounded crossing (hot) bends every edge
/// whose pixel span holds it; an edge end bends an edge already bent whose
/// pixel span holds it, which makes it hot in turn, to a fixed point; and a
/// point lying exactly on an edge cuts it without moving it.
fn snapRound(gpa: Allocator, edges: *const Edges, out: *std.ArrayList(Frag)) Allocator.Error!void {
    const ends = edges.ends.items;
    var points: std.ArrayList(Hot) = .empty;
    defer points.deinit(gpa);
    try pointsInto(gpa, ends, &points);
    var near: std.ArrayList(Near) = .empty;
    defer near.deinit(gpa);
    try nearInto(gpa, ends, points.items, &near);

    // Bent edges attract the edge ends in their pixel spans, which bend
    // other edges in turn. Each round heats a point, so the rounds end.
    const bent = try gpa.alloc(bool, ends.len);
    defer gpa.free(bent);
    @memset(bent, false);
    var grew = true;
    while (grew) {
        for (near.items) |n| {
            if (points.items[n.point.row].hot and !n.point.on) bent[n.edge] = true;
        }
        grew = false;
        for (near.items) |n| {
            const point = &points.items[n.point.row];
            if (!bent[n.edge] or point.hot) continue;
            point.hot = true;
            grew = true;
        }
    }

    var frags: std.ArrayList(Frag) = .empty;
    defer frags.deinit(gpa);
    var route: std.ArrayList(Stop) = .empty;
    defer route.deinit(gpa);
    var at: usize = 0;
    while (at < near.items.len) {
        const edge = near.items[at].edge;
        const e = ends[edge];
        route.clearRetainingCapacity();
        while (at < near.items.len and near.items[at].edge == edge) : (at += 1) {
            const point = near.items[at].point;
            const h = points.items[point.row];
            if (h.hot or point.on) try route.append(gpa, .{ .enter = pixelSpan(e[0], e[1], h.at).?[0], .at = h.at });
        }
        // Pixels are disjoint, so an edge enters them in a strict order; a
        // closed entry comes before an open one at the same parameter.
        std.mem.sort(Stop, route.items, {}, Stop.lessThan);
        for (route.items[0..route.items.len -| 1], route.items[@min(1, route.items.len)..]) |from, to| {
            assert(!eql(from.at, to.at));
            const forward = less(from.at, to.at);
            var wind = [2]i32{ 0, 0 };
            wind[@intFromBool(edge >= edges.right)] = if (forward) 1 else -1;
            try frags.append(gpa, if (forward) .{ .p = from.at, .q = to.at, .wind = wind } else .{ .p = to.at, .q = from.at, .wind = wind });
        }
    }
    near.clearAndFree(gpa);
    points.clearAndFree(gpa);
    try arrangement.cutInto(gpa, frags.items, &.{}, out);
}

/// Every edge end and every rounded crossing, one row per point, ascending;
/// a crossing is hot.
fn pointsInto(gpa: Allocator, edges: []const [2]P, out: *std.ArrayList(Hot)) Allocator.Error!void {
    try out.ensureTotalCapacity(gpa, edges.len);
    for (edges) |e| out.appendAssumeCapacity(.{ .at = e[0], .hot = false });
    var leaves: Leaves = .{};
    defer leaves.deinit(gpa);
    try leaves_mod.leavesInto(gpa, edges, null, &leaves);
    for (0..leaves.count()) |k| {
        const close = leaves.segments(k);
        for (close, 0..) |i, n| for (close[n + 1 ..]) |j| {
            if (crossing(edges[i], edges[j])) |at| try out.append(gpa, .{ .at = at, .hot = true });
        };
    }
    std.mem.sortUnstable(Hot, out.items, {}, Hot.lessThan);
    var kept: usize = 0;
    for (out.items) |h| {
        if (kept > 0 and eql(out.items[kept - 1].at, h.at)) continue;
        out.items[kept] = h;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
}

/// Every point in the box of an edge whose pixel the edge passes, by edge.
fn nearInto(gpa: Allocator, edges: []const [2]P, points: []const Hot, out: *std.ArrayList(Near)) Allocator.Error!void {
    assert(points.len <= std.math.maxInt(u31));
    const at = try gpa.alloc(P, points.len);
    defer gpa.free(at);
    for (at, points) |*p, h| p.* = h.at;
    var leaves: Leaves = .{};
    defer leaves.deinit(gpa);
    try leaves_mod.leavesInto(gpa, edges, at, &leaves);
    for (0..leaves.count()) |k| for (leaves.segments(k)) |i| {
        const a, const b = edges[i];
        for (leaves.points(k)) |j| {
            const h = at[j];
            if (h[0] < @min(a[0], b[0]) or h[0] > @max(a[0], b[0]) or h[1] < @min(a[1], b[1]) or h[1] > @max(a[1], b[1])) continue;
            if (pixelSpan(a, b, h) == null) continue;
            try out.append(gpa, .{ .edge = i, .point = .{ .row = @intCast(j), .on = onSegment(a, b, h) } });
        }
    };
    std.mem.sortUnstable(Near, out.items, {}, struct {
        fn lessThan(_: void, p: Near, q: Near) bool {
            return p.edge < q.edge or (p.edge == q.edge and p.point.row < q.point.row);
        }
    }.lessThan);
}
