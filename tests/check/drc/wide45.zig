//! Wide parts on a layer with a 45-degree edge (D01), as gf180mcu's
//! KLayout deck takes them (`sized(-w/2, 0).sized(0, -w/2).sized(w/2, 0)
//! .sized(0, w/2) & layer`): wide-metal spacing (M*.2b) and the wire band
//! of an enclosure (CO.6a, Vn.3c). Every expected value was run by hand
//! through KLayout 0.30 (`Region#sized(dx, dy, 2)`, the chain `&` the
//! layer, and the exact distance from each shape's wide part to the
//! other shape's edges).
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

const metal: LayerId = @fromBackingInt(1);
const via: LayerId = @fromBackingInt(0);

/// A polygon on layer 0 (via) or 1 (metal), as its points.
const Shape = struct { layer: u16, points: []const [2]i64 };

/// Every finding's measured value and the rule's examined count.
const Outcome = struct { values: []const i64, examined: u64 };

// ---- private ----

fn run(shapes: []const Shape, rule: Rule, values: *std.ArrayList(i64)) !u64 {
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
    try common.runRules(&sink, &store, &common.single(rule));
    const ran = sink.runs.items[0].outcome;
    try testing.expectEqual(check.report.Outcome.ran, ran);
    for (0..sink.out.len()) |k| try values.append(gpa, @intCast(sink.out.get(@intCast(k)).measured.exact()));
    std.mem.sortUnstable(i64, values.items, {}, std.sort.asc(i64));
    return sink.runs.items[0].examined;
}

fn expectRun(shapes: []const Shape, rule: Rule, want: Outcome) !void {
    var found: std.ArrayList(i64) = .empty;
    defer found.deinit(gpa);
    const examined = try run(shapes, rule, &found);
    try testing.expectEqualSlices(i64, want.values, found.items);
    try testing.expectEqual(want.examined, examined);
}

fn wideSpace(w: i64) Rule {
    return .{ .wide_dependent_spacing = .{ .layer = metal, .width_threshold = w, .limit = 300 } };
}

// ---- tests ----

test "wide space: the 45-degree square 10.05 um across is not wide in the chain" {
    // Oracle: KLayout 0.30 by hand: the diamond |x| + |y| <= 7107 and a
    // 20 um box 200 to its right. sized(-5000, 0) leaves |x| + |y| <= 2107
    // and sized(0, -5000) nothing (gf180mcu's M1.2b structure, which its
    // rule text calls wide), so only the box is wide: 200 from the
    // diamond's corner.
    const shapes = [_]Shape{
        .{ .layer = 1, .points = &.{ .{ 0, -7107 }, .{ 7107, 0 }, .{ 0, 7107 }, .{ -7107, 0 } } },
        .{ .layer = 1, .points = &.{ .{ 7307, -10000 }, .{ 27307, -10000 }, .{ 27307, 10000 }, .{ 7307, 10000 } } },
    };
    try expectRun(&shapes, wideSpace(10000), .{ .values = &.{200}, .examined = 1 });
}

test "wide space: a 45-degree band is wide past twice the width across x" {
    // Oracle: KLayout 0.30 by hand: a band between y = x and y = x + t,
    // 20 um long, and a 1800 x 800 box below it whose corner (10200, 9800)
    // is 400/√2 = 282.8 off the band. At w = 1000 each one-axis step moves
    // the band's edges 500 along its axis, so the band survives the chain
    // when t > 2000: t = 2004 is wide (282), t = 1996 is not and the box is
    // narrow, so no pair is examined.
    const box: Shape = .{ .layer = 1, .points = &.{ .{ 10200, 9000 }, .{ 12000, 9000 }, .{ 12000, 9800 }, .{ 10200, 9800 } } };
    const wide_band: Shape = .{ .layer = 1, .points = &.{ .{ 0, 0 }, .{ 20000, 20000 }, .{ 20000, 22004 }, .{ 0, 2004 } } };
    const narrow_band: Shape = .{ .layer = 1, .points = &.{ .{ 0, 0 }, .{ 20000, 20000 }, .{ 20000, 21996 }, .{ 0, 1996 } } };
    try expectRun(&.{ wide_band, box }, wideSpace(1000), .{ .values = &.{282}, .examined = 1 });
    try expectRun(&.{ narrow_band, box }, wideSpace(1000), .{ .values = &.{}, .examined = 0 });
}

test "wire band: a cut on a chamfered wire under 340 is held, on a wider one not" {
    // Oracle: KLayout 0.30 by hand: a wire 2000 long with its top right
    // corner cut at 45 degrees, and a 100 x 100 cut 30 from its left side
    // and 20 from its bottom. At 300 wide the chain at 340 erodes the wire
    // away: the cut is held and its opposite enclosure is 30 (x: 30 and
    // 170, by the rule's reading the better axis; y: 20). At 400 wide the chain leaves the wire's
    // lower part whole: the cut lies in it and is not held.
    const cut: Shape = .{ .layer = 0, .points = &.{ .{ 30, 20 }, .{ 130, 20 }, .{ 130, 120 }, .{ 30, 120 } } };
    for ([_]struct { i64, Outcome }{ .{ 300, .{ .values = &.{30}, .examined = 1 } }, .{ 400, .{ .values = &.{}, .examined = 0 } } }) |case| {
        const w = case[0];
        const wire: Shape = .{ .layer = 1, .points = &.{ .{ 0, 0 }, .{ w, 0 }, .{ w, 1900 }, .{ w - 100, 2000 }, .{ 0, 2000 } } };
        const rule: Rule = .{ .asymmetric_enclosure = .{ .outer = metal, .inner = via, .limit = 60, .wire = .{ .below = 340 } } };
        try expectRun(&.{ cut, wire }, rule, case[1]);
    }
}

test "wire band: a cut only partly on the wide part is held" {
    // Oracle: by hand, KLayout 0.30's chain at 340: a wire 400 wide up to
    // y 1000, then 300 wide up to 2000 with its top right corner cut at 45
    // degrees. sized(-170, 0) leaves x 170..230 below y 1000 and nothing
    // of the 300-wide part, so the wide part is the 400 x 1000 body. The
    // cut x 30..130, y 920..1020 has 80 of its 100 rows on it: not all of
    // its area, so it is held. Its better axis is y: 920 down, 980 up, so
    // 920 against 1000. Half coverage taken as cover would not hold it.
    const cut: Shape = .{ .layer = 0, .points = &.{ .{ 30, 920 }, .{ 130, 920 }, .{ 130, 1020 }, .{ 30, 1020 } } };
    const wire: Shape = .{ .layer = 1, .points = &.{ .{ 0, 0 }, .{ 400, 0 }, .{ 400, 1000 }, .{ 300, 1000 }, .{ 300, 1900 }, .{ 200, 2000 }, .{ 0, 2000 } } };
    const rule: Rule = .{ .asymmetric_enclosure = .{ .outer = metal, .inner = via, .limit = 1000, .wire = .{ .below = 340 } } };
    try expectRun(&.{ cut, wire }, rule, .{ .values = &.{920}, .examined = 1 });
}
