//! `enclosure_euclidean`, KLayout's `enclosed`/`enclosing(euclidian)` on
//! two layers' shapes, shielded (D01): axis boxes where an edge across the
//! gap shields a pair, and where it matters which layer is taken shape by
//! shape; and `separation_euclidean`, its `separation(euclidian)`, on
//! shapes apart, abutting and crossing. Every expected list was run by hand
//! through KLayout 0.30's `Region#enclosed_check`, `#enclosing_check` and
//! `#separation_check` (d=30, euclidian, ignore
//! angle 90, shielded) on the same boxes: the floored distance between the
//! two parts of each edge pair it returned.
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
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;

const inner_layer: LayerId = @fromBackingInt(0);
const outer_layer: LayerId = @fromBackingInt(1);

/// A polygon on layer 0 (inner) or 1 (outer), as its points.
const Shape = struct { layer: u16, points: []const [2]i64 };

/// The three checks: the inner layer shape by shape, the outer, and the
/// space from layer 0's shapes to layer 1's.
const Form = enum { enclosed, enclosing, separated };

// ---- private ----

/// The sorted values of every finding of the rule at 30 on `shapes`.
fn values(shapes: []const Shape, form: Form, out: *std.ArrayList(i64)) !void {
    var lb = testgen.shapes.LayoutBuilder.init(2);
    defer lb.deinit(gpa);
    for (shapes) |s| {
        var xs: [16]i64 = undefined;
        var ys: [16]i64 = undefined;
        for (s.points, 0..) |p, i| {
            xs[i] = p[0];
            ys[i] = p[1];
        }
        _ = try lb.push(gpa, s.layer, xs[0..s.points.len], ys[0..s.points.len]);
    }
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: testgen.shapes.Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    var sink: common.Sink = .{};
    defer sink.deinit();
    const rule: Rule = switch (form) {
        .enclosed, .enclosing => .{ .enclosure_euclidean = .{ .outer = outer_layer, .inner = inner_layer, .limit = 30, .by_outer = form == .enclosing } },
        .separated => .{ .separation_euclidean = .{ .a = inner_layer, .b = outer_layer, .limit = 30 } },
    };
    try common.runRules(&sink, &store, &common.single(rule));
    try testing.expectEqual(check.report.Outcome.ran, sink.runs.items[0].outcome);
    for (0..sink.out.len()) |k| try out.append(gpa, @intCast(sink.out.get(@intCast(k)).measured.exact()));
    std.mem.sortUnstable(i64, out.items, {}, std.sort.asc(i64));
}

fn expectValues(shapes: []const Shape, form: Form, want: []const i64) !void {
    var found: std.ArrayList(i64) = .empty;
    defer found.deinit(gpa);
    try values(shapes, form, &found);
    try testing.expectEqualSlices(i64, want, found.items);
}

/// Comptime, so the points are static and outlive the call.
fn box(comptime layer: u16, comptime x0: i64, comptime y0: i64, comptime x1: i64, comptime y1: i64) Shape {
    return .{ .layer = layer, .points = &.{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } } };
}

// ---- tests ----

test "an outer edge across the whole gap shields the pair; across half of it, not" {
    // Oracle: KLayout 0.30 by hand: the inner box (0,-20)-(100,10) in the
    // outer box (-50,-50)-(150,30) less a slot y 18..19. Across the box
    // the slot's upper edge shields the 20 to the top edge and KLayout
    // returns only the 8 to the slot; a slot ending at x=50 shields
    // nothing, both returned.
    try expectValues(&.{ box(0, 0, -20, 100, 10), box(1, -50, -50, 150, 18), box(1, -50, 19, 150, 30) }, .enclosed, &.{8});
    const notched: Shape = .{ .layer = 1, .points = &.{ .{ -50, -50 }, .{ 150, -50 }, .{ 150, 30 }, .{ -50, 30 }, .{ -50, 19 }, .{ 50, 19 }, .{ 50, 18 }, .{ -50, 18 } } };
    try expectValues(&.{ box(0, 0, -20, 100, 10), notched }, .enclosed, &.{ 8, 20 });
}

test "shape by shape: another inner shape shields only when the outer layer is taken" {
    // Oracle: KLayout 0.30 by hand: inner boxes (0,-20)-(100,10) and
    // (-40,15)-(140,17) in the outer box (-50,-50)-(150,30).
    // `inner.enclosed(outer)` takes each inner box alone: the second box's
    // edges do not shield the first's 20, and it returns 10, 10, 13, 20.
    // `outer.enclosing(inner)` sees both inner boxes against the one
    // outer: the second's edges shield the 20, leaving 10, 10, 13.
    const shapes = [_]Shape{ box(0, 0, -20, 100, 10), box(0, -40, 15, 140, 17), box(1, -50, -50, 150, 30) };
    try expectValues(&shapes, .enclosed, &.{ 10, 10, 13, 20 });
    try expectValues(&shapes, .enclosing, &.{ 10, 10, 13 });
}

test "separation: a step in a shape's side hides the shape behind that side" {
    // Oracle: KLayout 0.30's `a.separation(b, 30 nm, euclidian)` by hand on a
    // bar inside a shape whose side steps by 1: nothing, the shape's own side
    // stands between the step and the bar. A bar outside, past the same step,
    // is 5 from it.
    const stepped: Shape = .{ .layer = 1, .points = &.{ .{ 1, -50 }, .{ 200, -50 }, .{ 200, 200 }, .{ 0, 200 }, .{ 0, 105 }, .{ 1, 105 } } };
    try expectValues(&.{ box(0, 15, 90, 60, 100), stepped }, .separated, &.{});
    try expectValues(&.{ box(0, -60, 90, 1, 100), stepped }, .separated, &.{ 0, 5 });
}

test "separation: across the space between two layers, where crossing shapes face, never inside" {
    // Oracle: KLayout 0.30 by hand, `a.separation_check(b, 30, false,
    // Euclidian, 90)`: 15 apart; a corner 12 and 16 off (20, once per edge
    // pair); an abutment at 0; a strip crossing a bar and turning to run 20
    // above it (20, and nothing at the crossing); a strip ending 20 past
    // the bar, whose end faces away from it (nothing).
    const bar = box(1, -100, 0, 300, 100);
    try expectValues(&.{ box(0, 0, 0, 100, 10), box(1, 0, 25, 100, 50) }, .separated, &.{15});
    try expectValues(&.{ box(0, 0, 0, 100, 100), box(1, 112, 116, 200, 200) }, .separated, &.{ 20, 20 });
    try expectValues(&.{ box(0, 0, 0, 100, 100), box(1, 100, 20, 200, 80) }, .separated, &.{0});
    const foot: Shape = .{ .layer = 0, .points = &.{ .{ 0, -50 }, .{ 20, -50 }, .{ 20, 120 }, .{ 200, 120 }, .{ 200, 150 }, .{ 0, 150 } } };
    try expectValues(&.{ foot, bar }, .separated, &.{20});
    try expectValues(&.{ box(0, 0, -50, 20, 120), bar }, .separated, &.{});
}
