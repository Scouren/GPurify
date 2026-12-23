//! Segments and points filed by the leaves of a k-d split of the plane, so
//! that near things are found without comparing all of them. In: segments on
//! the grid, and points. Out: per leaf, the segments that pass within one
//! unit of its cell and the points inside it. Two segments that cross share a
//! leaf; a point and a segment within one unit of it share exactly one.
//!
//! Contents:
//! - `pub const P = [2]i64`, `pub const Leaves = struct`, `Leaves.deinit`, `Leaves.count(l: *const Leaves) usize`,
//!   `Leaves.segments(l: *const Leaves, k: usize) []const u32`, `Leaves.points(l: *const Leaves, k: usize) []const u32`
//! - `pub fn leavesInto(gpa: Allocator, segs: []const [2]P, points: ?[]const P, out: *Leaves) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// A grid point.
pub const P = [2]i64;

/// CSR over the leaves: leaf `k` holds the segments
/// `seg[seg_start[k]..seg_start[k + 1]]` and its points, the same of `point`.
pub const Leaves = struct {
    seg_start: std.ArrayList(u32) = .empty,
    seg: std.ArrayList(u32) = .empty,
    point_start: std.ArrayList(u32) = .empty,
    point: std.ArrayList(u32) = .empty,

    pub fn deinit(l: *Leaves, gpa: Allocator) void {
        l.seg_start.deinit(gpa);
        l.seg.deinit(gpa);
        l.point_start.deinit(gpa);
        l.point.deinit(gpa);
    }

    pub fn count(l: *const Leaves) usize {
        return l.seg_start.items.len - 1;
    }

    pub fn segments(l: *const Leaves, k: usize) []const u32 {
        return l.seg.items[l.seg_start.items[k]..l.seg_start.items[k + 1]];
    }

    pub fn points(l: *const Leaves, k: usize) []const u32 {
        return l.point.items[l.point_start.items[k]..l.point_start.items[k + 1]];
    }
};

/// A closed box of grid points.
const Cell = struct {
    lo: P,
    hi: P,

    /// The cell's half up to `at` along `axis`, or from `at + 1`.
    fn half(c: Cell, axis: usize, at: i64, upper: bool) Cell {
        assert(c.lo[axis] <= at and at < c.hi[axis]);
        var out = c;
        if (upper) out.lo[axis] = at + 1 else out.hi[axis] = at;
        return out;
    }
};

/// A leaf holds at most this many segments, unless no split helps.
const leaf_segments = 12;

/// Splits below this depth stop. Each halves a cell or a crowd; a crowd
/// halves at most 32 times and an axis of the domain at most 41.
const max_depth = 128;

const Work = struct {
    gpa: Allocator,
    segs: []const [2]P,
    points: ?[]const P,
    out: *Leaves,
    /// The rows of every cell on the way down, each cell's a tail of these.
    seg: std.ArrayList(u32) = .empty,
    point: std.ArrayList(u32) = .empty,

    /// Files the segments from `seg_from` on and the points from
    /// `point_from` on, all in `cell`, and takes them off the stacks.
    fn split(w: *Work, cell: Cell, seg_from: usize, point_from: usize, depth: u32) Allocator.Error!void {
        defer {
            w.seg.shrinkRetainingCapacity(seg_from);
            w.point.shrinkRetainingCapacity(point_from);
        }
        const seg_end = w.seg.items.len;
        const point_end = w.point.items.len;
        const crowd = seg_end - seg_from;
        // Nothing here meets anything.
        if (if (w.points == null) crowd < 2 else crowd == 0 or point_end == point_from) return;
        const cut = if (crowd <= leaf_segments or depth == max_depth) null else w.bestCut(cell, seg_from);
        if (cut == null) {
            try w.out.seg.appendSlice(w.gpa, w.seg.items[seg_from..]);
            try w.out.point.appendSlice(w.gpa, w.point.items[point_from..]);
            assert(w.out.seg.items.len <= std.math.maxInt(u32));
            try w.out.seg_start.append(w.gpa, @intCast(w.out.seg.items.len));
            try w.out.point_start.append(w.gpa, @intCast(w.out.point.items.len));
            return;
        }
        const axis, const at = cut.?;
        for ([2]bool{ false, true }) |upper| {
            const part = cell.half(axis, at, upper);
            for (seg_from..seg_end) |i| {
                const s = w.seg.items[i];
                if (passes(w.segs[s], part)) try w.seg.append(w.gpa, s);
            }
            for (point_from..point_end) |i| {
                const p = w.point.items[i];
                if ((w.points.?[p][axis] > at) == upper) try w.point.append(w.gpa, p);
            }
            try w.split(part, seg_end, point_end, depth + 1);
        }
    }

    /// Where to split a cell: across the axis that shares fewer segments
    /// between the halves, at the mean middle of its segments. Null when
    /// neither parts them: a split must drop a fifth of the crowd per half.
    fn bestCut(w: *const Work, cell: Cell, seg_from: usize) ?struct { usize, i64 } {
        const segs = w.seg.items[seg_from..];
        var best: ?struct { usize, i64 } = null;
        var fewest: usize = 2 * segs.len - segs.len * 2 / 5;
        for (0..2) |axis| {
            if (cell.lo[axis] == cell.hi[axis]) continue;
            var sum: i128 = 0;
            for (segs) |s| sum += w.segs[s][0][axis] + w.segs[s][1][axis];
            const mean: i64 = @intCast(@divFloor(sum, 2 * @as(i128, @intCast(segs.len))));
            const at = std.math.clamp(mean, cell.lo[axis], cell.hi[axis] - 1);
            var shared: usize = 0;
            for (segs) |s| {
                shared += @intFromBool(passes(w.segs[s], cell.half(axis, at, false)));
                shared += @intFromBool(passes(w.segs[s], cell.half(axis, at, true)));
            }
            if (shared >= fewest) continue;
            fewest = shared;
            best = .{ axis, at };
        }
        return best;
    }
};

/// Files `segs` (closed; a point is one with equal ends) and `points` into
/// `out` (cleared and refilled); with null `points`, segments alone. A leaf
/// with nothing to compare is left out. Expected work `O(n log n)`, more by
/// the leaves a long segment passes: a segment is filed once per leaf it
/// comes within one unit of.
pub fn leavesInto(gpa: Allocator, segs: []const [2]P, points: ?[]const P, out: *Leaves) Allocator.Error!void {
    inline for (@typeInfo(Leaves).@"struct".field_names) |name| @field(out, name).clearRetainingCapacity();
    try out.seg_start.append(gpa, 0);
    try out.point_start.append(gpa, 0);
    if (segs.len == 0) return;
    var w: Work = .{ .gpa = gpa, .segs = segs, .points = points, .out = out };
    defer w.seg.deinit(gpa);
    defer w.point.deinit(gpa);
    var cell: Cell = .{ .lo = segs[0][0], .hi = segs[0][0] };
    try w.seg.ensureTotalCapacity(gpa, 2 * segs.len);
    for (segs, 0..) |s, i| {
        w.seg.appendAssumeCapacity(@intCast(i));
        for (s) |p| for (0..2) |axis| {
            cell.lo[axis] = @min(cell.lo[axis], p[axis]);
            cell.hi[axis] = @max(cell.hi[axis], p[axis]);
        };
    }
    for (points orelse &.{}, 0..) |p, i| {
        for (0..2) |axis| {
            cell.lo[axis] = @min(cell.lo[axis], p[axis]);
            cell.hi[axis] = @max(cell.hi[axis], p[axis]);
        }
        try w.point.append(gpa, @intCast(i));
    }
    try w.split(cell, 0, 0, 0);
}

// ---- private ----

/// Whether a segment comes within one unit of `cell` along both axes.
fn passes(s: [2]P, cell: Cell) bool {
    for (0..2) |axis| {
        if (@max(s[0][axis], s[1][axis]) < cell.lo[axis] - 1) return false;
        if (@min(s[0][axis], s[1][axis]) > cell.hi[axis] + 1) return false;
    }
    const dx = s[1][0] - s[0][0];
    const dy = s[1][1] - s[0][1];
    // Its box is the segment itself.
    if (dx == 0 or dy == 0) return true;
    // The two corners of the grown cell farthest to either side of the line.
    const rising = (dx > 0) == (dy > 0);
    const west = cell.lo[0] - 1 - s[0][0];
    const east = cell.hi[0] + 1 - s[0][0];
    const south = cell.lo[1] - 1 - s[0][1];
    const north = cell.hi[1] + 1 - s[0][1];
    const one = [2]i64{ west, if (rising) north else south };
    const other = [2]i64{ east, if (rising) south else north };
    const a = @as(i128, dx) * one[1] - @as(i128, dy) * one[0];
    const b = @as(i128, dx) * other[1] - @as(i128, dy) * other[0];
    return !((a > 0 and b > 0) or (a < 0 and b < 0));
}

// ---- tests ----

test "every near segment and point share one leaf" {
    // Oracle: the scan of all pairs with an exact test written another way:
    // a segment comes within one unit of a point along both axes when it
    // meets the box of that half width, found by clipping its parameter to
    // the box's four sides (Liang and Barsky 1984). Random short and long
    // segments, one crowd of parallel ones, and points.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(3);
    const random = prng.random();
    var leaves: Leaves = .{};
    defer leaves.deinit(gpa);
    for (0..40) |round| {
        var segs: [150][2]P = undefined;
        var points: [120]P = undefined;
        for (&segs, 0..) |*s, i| {
            const long: i64 = if (i % 7 == 0) 1000 else 40;
            const from = P{ random.intRangeAtMost(i64, 0, 1000), random.intRangeAtMost(i64, 0, 1000) };
            s.* = .{ from, .{ from[0] + random.intRangeAtMost(i64, -long, long), from[1] + random.intRangeAtMost(i64, -long, long) } };
            if (round % 4 == 0 and i < 60) s.* = .{ .{ 0, @intCast(i) }, .{ 1000, @intCast(i) } };
        }
        for (&points) |*p| p.* = .{ random.intRangeAtMost(i64, 0, 1000), random.intRangeAtMost(i64, 0, 1000) };
        try leavesInto(gpa, &segs, &points, &leaves);
        const shared = try gpa.alloc(u8, segs.len * points.len);
        defer gpa.free(shared);
        @memset(shared, 0);
        for (0..leaves.count()) |k| for (leaves.segments(k)) |s| for (leaves.points(k)) |p| {
            shared[s * points.len + p] += 1;
        };
        for (segs, 0..) |s, i| for (points, 0..) |p, j| {
            const times = shared[i * points.len + j];
            try std.testing.expect(times <= 1);
            if (clips(s, p)) try std.testing.expectEqual(@as(u8, 1), times);
        };
    }
}

test "filing stays in proportion to the layout" {
    // Oracle: a count. `side x side` cells of eight short segments and eight
    // points, 4 to 64 cells a side: a segment much shorter than its leaf is
    // filed once or on both sides of a cut, so at most twice per axis, and
    // a leaf holds no more than the limit. Both counts per cell stay under
    // one bound as the layout grows; comparing all pairs grows with `side^2`.
    const gpa = std.testing.allocator;
    var leaves: Leaves = .{};
    defer leaves.deinit(gpa);
    for ([_]usize{ 4, 16, 64 }) |side| {
        var segs: std.ArrayList([2]P) = .empty;
        defer segs.deinit(gpa);
        var points: std.ArrayList(P) = .empty;
        defer points.deinit(gpa);
        for (0..side) |i| for (0..side) |j| for (0..8) |n| {
            const from = P{ @intCast(400 * i + 40 * n), @intCast(400 * j + 30 * n) };
            try segs.append(gpa, .{ from, .{ from[0] + 30, from[1] + 30 } });
            try points.append(gpa, from);
        };
        try leavesInto(gpa, segs.items, points.items, &leaves);
        try std.testing.expect(leaves.seg.items.len <= 4 * segs.items.len);
        try std.testing.expectEqual(points.items.len, leaves.point.items.len);
        for (0..leaves.count()) |k| try std.testing.expect(leaves.segments(k).len <= leaf_segments);
    }
}

fn clips(s: [2]P, p: P) bool {
    var t0: f64 = 0;
    var t1: f64 = 1;
    for (0..2) |axis| {
        const from: f64 = @floatFromInt(s[0][axis] - p[axis]);
        const along: f64 = @floatFromInt(s[1][axis] - s[0][axis]);
        if (along == 0) {
            if (@abs(from) > 1) return false;
            continue;
        }
        const a = (-1 - from) / along;
        const b = (1 - from) / along;
        t0 = @max(t0, @min(a, b));
        t1 = @min(t1, @max(a, b));
    }
    // A graze is left to rounding: the exact code may say either.
    return t0 < t1 - 1e-9;
}
