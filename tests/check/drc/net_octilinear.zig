//! Net spacing on layers with 45-degree edges (DRC-080, DRC-081): the wells
//! gf180mcu's NW.2b, LPW.2a and DN.2b space, chamfered. The distance is the
//! plain spacing's; what is new is the net of a derived layer's shape, read
//! from the area it shares with the conductors under it.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Rng = testgen.Rng;

const head =
    \\grid 1nm
    \\layer well = gds(1, 0)
    \\layer cont = gds(2, 0)
    \\layer m1 = gds(3, 0)
    \\layer hv = gds(4, 0)
    \\connect conductors [well, m1]
    \\connect touch_within_layer
    \\connect via cont [well, m1]
    \\layer well_hv = well.interacting(hv)
    \\rule plain space(well) >= 40nm
    \\rule diff space(well; nets: different) >= 40nm
    \\rule same space(well; nets: same) >= 40nm
    \\rule hv_diff space(well_hv; nets: different) >= 40nm
    \\rule hv_same space(well_hv; nets: same) >= 40nm
    \\rule pair space(well_hv, well; nets: different) >= 40nm
    \\
;

// ---- private ----

/// A 100-square at `(x, y)` with its corners cut by 30.
fn octagon(x: i64, y: i64) [8][2]i64 {
    return .{ .{ x + 30, y }, .{ x + 70, y }, .{ x + 100, y + 30 }, .{ x + 100, y + 70 }, .{ x + 70, y + 100 }, .{ x + 30, y + 100 }, .{ x, y + 70 }, .{ x, y + 30 } };
}

/// The findings of `id`, each as `x y measured`, sorted, one per line.
fn text(a: std.mem.Allocator, r: *const common.Run, id: []const u8) ![]const u8 {
    const row = r.row(id);
    try testing.expectEqual(.ran, row.outcome);
    const lines = try a.alloc([]const u8, row.findings.len);
    for (lines, row.findings) |*l, f| l.* = try std.fmt.allocPrint(a, "{d} {d} {d}", .{ f.at[0], f.at[1], f.measured.raw });
    std.mem.sort([]const u8, lines, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return std.mem.join(a, "\n", lines);
}

// ---- tests ----

test "chamfered wells are held to the net rules at their 45-degree distance" {
    // Oracle: construct-from-answer, on octagons A at (0, 0), B at (120, 60)
    // and C at (0, 130). A's corner (100, 70) and B's (120, 90) are the ends
    // of facing 45-degree edges, 20√2 = 28.28 apart; B's and C's edges lie
    // on x - y = -10 and x - y = -60 and face, 50/√2 = 35.36 apart; A and C
    // are 30 apart in y. Each is reported floored. A and C are one net
    // through m1, B its own; hv is on A and B.
    var layout: common.Layout = .{};
    defer layout.deinit();
    for ([_][2]i64{ .{ 0, 0 }, .{ 120, 60 }, .{ 0, 130 } }) |o| try layout.polygon("well", &octagon(o[0], o[1]));
    try layout.polygon("hv", &octagon(0, 0));
    try layout.polygon("hv", &octagon(120, 60));
    try layout.polygon("cont", &.{ .{ 40, 40 }, .{ 60, 40 }, .{ 60, 60 }, .{ 40, 60 } });
    try layout.polygon("cont", &.{ .{ 40, 170 }, .{ 60, 170 }, .{ 60, 190 }, .{ 40, 190 } });
    try layout.polygon("m1", &.{ .{ 40, 40 }, .{ 60, 40 }, .{ 60, 190 }, .{ 40, 190 } });
    var r = try common.run(head, &layout);
    defer r.deinit();
    for ([_]struct { []const u8, []const i128 }{
        .{ "plain", &.{ 28, 30, 35 } },
        .{ "diff", &.{ 28, 35 } },
        .{ "same", &.{30} },
        .{ "hv_diff", &.{28} },
        .{ "hv_same", &.{} },
        .{ "pair", &.{ 28, 28, 35 } },
    }) |want| {
        const row = r.row(want[0]);
        try testing.expectEqual(.ran, row.outcome);
        var got: [8]i128 = undefined;
        for (row.findings, got[0..row.findings.len]) |f, *g| g.* = f.measured.raw;
        std.mem.sort(i128, got[0..row.findings.len], {}, std.sort.asc(i128));
        testing.expectEqualSlices(i128, want[1], got[0..row.findings.len]) catch |e| {
            std.debug.print("{s}\n", .{want[0]});
            return e;
        };
    }
}

test "a far octagon changes no net finding on a layout of rectangles" {
    // Oracle: metamorphic. A layer of rectangles alone takes the rectangle
    // path to a derived shape's net; one octagon out of every rule's reach
    // sends the same layout down the polygon path, so the two answer alike.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = Rng.init(0x4E45);
    var found: usize = 0;
    for (0..60) |_| {
        var layout: common.Layout = .{};
        defer layout.deinit();
        for ([_]struct { []const u8, i64, i64, usize }{ .{ "well", 40, 120, 9 }, .{ "hv", 60, 200, 3 }, .{ "cont", 10, 20, 6 }, .{ "m1", 30, 300, 3 } }) |l| for (0..l[3]) |_| {
            const x = rng.range(0, 600);
            const y = rng.range(0, 600);
            const w = rng.range(l[1], l[2]);
            const h = rng.range(l[1], l[2]);
            try layout.polygon(l[0], &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } });
        };
        var straight = try common.run(head, &layout);
        defer straight.deinit();
        try layout.polygon("well", &octagon(5_000, 5_000));
        var sloped = try common.run(head, &layout);
        defer sloped.deinit();
        for ([_][]const u8{ "diff", "same", "hv_diff", "hv_same", "pair" }) |id| {
            const want = try text(a, &straight, id);
            try testing.expectEqualStrings(want, try text(a, &sloped, id));
            found += @intFromBool(want.len > 0);
        }
    }
    // Every rule and both paths see findings, not empty layouts.
    try testing.expect(found > 100);
}
