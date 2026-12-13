//! The `measure` sources LANG-DRC adds (`edges`, `windows`, `layer`)
//! against plain references written here: a bitmap of unit cells for
//! random rectilinear layouts (runs of boundary segments, cells inside a
//! window, boundary segments and connected cells of the layer), and a
//! polygon's own edges for random isolated 45-degree shapes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const report = check.report;
const Measurement = report.Measurement;
const drc_common = @import("../drc/common.zig");
const Layout = drc_common.Layout;
const deck_common = @import("common.zig");
const runMeasures = deck_common.runMeasures;
const gpa = testing.allocator;

/// The bitmap's side, in grid units (1 nm).
const side = 40;

/// Unit cells `[x][y]` covered by the layout's rectangles.
const Bitmap = [side][side]bool;

// ---- private ----

/// `n` random rectangles inside the bitmap, drawn on met1 and set in `bits`.
fn randomRects(rng: *testgen.Rng, l: *Layout, bits: *Bitmap, n: u32) !void {
    for (0..n) |_| {
        const x0 = rng.range(0, side - 2);
        const y0 = rng.range(0, side - 2);
        const x1 = rng.range(x0 + 1, @min(side, x0 + 16) + 1);
        const y1 = rng.range(y0 + 1, @min(side, y0 + 16) + 1);
        try l.rect("met1", x0, y0, x1, y1);
        for (@intCast(x0)..@intCast(x1)) |x| for (@intCast(y0)..@intCast(y1)) |y| {
            bits[x][y] = true;
        };
    }
}

fn covered(bits: *const Bitmap, x: i64, y: i64) bool {
    if (x < 0 or y < 0 or x >= side or y >= side) return false;
    return bits[@intCast(x)][@intCast(y)];
}

/// Every maximal run of boundary segments, horizontal and vertical, with
/// the cover on one side: their lengths.
fn boundaryRuns(a: Allocator, bits: *const Bitmap) ![]const i128 {
    var out: std.ArrayList(i128) = .empty;
    for (0..2) |axis| {
        for (0..side + 1) |line| {
            var run: i128 = 0;
            var way: i8 = 0;
            for (0..side + 1) |along| {
                const i: i64 = @intCast(along);
                const j: i64 = @intCast(line);
                // A segment on `line` at `along`, between the cells either side.
                const before, const after = if (axis == 0)
                    .{ covered(bits, i, j - 1), covered(bits, i, j) }
                else
                    .{ covered(bits, j - 1, i), covered(bits, j, i) };
                const here: i8 = if (along == side or before == after) 0 else if (after) 1 else -1;
                if (here != way and run > 0) {
                    try out.append(a, run);
                    run = 0;
                }
                way = here;
                if (here != 0) run += 1;
            }
        }
    }
    return out.items;
}

/// The covered cells' extent, `[xlo, ylo, xhi, yhi]`.
fn extent(bits: *const Bitmap) [4]i64 {
    var e: [4]i64 = .{ side, side, 0, 0 };
    for (0..side) |x| for (0..side) |y| if (bits[x][y]) {
        e = .{ @min(e[0], @as(i64, @intCast(x))), @min(e[1], @as(i64, @intCast(y))), @max(e[2], @as(i64, @intCast(x + 1))), @max(e[3], @as(i64, @intCast(y + 1))) };
    };
    return e;
}

/// Components of covered cells joined across a side or a corner, by
/// flood fill.
fn components(bits: *const Bitmap) u32 {
    var seen: Bitmap = @splat(@splat(false));
    var stack: [side * side][2]i64 = undefined;
    var count: u32 = 0;
    for (0..side) |x0| for (0..side) |y0| {
        if (!bits[x0][y0] or seen[x0][y0]) continue;
        count += 1;
        var top: usize = 1;
        stack[0] = .{ @intCast(x0), @intCast(y0) };
        seen[x0][y0] = true;
        while (top > 0) {
            top -= 1;
            const p = stack[top];
            for ([_][2]i64{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 }, .{ 1, 1 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 } }) |d| {
                const x = p[0] + d[0];
                const y = p[1] + d[1];
                if (!covered(bits, x, y) or seen[@intCast(x)][@intCast(y)]) continue;
                seen[@intCast(x)][@intCast(y)] = true;
                stack[top] = .{ x, y };
                top += 1;
            }
        }
    };
    return count;
}

fn expectSameMultiset(want: []const i128, got: []i128) !void {
    const w = try gpa.dupe(i128, want);
    defer gpa.free(w);
    std.mem.sortUnstable(i128, w, {}, std.sort.asc(i128));
    std.mem.sortUnstable(i128, got, {}, std.sort.asc(i128));
    try testing.expectEqualSlices(i128, w, got);
}

test "edges: each run's length equals the bitmap's boundary runs" {
    // Oracle: a bitmap of unit cells. A boundary run is a maximal line of
    // unit segments between a covered and an empty cell with the cover on
    // the same side; its length is the segment count. The engine merges
    // polygons and walks rings; the bitmap does neither.
    for (0..40) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(0x5eed_ed9e + seed);
        var l: Layout = .{};
        defer l.deinit();
        var bits: Bitmap = @splat(@splat(false));
        try randomRects(&rng, &l, &bits, 7);
        const want = try boundaryRuns(a, &bits);
        const ran = try runMeasures(a, "rule e measure(edges(met1), require: length >= 1000nm)", &l);
        try testing.expect(ran[0].run.outcome == .ran);
        try testing.expectEqual(@as(u64, want.len), ran[0].run.examined);
        const got = try a.alloc(i128, ran[0].found.len);
        for (got, ran[0].found) |*g, f| {
            try testing.expectEqual(Measurement.length(1000), f.limit);
            g.* = f.measured.raw;
        }
        try expectSameMultiset(want, got);
    }
}

test "edges: a slanted run is the floored root of its squared length" {
    // Oracle: each random octagon is drawn from its own eight vertices, set
    // apart so nothing merges; a diagonal of k steps is floor(k * sqrt 2),
    // the integer root of 2k^2 (std.math.sqrt on integers, no float).
    for (0..30) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(0x0c7a_9013 + seed);
        var l: Layout = .{};
        defer l.deinit();
        var want: std.ArrayList(i128) = .empty;
        for (0..3) |k| {
            const x0: i64 = @as(i64, @intCast(k)) * 1000;
            const w = rng.range(4, 300);
            const h = rng.range(4, 300);
            const cut = rng.range(1, @divTrunc(@min(w, h), 2));
            try l.polygon("met1", &.{
                .{ x0 + cut, 0 },     .{ x0 + w - cut, 0 }, .{ x0 + w, cut }, .{ x0 + w, h - cut },
                .{ x0 + w - cut, h }, .{ x0 + cut, h },     .{ x0, h - cut }, .{ x0, cut },
            });
            const diagonal: i128 = std.math.sqrt(@as(u64, @intCast(2 * cut * cut)));
            const sides = [_]i128{ w - 2 * cut, diagonal, h - 2 * cut, diagonal, w - 2 * cut, diagonal, h - 2 * cut, diagonal };
            for (sides) |s| if (s > 0) try want.append(a, s);
        }
        const ran = try runMeasures(a, "rule e measure(edges(met1), require: length >= 100000nm)", &l);
        try testing.expect(ran[0].run.outcome == .ran);
        const got = try a.alloc(i128, ran[0].found.len);
        for (got, ran[0].found) |*g, f| g.* = f.measured.raw;
        try expectSameMultiset(want.items, got);
    }
}

test "windows: each window's area is the bitmap's covered cells inside it and the die" {
    // Oracle: the bitmap. A finding is marked at its window's centre, so
    // the window is the square of the rule's side around it; the covered
    // cells inside it and inside the die (the drawn extent) are counted one
    // by one. Every window is a finding (`area < 0` never holds), so the
    // findings are every window, and they cover every die cell.
    for (0..30) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(0x3141_5926 + seed);
        var l: Layout = .{};
        defer l.deinit();
        var bits: Bitmap = @splat(@splat(false));
        try randomRects(&rng, &l, &bits, 6);
        const window = 2 * rng.range(2, 10);
        const step = rng.range(1, window + 1);
        const rule = try std.fmt.allocPrint(a, "rule w measure(windows(met1; window: {d}nm, step: {d}nm), require: area < 0nm2)", .{ window, step });
        const ran = try runMeasures(a, rule, &l);
        try testing.expect(ran[0].run.outcome == .ran);
        try testing.expectEqual(@as(u64, ran[0].found.len), ran[0].run.examined);
        const die = extent(&bits);
        var seen: Bitmap = @splat(@splat(false));
        for (ran[0].found) |f| {
            const half = @divExact(window, 2);
            var count: i128 = 0;
            var x = f.at.x - half;
            while (x < f.at.x + half) : (x += 1) {
                var y = f.at.y - half;
                while (y < f.at.y + half) : (y += 1) {
                    if (x < die[0] or y < die[1] or x >= die[2] or y >= die[3]) continue;
                    seen[@intCast(x)][@intCast(y)] = true;
                    if (bits[@intCast(x)][@intCast(y)]) count += 1;
                }
            }
            try testing.expectEqual(Measurement.area(count), f.measured);
        }
        for (@intCast(die[0])..@intCast(die[2])) |x| for (@intCast(die[1])..@intCast(die[3])) |y| try testing.expect(seen[x][y]);
    }
}

test "layer: area, perimeter and figures are the bitmap's cells, boundary segments and components" {
    // Oracle: the bitmap: covered cells; unit segments between a covered
    // and an empty cell; components of covered cells joined across a side
    // or a corner (a flood fill; the merge keeps shapes that touch at a
    // corner in one figure). One row, examined as many times as it has
    // figures.
    for (0..40) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rng: testgen.Rng = .init(0xa9e4_0001 + seed);
        var l: Layout = .{};
        defer l.deinit();
        var bits: Bitmap = @splat(@splat(false));
        try randomRects(&rng, &l, &bits, 8);
        // A ring, so the boundary has holes to count.
        const x0 = rng.range(0, side - 6);
        const y0 = rng.range(0, side - 6);
        const outer = [4]i64{ x0, y0, rng.range(x0 + 6, side + 1), rng.range(y0 + 6, side + 1) };
        const hole = [4]i64{ outer[0] + 2, outer[1] + 2, outer[2] - 2, outer[3] - 2 };
        try drc_common.ring(&l, "met1", outer, hole);
        for (@intCast(outer[0])..@intCast(outer[2])) |x| for (@intCast(outer[1])..@intCast(outer[3])) |y| {
            if (x < hole[0] or x >= hole[2] or y < hole[1] or y >= hole[3]) bits[x][y] = true;
        };
        const ran = try runMeasures(a,
            \\rule a measure(layer(met1, manhattan), require: area < 0nm2)
            \\rule p measure(layer(met1, manhattan), require: perimeter < 0nm)
            \\rule f measure(layer(met1), require: figures < 0)
        , &l);
        var cells: i128 = 0;
        var segments: i128 = 0;
        // Every unit segment, the far sides at `side` included.
        for (0..side + 1) |x| for (0..side + 1) |y| {
            const i: i64 = @intCast(x);
            const j: i64 = @intCast(y);
            if (covered(&bits, i, j)) cells += 1;
            if (y < side and covered(&bits, i, j) != covered(&bits, i - 1, j)) segments += 1;
            if (x < side and covered(&bits, i, j) != covered(&bits, i, j - 1)) segments += 1;
        };
        const figures = components(&bits);
        try testing.expectEqual(Measurement.area(cells), ran[0].found[0].measured);
        try testing.expectEqual(Measurement.length(@intCast(segments)), ran[1].found[0].measured);
        try testing.expectEqual(Measurement.count(@intCast(figures)), ran[2].found[0].measured);
        for (ran) |r| try testing.expectEqual(@as(u64, figures), r.run.examined);
    }
}

test "hand-worked: a short edge, a sparse window, a layer over its total area" {
    // Oracle: hand-worked. A 100 x 30 bar has two 30 nm edges under 50
    // nm, marked at their midpoints; a 50 nm square's edges are not. In
    // the 0..200 die swept by a 100 nm window in 100 nm steps, the bar
    // covers 3000 of the first window's 10000 (0.3), the square at
    // 150..200 2500 of the last one's (0.25), the other two none: two
    // windows under 0.25. The layer covers 3000 + 2500 nm2, over 4000.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try drc_common.met1(&.{ .{ 0, 0, 100, 30 }, .{ 150, 150, 200, 200 } });
    defer l.deinit();
    const ran = try runMeasures(arena.allocator(),
        \\rule e measure(edges(met1), require: length >= 50nm)
        \\rule w measure(windows(met1; window: 100nm, step: 100nm), require: density >= 0.25)
        \\rule t measure(layer(met1, manhattan), require: area <= 4000nm2)
    , &l);
    try testing.expectEqual(@as(u64, 8), ran[0].run.examined);
    try testing.expectEqual(2, ran[0].found.len);
    for (ran[0].found) |f| {
        try testing.expectEqual(Measurement.length(30), f.measured);
        try testing.expectEqual(@as(i64, 15), f.at.y);
    }
    try testing.expectEqual(@as(u64, 4), ran[1].run.examined);
    try testing.expectEqual(2, ran[1].found.len);
    try testing.expectEqual(1, ran[2].found.len);
    try testing.expectEqual(Measurement.area(5500), ran[2].found[0].measured);
    try testing.expectEqual(Measurement.area(4000), ran[2].found[0].limit);
    try testing.expectEqual(@as(u64, 2), ran[2].run.examined);
}

test "a window or a slanted edge past where f64 is exact is refused; an empty die is skipped" {
    // Oracle: the fail-closed rule (docs/src/reference/deck/measure.md): a
    // window of 2^25 grid units or more, and a slanted run whose squared
    // length reaches 2^50, refuse the rule; with nothing drawn every area
    // source is skipped, never clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: Layout = .{};
    defer l.deinit();
    try l.polygon("met1", &.{ .{ 0, 0 }, .{ 1 << 25, 0 }, .{ 0, 1 << 25 } });
    try l.rect("met2", 0, 0, 10, 10);
    const ran = try runMeasures(a,
        \\rule w measure(windows(met2; window: 33554432nm, step: 1nm), require: density >= 0)
        \\rule e measure(edges(met1), require: length >= 1nm)
    , &l);
    for (ran) |r| try testing.expect(r.run.outcome == .refused);
    var empty: Layout = .{};
    defer empty.deinit();
    const none = try runMeasures(a,
        \\rule w measure(windows(met1; window: 10nm, step: 10nm), require: density >= 0)
        \\rule t measure(layer(met1), require: figures >= 1)
    , &empty);
    for (none) |r| try testing.expect(r.run.outcome == .skipped);
}

test "properties: each finding carries its rule's named values" {
    // Oracle: hand-worked. A 300 x 100 nm bar and a 200 x 50 nm bar, both
    // under 1 um2: each a finding whose `w` is its width, `ratio` its
    // width over its height (3 and 4), and `n` its hole count plus one (a
    // count, 1). The 2000 x 1000 plate passes and carries nothing.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try drc_common.met1(&.{ .{ 0, 0, 300, 100 }, .{ 1000, 0, 1200, 50 }, .{ 3000, 0, 5000, 1000 } });
    defer l.deinit();
    const ran = try runMeasures(arena.allocator(), "rule p measure(figures(met1), require: area >= 1um2, property: w = width, ratio = width / height, n = holes + 1)", &l);
    try testing.expectEqual(2, ran[0].found.len);
    const want = [_]struct { i64, f64 }{ .{ 300, 3 }, .{ 200, 4 } };
    for (want) |w| {
        const k = for (ran[0].found, 0..) |f, i| {
            if ((f.at.x < 1000) == (w[0] == 300)) break i;
        } else return error.TestUnexpectedResult;
        const props = ran[0].props[k];
        try testing.expectEqual(3, props.len);
        try testing.expectEqual(Measurement.length(w[0]), props[0].value);
        try testing.expectEqual(Measurement.ratio(w[1]), props[1].value);
        try testing.expectEqual(Measurement.count(1), props[2].value);
    }
}

test "a property that is not finite refuses its rule" {
    // Oracle: the fail-closed rule: a property dividing by a zero height
    // difference is not finite on every row, so the rule is refused with
    // no findings, as a compared value would be.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var l = try drc_common.met1(&.{.{ 0, 0, 100, 100 }});
    defer l.deinit();
    const ran = try runMeasures(arena.allocator(), "rule p measure(figures(met1), require: area >= 1um2, property: q = width / (height - height))", &l);
    try testing.expect(ran[0].run.outcome == .refused);
    try testing.expectEqual(0, ran[0].found.len);
}
