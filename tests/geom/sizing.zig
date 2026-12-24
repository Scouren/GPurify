//! Sizing a rectilinear layer against the form it replaced: every rectangle
//! of the slab decomposition grown, then merged. In: random figures with
//! holes, islands and pinches, half of them a filled frame with shapes cut
//! out, as an erosion's complement is. The figures a box fits in, against a
//! painted grid. Also the memory an erosion holds as the shapes in its frame
//! multiply.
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

/// An operation that reads a layer's complement.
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

/// Whether some whole-unit place puts every unit cell of the box in `p`,
/// each cell read by even-odd crossings of `p`'s vertical edges.
fn holdsBox(arena: Allocator, p: geom.Polygon, box: [2]i64) !bool {
    const b = p.bbox();
    const w: usize = @intCast(b.width());
    const h: usize = @intCast(b.height());
    const cells = try arena.alloc(bool, w * h);
    @memset(cells, false);
    for (0..p.ringCount()) |k| {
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
    }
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
/// a column's bars all lie over one x and have no edge at the same one.
fn erosionBytesPerBar(op: Eroding, side: usize) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const boxes = try arena_state.allocator().alloc(geom.Bbox, side * side);
    const width: i64 = @intCast(2 * side);
    for (boxes, 0..) |*b, n| {
        const x = 4 * width * @as(i64, @intCast(n / side)) + @as(i64, @intCast(n % side));
        const y = 100 * @as(i64, @intCast(n % side));
        b.* = .{ .xlo = x, .ylo = y, .xhi = x + width, .yhi = y + 20 };
    }
    var bars: ValidatedLayer = .empty;
    try geom.derive.boxesInto(arena_state.allocator(), boxes, &bars);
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
    const area: i64 = switch (op) {
        .sized => 10 * (width - 10),
        .with_rect => 20 * width,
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
        const few = try erosionBytesPerBar(op, 8);
        const many = try erosionBytesPerBar(op, 64);
        try testing.expect(many <= 2 * few);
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
