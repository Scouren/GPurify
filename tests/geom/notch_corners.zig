//! Notches between two corners of one figure (`width.narrowestUnder`,
//! `width.narrowestPair2`, `width.narrowestPairAny` under `.notch`).
//!
//! Oracle: a brute-force scan of the drawn cells: a figure's notch is the
//! least distance between a cell side with nothing beyond it and one that
//! faces it from another cell, read from the cells and never from the merged
//! polygon; hand-worked pictures; the law of a turn by 45 degrees; and
//! hand-derived slanted figures. KLayout's own `notch` is the second checker
//! (tests/check/drc/klayout_notch.zig).

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const prop = testgen.prop;
const Rng = testgen.Rng;
const fx = @import("fixture.zig");
const gpa = fx.gpa;
const width = geom.width;
const Twice = geom.ops.Twice;

const Ring = []const [2]i64;
/// The side of a cell, and of the grid of cells a structure is drawn on.
const s: i64 = 10;
const side: usize = 9;
const far: i64 = 10_000;
const Grid = [side][side]bool;

// ---- private ----

fn has(g: *const Grid, x: usize, y: usize) bool {
    return x < side and y < side and g[y][x];
}

/// The squared gap between two runs of cells apart by `across` cells one way
/// and `along` the other: none along when they share a stretch, a corner or
/// lie in neighbouring columns.
fn apart2(across: usize, from: usize, to: usize) i64 {
    const steps: i64 = @intCast(@max(from, to) - @min(from, to));
    const along = @max(0, steps - 1) * s;
    const over = @as(i64, @intCast(across)) * s;
    return over * over + along * along;
}

/// Whether the side of open cell `(x, y)` towards `(dx, dy)` looks at cell
/// `(u, v)`: straight across, or past a corner of the figure, both cells one
/// step along towards it empty. A side that goes on there is nearer further
/// on, and one that ends at a wall sees nothing behind it.
fn sees(g: *const Grid, x: usize, y: usize, dx: i64, dy: i64, u: usize, v: usize) bool {
    const at = [2]i64{ @intCast(x), @intCast(y) };
    const to = [2]i64{ @intCast(u), @intCast(v) };
    const step: [2]i64 = if (dx != 0) .{ 0, std.math.sign(to[1] - at[1]) } else .{ std.math.sign(to[0] - at[0]), 0 };
    if (step[0] == 0 and step[1] == 0) return true;
    return !filled(g, at[0] + step[0], at[1] + step[1]) and !filled(g, at[0] + dx + step[0], at[1] + dy + step[1]);
}

fn filled(g: *const Grid, x: i64, y: i64) bool {
    return x >= 0 and y >= 0 and has(g, @intCast(x), @intCast(y));
}

/// The squared notch of the figure of `g`, whose cells are all one figure:
/// over every cell open to the right and every cell open to the left beyond
/// it, and the same upwards, that see each other, the least gap between those
/// two sides.
fn bruteNotch2(g: *const Grid) ?i64 {
    var best: ?i64 = null;
    for (0..side) |y| for (0..side) |x| {
        if (!has(g, x, y)) continue;
        for (0..side) |v| for (0..side) |u| {
            if (!has(g, u, v)) continue;
            const right = !has(g, x + 1, y) and (u == 0 or !has(g, u - 1, v));
            const up = !has(g, x, y + 1) and (v == 0 or !has(g, u, v - 1));
            if (right and u > x + 1 and sees(g, x, y, 1, 0, u, v) and sees(g, u, v, -1, 0, x, y)) best = @min(best orelse far * far, apart2(u - x - 1, y, v));
            if (up and v > y + 1 and sees(g, x, y, 0, 1, u, v) and sees(g, u, v, 0, -1, x, y)) best = @min(best orelse far * far, apart2(v - y - 1, x, u));
        };
    };
    return best;
}

/// Keeps only the cells joined to the first filled one, corners included.
fn oneFigure(g: *Grid) void {
    var seen: Grid = @splat(@splat(false));
    first: for (g, 0..) |row, y| for (row, 0..) |cell, x| if (cell) {
        seen[y][x] = true;
        break :first;
    };
    // One pass at least joins one more cell, or it is done.
    for (0..side * side) |_| {
        var grew = false;
        for (0..side) |y| for (0..side) |x| {
            if (!g[y][x] or seen[y][x]) continue;
            for (y -| 1..@min(side, y + 2)) |v| for (x -| 1..@min(side, x + 2)) |u| {
                if (seen[v][u] and !seen[y][x]) {
                    seen[y][x] = true;
                    grew = true;
                }
            };
        };
        if (!grew) break;
    }
    g.* = seen;
}

/// A block with two rooms in it that share one or two cells at a corner, so
/// two corners of the block face each other there. `open` runs the first room
/// out of the block's side: a dent, and not a hole.
fn twoRooms(rng: *Rng, open: bool) Grid {
    var g: Grid = @splat(@splat(true));
    const w: usize = @intCast(rng.range(3, 6));
    const h: usize = @intCast(rng.range(3, 6));
    const left = 1 + w - @as(usize, @intCast(rng.range(1, 3)));
    const low = 1 + h - @as(usize, @intCast(rng.range(1, 3)));
    const mirrored = rng.below(2) == 0;
    for (0..side) |y| for (0..side) |x| {
        const first = x >= @intFromBool(!open) and x < 1 + w and y >= 1 and y < 1 + h;
        const second = x >= left and x + 1 < side and y >= low and y + 1 < side;
        if (first or second) g[y][if (mirrored) side - 1 - x else x] = false;
    };
    return g;
}

/// Bars of cells, one figure: rings, combs and stairs.
fn randomGrid(rng: *Rng) Grid {
    var g: Grid = @splat(@splat(false));
    for (0..@intCast(rng.range(4, 14))) |_| {
        const x: usize = @intCast(rng.range(0, side));
        const y: usize = @intCast(rng.range(0, side));
        const long: usize = @intCast(rng.range(1, 6));
        const flat = rng.below(2) == 0;
        for (0..long) |k| {
            const u = if (flat) x + k else x;
            const v = if (flat) y else y + k;
            if (u < side and v < side) g[v][u] = true;
        }
    }
    oneFigure(&g);
    return g;
}

/// The figure of `g`'s cells, each cell one ring, through `turn`.
fn figureOf(arena: Allocator, g: *const Grid, comptime turn: fn ([2]i64) [2]i64) !geom.ValidatedLayer {
    var rings: std.ArrayList(Ring) = .empty;
    for (g, 0..) |row, y_| for (row, 0..) |cell, x_| if (cell) {
        const x = @as(i64, @intCast(x_)) * s;
        const y = @as(i64, @intCast(y_)) * s;
        const corners = [4][2]i64{ .{ x, y }, .{ x + s, y }, .{ x + s, y + s }, .{ x, y + s } };
        const ring = try arena.alloc([2]i64, 4);
        for (ring, corners) |*q, p| q.* = turn(p);
        try rings.append(arena, ring);
    };
    var layer = try fx.layerOf(rings.items, .any, true);
    errdefer layer.deinit(gpa);
    try testing.expectEqual(@as(u32, 1), layer.len());
    return layer;
}

fn still(p: [2]i64) [2]i64 {
    return p;
}

/// A turn by 45 degrees, every length times `√2`.
fn turn45(p: [2]i64) [2]i64 {
    return .{ p[0] - p[1], p[0] + p[1] };
}

/// The notch of a rectilinear figure, squared, at every limit about it.
fn expectNotch(layer: *const geom.ValidatedLayer, want2: ?i64) !void {
    var scratch: width.FacingScratch = .{};
    defer scratch.deinit(gpa);
    const got = try width.narrowestUnder(gpa, layer.get(0), .notch, far, &scratch);
    const want: ?i64 = if (want2) |w| geom.ops.isqrt(w) else null;
    try testing.expectEqual(want, if (got) |f| f.gap else null);
    const general = try width.narrowestPair2(gpa, layer.get(0), .notch, far);
    try testing.expectEqual(if (want2) |w| @as(?i128, 2 * w) else null, if (general) |f| f.d2 else null);
    const w = want orelse return;
    // A gap of exactly the limit is none, and one more flags it.
    const exact = w * w == want2.?;
    try testing.expectEqual(!exact, try width.narrowestUnder(gpa, layer.get(0), .notch, w + @intFromBool(!exact), &scratch) != null);
    try testing.expect(try width.narrowestUnder(gpa, layer.get(0), .notch, w + 1, &scratch) != null);
}

/// A picture, rows top to bottom, `#` a cell.
fn picture(comptime text: []const u8) Grid {
    var g: Grid = @splat(@splat(false));
    var rows = std.mem.splitScalar(u8, text, '|');
    var y = std.mem.countScalar(u8, text, '|') + 1;
    while (rows.next()) |row| {
        y -= 1;
        for (row, 0..) |cell, x| g[y][x] = cell == '#';
    }
    return g;
}

test "a figure's notch is the least gap between two of its open cell sides" {
    // Oracle: the brute-force scan of the cells above, on 3000 random
    // figures, straight (`narrowestUnder` and `narrowestPair2`) and turned by
    // 45 degrees, where every squared length doubles (`narrowestPair2` and
    // `narrowestPairAny`). Hundreds have a corner notch narrower than any
    // facing pair, on one ring and inside a hole.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var rng = Rng.init(0x2C0);
    var scratch: width.FacingScratch = .{};
    defer scratch.deinit(gpa);
    var corner: [2]u32 = .{ 0, 0 };
    for (0..3000) |i| {
        _ = arena.reset(.retain_capacity);
        const g = if (i % 3 == 0) twoRooms(&rng, i % 2 == 0) else randomGrid(&rng);
        errdefer std.debug.print("figure {d}: {any}\n", .{ i, g });
        const want2 = bruteNotch2(&g);
        var layer = try figureOf(arena.allocator(), &g, still);
        defer layer.deinit(gpa);
        try expectNotch(&layer, want2);
        const face = try width.narrowestFacing(gpa, layer.get(0), .notch, &scratch);
        if (want2) |w| if (face == null or face.?.gap * face.?.gap > w) {
            corner[@intFromBool(layer.get(0).ringCount() > 1)] += 1;
        };
        var turned = try figureOf(arena.allocator(), &g, turn45);
        defer turned.deinit(gpa);
        const four: ?i128 = if (want2) |w| 4 * w else null;
        const pair = try width.narrowestPair2(gpa, turned.get(0), .notch, far);
        try testing.expectEqual(four, if (pair) |f| f.d2 else null);
        const any = try width.narrowestPairAny(gpa, turned.get(0), .notch, far);
        try testing.expectEqual(if (four) |w| @as(?Twice, .whole(w)) else null, if (any) |f| f.d2 else null);
    }
    errdefer std.debug.print("corner notches: {any}\n", .{corner});
    try testing.expect(corner[0] >= 100 and corner[1] >= 100);
}

test "two corners of one shape across empty space are a notch" {
    // Oracle: hand-worked on cells of side 10. The hook's two inner parts are
    // nearest at the corners (20, 10) and (30, 20), `√200` apart; drawn a cell
    // wider and higher they are `√500` apart; with the corners level they are 10 apart.
    // In the ring the two blocks stand in the hole, corners `√200` apart, and
    // no sides face each other nearer than 20. A stair's corners all look away from
    // each other, so it has none.
    const Case = struct { Grid, ?i64 };
    for ([_]Case{
        .{ picture("######|#....#|#....#|#..###|#.....|##...."), 200 },
        .{ picture("########|#......#|#......#|#......#|#...####|#.......|##......"), 500 },
        .{ picture("#####|#...#|#...#|#.###|#....|##..."), 100 },
        .{ picture("######|#...##|#...##|#....#|###..#|######"), 200 },
        .{ picture("#..|##.|###"), null },
    }) |c| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        try testing.expectEqual(c[1], bruteNotch2(&c[0]));
        var layer = try figureOf(arena.allocator(), &c[0], still);
        defer layer.deinit(gpa);
        try expectNotch(&layer, c[1]);
    }
}

test "a corner notch is reported midway between its corners" {
    // Oracle: hand-worked: the hook's corners (20, 10) and (30, 20).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const g = picture("######|#....#|#....#|#..###|#.....|##....");
    var layer = try figureOf(arena.allocator(), &g, still);
    defer layer.deinit(gpa);
    const f = (try width.narrowestNeck(gpa, layer.get(0), .notch, 15)).?;
    try testing.expectEqual(width.Found{ .gap = 14, .at = .{ .x = 25, .y = 15 } }, f);
    const p = (try width.narrowestPair2(gpa, layer.get(0), .notch, 15)).?;
    try testing.expectEqual(width.Found2{ .d2 = 400, .at = .{ .x = 25, .y = 15 } }, p);
}

test "corners that touch at a point are joined and no notch" {
    // Oracle: the connected corner model (geom.boolean.unionInto): two
    // squares that meet at (10, 10) are one figure, 0 wide at the point, and
    // empty space does not pass it, so there is no gap to measure.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const g = picture(".#|#.");
    inline for (.{ still, turn45 }) |turn| {
        var layer = try figureOf(arena.allocator(), &g, turn);
        defer layer.deinit(gpa);
        const poly = layer.get(0);
        try testing.expectEqual(null, try width.narrowestPair2(gpa, poly, .notch, far));
        try testing.expectEqual(null, try width.narrowestPairAny(gpa, poly, .notch, far));
        try testing.expectEqual(@as(i128, 0), (try width.narrowestPair2(gpa, poly, .width, far)).?.d2);
    }
    var layer = try figureOf(arena.allocator(), &g, still);
    defer layer.deinit(gpa);
    try expectNotch(&layer, null);
}

test "a notch reads a slanted side as KLayout does" {
    // Oracle: hand-derived. A post's corner (20, 50) under an overhang whose
    // lower side runs from (20, 80) to (60, 40): the line `x + y = 100` is
    // `30/√2` from the corner (twice squared, 900) and the two posts are 40
    // apart. A V with 45 degrees of empty space is 0 wide at its bottom; one
    // of 90 degrees is no notch, as its sides do not face each other.
    const Case = struct { Ring, ?i128 };
    for ([_]Case{
        .{ &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 100, 100 }, .{ 20, 100 }, .{ 20, 80 }, .{ 60, 40 }, .{ 60, 10 }, .{ 20, 10 }, .{ 20, 50 }, .{ 0, 50 } }, 900 },
        .{ &.{ .{ 0, 0 }, .{ 50, 0 }, .{ 50, 50 }, .{ 20, 50 }, .{ 20, 20 }, .{ 0, 40 } }, 0 },
        .{ &.{ .{ 0, 0 }, .{ 60, 0 }, .{ 60, 50 }, .{ 30, 20 }, .{ 0, 50 } }, null },
    }) |c| {
        var layer = try fx.layerOf(&.{c[0]}, .octilinear, true);
        defer layer.deinit(gpa);
        const pair = try width.narrowestPair2(gpa, layer.get(0), .notch, far);
        try testing.expectEqual(c[1], if (pair) |f| f.d2 else null);
        const any = try width.narrowestPairAny(gpa, layer.get(0), .notch, far);
        try testing.expectEqual(if (c[1]) |w| @as(?Twice, .whole(w)) else null, if (any) |f| f.d2 else null);
    }
}
