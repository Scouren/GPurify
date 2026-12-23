//! The part the octilinear and the any-angle booleans share: segments that
//! meet only at their ends, and the sweep over them. In: directed fragments
//! of both operands' edges. Out: the boundary of `op(a, b)` as pieces with
//! the material on their left, for `trace.link` to walk into rings.
//!
//! A line sweeps over the fragments' ends. The cut under it is the fragments
//! it crosses, bottom to top, each with the two windings above it. Fragments
//! never cross, so an end changes the cut at its own point; a winding also
//! changes along a vertical edge, whose stretch of the cut is walked and no
//! other. A vertical fragment is not looked at: where the windings left and
//! right of the line differ, there is one.
//!
//! Contents:
//! - `pub const Frag = struct { p: P, q: P, wind: [2]i32 }`, `pub fn less(a: P, b: P) bool`, `pub fn eql(a: P, b: P) bool`,
//!   `pub fn onSegment(a: P, b: P, h: P) bool`, `pub fn cross(o: P, a: P, b: P) i128`
//! - `pub fn cutInto(gpa: Allocator, frags: []const Frag, extra: []const P, out: *std.ArrayList(Frag)) Allocator.Error!void`
//! - `pub fn piecesInto(gpa: Allocator, frags: []const Frag, op: Op, pieces: *std.ArrayList(Piece)) Allocator.Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Op = @import("../flat_rings.zig").Op;
const leaves_mod = @import("../leaves.zig");
const Leaves = leaves_mod.Leaves;
const P = leaves_mod.P;
const order_tree = @import("order_tree.zig");
const none = order_tree.none;
const OrderTree = order_tree.OrderTree;
const Piece = @import("trace.zig").Piece;

/// One fragment, `p < q` (by x, then y), with each operand's winding: `+1`
/// per ring edge running `p` to `q`, `-1` back.
pub const Frag = struct { p: P, q: P, wind: [2]i32 };

/// A fragment of the cut.
const Crossed = struct {
    /// The windings just above it, right of the line once it was visited.
    wind: [2]i32,
    /// The open piece running along it, `no_piece` when there is none, and
    /// whether that piece runs right, its material above.
    piece: packed struct(u32) { row: u31, rightward: bool },

    comptime {
        assert(@sizeOf(Crossed) == 12);
    }
};

const no_piece: u31 = std.math.maxInt(u31);

/// A point some fragment passes through or ends at.
const Stop = struct {
    frag: u32,
    at: P,

    fn lessThan(_: void, a: Stop, b: Stop) bool {
        return a.frag < b.frag or (a.frag == b.frag and less(a.at, b.at));
    }
};

/// Whether a fragment of the cut passes under a point on the line.
const Under = struct {
    frags: []const Frag,
    at: P,

    pub fn under(c: Under, row: u32) bool {
        // Below its fragment's left side is right of the way `p` to `q`.
        return cross(c.frags[row].p, c.frags[row].q, c.at) > 0;
    }
};

const Sweep = struct {
    gpa: Allocator,
    frags: []const Frag,
    /// The fragments that are not vertical by `(p, slope)`, and their right ends sorted.
    starts: []const u32,
    ends: []const P,
    next_start: usize = 0,
    next_end: usize = 0,
    tree: OrderTree,
    cut: []Crossed,
    pieces: *std.ArrayList(Piece),
    /// The vertical pieces, kept apart: `pieces` ends with them.
    upright: std.ArrayList(Piece) = .empty,
    /// Stops of the walk along the line, in a test build.
    visited: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {},

    /// The next point where a fragment starts or ends, by x then y.
    fn nextPoint(s: *const Sweep) P {
        const end = s.ends[s.next_end];
        if (s.next_start == s.starts.len) return end;
        const start = s.frags[s.starts[s.next_start]].p;
        return if (less(start, end)) start else end;
    }

    /// Ends the piece along `row` at `at`, if one is open.
    fn close(s: *Sweep, row: u32, at: P) void {
        const open_piece = s.cut[row].piece;
        if (open_piece.row == no_piece) return;
        // Opened with both ends at its left one.
        const p = &s.pieces.items[open_piece.row];
        if (open_piece.rightward) p.to = at else p.from = at;
        s.cut[row].piece.row = no_piece;
    }

    /// Starts a piece along `row` at `at` when the result differs below and
    /// above it.
    fn open(s: *Sweep, comptime op: Op, row: u32, at: P, below: [2]i32) Allocator.Error!void {
        assert(s.cut[row].piece.row == no_piece);
        const above = covers(op, s.cut[row].wind);
        if (above == covers(op, below)) return;
        assert(s.pieces.items.len < no_piece);
        s.cut[row].piece = .{ .row = @intCast(s.pieces.items.len), .rightward = above };
        try s.pieces.append(s.gpa, .{ .from = at, .to = at });
    }

    /// Everything that changes on the line from the point `at` up, until the
    /// windings left and right of it agree again.
    fn step(s: *Sweep, comptime op: Op, first: P) Allocator.Error!void {
        const x = first[0];
        var at = first;
        // The last fragment under `at`, and the windings above it.
        var under = s.tree.last(Under{ .frags = s.frags, .at = at });
        var left: [2]i32 = if (under == none) .{ 0, 0 } else s.cut[under].wind;
        var right = left;
        while (true) {
            if (builtin.is_test) s.visited += 1;
            var row = s.tree.after(under);
            while (row != none and eql(s.frags[row].q, at)) {
                left = add(left, s.frags[row].wind);
                s.close(row, at);
                s.tree.removeAfter(under, row);
                s.next_end += 1;
                row = s.tree.after(under);
            }
            // One that passes: only its windings change, and its piece goes
            // on while the same side of it is covered.
            if (row != none and eql(.{ x, heightAt(s.frags[row], x) }, at)) {
                const below = right;
                left = add(left, s.frags[row].wind);
                right = add(right, s.frags[row].wind);
                s.cut[row].wind = right;
                const above = covers(op, right);
                const was = s.cut[row].piece;
                const goes_on = if (above == covers(op, below)) was.row == no_piece else was.row != no_piece and was.rightward == above;
                if (!goes_on) {
                    s.close(row, at);
                    try s.open(op, row, at, below);
                }
                under = row;
                assert(s.next_start == s.starts.len or !eql(s.frags[s.starts[s.next_start]].p, at));
            }
            while (s.next_start < s.starts.len and eql(s.frags[s.starts[s.next_start]].p, at)) : (s.next_start += 1) {
                const new = s.starts[s.next_start];
                const below = right;
                right = add(right, s.frags[new].wind);
                s.tree.insertAfter(under, new);
                s.cut[new] = .{ .wind = right, .piece = .{ .row = no_piece, .rightward = false } };
                try s.open(op, new, at, below);
                under = new;
            }
            if (left[0] == right[0] and left[1] == right[1]) return;
            // A vertical edge: up to the next fragment, met or starting.
            var next: i64 = std.math.maxInt(i64);
            row = s.tree.after(under);
            if (row != none) next = heightAt(s.frags[row], x);
            if (s.next_start < s.starts.len) {
                const p = s.frags[s.starts[s.next_start]].p;
                if (p[0] == x) next = @min(next, p[1]);
            }
            // The windings above the last fragment are zero on both sides.
            assert(next > at[1] and next != std.math.maxInt(i64));
            const in_left = covers(op, left);
            if (in_left != covers(op, right)) {
                const top = P{ x, next };
                try s.upright.append(s.gpa, if (in_left) .{ .from = at, .to = top } else .{ .from = top, .to = at });
            }
            at[1] = next;
        }
    }
};

/// Cuts each fragment at every point of `extra` and every fragment's end
/// lying exactly inside it, so fragments meet only at those points and
/// coincide whole or not at all; then merges coincident ones, summing
/// windings, and drops the cancelled; ascending by `(p, q)`, into `out`
/// (cleared and refilled).
pub fn cutInto(gpa: Allocator, frags: []const Frag, extra: []const P, out: *std.ArrayList(Frag)) Allocator.Error!void {
    var ends: std.ArrayList(P) = .empty;
    defer ends.deinit(gpa);
    try ends.ensureTotalCapacityPrecise(gpa, 2 * frags.len + extra.len);
    for (frags) |f| ends.appendSliceAssumeCapacity(&.{ f.p, f.q });
    ends.appendSliceAssumeCapacity(extra);
    sortPoints(&ends);

    var stops: std.ArrayList(Stop) = .empty;
    defer stops.deinit(gpa);
    {
        const segs = try gpa.alloc([2]P, frags.len);
        defer gpa.free(segs);
        for (segs, frags) |*s, f| s.* = .{ f.p, f.q };
        var leaves: Leaves = .{};
        defer leaves.deinit(gpa);
        try leaves_mod.leavesInto(gpa, segs, ends.items, &leaves);
        for (0..leaves.count()) |k| for (leaves.segments(k)) |f| for (leaves.points(k)) |p| {
            const at = ends.items[p];
            if (onSegment(frags[f].p, frags[f].q, at)) try stops.append(gpa, .{ .frag = f, .at = at });
        };
    }
    // Along a fragment points ascend by (x, y), `p` first and `q` last.
    std.mem.sortUnstable(Stop, stops.items, {}, Stop.lessThan);
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, stops.items.len -| frags.len);
    for (stops.items[0..stops.items.len -| 1], stops.items[@min(1, stops.items.len)..]) |a, b| {
        if (a.frag == b.frag) out.appendAssumeCapacity(.{ .p = a.at, .q = b.at, .wind = frags[a.frag].wind });
    }
    std.mem.sortUnstable(Frag, out.items, {}, struct {
        fn lessThan(_: void, a: Frag, b: Frag) bool {
            if (!eql(a.p, b.p)) return less(a.p, b.p);
            return less(a.q, b.q);
        }
    }.lessThan);
    var kept: usize = 0;
    var at: usize = 0;
    while (at < out.items.len) {
        var sum = out.items[at];
        at += 1;
        while (at < out.items.len and eql(out.items[at].p, sum.p) and eql(out.items[at].q, sum.q)) : (at += 1) sum.wind = add(sum.wind, out.items[at].wind);
        if (sum.wind[0] == 0 and sum.wind[1] == 0) continue;
        out.items[kept] = sum;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
}

/// The boundary of `op` over the arrangement `frags` (`cutInto`'s), into
/// `pieces` (cleared and refilled): the pieces that are not vertical first,
/// in the order they start, by x and bottom to top; then the vertical ones.
///
/// Work: `O(n log n + k)` for `n` fragments and the `k` places where a
/// vertical edge of the operands crosses one. Memory: `O(n)` and the pieces.
pub fn piecesInto(gpa: Allocator, frags: []const Frag, op: Op, pieces: *std.ArrayList(Piece)) Allocator.Error!void {
    _ = try sweepInto(gpa, frags, op, pieces);
}

pub fn less(a: P, b: P) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

pub fn eql(a: P, b: P) bool {
    return a[0] == b[0] and a[1] == b[1];
}

/// Twice the signed area of `o`, `a`, `b`: positive where `b` lies left of
/// the way `o` to `a`.
pub fn cross(o: P, a: P, b: P) i128 {
    const ax: i128 = a[0] - o[0];
    const ay: i128 = a[1] - o[1];
    const bx: i128 = b[0] - o[0];
    const by: i128 = b[1] - o[1];
    return ax * by - ay * bx;
}

/// Whether the grid point `h` lies on the closed segment `a`-`b`.
pub fn onSegment(a: P, b: P, h: P) bool {
    return h[0] >= @min(a[0], b[0]) and h[0] <= @max(a[0], b[0]) and
        h[1] >= @min(a[1], b[1]) and h[1] <= @max(a[1], b[1]) and cross(a, b, h) == 0;
}

// ---- private ----

/// `piecesInto`; returns the sweep's count of stops, nothing outside a test
/// build.
fn sweepInto(gpa: Allocator, frags: []const Frag, op: Op, pieces: *std.ArrayList(Piece)) Allocator.Error!@FieldType(Sweep, "visited") {
    pieces.clearRetainingCapacity();
    var starts: std.ArrayList(u32) = .empty;
    defer starts.deinit(gpa);
    var ends: std.ArrayList(P) = .empty;
    defer ends.deinit(gpa);
    for (frags, 0..) |f, i| {
        assert(less(f.p, f.q));
        if (f.p[0] == f.q[0]) continue;
        try starts.append(gpa, @intCast(i));
        try ends.append(gpa, f.q);
    }
    if (starts.items.len == 0) return if (builtin.is_test) 0 else {};
    std.mem.sortUnstable(u32, starts.items, frags, struct {
        fn lessThan(fr: []const Frag, i: u32, j: u32) bool {
            if (!eql(fr[i].p, fr[j].p)) return less(fr[i].p, fr[j].p);
            // Out of one point, bottom to top; no two run the same way.
            return cross(fr[i].p, fr[i].q, fr[j].q) > 0;
        }
    }.lessThan);
    std.mem.sortUnstable(P, ends.items, {}, struct {
        fn lessThan(_: void, a: P, b: P) bool {
            return less(a, b);
        }
    }.lessThan);
    const cut = try gpa.alloc(Crossed, frags.len);
    defer gpa.free(cut);
    var s: Sweep = .{ .gpa = gpa, .frags = frags, .starts = starts.items, .ends = ends.items, .tree = undefined, .cut = cut, .pieces = pieces };
    s.tree = try .init(gpa, frags.len);
    defer s.tree.deinit(gpa);
    defer s.upright.deinit(gpa);
    switch (op) {
        inline else => |known| while (s.next_end < s.ends.len) try s.step(known, s.nextPoint()),
    }
    // Every fragment started has ended.
    assert(s.next_start == s.starts.len and s.tree.after(none) == none);
    try pieces.appendSlice(gpa, s.upright.items);
    return s.visited;
}

fn covers(comptime op: Op, wind: [2]i32) bool {
    return op.apply(wind[0] != 0, wind[1] != 0);
}

fn add(w: [2]i32, v: [2]i32) [2]i32 {
    return .{ w[0] + v[0], w[1] + v[1] };
}

/// Sorts points and drops the repeats.
fn sortPoints(points: *std.ArrayList(P)) void {
    std.mem.sortUnstable(P, points.items, {}, struct {
        fn lessThan(_: void, a: P, b: P) bool {
            return less(a, b);
        }
    }.lessThan);
    var kept: usize = 0;
    for (points.items) |p| {
        if (kept > 0 and eql(points.items[kept - 1], p)) continue;
        points.items[kept] = p;
        kept += 1;
    }
    points.shrinkRetainingCapacity(kept);
}

/// A fragment's height at `x`, within its span, rounded up. Where a vertical
/// edge meets the fragment it is a grid point, as every crossing in the
/// arrangement is one, so an edge ending below the fragment ends below this.
fn heightAt(f: Frag, x: i64) i64 {
    const dx: i128 = f.q[0] - f.p[0];
    const dy: i128 = f.q[1] - f.p[1];
    if (dy == 0) return f.p[1];
    return f.p[1] - @as(i64, @intCast(@divFloor(-dy * (x - f.p[0]), dx)));
}

// ---- tests ----

test "the sweep stops at each fragment's ends and crossings and nowhere else" {
    // Oracle: a count by hand. `side x side` cells apart from each other, in
    // each a diamond of operand `a` and, right of it, a square of `a` whose
    // two verticals a bar of `b` passes. The diamond has 4 corners. The
    // square has 4 and the bar 4, and each of the square's two verticals
    // meets both of the bar's edges: 16 stops a cell, however many cells
    // there are. A sweep that reads its whole cut at every x looks at a
    // number growing with `side^2 * side`.
    const gpa = std.testing.allocator;
    for ([_]i64{ 4, 16, 48 }) |side| {
        var edges: std.ArrayList(Frag) = .empty;
        defer edges.deinit(gpa);
        for (0..@intCast(side)) |i| for (0..@intCast(side)) |j| {
            const x: i64 = @intCast(200 * i);
            const y: i64 = @intCast(100 * j);
            const Edge = struct { a: P, b: P, wind: [2]i32 };
            for ([_]Edge{
                .{ .a = .{ 0, 20 }, .b = .{ 20, 0 }, .wind = .{ 1, 0 } },
                .{ .a = .{ 0, 20 }, .b = .{ 20, 40 }, .wind = .{ -1, 0 } },
                .{ .a = .{ 20, 0 }, .b = .{ 40, 20 }, .wind = .{ 1, 0 } },
                .{ .a = .{ 20, 40 }, .b = .{ 40, 20 }, .wind = .{ -1, 0 } },
                .{ .a = .{ 100, 0 }, .b = .{ 140, 0 }, .wind = .{ 1, 0 } },
                .{ .a = .{ 100, 40 }, .b = .{ 140, 40 }, .wind = .{ -1, 0 } },
                .{ .a = .{ 90, 10 }, .b = .{ 150, 10 }, .wind = .{ 0, 1 } },
                .{ .a = .{ 90, 30 }, .b = .{ 150, 30 }, .wind = .{ 0, -1 } },
            }) |e| try edges.append(gpa, .{ .p = .{ x + e.a[0], y + e.a[1] }, .q = .{ x + e.b[0], y + e.b[1] }, .wind = e.wind });
        };
        var frags: std.ArrayList(Frag) = .empty;
        defer frags.deinit(gpa);
        try cutInto(gpa, edges.items, &.{}, &frags);
        try std.testing.expectEqual(edges.items.len, frags.items.len);
        var pieces: std.ArrayList(Piece) = .empty;
        defer pieces.deinit(gpa);
        for ([_]Op{ .unite, .intersect, .subtract }) |op| {
            const cells: u64 = @intCast(side * side);
            try std.testing.expectEqual(16 * cells, try sweepInto(gpa, frags.items, op, &pieces));
        }
    }
}
