//! Track masks and the SADP cut mask (D41, D43) against hand-derived
//! masks, the tiling of the windows (the masks are the layer, disjoint),
//! and the conservation of each track's length between lines and cuts.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const fx = @import("fixture.zig");
const gpa = fx.gpa;
const derive = geom.derive;
const DbuArea = geom.DbuArea;
const ValidatedLayer = geom.ValidatedLayer;
const Rng = @import("testgen").Rng;

const Box = [4]i64;

/// Horizontal tracks 20 apart, track 0 at y = 10.
const grid: derive.Grid = .{ .vertical = false, .pitch = 20, .offset = 10 };

// ---- private ----

fn boxRing(b: Box) [4][2]i64 {
    return .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
}

/// A merged layer of CCW rectangles.
fn rects(boxes: []const Box) !ValidatedLayer {
    const rings = try gpa.alloc([4][2]i64, boxes.len);
    defer gpa.free(rings);
    const refs = try gpa.alloc([]const [2]i64, boxes.len);
    defer gpa.free(refs);
    for (boxes, rings, refs) |b, *r, *ref| {
        r.* = boxRing(b);
        ref.* = r;
    }
    return fx.layerOf(refs, .rectilinear, true);
}

/// The two regions are one: neither has area the other lacks.
fn same(got: *const ValidatedLayer, want: *const ValidatedLayer) !void {
    var d = try fx.run(.not, got, want);
    defer d.deinit(gpa);
    try testing.expectEqual(@as(DbuArea, 0), fx.totalArea(&d));
    var e = try fx.run(.not, want, got);
    defer e.deinit(gpa);
    try testing.expectEqual(@as(DbuArea, 0), fx.totalArea(&e));
}

/// A line 10 wide along x on track `k`, from `x0` to `x1`.
fn line(k: i64, x0: i64, x1: i64) Box {
    return .{ x0, 10 + 20 * k - 5, x1, 10 + 20 * k + 5 };
}

// ---- tests ----

test "SAQP tracks take masks a b c b, and alternate tracks two masks" {
    // Oracle: hand-derived from the a b c b sequence (Kodama et al.,
    // ASP-DAC 2013): tracks 0 and 4 core, 1, 3 and 5 the first spacer's,
    // 2 the gap's; alternating, the even tracks and the odd.
    var lines: [6]Box = undefined;
    for (&lines, 0..) |*l, k| l.* = line(@intCast(k), 0, 100);
    var l = try rects(&lines);
    defer l.deinit(gpa);
    const saqp = [3][]const Box{ &.{ lines[0], lines[4] }, &.{ lines[1], lines[3], lines[5] }, &.{lines[2]} };
    for (saqp, 0..) |want_boxes, m| {
        var got: ValidatedLayer = .empty;
        defer got.deinit(gpa);
        try derive.trackMaskInto(gpa, &l, grid, .saqp, @intCast(m), &got);
        var want = try rects(want_boxes);
        defer want.deinit(gpa);
        try same(&got, &want);
    }
    const alternate = [2][]const Box{ &.{ lines[0], lines[2], lines[4] }, &.{ lines[1], lines[3], lines[5] } };
    for (alternate, 0..) |want_boxes, m| {
        var got: ValidatedLayer = .empty;
        defer got.deinit(gpa);
        try derive.trackMaskInto(gpa, &l, grid, .alternate, @intCast(m), &got);
        var want = try rects(want_boxes);
        defer want.deinit(gpa);
        try same(&got, &want);
    }
}

test "the track masks of any layer are disjoint and together the layer" {
    // Oracle: the windows tile the plane: by boolean area, the masks'
    // union is the layer and no two share area, under either scheme, on
    // random layouts and grids (figures astride windows included).
    var rng = Rng.init(0x2041);
    for (0..60) |_| {
        var boxes: [8]Box = undefined;
        const n: usize = @intCast(rng.range(1, 9));
        for (boxes[0..n]) |*b| {
            const x = rng.range(-50, 50);
            const y = rng.range(-50, 50);
            b.* = .{ x, y, x + rng.range(1, 40), y + rng.range(1, 40) };
        }
        var l = try rects(boxes[0..n]);
        defer l.deinit(gpa);
        const g: derive.Grid = .{ .vertical = rng.range(0, 2) == 1, .pitch = rng.range(1, 30), .offset = rng.range(-20, 20) };
        for ([_]derive.TrackScheme{ .alternate, .saqp }) |scheme| {
            var masks: [3]ValidatedLayer = .{ .empty, .empty, .empty };
            defer for (&masks) |*m| m.deinit(gpa);
            var all: ValidatedLayer = .empty;
            defer all.deinit(gpa);
            var sum: DbuArea = 0;
            for (masks[0..scheme.masks()], 0..) |*m, k| {
                try derive.trackMaskInto(gpa, &l, g, scheme, @intCast(k), m);
                sum += fx.totalArea(m);
                var next = try fx.run(.@"or", &all, m);
                std.mem.swap(ValidatedLayer, &all, &next);
                next.deinit(gpa);
            }
            try same(&all, &l);
            try testing.expectEqual(fx.totalArea(&l), sum);
        }
    }
}

test "SADP cuts end the lines on a track and span the gaps between them" {
    // Oracle: hand-derived. On track 0, lines [0, 40], [60, 100] and
    // [130, 150]: cuts [40, 60] and [100, 130], each the line's 10 across
    // grown by 2 each side (14): 280 + 420. Track 1's one line needs none.
    var l = try rects(&.{ line(0, 0, 40), line(0, 60, 100), line(0, 130, 150), line(1, 0, 100) });
    defer l.deinit(gpa);
    var got: ValidatedLayer = .empty;
    defer got.deinit(gpa);
    try derive.trackCutsInto(gpa, &l, grid, 2, &got);
    var want = try rects(&.{ .{ 40, 3, 60, 17 }, .{ 100, 3, 130, 17 } });
    defer want.deinit(gpa);
    try same(&got, &want);
    try testing.expectEqual(@as(DbuArea, 700), fx.totalArea(&got));
}

test "SADP cuts refuse a line off the grid and a figure that is no rectangle" {
    // Oracle: the spec: only a rectangle centred on a track has a track to
    // cut; anything else is `Invalid`, never a guess.
    var off = try rects(&.{ line(0, 0, 40), .{ 60, 6, 100, 16 } });
    defer off.deinit(gpa);
    var got: ValidatedLayer = .empty;
    defer got.deinit(gpa);
    try testing.expectError(error.Invalid, derive.trackCutsInto(gpa, &off, grid, 0, &got));
    var ell = try rects(&.{ line(0, 0, 40), .{ 30, 15, 40, 40 } });
    defer ell.deinit(gpa);
    try testing.expectError(error.Invalid, derive.trackCutsInto(gpa, &ell, grid, 0, &got));
}

test "each track's lines and cuts fill it from its first line's start to its last line's end" {
    // Oracle: conservation of length: with no extension, the cuts and the
    // lines are disjoint and together cover, per track, the span of its
    // lines; summed, the areas agree.
    var rng = Rng.init(0x2043);
    for (0..60) |_| {
        var boxes: std.ArrayList(Box) = .empty;
        defer boxes.deinit(gpa);
        var hull: DbuArea = 0;
        for (0..@as(usize, @intCast(rng.range(1, 6)))) |k| {
            var x = rng.range(0, 20);
            const first = x;
            var last = x;
            for (0..@as(usize, @intCast(rng.range(1, 5)))) |_| {
                const len = rng.range(1, 30);
                try boxes.append(gpa, line(@intCast(k), x, x + len));
                last = x + len;
                x += len + rng.range(1, 25);
            }
            hull += 10 * (last - first);
        }
        var l = try rects(boxes.items);
        defer l.deinit(gpa);
        var cuts: ValidatedLayer = .empty;
        defer cuts.deinit(gpa);
        try derive.trackCutsInto(gpa, &l, grid, 0, &cuts);
        var both = try fx.run(.@"and", &l, &cuts);
        defer both.deinit(gpa);
        try testing.expectEqual(@as(DbuArea, 0), fx.totalArea(&both));
        try testing.expectEqual(hull, fx.totalArea(&l) + fx.totalArea(&cuts));
    }
}
