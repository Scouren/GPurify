//! `figures(A, B)`'s `covered`, the area of B inside each figure of A,
//! against a bitmap written here: 2 nm cells, each cut by its diagonals
//! into four triangles of 1 nm2, so a 45 degree edge between even points
//! runs along cell diagonals and every crossing lies on the grid. Shapes
//! are rectangles, octagons and rings, on both layers; the figures of A are
//! the triangles joined through any shared point.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const Measurement = check.report.Measurement;
const drc_common = @import("../drc/common.zig");
const Layout = drc_common.Layout;
const runMeasures = @import("common.zig").runMeasures;
const gpa = testing.allocator;

/// The bitmap's side, in 2 nm cells.
const side = 20;
const triangles = side * side * 4;

/// Whether each triangle is covered: cell `(x, y)`'s are `4 * (y * side + x)`
/// and the three after it, on its bottom, right, top and left side.
const Bitmap = [triangles]bool;

/// A figure of A: its area and B's inside it, in nm2.
const Figure = [2]i128;

// ---- private ----

/// Draws an octagon with corners cut by `cut` cells (0: a rectangle) over
/// cells `box` on `layer`, minus the cells `hole`, and sets its triangles.
fn draw(l: *Layout, bits: *Bitmap, layer: []const u8, box: [4]i64, cut: i64, hole: ?[4]i64) !void {
    const x0, const y0, const x1, const y1 = box;
    if (hole) |h| {
        std.debug.assert(cut == 0);
        try drc_common.ring(l, layer, .{ 2 * x0, 2 * y0, 2 * x1, 2 * y1 }, .{ 2 * h[0], 2 * h[1], 2 * h[2], 2 * h[3] });
    } else if (cut == 0) {
        try l.rect(layer, 2 * x0, 2 * y0, 2 * x1, 2 * y1);
    } else try l.polygon(layer, &.{
        .{ 2 * (x0 + cut), 2 * y0 }, .{ 2 * (x1 - cut), 2 * y0 }, .{ 2 * x1, 2 * (y0 + cut) }, .{ 2 * x1, 2 * (y1 - cut) },
        .{ 2 * (x1 - cut), 2 * y1 }, .{ 2 * (x0 + cut), 2 * y1 }, .{ 2 * x0, 2 * (y1 - cut) }, .{ 2 * x0, 2 * (y0 + cut) },
    });
    for (bits, 0..) |*bit, t| {
        // The triangle's centroid, in sixths of a cell.
        const cx: i64 = @intCast(t / 4 % side);
        const cy: i64 = @intCast(t / 4 / side);
        const off = [4][2]i64{ .{ 3, 1 }, .{ 5, 3 }, .{ 3, 5 }, .{ 1, 3 } };
        const x = 6 * cx + off[t % 4][0];
        const y = 6 * cy + off[t % 4][1];
        if (x < 6 * x0 or x > 6 * x1 or y < 6 * y0 or y > 6 * y1) continue;
        if (hole) |h| if (x > 6 * h[0] and x < 6 * h[2] and y > 6 * h[1] and y < 6 * h[3]) continue;
        const dx = @min(x - 6 * x0, 6 * x1 - x);
        const dy = @min(y - 6 * y0, 6 * y1 - y);
        if (dx + dy > 6 * cut) bit.* = true;
    }
}

/// `n` random shapes on `layer`, one ring among them; `slanted` cuts some
/// corners at 45 degrees.
fn randomShapes(rng: *testgen.Rng, l: *Layout, bits: *Bitmap, layer: []const u8, n: u32, slanted: bool) !void {
    for (0..n) |k| {
        const x0 = rng.range(0, side - 5);
        const y0 = rng.range(0, side - 5);
        const box = [4]i64{ x0, y0, rng.range(x0 + 1, @min(side, x0 + 9) + 1), rng.range(y0 + 1, @min(side, y0 + 9) + 1) };
        const least = @min(box[2] - box[0], box[3] - box[1]);
        if (k == 0) {
            const outer = [4]i64{ x0, y0, x0 + 5, y0 + 5 };
            try draw(l, bits, layer, outer, 0, .{ x0 + 1, y0 + 1, x0 + rng.range(2, 5), y0 + rng.range(2, 5) });
        } else try draw(l, bits, layer, box, if (slanted and least > 2) rng.range(0, @divTrunc(least - 1, 2) + 1) else 0, null);
    }
}

/// The figure each point belongs to, by union-find.
fn rootOf(parent: []u32, i: u32) u32 {
    var r = i;
    for (0..parent.len) |_| {
        if (parent[r] == r) return r;
        parent[r] = parent[parent[r]];
        r = parent[r];
    }
    unreachable; // the chain is shorter than the table
}

/// Each figure of `a` with its area and `b`'s inside it, sorted.
fn figuresOf(arena: std.mem.Allocator, a: *const Bitmap, b: *const Bitmap) ![]Figure {
    // Nodes: the cells' centres, then the lattice points.
    const centres = side * side;
    var parent: [centres + (side + 1) * (side + 1)]u32 = undefined;
    for (&parent, 0..) |*p, i| p.* = @intCast(i);
    for (a, 0..) |set, t| if (set) {
        const x = t / 4 % side;
        const y = t / 4 / side;
        const ends = [4][2][2]usize{ .{ .{ 0, 0 }, .{ 1, 0 } }, .{ .{ 1, 0 }, .{ 1, 1 } }, .{ .{ 1, 1 }, .{ 0, 1 } }, .{ .{ 0, 1 }, .{ 0, 0 } } };
        for (ends[t % 4]) |e| {
            const point: u32 = @intCast(centres + (y + e[1]) * (side + 1) + x + e[0]);
            parent[rootOf(&parent, point)] = rootOf(&parent, @intCast(t / 4));
        }
    };
    var sums: [parent.len]Figure = @splat(.{ 0, 0 });
    for (a, b, 0..) |in_a, in_b, t| if (in_a) {
        const sum = &sums[rootOf(&parent, @intCast(t / 4))];
        sum[0] += 1;
        sum[1] += @intFromBool(in_b);
    };
    var out: std.ArrayList(Figure) = .empty;
    for (sums) |s| if (s[0] > 0) try out.append(arena, s);
    std.mem.sortUnstable(Figure, out.items, {}, less);
    return out.items;
}

fn less(_: void, x: Figure, y: Figure) bool {
    return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]);
}

// ---- tests ----

test "covered: each figure holds the bitmap's area of the second layer inside it" {
    // Oracle: the bitmap (module doc): the triangles set in both layers,
    // counted per component of the first. The engine merges polygons and
    // sums rectangle overlaps or a boolean's rings; the bitmap does
    // neither. Rings give holes on both layers; the shapes overlap, cross
    // each other's edges and lie over several figures, which the last
    // lines count, so the generator cannot stop drawing them.
    var split: u32 = 0;
    var bare: u32 = 0;
    var part: u32 = 0;
    for (0..120) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var rng: testgen.Rng = .init(0xc0fe_ed00 + seed);
        var l: Layout = .{};
        defer l.deinit();
        var a: Bitmap = @splat(false);
        var b: Bitmap = @splat(false);
        try randomShapes(&rng, &l, &a, "met1", 5, seed % 3 == 1);
        try randomShapes(&rng, &l, &b, "met2", 6, seed % 3 != 0);
        const want = try figuresOf(arena.allocator(), &a, &b);
        const ran = try runMeasures(arena.allocator(), "rule c measure(figures(met1, met2), require: covered < 0nm2, property: whole = area)", &l);
        try testing.expect(ran[0].run.outcome == .ran);
        try testing.expectEqual(@as(u64, want.len), ran[0].run.examined);
        const got = try arena.allocator().alloc(Figure, ran[0].found.len);
        for (got, ran[0].found, ran[0].props) |*g, f, p| {
            try testing.expectEqual(Measurement.area(0), f.limit);
            g.* = .{ p[0].value.raw, f.measured.raw };
        }
        std.mem.sortUnstable(Figure, got, {}, less);
        testing.expectEqualSlices(Figure, want, got) catch |e| {
            std.debug.print("seed {d}\n", .{seed});
            return e;
        };
        var holding: u32 = 0;
        for (want) |f| {
            holding += @intFromBool(f[1] > 0);
            bare += @intFromBool(f[1] == 0);
            part += @intFromBool(f[1] > 0 and f[1] < f[0]);
        }
        split += @intFromBool(holding > 1);
    }
    try testing.expect(split > 20 and bare > 20 and part > 100);
}

test "covered: overlaps once, holes and what lies outside not at all" {
    // Oracle: closed form. A 100 nm plate with a 40 nm hole and a 100 x 50
    // bar 100 nm to its right. B: two rectangles overlapping by half over
    // the plate's lower band (30 x 20 each, 45 x 20 together: 900), one 20
    // nm tall from the plate's middle to past the bar (over the plate's
    // right wall 30 x 20, over the bar's whole width 100 x 20), and one
    // inside the hole (nothing). A diamond of half-diagonal 10 in the bar's
    // upper left corner region, 200 nm2, meets the bar whole.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const rules =
        \\rule c measure(figures(met1, met2), require: covered <= 1500nm2)
        \\rule d measure(figures(met1, met2, manhattan), where: covered > 0nm2, require: covered / area <= 40%)
    ;
    for ([_]bool{ false, true }) |diamond| {
        var l: Layout = .{};
        defer l.deinit();
        try drc_common.ring(&l, "met1", .{ 0, 0, 100, 100 }, .{ 30, 30, 70, 70 });
        try l.rect("met1", 200, 40, 300, 90);
        try l.rect("met2", 5, 5, 35, 25);
        try l.rect("met2", 20, 5, 50, 25);
        try l.rect("met2", 50, 45, 320, 65);
        try l.rect("met2", 35, 32, 45, 42);
        if (diamond) try l.polygon("met2", &.{ .{ 212, 65 }, .{ 222, 75 }, .{ 212, 85 }, .{ 202, 75 } });
        const ran = try runMeasures(arena.allocator(), rules, &l);
        // The plate holds 45 * 20 + 30 * 20 = 1500, at the limit.
        try testing.expectEqual(@as(u64, 2), ran[0].run.examined);
        try testing.expectEqual(1, ran[0].found.len);
        try testing.expectEqual(Measurement.area(if (diamond) 2200 else 2000), ran[0].found[0].measured);
        // `manhattan` refuses a slanted edge on either layer.
        try testing.expectEqual(diamond, ran[1].run.outcome == .refused);
        if (!diamond) try testing.expectEqual(0, ran[1].found.len);
    }
}
