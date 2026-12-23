//! `gpurify fill`'s density targets (catalog FLOW-007, report F22): a
//! `cover_density` fills each window to its fraction, `density_balance`
//! brings windows next to each other within its bound, `density_cmp`
//! brings a rule's window range within its bound. Each is checked three
//! ways on the written GDS: hand-derived squares, a plain window-area
//! count (work.zig, `Work.densities`), and the deck's own density DRC.
//! The shapes, timing and tile suites are this file's siblings.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;

// ---- private ----

/// A deck over met1 and its fill with one density rule pair on `die`
/// (`window`, `step`, `min`, `max`), the fill rules, and one `fill` line
/// ending in `keys`.
fn deck(gpa: Allocator, window: []const u8, min: []const u8, max: []const u8, fill: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\rule pd.min density(m1all, die; window: {s}, step: {s}) >= {s}
        \\rule pd.max density(m1all, die; window: {s}, step: {s}) <= {s}
        \\rule f.w width(fill1) >= 1um
        \\rule f.s space(fill1) >= 250nm
        \\rule f.d space(fill1, met1) >= 1um
        \\rule f.x forbidden(fill1 and nofill)
        \\fill fill1 for m1all {s}
        \\
    , .{ window, window, min, window, window, max, fill });
}

fn count(names: []const []const u8, rule: []const u8) usize {
    var n: usize = 0;
    for (names) |r| n += @intFromBool(std.mem.eql(u8, r, rule));
    return n;
}

test "cover_density fills a window to its fraction, not only to the minimum" {
    // Oracle: hand-derived, then a plain window count and the deck's DRC.
    // A 10 um die, met1 on its left 2 um (20 %). Sites are 1 um squares on
    // a 1.5 um pitch; within 1 um of met1 are the columns at 0 and 1.5 um,
    // leaving five columns (3 to 9 um) of seven rows, 1 % each. The minimum
    // 0.3 takes ten squares (rows 0 and 1); `cover_density 0.4` takes
    // twenty (rows 0 to 3), and the window ends at exactly 0.4.
    const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };
    const met1: Rect = .{ "met1", 0, 0, 2_000, 10_000 };
    const line = "size 1um space 500nm keep 1um avoid [met1, nofill]";
    inline for (.{ .{ "", 10, 0.3 }, .{ " cover_density 0.4", 20, 0.4 } }) |c| {
        var w: Work = try .init(try deck(testing.allocator, "10um", "0.3", "0.6", line ++ c[0]), &.{ die, met1 }, &.{});
        defer w.deinit();
        const filled = (try w.fill(.{}))[0];
        try testing.expectEqual(c[1], filled[0].squares.len);
        var corners: [20][2]i64 = undefined;
        for (corners[0..c[1]], 0..) |*k, i| k.* = .{ 3000 + 1500 * @as(i64, @intCast(i % 5)), 1500 * @as(i64, @intCast(i / 5)) };
        try testing.expectEqualDeep(try work.squares(w.arena(), 1000, corners[0..c[1]]), try w.boxes("out.gds", "fill1"));
        const d = try w.densities("out.gds", &.{ "met1", "fill1" }, 10_000, 10_000, 1, 1);
        try testing.expectApproxEqAbs(@as(f64, c[2]), d[0], 1e-12);
        try testing.expectEqual(0, (try w.drc("out.gds")).len);
    }
}

test "density_balance brings a window within its bound of a denser neighbour" {
    // Oracle: hand-derived, then a plain window count. A 20 by 10 um die in
    // two 10 um windows; met1 covers the left one's first 6 um (0.6). Sites
    // are 1 um on a 1.25 um pitch, 8 by 8 in the right window. The minimum
    // 0.2 alone takes 20 squares there, 0.4 apart; with `density_balance
    // 0.1` its target is 0.6 - 0.1 = 0.5: fifty squares (six rows and two),
    // and the two windows end exactly 0.1 apart. The left window, above its
    // own targets, takes none.
    const die: Rect = .{ "die", 0, 0, 20_000, 10_000 };
    const met1: Rect = .{ "met1", 0, 0, 6_000, 10_000 };
    const line = "size 1um space 250nm keep 1um avoid [met1, nofill]";
    inline for (.{ .{ "", 20, 0.2 }, .{ " density_balance 0.1", 50, 0.5 } }) |c| {
        var w: Work = try .init(try deck(testing.allocator, "10um", "0.2", "0.8", line ++ c[0]), &.{ die, met1 }, &.{});
        defer w.deinit();
        const filled = (try w.fill(.{}))[0];
        try testing.expectEqual(c[1], filled[0].squares.len);
        for (filled[0].squares) |s| try testing.expect(s.xlo >= 10_000);
        const d = try w.densities("out.gds", &.{ "met1", "fill1" }, 10_000, 10_000, 2, 1);
        try testing.expectApproxEqAbs(0.6, d[0], 1e-12);
        try testing.expectApproxEqAbs(@as(f64, c[2]), d[1], 1e-12);
        try testing.expectEqual(0, (try w.drc("out.gds")).len);
    }
}

test "density_cmp brings the range of a rule's windows within its bound" {
    // Oracle: law, by a plain window count: after fill the highest and
    // lowest of the three 10 um windows differ by at most the bound, and
    // each window is at its minimum or above; hand-derived: with met1 at
    // 0.6 in the left window the other two are filled to 0.6 - 0.3 = 0.3
    // exactly (30 squares each of their 64 sites), where the minimum 0.1
    // alone takes ten.
    const die: Rect = .{ "die", 0, 0, 30_000, 10_000 };
    const met1: Rect = .{ "met1", 0, 0, 6_000, 10_000 };
    const line = "size 1um space 250nm keep 1um avoid [met1, nofill]";
    inline for (.{ .{ "", 0.1 }, .{ " density_cmp 0.3", 0.3 } }) |c| {
        var w: Work = try .init(try deck(testing.allocator, "10um", "0.1", "0.8", line ++ c[0]), &.{ die, met1 }, &.{});
        defer w.deinit();
        _ = try w.fill(.{});
        const d = try w.densities("out.gds", &.{ "met1", "fill1" }, 10_000, 10_000, 3, 1);
        try testing.expectApproxEqAbs(0.6, d[0], 1e-12);
        try testing.expectApproxEqAbs(@as(f64, c[1]), d[1], 1e-12);
        try testing.expectApproxEqAbs(@as(f64, c[1]), d[2], 1e-12);
        if (c[0].len > 0) try testing.expect(std.mem.max(f64, d) - std.mem.min(f64, d) <= 0.3 + 1e-12);
        try testing.expectEqual(0, (try w.drc("out.gds")).len);
    }
}

test "fill serves the end windows where the rule puts them" {
    // Oracle: the deck's own density DRC on the filled layout, and hand
    // numbers. A 15 um die, 10 um windows every 10 um. Moved back `inside`,
    // the end windows start at 5 um and fill brings each to 0.3. Left
    // hanging `over`, the corner one starts at 10 um, a quarter of it die:
    // 0.3 of the window is more than the sites there hold, and DRC flags it.
    const die: Rect = .{ "die", 0, 0, 15_000, 15_000 };
    const line = "size 1um space 500nm keep 1um avoid [met1, nofill]";
    inline for (.{ .{ "10um", 1 }, .{ "10um, edge: inside", 0 } }) |c| {
        const plain = try deck(testing.allocator, "10um", "0.3", "0.6", line);
        defer testing.allocator.free(plain);
        const text = try std.mem.replaceOwned(u8, testing.allocator, plain, "step: 10um", "step: " ++ c[0]);
        var w: Work = try .init(text, &.{die}, &.{});
        defer w.deinit();
        _ = try w.fill(.{});
        const found = try w.drc("out.gds");
        try testing.expectEqual(c[1] > 0, count(found, "pd.min") > 0);
        try testing.expectEqual(0, count(found, "pd.max"));
    }
}

test "a target past the maximum stops at the maximum" {
    // Oracle: hand-derived and the deck's DRC. `cover_density 0.9` over a
    // 0.25 maximum: the window holds met1's 0.2 and five 1 % squares, the
    // last that keeps it at or under 0.25; `pd.max` reports nothing.
    const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };
    const met1: Rect = .{ "met1", 0, 0, 2_000, 10_000 };
    var w: Work = try .init(try deck(testing.allocator, "10um", "0.1", "0.25", "size 1um space 500nm keep 1um avoid [met1, nofill] cover_density 0.9"), &.{ die, met1 }, &.{});
    defer w.deinit();
    try testing.expectEqual(5, (try w.fill(.{}))[0][0].squares.len);
    const d = try w.densities("out.gds", &.{ "met1", "fill1" }, 10_000, 10_000, 1, 1);
    try testing.expectApproxEqAbs(0.25, d[0], 1e-12);
    try testing.expectEqual(0, count(try w.drc("out.gds"), "pd.max"));
}

test {
    _ = @import("shapes.zig");
    _ = @import("timing.zig");
    _ = @import("tiles.zig");
    _ = @import("bound.zig");
    _ = @import("masks.zig");
    _ = @import("ground.zig");
    _ = @import("eco.zig");
    _ = @import("pack.zig");
    _ = @import("limits.zig");
    if (@import("paths").comparison_tests) {
        _ = @import("klayout.zig");
        _ = @import("openroad.zig");
    }
}
