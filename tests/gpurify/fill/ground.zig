//! Grounded `gpurify fill` (report F22): every square tied to the line's
//! ground net by a cut to it or a bar to a tied square, checked by the
//! run's own connectivity extraction of the written GDS and by the deck's
//! DRC on the ties.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const Label = work.Label;

/// The strap a tied square's cut lands on, its label, and the die.
const strap: Rect = .{ "met2", 0, 0, 10_000, 1_000 };
const vss: Label = .{ "m2lbl", "VSS", 500, 500 };
const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };

const line = "size 1um space 1um keep 1um avoid [met1]";
const tie = " ground \"VSS\" tie via1 tie_size 400nm tie_enclosure 100nm tie_space 400nm";

// ---- private ----

/// met1, its fill and met2 over it, via1 joining both to met2, the ties'
/// width, spacing and enclosure rules, and one `fill` line.
fn deck(gpa: Allocator, min: []const u8, fill: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer via1 = gds(5, 0)
        \\layer met2 = gds(2, 0)
        \\layer m2lbl = gds(2, 5)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\layer fill_cut = via1 and fill1
        \\connect conductors [m1all, met2]
        \\connect touch_within_layer
        \\connect via via1 [m1all, met2]
        \\connect label m2lbl names met2
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= {s}
        \\rule f.w width(fill1) >= 200nm
        \\rule f.s space(fill1) >= 200nm
        \\rule f.d space(fill1, met1) >= 300nm
        \\rule f.v space(via1) >= 200nm
        \\rule f.e enclosure(fill_cut, fill1) >= 50nm
        \\rule f.e2 enclosure(fill_cut, met2) >= 50nm
        \\fill fill1 for m1all {s}
        \\
    , .{ min, fill });
}

test "a square is tied by a cut to the strap or a bar to a tied square" {
    // Oracle: hand-derived. A VSS strap over the bottom row of 1 um squares
    // on a 2 um pitch: five squares each take a cut centred in them. The
    // rows above touch no strap; each square is tied by a 400 nm bar down
    // to the one below it, 1.4 um² a pair. The minimum 0.25 (25 um²) needs
    // 5 + 1.4·n >= 25, n = 15: rows 1 to 3. Without `link` only the bottom
    // row can be tied and the window stays short.
    inline for (.{ .{ " link 400nm", 20 }, .{ "", 5 } }) |c| {
        var w: Work = try .init(try deck(testing.allocator, "0.25", line ++ tie ++ c[0]), &.{ die, strap }, &.{vss});
        defer w.deinit();
        const f = (try w.fill(.{}))[0][0];
        try testing.expectEqual(c[1], f.squares.len);
        try testing.expectEqual(5, f.cuts.len);
        try testing.expectEqual(c[1] - 5, f.links.len);
        var cuts: [5][2]i64 = undefined;
        for (&cuts, 0..) |*k, i| k.* = .{ 2000 * @as(i64, @intCast(i)) + 300, 300 };
        try testing.expectEqualDeep(try work.squares(w.arena(), 400, &cuts), try w.boxes("out.gds", "via1"));
        for (f.links, 0..) |b, i| {
            const x = 2000 * @as(i64, @intCast(i % 5)) + 300;
            const y = 2000 * @as(i64, @intCast(i / 5)) + 1000;
            try testing.expectEqual([4]i64{ x, y, x + 400, y + 1000 }, [4]i64{ b.xlo, b.ylo, b.xhi, b.yhi });
        }
        try testing.expectEqual(0, try w.off("out.gds", "fill1", "m1all", "VSS"));
        const found = try w.drc("out.gds");
        try testing.expectEqual(@as(usize, if (c[1] == 20) 0 else 1), found.len);
        if (found.len > 0) try testing.expectEqualStrings("pd.min", found[0]);
    }
}

test "a layout without the ground net is refused, naming it" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (Grounded fill):
    // no net matching the pattern on the conductor the cuts land on.
    var w: Work = try .init(try deck(testing.allocator, "0.25", line ++ tie), &.{ die, strap }, &.{.{ "m2lbl", "VDD", 500, 500 }});
    defer w.deinit();
    try testing.expectError(error.NoGroundNet, w.fill(.{}));
}

test "every square of random grounded fill is on the ground net and shorts nothing" {
    // Oracle: the connectivity extraction of the written GDS, which shares
    // no code with the fill's ties, and the deck's DRC on them: every fill
    // shape on VSS, no wire of another net on it, no width, spacing or
    // enclosure finding. Every tile edge and thread count writes the same
    // bytes. 15 random layouts of met1 wires, straps of two nets and cuts
    // already drawn, some of them bare: no square lands on one.
    var tied: usize = 0;
    var linked: usize = 0;
    for (0..15) |seed| {
        var rng: testgen.Rng = .init(seed);
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.append(testing.allocator, die);
        for (0..@intCast(rng.range(0, 5))) |_| {
            const x = rng.range(0, 90) * 100;
            const y = rng.range(0, 90) * 100;
            try rects.append(testing.allocator, .{ "met1", x, y, x + rng.range(4, 30) * 100, y + rng.range(4, 30) * 100 });
        }
        const first = rng.range(0, 25) * 100;
        const wide = rng.range(4, 10) * 100;
        const step = wide + rng.range(3, 30) * 100;
        try rects.append(testing.allocator, .{ "met2", first, 0, first + wide, 10_000 });
        try rects.append(testing.allocator, .{ "met2", first + step, 0, first + step + wide, 10_000 });
        for (0..@intCast(rng.range(0, 6))) |k| {
            const y = @as(i64, @intCast(k)) * 1500 + 100;
            try rects.append(testing.allocator, .{ "via1", first + 100, y, first + 300, y + 200 });
        }
        const labels = [_]Label{ .{ "m2lbl", "VSS", first + 50, 50 }, .{ "m2lbl", "VDD", first + step + 50, 50 } };
        const keys = if (rng.below(2) == 0) "size 500nm" else "size [900nm, 400nm] stagger 200nm";
        const fill = try std.fmt.allocPrint(testing.allocator, "{s} space 300nm keep 300nm avoid [met1] ground \"VSS\" tie via1 tie_size 200nm tie_enclosure 100nm tie_space 200nm link 200nm", .{keys});
        defer testing.allocator.free(fill);
        var w: Work = try .init(try deck(testing.allocator, "0.4", fill), rects.items, &labels);
        defer w.deinit();
        const got = try w.fill(.{});
        const f = got[0][0];
        tied += f.cuts.len;
        linked += f.links.len;
        try testing.expectEqual(f.squares.len, f.cuts.len + f.links.len);
        try testing.expectEqual(0, try w.off("out.gds", "fill1", "m1all", "VSS"));
        try testing.expectEqual(0, try w.off("out.gds", "met2", "met2", "V*"));
        const bytes = try w.arena().dupe(u8, got[1]);
        for (try w.drc("out.gds")) |rule| if (rule[0] == 'f') {
            std.debug.print("seed {d}: {s}\n", .{ seed, rule });
            return error.TestFillFinding;
        };
        for ([_]u32{ 8, 32 }) |edge| try testing.expect(std.mem.eql(u8, bytes, (try w.fill(.{ .tile_sites = edge, .threads = 3 }))[1]));
    }
    try testing.expect(tied > 50 and linked > 100);
}

test "a ground net whose only label lies on no shape is refused, naming the label" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (Grounded fill):
    // the strap may be VSS, and no label says so. With the same text on the
    // strap too, the fill is that of the layout without the stray one.
    const stray: Label = .{ "m2lbl", "VSS", 50_000, 50_000 };
    var lost: Work = try .init(try deck(testing.allocator, "0.05", line ++ tie), &.{ die, strap }, &.{stray});
    defer lost.deinit();
    try testing.expectError(error.UnplacedNet, lost.fill(.{}));
    var squares: [2]usize = undefined;
    for ([_][]const Label{ &.{vss}, &.{ stray, vss } }, &squares) |labels, *n| {
        var w: Work = try .init(try deck(testing.allocator, "0.05", line ++ tie), &.{ die, strap }, labels);
        defer w.deinit();
        n.* = (try w.fill(.{}))[0][0].squares.len;
    }
    try testing.expect(squares[0] > 0);
    try testing.expectEqual(squares[0], squares[1]);
}
