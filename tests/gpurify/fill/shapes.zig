//! `gpurify fill`'s shape forms (report F22): staggered rows, several
//! sizes largest first, and a keep per avoided layer. Each case's squares
//! are hand-derived, and the deck's own DRC on the written GDS reports no
//! fill width, spacing or fill-to-drawn finding.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;

/// The die: the 10 um square every case fills.
const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };

// ---- private ----

/// A 10 um die's deck: met1 and its fill, one minimum density rule at
/// `min` over the whole die, the fill rules, and a `fill` line ending in
/// `line`.
fn deck(gpa: Allocator, min: []const u8, line: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= {s}
        \\rule f.w width(fill1) >= 1um
        \\rule f.s space(fill1) >= 1um
        \\rule f.d space(fill1, met1) >= 1um
        \\rule f.x space(fill1, nofill) >= 500nm
        \\fill fill1 for m1all {s}
        \\
    , .{ min, line });
}

test "a staggered row starts the stagger on from the row below" {
    // Oracle: hand-derived. A bare 10 um die filled to the end (a minimum of
    // 1 it cannot reach), 1 um squares on a 2 um pitch, `stagger 1um`: the
    // rows at y = 0, 4, 8 um start at x = 0 and the rows at 2 and 6 um at
    // x = 1 um, five squares each (the last at 9 um ends on the die edge).
    var w: Work = try .init(try deck(testing.allocator, "1", "size 1um space 1um keep 1um avoid [met1, nofill] stagger 1um"), &.{die}, &.{});
    defer w.deinit();
    try testing.expectEqual(25, (try w.fill(.{}))[0][0].squares.len);
    var corners: [25][2]i64 = undefined;
    for (&corners, 0..) |*c, i| {
        const row: i64 = @intCast(i / 5);
        c.* = .{ 2000 * @as(i64, @intCast(i % 5)) + 1000 * @mod(row, 2), 2000 * row };
    }
    try testing.expectEqualDeep(try work.squares(w.arena(), 1000, &corners), try w.boxes("out.gds", "fill1"));
    const found = try w.drc("out.gds");
    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings("pd.min", found[0]);
}

test "several sizes fill largest first and the smaller fill the gaps" {
    // Oracle: hand-derived. met1 down x = 4 to 6 um keeps 1 um: 2 um
    // squares on a 3 um pitch fit only in the column at x = 0 (rows at 0,
    // 3, 6 um; x = 3 and 6 um are within 1 um of met1). The 1 um squares
    // on a 2 um pitch keep 1 um from those too, which shuts every column
    // but x = 8 um: five of them. With the minimum at 0.37, met1's 0.2,
    // three 4 % and five 1 % squares end the window on it exactly.
    const met1: Rect = .{ "met1", 4_000, 0, 6_000, 10_000 };
    var w: Work = try .init(try deck(testing.allocator, "0.37", "size [2um, 1um] space 1um keep 1um avoid [met1, nofill]"), &.{ die, met1 }, &.{});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(8, filled.squares.len);
    // The large squares come first.
    for (filled.squares[0..3]) |s| try testing.expectEqual(@as(i64, 2000), s.xhi - s.xlo);
    var want: std.ArrayList([4]i64) = .empty;
    try want.appendSlice(w.arena(), try work.squares(w.arena(), 2000, &.{ .{ 0, 0 }, .{ 0, 3000 }, .{ 0, 6000 } }));
    try want.appendSlice(w.arena(), try work.squares(w.arena(), 1000, &.{ .{ 8000, 0 }, .{ 8000, 2000 }, .{ 8000, 4000 }, .{ 8000, 6000 }, .{ 8000, 8000 } }));
    std.mem.sort([4]i64, want.items, {}, work.lessBox);
    try testing.expectEqualDeep(@as([]const [4]i64, want.items), try w.boxes("out.gds", "fill1"));
    try testing.expectEqual(0, (try w.drc("out.gds")).len);
}

test "keep_by keeps its own distance from one avoided layer" {
    // Oracle: hand-derived. A no-fill box over x = 6 to 10 um: with `keep
    // 1um` for both layers, the columns at 4 um and left of met1's 1 um are
    // shut only by met1 (x < 3 um) and the box (x > 5 um), so x = 4 um is
    // free; `keep_by [(nofill, 500nm)]` lets no other column in (x = 6 um
    // is on the box). `keep_by [(nofill, 2um)]` shuts x = 4 um too, and off
    // the grid leaves x = 3 to 4 um: a column there. Each
    // output keeps at least its own distance (f.x, 500 nm).
    const met1: Rect = .{ "met1", 0, 0, 2_000, 10_000 };
    const nofill: Rect = .{ "nofill", 6_000, 0, 10_000, 10_000 };
    inline for (.{ .{ "", 4000 }, .{ " keep_by [(nofill, 500nm)]", 4000 }, .{ " keep_by [(nofill, 2um)]", 3000 } }) |c| {
        var w: Work = try .init(try deck(testing.allocator, "0.6", "size 1um space 1um keep 1um avoid [met1, nofill]" ++ c[0]), &.{ die, met1, nofill }, &.{});
        defer w.deinit();
        const squares = (try w.fill(.{}))[0][0].squares;
        try testing.expectEqual(5, squares.len);
        for (squares) |s| try testing.expectEqual(@as(i64, c[1]), s.xlo);
        try testing.expectEqual(0, std.mem.count(u8, try std.mem.join(w.arena(), " ", try w.drc("out.gds")), "f."));
    }
}
