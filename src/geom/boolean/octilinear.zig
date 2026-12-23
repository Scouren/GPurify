//! The boolean of octilinear operands: every edge horizontal, vertical or at
//! 45 degrees. In: flat rings at doubled scale (every coordinate times two),
//! so two octilinear edges always cross at an integer. Out: the result's
//! rings at doubled scale, in the connected corner model; `snapInto` then
//! moves a vertex between grid points onto the grid.
//!
//! The edges are cut where they cross or touch and the arrangement swept
//! (`arrangement.zig`). Every coordinate formed is an integer combination of
//! the input's: exact.
//!
//! Contents:
//! - `pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void`
//! - `pub fn offGrid(rings: *const Rings) bool`
//! - `pub fn snapInto(gpa: Allocator, rings: *const Rings, out: *Rings) Allocator.Error!void`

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
const trace = @import("trace.zig");

/// The rings of `op(a, b)` into `out` (cleared and refilled), at the doubled
/// scale the operands are given at. Work: `O(n log n + k)` expected for `n`
/// edges and `k` crossings; memory: `O(n + c)` for the `c` crossings with a
/// 45-degree edge.
pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void {
    var edges: std.ArrayList(Frag) = .empty;
    defer edges.deinit(gpa);
    try edgesInto(gpa, a, 0, &edges);
    try edgesInto(gpa, b, 1, &edges);
    var crossings: std.ArrayList(P) = .empty;
    defer crossings.deinit(gpa);
    try crossingsInto(gpa, edges.items, &crossings);
    var frags: std.ArrayList(Frag) = .empty;
    defer frags.deinit(gpa);
    try arrangement.cutInto(gpa, edges.items, crossings.items, &frags);
    edges.clearAndFree(gpa);

    // Every x at which something happens: a ring's first vertex depends on it.
    var lines: std.ArrayList(i64) = .empty;
    defer lines.deinit(gpa);
    try lines.ensureTotalCapacityPrecise(gpa, a.xs.items.len + b.xs.items.len + crossings.items.len);
    lines.appendSliceAssumeCapacity(a.xs.items);
    lines.appendSliceAssumeCapacity(b.xs.items);
    for (crossings.items) |c| lines.appendAssumeCapacity(c[0]);
    std.mem.sortUnstable(i64, lines.items, {}, std.sort.asc(i64));

    var pieces: std.ArrayList(trace.Piece) = .empty;
    defer pieces.deinit(gpa);
    try arrangement.piecesInto(gpa, frags.items, op, &pieces);
    frags.clearAndFree(gpa);
    try trace.link(gpa, pieces.items, lines.items, out);
}

/// Whether some vertex lies between grid points: an odd doubled coordinate.
pub fn offGrid(rings: *const Rings) bool {
    for (rings.xs.items) |c| if (@rem(c, 2) != 0) return true;
    for (rings.ys.items) |c| if (@rem(c, 2) != 0) return true;
    return false;
}

/// Every ring with each vertex between grid points snapped onto the grid,
/// into `out` (cleared and refilled), at doubled scale. Such a vertex is
/// where a rising and a falling 45-degree edge meet, at `(i + ½, j + ½)`; it
/// is replaced by the two grid points half a diagonal step from it, back
/// along its way in and on along its way out, joined by a unit axis edge:
/// the tip of the right angle is cut off. A convex corner loses a
/// quarter-unit triangle, a concave one gains one, and a pinch becomes a neck
/// one unit wide. The rings may then hold a slit or a vanished sliver, which
/// a pass through `combineInto` removes.
pub fn snapInto(gpa: Allocator, rings: *const Rings, out: *Rings) Allocator.Error!void {
    try out.reset(gpa);
    for (0..rings.count()) |k| {
        const lo, const hi = rings.range(k);
        const n = hi - lo;
        for (0..n) |i| {
            const x = rings.xs.items[lo + i];
            const y = rings.ys.items[lo + i];
            if (@rem(x, 2) == 0) {
                // A crossing is on the grid or at a half-grid point.
                assert(@rem(y, 2) == 0);
                try out.push(gpa, x, y);
                continue;
            }
            const back = lo + (i + n - 1) % n;
            const on = lo + (i + 1) % n;
            const in_x = std.math.sign(x - rings.xs.items[back]);
            const in_y = std.math.sign(y - rings.ys.items[back]);
            const out_x = std.math.sign(rings.xs.items[on] - x);
            const out_y = std.math.sign(rings.ys.items[on] - y);
            // Only two diagonals pass a half-grid point.
            assert(in_x != 0 and in_y != 0 and out_x != 0 and out_y != 0);
            try out.push(gpa, x - in_x, y - in_y);
            try out.push(gpa, x + out_x, y + out_y);
        }
        try out.closeRing(gpa);
    }
}

// ---- private ----

/// Every non-vertical edge of one operand, left end first, appended. Asserts
/// each is octilinear: a skew edge would cross others between grid points.
fn edgesInto(gpa: Allocator, rings: *const Rings, operand: u1, out: *std.ArrayList(Frag)) Allocator.Error!void {
    for (0..rings.count()) |k| {
        const lo, const hi = rings.range(k);
        for (lo..hi) |i| {
            const j = if (i + 1 == hi) lo else i + 1;
            const from = P{ rings.xs.items[i], rings.ys.items[i] };
            const to = P{ rings.xs.items[j], rings.ys.items[j] };
            if (from[0] == to[0]) continue;
            assert(from[1] == to[1] or @abs(to[1] - from[1]) == @abs(to[0] - from[0]));
            // Running toward +x, a ring's material is above.
            const forward = from[0] < to[0];
            var wind = [2]i32{ 0, 0 };
            wind[operand] = if (forward) 1 else -1;
            try out.append(gpa, .{ .p = if (forward) from else to, .q = if (forward) to else from, .wind = wind });
        }
    }
}

/// Where two edges cross at a point inside both, into `out` (cleared and
/// refilled); a crossing may be listed more than once. Two horizontal edges
/// never do, so the horizontals far from every 45-degree edge cost a filing.
fn crossingsInto(gpa: Allocator, edges: []const Frag, out: *std.ArrayList(P)) Allocator.Error!void {
    out.clearRetainingCapacity();
    const segs = try gpa.alloc([2]P, edges.len);
    defer gpa.free(segs);
    for (segs, edges) |*s, e| s.* = .{ e.p, e.q };
    var leaves: Leaves = .{};
    defer leaves.deinit(gpa);
    try leaves_mod.leavesInto(gpa, segs, null, &leaves);
    for (0..leaves.count()) |k| {
        const near = leaves.segments(k);
        for (near, 0..) |i, n| for (near[n + 1 ..]) |j| {
            if (crossing(segs[i], segs[j])) |at| try out.append(gpa, at);
        };
    }
}

/// Where two edges cross strictly inside both, or null: at doubled scale
/// always an integer point.
fn crossing(e: [2]P, f: [2]P) ?P {
    // `sign` answers in two bits, too few for the difference of two slopes.
    const se: i64 = std.math.sign(e[1][1] - e[0][1]);
    const sf: i64 = std.math.sign(f[1][1] - f[0][1]);
    if (se == sf) return null;
    // Heights at x = 0 of the lines: y = c + s x.
    const apart = (f[0][1] - sf * f[0][0]) - (e[0][1] - se * e[0][0]);
    const x = @divFloor(apart, se - sf);
    if (x <= @max(e[0][0], f[0][0]) or x >= @min(e[1][0], f[1][0])) return null;
    assert(x * (se - sf) == apart);
    return .{ x, e[0][1] + se * (x - e[0][0]) };
}
