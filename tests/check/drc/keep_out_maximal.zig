//! `eol_keep_out`'s `EXCEPTWITHIN` per maximal rectangle (DRC-030, D14):
//! `LEF58_EOLKEEPOUT 1.3 EXTENSION 0.2 0.3 1.0 EXCEPTWITHIN 0.4 0.8` as
//! OpenROAD's TritonRoute reads it (no public text defines
//! `LEF58_EOLKEEPOUT`): an intruding figure is exempt only when each of
//! its maximal rectangles that intrudes also reaches a side zone; with
//! `CORNERONLY`, a corner strictly inside a side zone is no intruder. Held to
//! hand-drawn figures (each run through `drt::check_drc` when this was
//! written, the verdicts in the tests' comments; tests/check/drc/
//! tritonroute.zig repeats them under `-Dcomparison-tests`) and to a
//! brute-force reference over random figures.
//!
//! The reference paints each figure on its 200 grid and reads the rule
//! off the cells: maximal rectangles are the wholly painted grid
//! rectangles that cannot grow a step; a vertex is a grid point with one
//! or three of its four cells painted; the area inside the box sums the
//! painted cells' overlaps. It shares no code with the kernel.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const A = common.a;
const drc = check.drc;
const RuleSet = drc.RuleSet;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Rng = testgen.Rng;

/// One finding: the intruder's lowest box index and what it measures.
const Found = struct { b: u32, measured: i128 };

/// A 1000-wide line ending at y = 0 (the end keeps out x = -300..1300,
/// y = -200..1000; the side zones are x = -800..-400 and 1400..1800).
const line = [4]i64{ 0, -3000, 1000, 0 };

/// The reference's grid: cells of 200 from (-1400, -1400), 15 x 15.
const step = 200;
const origin = -1400;
const cells = 15;

// ---- private ----

/// Runs the rule over `boxes` (`boxes[0]` the line) and returns the
/// findings at the line's ends, by intruder.
fn findings(boxes: []const [4]i64, eol_width: i64, except: ?[2]i64, corner_only: bool) ![]Found {
    var lb = LayoutBuilder.init(1);
    var handles: std.ArrayList(testgen.shapes.Handle) = .empty;
    defer handles.deinit(gpa);
    for (boxes) |r| try handles.append(gpa, try lb.rect(gpa, 0, r[0], r[1], r[2], r[3]));
    var built = try common.finish(&lb);
    defer built.deinit();
    var set: RuleSet = .{};
    defer set.deinit(gpa);
    try set.push(gpa, common.rule_id, .{ .eol_keep_out = .{ .layer = A, .eol_width = eol_width, .backward = 200, .side = 300, .forward = 1000, .except_within = except, .corner_only = corner_only } }, .@"error");
    var sink: common.Sink = .{};
    defer sink.deinit();
    try drc.run(gpa, .cpu, null, &set, &built.store, null, &sink.out, &sink.runs);
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        if (v.shape_a != built.of(handles.items[0])) continue;
        for (handles.items, 0..) |h, i| if (built.of(h) == v.shape_b) try out.append(gpa, .{ .b = @intCast(i), .measured = v.measured.exact() });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

fn lessFound(_: void, x: Found, y: Found) bool {
    return x.b < y.b or (x.b == y.b and x.measured < y.measured);
}

fn expectFound(boxes: []const [4]i64, except: ?[2]i64, corner_only: bool, want: []const Found) !void {
    const got = try findings(boxes, 1300, except, corner_only);
    defer gpa.free(got);
    try testing.expectEqualSlices(Found, want, got);
}

/// The reference (module doc) for a 100-wide line ending at y = 0
/// (`boxes[0]`) and figures `figs` (each a run of `boxes`, its first box
/// its lowest index).
fn reference(boxes: []const [4]i64, figs: []const [2]usize, except: [2]i64, corner_only: bool) ![]Found {
    const zone = [4]i64{ -300, -200, 400, 1000 };
    const sides = [2][4]i64{ .{ -except[1], -200, -except[0], 1000 }, .{ 100 + except[0], -200, 100 + except[1], 1000 } };
    var out: std.ArrayList(Found) = .empty;
    errdefer out.deinit(gpa);
    for (figs) |fig| {
        var paint: [cells][cells]bool = @splat(@splat(false));
        for (boxes[fig[0]..fig[1]]) |b| for (0..cells) |j| for (0..cells) |i| {
            const c = cellBox(i, j);
            if (b[0] <= c[0] and c[2] <= b[2] and b[1] <= c[1] and c[3] <= b[3]) paint[j][i] = true;
        };
        var area: i128 = 0;
        for (0..cells) |j| for (0..cells) |i| if (paint[j][i]) {
            area += overlapArea(cellBox(i, j), zone);
        };
        var corners: std.ArrayList([2]i64) = .empty;
        defer corners.deinit(gpa);
        for (0..cells + 1) |j| for (0..cells + 1) |i| {
            const n = @as(u32, @intFromBool(at(&paint, i, j))) + @intFromBool(at(&paint, i -% 1, j)) + @intFromBool(at(&paint, i, j -% 1)) + @intFromBool(at(&paint, i -% 1, j -% 1));
            const x = origin + @as(i64, @intCast(i)) * step;
            const y = origin + @as(i64, @intCast(j)) * step;
            const in_side = for (sides) |z| {
                if (z[0] < x and x < z[2] and z[1] < y and y < z[3]) break true;
            } else false;
            if ((n == 1 or n == 3) and zone[0] < x and x < zone[2] and zone[1] < y and y < zone[3] and !in_side) try corners.append(gpa, .{ x, y });
        };
        if (corner_only) {
            if (corners.items.len > 0) try out.append(gpa, .{ .b = @intCast(fig[0]), .measured = @intCast(corners.items.len) });
            continue;
        }
        if (area == 0) continue;
        // Exempt unless one intruding maximal rectangle misses both sides.
        var flagged = false;
        for (0..cells) |x0| for (x0 + 1..cells + 1) |x1| for (0..cells) |y0| for (y0 + 1..cells + 1) |y1| {
            if (!full(&paint, x0, x1, y0, y1)) continue;
            if ((x0 > 0 and full(&paint, x0 - 1, x1, y0, y1)) or (x1 < cells and full(&paint, x0, x1 + 1, y0, y1)) or
                (y0 > 0 and full(&paint, x0, x1, y0 - 1, y1)) or (y1 < cells and full(&paint, x0, x1, y0, y1 + 1))) continue;
            const m = [4]i64{ origin + @as(i64, @intCast(x0)) * step, origin + @as(i64, @intCast(y0)) * step, origin + @as(i64, @intCast(x1)) * step, origin + @as(i64, @intCast(y1)) * step };
            flagged = flagged or (overlapArea(m, zone) > 0 and overlapArea(m, sides[0]) == 0 and overlapArea(m, sides[1]) == 0);
        };
        if (flagged) try out.append(gpa, .{ .b = @intCast(fig[0]), .measured = area });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return out.toOwnedSlice(gpa);
}

fn cellBox(i: usize, j: usize) [4]i64 {
    const x = origin + @as(i64, @intCast(i)) * step;
    const y = origin + @as(i64, @intCast(j)) * step;
    return .{ x, y, x + step, y + step };
}

fn at(paint: *const [cells][cells]bool, i: usize, j: usize) bool {
    return i < cells and j < cells and paint[j][i];
}

fn full(paint: *const [cells][cells]bool, x0: usize, x1: usize, y0: usize, y1: usize) bool {
    for (y0..y1) |j| for (x0..x1) |i| if (!paint[j][i]) return false;
    return true;
}

fn overlapArea(p: [4]i64, q: [4]i64) i128 {
    const w: i128 = @max(0, @min(p[2], q[2]) - @max(p[0], q[0]));
    const h: i128 = @max(0, @min(p[3], q[3]) - @max(p[1], q[1]));
    return w * h;
}

/// Whether the union of `fig` (on the reference grid) meets itself at a
/// point: two cells diagonal across a grid point, the other two empty.
fn pinched(fig: []const [4]i64) bool {
    var paint: [cells + 1][cells + 1]bool = @splat(@splat(false));
    for (fig) |b| {
        var y = b[1];
        while (y < b[3]) : (y += step) {
            var x = b[0];
            while (x < b[2]) : (x += step) paint[@intCast(@divExact(y - origin, step))][@intCast(@divExact(x - origin, step))] = true;
        }
    }
    for (1..cells + 1) |j| for (1..cells + 1) |i| {
        const ul = paint[j][i - 1];
        const ur = paint[j][i];
        const ll = paint[j - 1][i - 1];
        const lr = paint[j - 1][i];
        if ((ul and lr and !ur and !ll) or (ur and ll and !ul and !lr)) return true;
    };
    return false;
}

/// Whether `r` stays at least 1 apart from every one of `boxes`.
fn apart(r: [4]i64, boxes: []const [4]i64) bool {
    for (boxes) |q| if (!(r[2] < q[0] or q[2] < r[0] or r[3] < q[1] or q[3] < r[1])) return false;
    return true;
}

// ---- tests ----

test "a U whose one leg reaches the side zone still intrudes with its other leg" {
    // Oracle: TritonRoute (`drt::check_drc`, recorded): a U of legs x =
    // 500..700 and 1400..1600 joined at y = 2500..3000 is flagged with
    // EXCEPTWITHIN 0.4 0.8; the left leg is a maximal rectangle inside the
    // box (200 x 500 = 100000) that misses both side zones, though the
    // right leg reaches x = 1400..1800. An L whose foot reaches the zone and
    // whose upright does not is flagged the same way (its 800 x 200 foot
    // and 200 x 300 of upright inside).
    try expectFound(&.{ line, .{ 500, 500, 700, 3000 }, .{ 500, 2500, 1600, 3000 }, .{ 1400, 500, 1600, 3000 } }, .{ 400, 800 }, false, &.{.{ .b = 1, .measured = 100_000 }});
    try expectFound(&.{ line, .{ 500, 500, 1600, 700 }, .{ 500, 700, 700, 3000 } }, .{ 400, 800 }, false, &.{.{ .b = 1, .measured = 220_000 }});
}

test "a block is exempt once it overlaps a side zone, not while it only touches it" {
    // Oracle: TritonRoute (recorded): a block from x = -250 to 1401 is
    // clean and to 1400 flagged; positive-area overlap is the boundary, as
    // the block is its own one maximal rectangle (1550 x 500 inside).
    try expectFound(&.{ line, .{ -250, 500, 1401, 2000 } }, .{ 400, 800 }, false, &.{});
    try expectFound(&.{ line, .{ -250, 500, 1400, 2000 } }, .{ 400, 800 }, false, &.{.{ .b = 1, .measured = 1550 * 500 }});
}

test "with CORNERONLY a corner is exempt strictly inside a side zone, whatever its figure reaches" {
    // Oracle: TritonRoute (recorded): with EXCEPTWITHIN 0.4 0.8, a block
    // whose corner (500, 500) is inside is flagged whether it stops at
    // x = 1400, 1401 or 2500 (the corner is in no side zone); an L of foot
    // x = 500..1600 and upright x = 500..700 is flagged (corners (500, 500)
    // and (700, 700)). With EXCEPTWITHIN 0.1 0.8 (right zone x =
    // 1100..1800, overlapping the box) a block from x = 1101 is clean, its
    // corner strictly inside the zone, and from x = 1100 flagged, the
    // corner on the zone's edge.
    for ([_]i64{ 1400, 1401, 2500 }) |x| try expectFound(&.{ line, .{ 500, 500, x, 2000 } }, .{ 400, 800 }, true, &.{.{ .b = 1, .measured = 1 }});
    try expectFound(&.{ line, .{ 500, 500, 1600, 700 }, .{ 500, 700, 700, 3000 } }, .{ 400, 800 }, true, &.{.{ .b = 1, .measured = 2 }});
    try expectFound(&.{ line, .{ 1101, 500, 2500, 2000 } }, .{ 100, 800 }, true, &.{});
    try expectFound(&.{ line, .{ 1100, 500, 2500, 2000 } }, .{ 100, 800 }, true, &.{.{ .b = 1, .measured = 1 }});
}

test "random figures: every finding equals the painted-grid reference" {
    // Oracle: the module doc's brute-force reference over 150 random
    // layouts of up to 5 figures, each 1 to 3 boxes on a 200 grid joined
    // by area and meeting nowhere at a point alone, beside a 100-wide end
    // (eol width 150, so no 200-grid edge is an end; EXCEPTWITHIN 0.4 0.8
    // on its sides of x = -800..-400 and 500..900), with and without
    // CORNERONLY.
    var rng = Rng.init(0xD14E);
    var flagged: usize = 0;
    var exempt: usize = 0;
    for (0..150) |round| {
        var boxes: std.ArrayList([4]i64) = .empty;
        defer boxes.deinit(gpa);
        try boxes.append(gpa, .{ 0, -3000, 100, 0 });
        var figs: std.ArrayList([2]usize) = .empty;
        defer figs.deinit(gpa);
        var tries: u32 = 0;
        while (figs.items.len < 5 and tries < 200) : (tries += 1) {
            const from = boxes.items.len;
            var fig: [3][4]i64 = undefined;
            const count: usize = @intCast(rng.range(1, 4));
            for (0..count) |k| {
                const w = rng.range(1, 6) * step;
                const h = rng.range(1, 6) * step;
                const x = if (k == 0) rng.range(-6, 6) * step else rng.range(@divExact(fig[0][0] - w, step) + 1, @divExact(fig[0][2], step)) * step;
                const y = if (k == 0) rng.range(1, 5) * step else rng.range(@max(1, @divExact(fig[0][1] - h, step) + 1), @divExact(fig[0][3], step)) * step;
                fig[k] = .{ x, y, x + w, y + h };
            }
            var ok = true;
            for (fig[0..count]) |b| ok = ok and b[0] >= origin and b[2] <= origin + cells * step and b[3] <= origin + cells * step and apart(.{ b[0] - step + 1, b[1] - step + 1, b[2] + step - 1, b[3] + step - 1 }, boxes.items);
            if (!ok or pinched(fig[0..count])) continue;
            try boxes.appendSlice(gpa, fig[0..count]);
            try figs.append(gpa, .{ from, boxes.items.len });
        }
        const corner_only = round % 2 == 1;
        const got = try findings(boxes.items, 150, .{ 400, 800 }, corner_only);
        defer gpa.free(got);
        const want = try reference(boxes.items, figs.items, .{ 400, 800 }, corner_only);
        defer gpa.free(want);
        try testing.expectEqualSlices(Found, want, got);
        flagged += got.len;
        const plain = try findings(boxes.items, 150, null, corner_only);
        defer gpa.free(plain);
        exempt += plain.len - got.len;
    }
    // The layouts exercise both outcomes.
    try testing.expect(flagged > 40);
    try testing.expect(exempt > 20);
}
