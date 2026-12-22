//! Multi-patterning-aware `gpurify fill` (report F22): each square on one
//! mask's fill layer, the masks' densities balanced, and no square closer
//! than `mask_space` to its own mask. The drawn metal is split by the
//! deck's own LELE decomposition, and the deck's DRC checks the result.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;

// ---- private ----

/// met1 split over two masks at 300 nm, a fill layer per mask, the rules
/// on each mask's metal and fill together, and one `fill` line.
fn deck(gpa: Allocator, window: []const u8, min: []const u8, space: []const u8, fill: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill_a = gds(1, 1)
        \\layer fill_b = gds(1, 2)
        \\layer die = gds(3, 0)
        \\layer met1_a = met1.lele(mask: 1, space: 300nm)
        \\layer met1_b = met1.lele(mask: 2, space: 300nm)
        \\layer mask_a = met1_a or fill_a
        \\layer mask_b = met1_b or fill_b
        \\layer m1all = met1 or fill_a or fill_b
        \\rule pd.min density(m1all, die; window: {s}, step: {s}) >= {s}
        \\rule f.a space(mask_a) >= {s}
        \\rule f.b space(mask_b) >= {s}
        \\fill fill_a for m1all {s} masks [(met1_a, fill_a), (met1_b, fill_b)] mask_space {s}
        \\
    , .{ window, window, min, space, space, fill, space });
}

test "squares take turns on the masks, and none has a neighbour on its own" {
    // Oracle: hand-derived. A bare 10 um die, 1 um squares on a 2 um pitch,
    // ten squares for 0.1. Corner neighbours are 1.414 um apart. With a
    // mask space of 1.4 um the two rows colour as a checkerboard, five
    // squares a mask. With 1.5 um a square over the pair A, B can be on
    // neither, so the second row used is the third.
    const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };
    for ([_][]const u8{ "1400nm", "1500nm" }, [_][2][5][2]i64{
        .{ .{ .{ 0, 0 }, .{ 4000, 0 }, .{ 8000, 0 }, .{ 2000, 2000 }, .{ 6000, 2000 } }, .{ .{ 2000, 0 }, .{ 6000, 0 }, .{ 0, 2000 }, .{ 4000, 2000 }, .{ 8000, 2000 } } },
        .{ .{ .{ 0, 0 }, .{ 4000, 0 }, .{ 8000, 0 }, .{ 2000, 4000 }, .{ 6000, 4000 } }, .{ .{ 2000, 0 }, .{ 6000, 0 }, .{ 0, 4000 }, .{ 4000, 4000 }, .{ 8000, 4000 } } },
    }) |space, want| {
        var w: Work = try .init(try deck(testing.allocator, "10um", "0.1", space, "size 1um space 1um keep 1um avoid [met1]"), &.{die}, &.{});
        defer w.deinit();
        const filled = (try w.fill(.{}))[0];
        try testing.expectEqual(2, filled.len);
        for ([_][]const u8{ "fill_a", "fill_b" }, &want) |layer, *corners| try testing.expectEqualDeep(try work.squares(w.arena(), 1000, corners), try w.boxes("out.gds", layer));
        try testing.expectEqual(0, (try w.drc("out.gds")).len);
    }
}

test "each window's masks end as near as the fill can bring them" {
    // Oracle: law, by a plain area count and the deck's DRC, on 15 random
    // layouts. Squares lie the mask space apart, so each may go on either
    // mask; windows are disjoint and every square lies in one. So a
    // window's fill, each square on its lighter mask, leaves the masks
    // apart by at most one square, or by what the drawn metal's imbalance
    // was less all of the window's fill. Every window meets its minimum
    // and no two shapes of a mask are closer than the mask space.
    for (0..15) |seed| {
        var rng: testgen.Rng = .init(seed);
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.append(testing.allocator, .{ "die", 0, 0, 20_000, 20_000 });
        for (0..@intCast(rng.range(1, 6))) |k| {
            // A pair of wires 200 nm apart, so on two masks, or one alone,
            // each in its own 3 um row: no two touch.
            const x = rng.range(0, 150) * 100;
            const y = @as(i64, @intCast(k)) * 3000 + rng.range(0, 15) * 100;
            const long = rng.range(10, 50) * 100;
            try rects.append(testing.allocator, .{ "met1", x, y, x + long, y + 400 });
            if (rng.below(2) == 0) try rects.append(testing.allocator, .{ "met1", x, y + 600, x + long, y + 1000 });
        }
        var w: Work = try .init(try deck(testing.allocator, "5um", "0.12", "300nm", "size 200nm space 300nm keep 300nm avoid [met1]"), rects.items, &.{});
        defer w.deinit();
        const filled = (try w.fill(.{}))[0];
        const square = 200.0 * 200.0 / (5000.0 * 5000.0);
        const before = [2][]const f64{ try w.densities("in.gds", &.{"mask_a"}, 5000, 5000, 4, 4), try w.densities("in.gds", &.{"mask_b"}, 5000, 5000, 4, 4) };
        const after = [2][]const f64{ try w.densities("out.gds", &.{"mask_a"}, 5000, 5000, 4, 4), try w.densities("out.gds", &.{"mask_b"}, 5000, 5000, 4, 4) };
        try testing.expect(filled[0].squares.len > 0 and filled[1].squares.len > 0);
        for (before[0], before[1], after[0], after[1], 0..) |a0, b0, a1, b1, k| {
            const added = (a1 - a0) + (b1 - b0);
            const most = @max(square, @abs(a0 - b0) - added) + 1e-12;
            if (@abs(a1 - b1) <= most) continue;
            std.debug.print("seed {d} window {d}: {d} against {d}, more than {d} apart\n", .{ seed, k, a1, b1, most });
            return error.TestUnbalanced;
        }
        for (try w.drc("out.gds")) |rule| {
            std.debug.print("seed {d}: {s}\n", .{ seed, rule });
            return error.TestUnexpectedFinding;
        }
    }
}
