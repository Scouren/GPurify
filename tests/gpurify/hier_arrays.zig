//! Interacting arrays evaluated by pitch (`hier_drc.stencil`) against the
//! flat run: random cells arrayed with gaps under and over the spacing
//! halos, every orientation, magnification 2, skewed and reversed steps,
//! rings of the parent beside the array's border, and the parent placed
//! twice, once turned; then the same arrays with some of the child's
//! rectangles cut at 45 degrees.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testgen = @import("testgen");
const gds = testgen.gds;
const paths = @import("paths");
const common = @import("hier_common.zig");
const gpa = testing.allocator;

const Rect = struct { u16, u16, [4]i32 };
const Poly = struct { u16, u16, []const [2]i32 };

// ---- private ----

/// One seed's library: `C0` a few rectangles, `C1` an array of `C0` whose
/// elements never touch, plus rectangles near the array, `TOP` placing
/// `C1` once as it is and, every other seed, once more turned beside it.
/// `slanted` cuts a corner off about half of `C0`'s rectangles at 45
/// degrees, the first always and moved to layer `a`, so spacing on `a`
/// meets a slanted edge in every element; the rest of the case draws the
/// same random numbers.
fn arrayCase(arena: Allocator, seed: u64, slanted: bool) Allocator.Error![]const gds.Structure {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const layers = common.test_layers;
    const drawn = try arena.alloc(Rect, r.intRangeAtMost(usize, 1, 5));
    var child: std.ArrayList(Rect) = .empty;
    var cut: std.ArrayList(Poly) = .empty;
    var box: [4]i32 = .{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
    for (drawn, 0..) |*c, i| {
        const pick = layers[r.uintLessThan(usize, layers.len)];
        const l = if (slanted and i == 0) layers[0] else pick;
        const x = r.intRangeAtMost(i32, 0, 120);
        const y = r.intRangeAtMost(i32, 0, 120);
        const rect: [4]i32 = .{ x, y, x + r.intRangeAtMost(i32, 20, 80), y + r.intRangeAtMost(i32, 20, 80) };
        c.* = .{ l[0], l[1], rect };
        box = .{ @min(box[0], rect[0]), @min(box[1], rect[1]), @max(box[2], rect[2]), @max(box[3], rect[3]) };
        if (slanted and (i == 0 or r.boolean())) {
            try cut.append(arena, .{ l[0], l[1], try chamfered(arena, rect) });
        } else try child.append(arena, c.*);
    }
    assert(child.items.len + cut.items.len == drawn.len);
    const turns: u2 = @intCast(r.uintLessThan(u8, 4));
    const mag: u32 = if (r.uintLessThan(u8, 6) == 0) 2 else 1;
    var w: i32 = (box[2] - box[0]) * @as(i32, @intCast(mag));
    var h: i32 = (box[3] - box[1]) * @as(i32, @intCast(mag));
    if (turns % 2 == 1) std.mem.swap(i32, &w, &h);
    // Gaps under and over the halos (50 nm, 25 nm): elements interact,
    // or not; never touch.
    var col: [2]i32 = .{ w + r.intRangeAtMost(i32, 1, 70), 0 };
    var row: [2]i32 = .{ 0, h + r.intRangeAtMost(i32, 1, 70) };
    if (r.uintLessThan(u8, 4) == 0) row[0] = r.intRangeAtMost(i32, -w, w);
    if (r.uintLessThan(u8, 4) == 0) col[1] = r.intRangeAtMost(i32, -h, h);
    if (r.boolean()) col = .{ -col[0], -col[1] };
    if (r.uintLessThan(u8, 3) == 0) row = .{ -row[0], -row[1] };
    const cols = r.intRangeAtMost(u16, 1, 8);
    const rows = r.intRangeAtMost(u16, 1, 8);
    const refs = try arena.alloc(gds.Placement, 1);
    refs[0] = .{ .cell = "C0", .reflect = r.boolean(), .quarter_turns = turns, .mag = mag, .at = .{ 0, 0 }, .array = .{ .cols = cols, .rows = rows, .col_step = col, .row_step = row } };
    // Rectangles beside the array: over its corners and edges, or apart.
    const span_x = @as(i32, cols) * @as(i32, @intCast(@abs(col[0]))) + w;
    const span_y = @as(i32, rows) * @as(i32, @intCast(@abs(row[1]))) + h;
    const own = try arena.alloc(Rect, r.uintLessThan(usize, 4));
    for (own) |*o| {
        const l = layers[r.uintLessThan(usize, layers.len)];
        const x = r.intRangeAtMost(i32, -span_x - 100, span_x + 100);
        const y = r.intRangeAtMost(i32, -span_y - 100, span_y + 100);
        o.* = .{ l[0], l[1], .{ x, y, x + r.intRangeAtMost(i32, 20, 90), y + r.intRangeAtMost(i32, 20, 90) } };
    }
    const tops = try arena.alloc(gds.Placement, if (seed % 2 == 0) 1 else 2);
    tops[0] = .{ .cell = "C1" };
    if (tops.len == 2) tops[1] = .{ .cell = "C1", .reflect = r.boolean(), .quarter_turns = @intCast(r.uintLessThan(u8, 4)), .at = .{ r.intRangeAtMost(i32, -span_x, span_x), r.intRangeAtMost(i32, -span_y, span_y) } };
    const cells = try arena.alloc(gds.Structure, 3);
    cells[0] = .{ .name = "C0", .rects = child.items, .polys = cut.items };
    cells[1] = .{ .name = "C1", .rects = own, .refs = refs };
    cells[2] = .{ .name = "TOP", .refs = tops };
    assert(cells.len == 3 and w > 0 and h > 0);
    return cells;
}

/// Box `b` with its upper-right corner cut at 45 degrees, half its shorter
/// side deep: five vertices, counter-clockwise.
fn chamfered(arena: Allocator, b: [4]i32) Allocator.Error![]const [2]i32 {
    const deep = @divTrunc(@min(b[2] - b[0], b[3] - b[1]), 2);
    assert(deep >= 1 and b[0] < b[2] and b[1] < b[3]);
    return arena.dupe([2]i32, &.{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] - deep }, .{ b[2] - deep, b[3] }, .{ b[0], b[3] } });
}

/// Runs array cases 0 to `seeds` and `more` through both routes, failing
/// on the first difference with its seed printed; returns the elements evaluated by
/// pitch and the seeds where any were.
fn sweep(seeds: u32, more: ?u32, slanted: bool) !struct { u64, u32 } {
    var stencilled: u64 = 0;
    var by_pitch: u32 = 0;
    for (0..seeds + @intFromBool(more != null)) |k| {
        const seed = if (k < seeds) k else more.?;
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try arrayCase(a, seed, slanted);
        const loaded = try common.loadCells(a, cells, common.test_deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        common.expectSame(&loaded.strings, &both) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
        stencilled += both.stencilled;
        by_pitch += @intFromBool(both.stencilled != 0);
    }
    assert(by_pitch <= seeds + 1);
    return .{ stencilled, by_pitch };
}

// ---- tests ----

test "interacting arrays evaluated by pitch report what flat DRC reports" {
    // Oracle: differential against the flat run (it reads the flattened
    // store, never the hierarchy), row for row and run for run, on seeded
    // arrays whose elements interact through the spacing halos without
    // touching, beside rectangles of their parent that reach the border,
    // under every orientation and skewed or reversed steps. 80 seeds by
    // default, 1000 under -Dslow-tests. Most seeds must take the pitch
    // path for some element.
    const seeds: u32 = if (paths.slow_tests) 1000 else 80;
    const stencilled, const by_pitch = try sweep(seeds, null, false);
    try testing.expect(by_pitch >= seeds / 3);
    try testing.expect(stencilled >= 10 * seeds);
}

test "interacting arrays with 45-degree edges evaluated by pitch report what flat DRC reports" {
    // Oracle: differential against the flat run, as above, on the same
    // seeded arrays with a corner cut at 45 degrees off at least one of
    // the child's rectangles. Spacing on one layer takes any angle
    // (`kinds.anyAngle`), so its templates now hold slanted edges while
    // the rectilinear-only kinds on those layers go flat. Most seeds must
    // still take the pitch path. Seed 252 found spacing between two layers
    // marking a slanted crossing at a point rounded toward zero, which
    // differs between a template's frame and the die's: it always runs.
    const seeds: u32 = if (paths.slow_tests) 1000 else 80;
    const stencilled, const by_pitch = try sweep(seeds, 252, true);
    try testing.expect(by_pitch >= seeds / 3);
    try testing.expect(stencilled >= 10 * seeds);
}
