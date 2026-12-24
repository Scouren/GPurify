//! Sizing a rectilinear layer against the form it replaced: every rectangle
//! of the slab decomposition grown, then merged. In: random figures with
//! holes, islands and pinches, half of them a filled frame with shapes cut
//! out, as an erosion's complement is. The figures a box fits in, against a
//! painted grid. Also the memory an erosion holds as the shapes in its frame
//! multiply, and that a box takes no complement.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const prop = testgen.prop;
const Rng = testgen.Rng;
const LayerRect = prop.LayerRect;
const fx = @import("fixture.zig");
const ValidatedLayer = geom.ValidatedLayer;

/// An operation that shrinks a layer's figures.
const Eroding = enum { sized, with_rect };

// ---- private ----

/// Rectangles drawn (layer 0) and cut away (layer 1) in `[0, side)²`.
fn generate(arena: Allocator, rng: *Rng) Allocator.Error![]const LayerRect {
    var rects: std.ArrayList(LayerRect) = .empty;
    const side = rng.range(4, 28);
    // A filled frame, its cuts reaching its border or not.
    const framed = rng.range(0, 2) == 0;
    if (framed) try rects.append(arena, .{ .layer = 0, .box = .{ -1, -1, side + 1, side + 1 } });
    for (0..2) |layer| {
        for (0..@intCast(rng.range(1, 24))) |_| {
            const x = rng.range(-1, side);
            const y = rng.range(-1, side);
            const reach = rng.range(2, if (framed) 6 else side + 1);
            try rects.append(arena, .{ .layer = @intCast(layer), .box = .{ x, y, x + rng.range(1, reach), y + rng.range(1, reach) } });
        }
    }
    return rects.items;
}

/// The drawn rectangles less the cuts, merged.
fn figureOf(arena: Allocator, rects: []const LayerRect) !ValidatedLayer {
    var lb: testgen.shapes.LayoutBuilder = .init(2);
    for (rects) |r| _ = try lb.rect(arena, r.layer, r.box[0], r.box[1], r.box[2], r.box[3]);
    var store: geom.GeometryStore = .empty;
    var ids: testgen.shapes.Ids = .{};
    try lb.finish(arena, &store, &ids);
    var drawn: ValidatedLayer = .empty;
    var cuts: ValidatedLayer = .empty;
    try testing.expectEqual(null, try geom.view.validateLayer(arena, &store, @fromBackingInt(@as(u16, 0)), .rectilinear, &drawn));
    try testing.expectEqual(null, try geom.view.validateLayer(arena, &store, @fromBackingInt(@as(u16, 1)), .rectilinear, &cuts));
    var figure: ValidatedLayer = .empty;
    try geom.boolean.subtractionInto(arena, &drawn, &cuts, &figure);
    return figure;
}

fn sizes(arena: Allocator, rects: []const LayerRect, why: *prop.Why) anyerror!void {
    const figure = try figureOf(arena, rects);
    for ([_][2]i64{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 1 }, .{ 0, 3 }, .{ 3, 0 }, .{ 4, 4 }, .{ -1, -1 }, .{ -1, -2 }, .{ 0, -1 }, .{ -3, 0 } }) |d| {
        var got: ValidatedLayer = .empty;
        try geom.derive.sizedInto(arena, &figure, d[0], d[1], &got);
        var want: ValidatedLayer = .empty;
        try sizedByRectangles(arena, &figure, d[0], d[1], &want);
        // Both polygon by polygon: an outer, then its holes.
        const have = try fx.ringsOf(arena, &got);
        const need = try fx.ringsOf(arena, &want);
        inline for (.{ "start", "xs", "ys" }) |column| {
            const h = @field(have, column).items;
            const n = @field(need, column).items;
            if (!std.mem.eql(@TypeOf(h[0]), h, n)) return why.fail("sized({d}, {d}): {s} is {any}, wanted {any}", .{ d[0], d[1], column, h, n });
        }
    }
}

fn fits(arena: Allocator, rects: []const LayerRect, why: *prop.Why) anyerror!void {
    const figure = try figureOf(arena, rects);
    const flags = try arena.alloc(bool, figure.len());
    for ([_][2]i64{ .{ 1, 1 }, .{ 2, 1 }, .{ 2, 2 }, .{ 1, 4 }, .{ 3, 5 }, .{ 7, 3 } }) |box| {
        for (flags, 0..) |*f, i| f.* = try holdsBox(arena, figure.get(@intCast(i)), box) or try holdsBox(arena, figure.get(@intCast(i)), .{ box[1], box[0] });
        for ([_]bool{ true, false }) |keep| {
            var got: ValidatedLayer = .empty;
            try geom.derive.withRectInto(arena, &figure, box[0], box[1], keep, &got);
            var want: ValidatedLayer = .empty;
            const chosen = try arena.alloc(bool, flags.len);
            for (chosen, flags) |*c, f| c.* = f == keep;
            try figure.selectInto(arena, chosen, &want);
            const have = try fx.ringsOf(arena, &got);
            const need = try fx.ringsOf(arena, &want);
            if (!std.mem.eql(i64, have.xs.items, need.xs.items) or !std.mem.eql(i64, have.ys.items, need.ys.items))
                return why.fail("with_rect({d} x {d}), keep {}: {d} figures, wanted {d}", .{ box[0], box[1], keep, got.len(), want.len() });
        }
    }
}

/// The unit cells of `b` that the polygons cover, each read by even-odd
/// crossings of their vertical edges, row by row from below.
fn paint(arena: Allocator, polys: []const geom.Polygon, b: geom.Bbox) ![]bool {
    const w: usize = @intCast(b.width());
    const cells = try arena.alloc(bool, w * @as(usize, @intCast(b.height())));
    @memset(cells, false);
    for (polys) |p| for (0..p.ringCount()) |k| {
        const r = p.ring(@intCast(k));
        for (r.xs, r.ys, 0..) |x, y, i| {
            const j = (i + 1) % r.xs.len;
            if (r.xs[j] != x) continue;
            // Every cell right of the edge, in the rows it spans.
            var row = @min(y, r.ys[j]);
            while (row < @max(y, r.ys[j])) : (row += 1) {
                const at: usize = @intCast(row - b.ylo);
                for (cells[at * w ..][@intCast(x - b.xlo)..w]) |*c| c.* = !c.*;
            }
        }
    };
    return cells;
}

/// Whether some whole-unit place puts every unit cell of the box in `p`.
fn holdsBox(arena: Allocator, p: geom.Polygon, box: [2]i64) !bool {
    const b = p.bbox();
    const w: usize = @intCast(b.width());
    const h: usize = @intCast(b.height());
    const cells = try paint(arena, &.{p}, b);
    const bw: usize = @intCast(box[0]);
    const bh: usize = @intCast(box[1]);
    if (bw > w or bh > h) return false;
    for (0..h - bh + 1) |y0| for (0..w - bw + 1) |x0| {
        const full = for (y0..y0 + bh) |y| {
            if (std.mem.indexOfScalar(bool, cells[y * w ..][x0 .. x0 + bw], false) != null) break false;
        } else true;
        if (full) return true;
    };
    return false;
}

/// Fails unless `got` is `figure` shrunk by `by`: a painted cell stays when
/// every cell within `by` of it, along each axis, is painted.
fn expectShrunk(arena: Allocator, figure: *const ValidatedLayer, by: [2]i64, got: *const ValidatedLayer) !void {
    var frame = geom.Bbox.empty;
    for (figure.bboxes()) |b| frame = frame.merge(b);
    frame = .{ .xlo = frame.xlo - by[0], .ylo = frame.ylo - by[1], .xhi = frame.xhi + by[0], .yhi = frame.yhi + by[1] };
    const w: usize = @intCast(frame.width());
    var painted: [2][]bool = undefined;
    for (&painted, [2]*const ValidatedLayer{ figure, got }) |*cells, layer| {
        const polys = try arena.alloc(geom.Polygon, layer.len());
        for (polys, 0..) |*p, i| p.* = layer.get(@intCast(i));
        cells.* = try paint(arena, polys, frame);
    }
    const dx: usize = @intCast(by[0]);
    const dy: usize = @intCast(by[1]);
    for (painted[1], 0..) |has, at| {
        const x = at % w;
        const y = at / w;
        const stays = x >= dx and x + dx < w and y >= dy and (y + dy + 1) * w <= painted[0].len and for (y - dy..y + dy + 1) |row| {
            if (std.mem.indexOfScalar(bool, painted[0][row * w ..][x - dx .. x + dx + 1], false) != null) break false;
        } else true;
        try testing.expectEqual(stays, has);
    }
}

/// `geom.derive.sizedInto` as it was.
fn sizedByRectangles(gpa: Allocator, a: *const ValidatedLayer, dx: i64, dy: i64, out: *ValidatedLayer) !void {
    if (dx >= 0 and dy >= 0) return grownByRectangles(gpa, a, dx, dy, out);
    if (a.len() == 0) return geom.derive.mergeInto(gpa, a, out);
    var extent = geom.Bbox.empty;
    for (a.bboxes()) |b| extent = extent.merge(b);
    // The complement within a frame the growing cannot cross.
    var frame: ValidatedLayer = .empty;
    try geom.derive.boxesInto(gpa, &.{.{ .xlo = extent.xlo + dx, .ylo = extent.ylo + dy, .xhi = extent.xhi - dx, .yhi = extent.yhi - dy }}, &frame);
    var outside: ValidatedLayer = .empty;
    try geom.boolean.subtractionInto(gpa, &frame, a, &outside);
    var eaten: ValidatedLayer = .empty;
    try grownByRectangles(gpa, &outside, -dx, -dy, &eaten);
    try geom.boolean.subtractionInto(gpa, a, &eaten, out);
}

fn grownByRectangles(gpa: Allocator, a: *const ValidatedLayer, dx: i64, dy: i64, out: *ValidatedLayer) !void {
    var boxes: std.ArrayList(geom.Bbox) = .empty;
    var start: std.ArrayList(u32) = .empty;
    try geom.rects.decomposeInto(gpa, a, &boxes, &start);
    for (boxes.items) |*b| b.* = .{ .xlo = b.xlo - dx, .ylo = b.ylo - dy, .xhi = b.xhi + dx, .yhi = b.yhi + dy };
    var raw: ValidatedLayer = .empty;
    try geom.derive.boxesInto(gpa, boxes.items, &raw);
    try geom.derive.mergeInto(gpa, &raw, out);
}

/// Bytes live at once at most while `op` reads `side x side` bars, over the
/// bars: `side` columns of them, each bar one unit right of the one below, so
/// a column's bars all lie over one x and have no edge at the same one. A
/// `stepped` bar is one unit taller over its left half, so it is no box and
/// is shrunk by way of the complement.
fn erosionBytesPerBar(op: Eroding, side: usize, stepped: bool) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const boxes = try arena_state.allocator().alloc(geom.Bbox, 2 * side * side);
    const width: i64 = @intCast(2 * side);
    for (boxes[0 .. side * side], boxes[side * side ..], 0..) |*b, *step, n| {
        const x = 4 * width * @as(i64, @intCast(n / side)) + @as(i64, @intCast(n % side));
        const y = 100 * @as(i64, @intCast(n % side));
        b.* = .{ .xlo = x, .ylo = y, .xhi = x + width, .yhi = y + 20 };
        step.* = .{ .xlo = x, .ylo = y + 20, .xhi = x + @divExact(width, 2), .yhi = y + 21 };
    }
    var drawn: ValidatedLayer = .empty;
    try geom.derive.boxesInto(arena_state.allocator(), boxes[0..if (stepped) boxes.len else side * side], &drawn);
    var bars: ValidatedLayer = .empty;
    try geom.derive.mergeInto(arena_state.allocator(), &drawn, &bars);
    var counting: testgen.Counting = .{ .child = testing.allocator };
    const gpa = counting.allocator();
    var out: ValidatedLayer = .empty;
    defer out.deinit(gpa);
    switch (op) {
        .sized => try geom.derive.sizedInto(gpa, &bars, -5, -5, &out),
        // It fits lying down and not standing up.
        .with_rect => try geom.derive.withRectInto(gpa, &bars, width, 20, true, &out),
    }
    try testing.expectEqual(@as(usize, side * side), out.len());
    const half = @divExact(width, 2);
    const area: i64 = switch (op) {
        .sized => 10 * (width - 10) + if (stepped) @max(half - 10, 0) else 0,
        .with_rect => 20 * width + if (stepped) half else 0,
    };
    try testing.expectEqual(@as(i128, area) * @as(i128, @intCast(side * side)), fx.totalArea(&out));
    return counting.peak / (side * side);
}

// ---- tests ----

test "sizing gives the rings of its rectangles grown one by one" {
    // Oracle: reference implementation, the former one: the figure's slab
    // rectangles, each grown, merged; an erosion by way of the complement.
    try prop.check(fx.gpa, []const LayerRect, "sizing_rectilinear", 400, &.{}, generate, prop.shrinkRects, sizes);
}

test "a box fits where a painted grid has room for it" {
    // Oracle: brute force on another representation. Each figure painted as
    // unit cells by even-odd crossings, and the box tried at every place,
    // either way round.
    try prop.check(fx.gpa, []const LayerRect, "with_rect", 300, &.{}, generate, prop.shrinkRects, fits);
}

test "an erosion's memory grows as its shapes" {
    // Oracle: a count of live bytes through the erosion's allocator, 8 x 8
    // bars and then 64 x 64. A table with a row per boundary edge keeps its
    // bytes per bar. One with a row per slab rectangle of the complement has
    // two slabs a bar, each cut by a column's bars: 8 times the bytes a bar.
    for (std.enums.values(Eroding)) |op| {
        const few = try erosionBytesPerBar(op, 8, true);
        const many = try erosionBytesPerBar(op, 64, true);
        try testing.expect(many <= 2 * few);
    }
}

test "a box is shrunk without its complement" {
    // Oracle: a count of live bytes, relative. A box is one ring in and at
    // most one out; a stepped bar's complement grows a ring for each of its
    // six edges and one for the hole, so it needs over three times the bytes.
    for (std.enums.values(Eroding)) |op| {
        const box = try erosionBytesPerBar(op, 64, false);
        const bar = try erosionBytesPerBar(op, 64, true);
        if (3 * box > bar) {
            std.debug.print("{t}: {d} bytes a box, {d} a stepped bar\n", .{ op, box, bar });
            return error.TestUnexpectedResult;
        }
    }
}

test "boxes that meet shrink as one figure, and a box to nothing at its half" {
    // Oracle: the former method's rings, and a painted grid. Each layout
    // holds 10 x 6 boxes, so (5, _) and (_, 3) leave a box no width or no
    // height, and (4, 2) leaves it 2 x 2.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Rects = []const [4]i64;
    const layouts = [_]struct { figures: u32, drawn: Rects, cut: Rects = &.{} }{
        .{ .figures = 1, .drawn = &.{.{ 0, 0, 10, 6 }} },
        // One wider and one taller by a unit: what is left is a unit across.
        .{ .figures = 2, .drawn = &.{ .{ 0, 0, 11, 7 }, .{ 20, 0, 30, 6 } } },
        // Side by side, on top of each other, overlapping: one figure.
        .{ .figures = 1, .drawn = &.{ .{ 0, 0, 10, 6 }, .{ 10, 0, 20, 6 } } },
        .{ .figures = 1, .drawn = &.{ .{ 0, 0, 10, 6 }, .{ 0, 6, 10, 12 } } },
        .{ .figures = 1, .drawn = &.{ .{ 0, 0, 10, 6 }, .{ 4, 0, 14, 6 } } },
        .{ .figures = 1, .drawn = &.{ .{ 0, 0, 10, 6 }, .{ 10, 3, 20, 9 } } },
        // Two at a corner, beside one alone.
        .{ .figures = 2, .drawn = &.{ .{ 0, 0, 10, 6 }, .{ 10, 6, 20, 12 }, .{ 30, 0, 40, 6 } } },
        // One in the hole of a frame, one a unit from it.
        .{ .figures = 3, .drawn = &.{ .{ 0, 0, 40, 30 }, .{ 41, 0, 51, 6 } }, .cut = &.{ .{ 10, 10, 30, 11 }, .{ 10, 11, 11, 20 }, .{ 21, 11, 30, 20 }, .{ 10, 17, 30, 20 } } },
    };
    for (layouts) |l| {
        var rects: std.ArrayList(LayerRect) = .empty;
        for ([2]Rects{ l.drawn, l.cut }, 0..) |list, layer| for (list) |box| try rects.append(arena, .{ .layer = @intCast(layer), .box = box });
        const figure = try figureOf(arena, rects.items);
        try testing.expectEqual(l.figures, figure.len());
        for ([_][2]i64{ .{ 1, 1 }, .{ 4, 2 }, .{ 5, 2 }, .{ 4, 3 }, .{ 5, 3 }, .{ 0, 2 }, .{ 0, 3 }, .{ 4, 0 }, .{ 5, 0 }, .{ 6, 1 } }) |by| {
            var got: ValidatedLayer = .empty;
            try geom.derive.sizedInto(arena, &figure, -by[0], -by[1], &got);
            try expectShrunk(arena, &figure, by, &got);
            var want: ValidatedLayer = .empty;
            try sizedByRectangles(arena, &figure, -by[0], -by[1], &want);
            const have = try fx.ringsOf(arena, &got);
            const need = try fx.ringsOf(arena, &want);
            inline for (.{ "start", "xs", "ys" }) |column| try testing.expectEqualSlices(std.meta.Elem(@TypeOf(@field(have, column).items)), @field(need, column).items, @field(have, column).items);
        }
        for ([_][2]i64{ .{ 10, 6 }, .{ 6, 10 }, .{ 11, 6 }, .{ 10, 7 }, .{ 7, 11 }, .{ 9, 6 } }) |box| {
            var held: u32 = 0;
            for (0..figure.len()) |i| {
                const p = figure.get(@intCast(i));
                held += @intFromBool(try holdsBox(arena, p, box) or try holdsBox(arena, p, .{ box[1], box[0] }));
            }
            var got: ValidatedLayer = .empty;
            try geom.derive.withRectInto(arena, &figure, box[0], box[1], true, &got);
            try testing.expectEqual(held, got.len());
        }
    }
}

test "growing holds its rings once" {
    // Oracle: relative, a count of live bytes. Growing apart boxes merges one
    // ring a box, and so does merging the boxes as they are; the layer read
    // is not counted in either.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const boxes = try arena_state.allocator().alloc(geom.Bbox, 4096);
    for (boxes, 0..) |*b, n| {
        const x = 100 * @as(i64, @intCast(n / 64)) + @as(i64, @intCast(n % 64));
        const y = 100 * @as(i64, @intCast(n % 64));
        b.* = .{ .xlo = x, .ylo = y, .xhi = x + 20, .yhi = y + 20 };
    }
    var a: ValidatedLayer = .empty;
    try geom.derive.boxesInto(arena_state.allocator(), boxes, &a);
    var peak: [2]usize = undefined;
    for (&peak, [_]bool{ false, true }) |*p, grow| {
        var counting: testgen.Counting = .{ .child = testing.allocator };
        const gpa = counting.allocator();
        var out: ValidatedLayer = .empty;
        defer out.deinit(gpa);
        if (grow) try geom.derive.sizedInto(gpa, &a, 5, 5, &out) else try geom.derive.mergeInto(gpa, &a, &out);
        try testing.expectEqual(@as(usize, boxes.len), out.len());
        p.* = counting.peak;
    }
    if (peak[1] > peak[0] + peak[0] / 8) {
        std.debug.print("growing holds {d} bytes, merging {d}\n", .{ peak[1], peak[0] });
        return error.TestUnexpectedResult;
    }
}
