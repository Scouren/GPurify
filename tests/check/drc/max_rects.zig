//! `drc.max_rects` (D12, D14): the maximal rectangles of a rectilinear
//! figure. Held to hand-drawn figures and to a brute-force reference: the
//! union painted on the grid of every box side, every grid rectangle that
//! is wholly painted and cannot grow by one grid step on any side. It
//! shares no code with the slab sweep.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const Bbox = geom.Bbox;
const Rng = testgen.Rng;
const gpa = testing.allocator;

// ---- private ----

fn box(xlo: i64, ylo: i64, xhi: i64, yhi: i64) Bbox {
    return .{ .xlo = xlo, .ylo = ylo, .xhi = xhi, .yhi = yhi };
}

fn lessBox(_: void, x: Bbox, y: Bbox) bool {
    const kx = [4]i64{ x.xlo, x.ylo, x.xhi, x.yhi };
    const ky = [4]i64{ y.xlo, y.ylo, y.xhi, y.yhi };
    return std.mem.order(i64, &kx, &ky) == .lt;
}

/// The kernel's maximal rectangles of `boxes`, sorted.
fn maximal(boxes: []const Bbox) ![]Bbox {
    var out: std.ArrayList(Bbox) = .empty;
    errdefer out.deinit(gpa);
    try check.drc.max_rects.maximalInto(gpa, boxes, &out);
    std.mem.sortUnstable(Bbox, out.items, {}, lessBox);
    return out.toOwnedSlice(gpa);
}

/// The reference: paint the union on the grid of every side, then keep
/// each wholly painted grid rectangle that no one-step growth keeps
/// painted.
fn reference(boxes: []const Bbox) ![]Bbox {
    var xs: std.ArrayList(i64) = .empty;
    defer xs.deinit(gpa);
    var ys: std.ArrayList(i64) = .empty;
    defer ys.deinit(gpa);
    for (boxes) |b| {
        try xs.appendSlice(gpa, &.{ b.xlo, b.xhi });
        try ys.appendSlice(gpa, &.{ b.ylo, b.yhi });
    }
    const gx = try unique(xs.items);
    const gy = try unique(ys.items);
    const nx = gx.len - 1;
    const ny = gy.len - 1;
    const paint = try gpa.alloc(bool, nx * ny);
    defer gpa.free(paint);
    for (0..ny) |j| for (0..nx) |i| {
        const cx = gx[i] * 2 + 1;
        const cy = gy[j] * 2 + 1;
        var in = false;
        for (boxes) |b| in = in or (b.xlo * 2 < cx and cx < b.xhi * 2 and b.ylo * 2 < cy and cy < b.yhi * 2);
        paint[j * nx + i] = in;
    };
    var out: std.ArrayList(Bbox) = .empty;
    errdefer out.deinit(gpa);
    for (0..nx) |x0| for (x0 + 1..nx + 1) |x1| for (0..ny) |y0| for (y0 + 1..ny + 1) |y1| {
        if (!full(paint, nx, x0, x1, y0, y1)) continue;
        const grows = (x0 > 0 and full(paint, nx, x0 - 1, x1, y0, y1)) or
            (x1 < nx and full(paint, nx, x0, x1 + 1, y0, y1)) or
            (y0 > 0 and full(paint, nx, x0, x1, y0 - 1, y1)) or
            (y1 < ny and full(paint, nx, x0, x1, y0, y1 + 1));
        if (!grows) try out.append(gpa, box(gx[x0], gy[y0], gx[x1], gy[y1]));
    };
    std.mem.sortUnstable(Bbox, out.items, {}, lessBox);
    return out.toOwnedSlice(gpa);
}

fn full(paint: []const bool, nx: usize, x0: usize, x1: usize, y0: usize, y1: usize) bool {
    for (y0..y1) |j| for (x0..x1) |i| if (!paint[j * nx + i]) return false;
    return true;
}

/// Sorted distinct values of `v`, in place.
fn unique(v: []i64) ![]i64 {
    std.mem.sortUnstable(i64, v, {}, std.sort.asc(i64));
    var n: usize = 0;
    for (v) |x| if (n == 0 or v[n - 1] != x) {
        v[n] = x;
        n += 1;
    };
    return v[0..n];
}

fn expectMaximal(boxes: []const Bbox, want: []const Bbox) !void {
    const got = try maximal(boxes);
    defer gpa.free(got);
    const sorted = try gpa.dupe(Bbox, want);
    defer gpa.free(sorted);
    std.mem.sortUnstable(Bbox, sorted, {}, lessBox);
    try testing.expectEqualSlices(Bbox, sorted, got);
}

// ---- tests ----

test "an L, a U and a ring are their arms" {
    // Oracle: hand-drawn figures whose maximal rectangles are read off the
    // drawing: an L is its two arms, each through the shared corner square;
    // a U its two legs and its base; a square ring (four boxes) its four
    // sides; a box drawn as two overlapping halves is the box.
    try expectMaximal(&.{ box(0, 0, 100, 20), box(0, 20, 20, 100) }, &.{ box(0, 0, 100, 20), box(0, 0, 20, 100) });
    try expectMaximal(&.{ box(0, 0, 20, 100), box(20, 0, 80, 20), box(80, 0, 100, 100) }, &.{ box(0, 0, 20, 100), box(0, 0, 100, 20), box(80, 0, 100, 100) });
    try expectMaximal(&.{ box(0, 0, 30, 10), box(0, 20, 30, 30), box(0, 10, 10, 20), box(20, 10, 30, 20) }, &.{ box(0, 0, 30, 10), box(0, 20, 30, 30), box(0, 0, 10, 30), box(20, 0, 30, 30) });
    try expectMaximal(&.{ box(0, 0, 60, 40), box(40, 0, 100, 40) }, &.{box(0, 0, 100, 40)});
}

test "a step whose corner rectangle is bounded far away" {
    // Oracle: hand-drawn. A block [1200,3000]x[-500,5000] with a notch
    // [3000,4000]x[600,5000] beside it: the block, and the wide rectangle
    // over the notch whose lower-left corner (1200, 600) is no vertex of
    // the figure. Boxes that touch at a corner only stay two figures' worth
    // of rectangles; a zero-area box adds nothing.
    try expectMaximal(&.{ box(1200, -500, 3000, 5000), box(3000, 600, 4000, 5000) }, &.{ box(1200, -500, 3000, 5000), box(1200, 600, 4000, 5000) });
    try expectMaximal(&.{ box(0, 0, 10, 10), box(10, 10, 20, 20), box(5, 5, 5, 30) }, &.{ box(0, 0, 10, 10), box(10, 10, 20, 20) });
}

test "random unions: the slab sweep equals the painted-grid reference" {
    // Oracle: the module doc's brute-force reference over 300 random
    // unions of up to 7 overlapping boxes on a coarse grid.
    var rng = Rng.init(0xD14);
    var total: usize = 0;
    for (0..300) |_| {
        var boxes: std.ArrayList(Bbox) = .empty;
        defer boxes.deinit(gpa);
        const count = rng.range(1, 7);
        for (0..@intCast(count)) |_| {
            const x = rng.range(0, 8) * 10;
            const y = rng.range(0, 8) * 10;
            try boxes.append(gpa, box(x, y, x + rng.range(1, 5) * 10, y + rng.range(1, 5) * 10));
        }
        const got = try maximal(boxes.items);
        defer gpa.free(got);
        const want = try reference(boxes.items);
        defer gpa.free(want);
        try testing.expectEqualSlices(Bbox, want, got);
        total += got.len;
    }
    try testing.expect(total > 600);
}
