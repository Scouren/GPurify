//! `edge_enclosure_euclidean`, KLayout's `enclosed(euclidian)` on edges
//! (D01): over the edges of a 100 square written by hand with its shape on
//! the left, inside an outer layer of axis and 45-degree polygons. Every
//! expected pair was run by hand through KLayout 0.30's
//! `Edges#enclosed_check(euclidian, ignore angle 90)` on the same square and
//! outer polygon; values are exact and floored, where KLayout rounds a
//! distance to a 45-degree line to the unit.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Rule = check.drc.Rule;
const Seg = geom.Seg;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;

const E: LayerId = @fromBackingInt(0);
const outer_layer: LayerId = @fromBackingInt(1);

/// One finding: its measured length and point.
const Found = struct { m: i64, x: i64, y: i64 };

/// The square (0, 0)-(100, 100) as its four edges, counter-clockwise.
const square = [_]Seg{ seg(0, 0, 100, 0), seg(100, 0, 100, 100), seg(100, 100, 0, 100), seg(0, 100, 0, 0) };

// ---- private ----

fn seg(ax: i64, ay: i64, bx: i64, by: i64) Seg {
    return .{ .a = .{ .x = ax, .y = ay }, .b = .{ .x = bx, .y = by } };
}

/// Every finding of the rule at `limit` on `square` inside `outer`, sorted.
fn run(outer: []const [2]i64, limit: i64, out: *std.ArrayList(Found)) !check.report.RuleRun {
    var lb = testgen.shapes.LayoutBuilder.init(2);
    defer lb.deinit(gpa);
    var xs: [16]i64 = undefined;
    var ys: [16]i64 = undefined;
    for (outer, 0..) |p, i| {
        xs[i] = p[0];
        ys[i] = p[1];
    }
    _ = try lb.push(gpa, 1, xs[0..outer.len], ys[0..outer.len]);
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: testgen.shapes.Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    try store.appendEdges(gpa, E, &square);
    var sink: common.Sink = .{};
    defer sink.deinit();
    const rule: Rule = .{ .edge_enclosure_euclidean = .{ .edges = E, .outer = outer_layer, .limit = limit } };
    try common.runRules(&sink, &store, &common.single(rule));
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        try out.append(gpa, .{ .m = @intCast(v.measured.exact()), .x = v.at.x, .y = v.at.y });
    }
    std.mem.sortUnstable(Found, out.items, {}, lessFound);
    return sink.runs.items[0];
}

fn lessFound(_: void, a: Found, b: Found) bool {
    return std.mem.order(i64, &.{ a.m, a.x, a.y }, &.{ b.m, b.x, b.y }) == .lt;
}

fn expectFound(outer: []const [2]i64, limit: i64, want: []const Found) !void {
    var found: std.ArrayList(Found) = .empty;
    defer found.deinit(gpa);
    const row = try run(outer, limit, &found);
    try testing.expectEqual(check.report.Outcome.ran, row.outcome);
    try testing.expectEqualSlices(Found, want, found.items);
}

// ---- tests ----

test "euclidean edge enclosure pairs each side with the outer side facing it" {
    // Oracle: KLayout by hand. The outer box runs 30 left of the square and
    // 50 past its other sides: at 40 only the left side, 30 at the middle
    // of the gap; at 60 all four. An outer side on the square's own left
    // side is a pair at 0.
    const left30 = [_][2]i64{ .{ -30, -50 }, .{ 150, -50 }, .{ 150, 150 }, .{ -30, 150 } };
    try expectFound(&left30, 40, &.{.{ .m = 30, .x = -15, .y = 50 }});
    try expectFound(&left30, 60, &.{ .{ .m = 30, .x = -15, .y = 50 }, .{ .m = 50, .x = 50, .y = -25 }, .{ .m = 50, .x = 50, .y = 125 }, .{ .m = 50, .x = 125, .y = 50 } });
    const flush = [_][2]i64{ .{ 0, -50 }, .{ 150, -50 }, .{ 150, 150 }, .{ 0, 150 } };
    try expectFound(&flush, 40, &.{.{ .m = 0, .x = 0, .y = 50 }});
}

test "euclidean edge enclosure leaves a side outside the layer unpaired" {
    // Oracle: KLayout by hand: the outer box starts at x 50, so the square's
    // left side lies outside it and no outer side faces it (the strip
    // reading would report 0 there). At 120: the top and bottom 50 over
    // x 50..100, the right side 100.
    const right = [_][2]i64{ .{ 50, -50 }, .{ 200, -50 }, .{ 200, 150 }, .{ 50, 150 } };
    try expectFound(&right, 40, &.{});
    try expectFound(&right, 120, &.{ .{ .m = 50, .x = 75, .y = -25 }, .{ .m = 50, .x = 75, .y = 125 }, .{ .m = 100, .x = 150, .y = 50 } });
}

test "euclidean edge enclosure reaches a 45 degree chamfer past a corner" {
    // Oracle: KLayout by hand (gf180mcu ESD.4a's case): the chamfer on
    // x + y = 246 is `46/√2 ≈ 32.53` from the corner (100, 100), past the
    // end of both sides that meet there, and pairs with each; at the middle
    // of the corner and its foot (123, 123). On x + y = 270 it is
    // `70/√2 ≈ 49.50`: under 50, not under 49.
    const chamfer = [_][2]i64{ .{ -50, -50 }, .{ 150, -50 }, .{ 150, 96 }, .{ 96, 150 }, .{ -50, 150 } };
    try expectFound(&chamfer, 40, &.{ .{ .m = 32, .x = 111, .y = 111 }, .{ .m = 32, .x = 111, .y = 111 } });
    const far = [_][2]i64{ .{ -50, -50 }, .{ 150, -50 }, .{ 150, 120 }, .{ 120, 150 }, .{ -50, 150 } };
    try expectFound(&far, 50, &.{ .{ .m = 49, .x = 117, .y = 117 }, .{ .m = 49, .x = 117, .y = 117 } });
    try expectFound(&far, 49, &.{});
}
