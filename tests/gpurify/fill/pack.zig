//! Fill off the lattice (src/gpurify/fill/pack.zig): a window the line's
//! lattice leaves short is packed again, and none ends lower for it.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const work = @import("work.zig");
const eco = @import("eco.zig");
const Work = work.Work;
const Rect = work.Rect;

test "a short window is packed from its own corner when its squares lie off it" {
    // Oracle: hand-derived. met1 up x = 0 to 1 um keeps 1 um: the free
    // ground is x = 2 to 10 um, 8 um. 2 um squares on the die's 3 um pitch
    // stand at x = 3 and 6 um, two a row; from the ground's corner, at 2, 5
    // and 8 um, three. Up from 0 both have three rows and no fourth. The
    // window at 0.1 of met1 ends at 0.34 with six and 0.46 with nine, so a
    // minimum of 0.34 leaves the lattice's six and 0.46 takes the nine.
    const deck =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\rule f.s space(fill1) >= 1um
        \\rule f.d space(fill1, met1) >= 1um
        \\fill fill1 for m1all size 2um space 1um keep 1um avoid [met1]
        \\
    ;
    inline for (.{ .{ "0.34", &[_]i64{ 3000, 6000 } }, .{ "0.46", &[_]i64{ 2000, 5000, 8000 } } }) |c| {
        const text = try std.mem.concat(testing.allocator, u8, &.{ deck, "rule pd.min density(m1all, die; window: 10um, step: 10um) >= ", c[0], "\n" });
        var w: Work = try .init(text, &.{ .{ "die", 0, 0, 10_000, 10_000 }, .{ "met1", 0, 0, 1_000, 10_000 } }, &.{});
        defer w.deinit();
        var corners: std.ArrayList([2]i64) = .empty;
        for ([_]i64{ 0, 3000, 6000 }) |y| for (c[1]) |x| try corners.append(w.arena(), .{ x, y });
        _ = try w.fill(.{});
        try testing.expectEqualDeep(try work.squares(w.arena(), 2000, corners.items), try w.boxes("out.gds", "fill1"));
        try testing.expectEqual(0, (try w.drc("out.gds")).len);
    }
}

test "off the lattice no window ends lower, the rules hold and a re-fill gives the bytes" {
    // Oracle: laws, over every fill form of eco.zig, and grounded fill
    // without links, on 6 random layouts each, at a minimum most of the
    // overlapping windows cannot reach: against the lattice alone, by a
    // plain area count, no window is lower (each counted up to the minimum)
    // and many are higher; the deck's DRC finds only short windows; every
    // square of a grounded form is on the ground net; any tiles and threads
    // write the same bytes, and so does `--eco`.
    const grounded = eco.lines.len - 1;
    const unlinked = eco.lines[grounded][0 .. eco.lines[grounded].len - " link 200nm".len];
    const min = 0.5;
    var higher: usize = 0;
    for (eco.lines ++ [_][]const u8{unlinked}, 0..) |line, form| for (0..6) |seed| {
        var rng: testgen.Rng = .init(200 + seed);
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.appendSlice(testing.allocator, &eco.frame);
        for (0..@intCast(rng.range(2, 8))) |_| {
            const x = rng.range(0, 180) * 100;
            const y = rng.range(0, 180) * 100;
            try rects.append(testing.allocator, .{ "met1", x, y, x + rng.range(4, 20) * 100, y + rng.range(4, 20) * 100 });
        }
        if (form == eco.timed_form) try rects.append(testing.allocator, eco.clock);
        const text = try std.mem.concat(testing.allocator, u8, &.{ eco.head, line, "\nrule pd.high density(m1all, die; window: 5um, step: 2500nm) >= 0.5\n" });
        var w: Work = try .init(text, rects.items, &eco.labels);
        defer w.deinit();
        const layers = [_][]const u8{ "met1", "fill1", "fill2" };
        _ = try w.fill(.{ .off_lattice = false });
        const alone = try w.densities("out.gds", &layers, 5000, 2500, 7, 7);
        const got = try w.fill(.{});
        const with = try w.densities("out.gds", &layers, 5000, 2500, 7, 7);
        for (alone, with) |a, p| {
            try testing.expect(@min(p, min) >= @min(a, min) - 1e-12);
            higher += @intFromBool(@min(p, min) > @min(a, min) + 1e-12);
        }
        for (try w.drc("out.gds")) |rule| if (!std.mem.eql(u8, rule, "pd.high") and !std.mem.eql(u8, rule, "pd.min")) {
            std.debug.print("form {d} seed {d}: {s}\n", .{ form, seed, rule });
            return error.TestUnexpectedFinding;
        };
        if (form >= grounded) try testing.expectEqual(0, try w.off("out.gds", "fill1", "m1all", "VSS"));
        const bytes = got[1];
        try testing.expect(std.mem.eql(u8, bytes, (try w.fill(.{ .tile_sites = 8, .threads = 3 }))[1]));
        if (!std.mem.eql(u8, bytes, (try w.eco(bytes, .{}))[1])) {
            std.debug.print("form {d} seed {d}: a re-fill differs\n", .{ form, seed });
            return error.TestNotIdempotent;
        }
    };
    try testing.expect(higher > 50);
}
