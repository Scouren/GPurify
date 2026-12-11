//! The edge kinds on 45-degree edges (D01): `edge_min_length`,
//! `edge_spacing`, `edge_width`, `edge_facing_space` and `edge_enclosure`
//! over segments written by hand with their shape on the left, beside an
//! outer layer of octilinear polygons. Each irrational value sits just under
//! or just over its limit: `k/√2` against `l` is decided by `k²` against
//! `2l²`, never by a float.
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
const Rng = testgen.Rng;

const E: LayerId = @fromBackingInt(0);
const F: LayerId = @fromBackingInt(1);
const outer_layer: LayerId = @fromBackingInt(2);

/// One finding: its measured length and point.
const Found = struct { m: i64, x: i64, y: i64 };

/// Every finding, sorted, and the rule's row.
const Result = struct {
    found: std.ArrayList(Found) = .empty,
    row: check.report.RuleRun = undefined,

    fn deinit(r: *Result) void {
        r.found.deinit(gpa);
    }
};

/// A 45-degree bar between `y = x` and `y = x + 99` from x 0 to 1000, as
/// its two long sides (shape on the left): `99/√2 ≈ 70.004` across,
/// twice-squared `99² = 9801`, against `2·70² = 9800`.
const bar = [_]Seg{ seg(0, 0, 1000, 1000), seg(1000, 1099, 0, 99) };

/// The parallelogram between `y = x` and `y = x - 99`, from x -50 to 150:
/// it covers the strip below the edge (0, 0)-(100, 100) to `99/√2` deep.
const sliver = [_][2]i64{ .{ -50, -50 }, .{ 49, -50 }, .{ 249, 150 }, .{ 150, 150 } };

// ---- private ----

fn seg(ax: i64, ay: i64, bx: i64, by: i64) Seg {
    return .{ .a = .{ .x = ax, .y = ay }, .b = .{ .x = bx, .y = by } };
}

/// A store with edge layers E and F and polygons on the outer layer.
fn makeStore(e: []const Seg, f: []const Seg, outer: []const []const [2]i64) !GeometryStore {
    var lb = testgen.shapes.LayoutBuilder.init(3);
    defer lb.deinit(gpa);
    for (outer) |ring| {
        var xs: [16]i64 = undefined;
        var ys: [16]i64 = undefined;
        for (ring, 0..) |p, i| {
            xs[i] = p[0];
            ys[i] = p[1];
        }
        _ = try lb.push(gpa, 2, xs[0..ring.len], ys[0..ring.len]);
    }
    var store: GeometryStore = .empty;
    errdefer store.deinit(gpa);
    var ids: testgen.shapes.Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    try store.appendEdges(gpa, E, e);
    try store.appendEdges(gpa, F, f);
    return store;
}

fn runOne(e: []const Seg, f: []const Seg, outer: []const []const [2]i64, rule: Rule) !Result {
    var store = try makeStore(e, f, outer);
    defer store.deinit(gpa);
    var sink: common.Sink = .{};
    defer sink.deinit();
    try common.runRules(&sink, &store, &common.single(rule));
    var r: Result = .{ .row = sink.runs.items[0] };
    errdefer r.deinit();
    for (0..sink.out.len()) |k| {
        const v = sink.out.get(@intCast(k));
        try r.found.append(gpa, .{ .m = @intCast(v.measured.exact()), .x = v.at.x, .y = v.at.y });
    }
    std.mem.sortUnstable(Found, r.found.items, {}, lessFound);
    return r;
}

fn lessFound(_: void, a: Found, b: Found) bool {
    return std.mem.order(i64, &.{ a.m, a.x, a.y }, &.{ b.m, b.x, b.y }) == .lt;
}

/// The measured values alone, sorted.
fn values(r: *const Result, buf: []i64) []i64 {
    for (r.found.items, 0..) |f, i| buf[i] = f.m;
    std.mem.sortUnstable(i64, buf[0..r.found.items.len], {}, std.sort.asc(i64));
    return buf[0..r.found.items.len];
}

/// A segment under a symmetry of the grid; a mirror reverses it, so its
/// shape stays on its left.
fn moved(s: common.Symmetry, e: Seg) Seg {
    const a = common.apply(s, .{ e.a.x, e.a.y });
    const b = common.apply(s, .{ e.b.x, e.b.y });
    const pa: geom.Point = .{ .x = a[0], .y = a[1] };
    const pb: geom.Point = .{ .x = b[0], .y = b[1] };
    return if (s.mirror) .{ .a = pb, .b = pa } else .{ .a = pa, .b = pb };
}

/// A ring under a symmetry, kept counter-clockwise.
fn movedRing(s: common.Symmetry, ring: []const [2]i64, out: [][2]i64) []const [2]i64 {
    for (ring, 0..) |p, i| out[if (s.mirror) ring.len - 1 - i else i] = common.apply(s, p);
    return out[0..ring.len];
}

test "a diagonal edge's length is Euclidean and exact at the limit" {
    // Oracle: hand-derived. (0, 0)-(30, 30) is `30√2 ≈ 42.43` long: squared
    // 1800, under 43² = 1849 (reported floored, 42, at its middle (15, 15))
    // and over 42² = 1764 (legal). (100, 0)-(70, 30) falls the other way,
    // the same length. An edge of slope 1/2 is D02's and still refused.
    const edges = [_]Seg{ seg(0, 0, 30, 30), seg(100, 0, 70, 30) };
    var r = try runOne(&edges, &.{}, &.{}, .{ .edge_min_length = .{ .layer = E, .limit = 43 } });
    defer r.deinit();
    try testing.expectEqualSlices(Found, &.{ .{ .m = 42, .x = 15, .y = 15 }, .{ .m = 42, .x = 85, .y = 15 } }, r.found.items);
    try testing.expectEqual(check.report.Outcome.ran, r.row.outcome);
    try testing.expectEqual(@as(u64, 2), r.row.examined);
    var legal = try runOne(&edges, &.{}, &.{}, .{ .edge_min_length = .{ .layer = E, .limit = 42 } });
    defer legal.deinit();
    try testing.expectEqual(@as(usize, 0), legal.found.items.len);
    var skew = try runOne(&.{seg(0, 0, 40, 20)}, &.{}, &.{}, .{ .edge_min_length = .{ .layer = E, .limit = 43 } });
    defer skew.deinit();
    try testing.expectEqual(check.report.Outcome.refused, skew.row.outcome);
}

test "edge spacing pairs only edges that rise or fall together" {
    // Oracle: hand-derived. (50, 0)-(150, 100) runs `50/√2 ≈ 35.36` below
    // (0, 0)-(100, 100) (twice-squared 2500): under 36 (2592), floored to 35,
    // at the middle of the first nearest pair found (the first's end
    // (100, 100) and its foot (125, 75) on the second: (112.5, 87.5),
    // floored); over 35 (2450). The falling edge (300, 100)-(400, 0) and the
    // horizontal one at y -10 are not parallel to them and not measured;
    // one pair examined.
    const edges = [_]Seg{ seg(0, 0, 100, 100), seg(50, 0, 150, 100), seg(300, 100, 400, 0), seg(0, -10, 100, -10) };
    var r = try runOne(&edges, &.{}, &.{}, .{ .edge_spacing = .{ .a = E, .b = null, .limit = 36 } });
    defer r.deinit();
    try testing.expectEqualSlices(Found, &.{.{ .m = 35, .x = 112, .y = 87 }}, r.found.items);
    try testing.expectEqual(@as(u64, 1), r.row.examined);
    var legal = try runOne(&edges, &.{}, &.{}, .{ .edge_spacing = .{ .a = E, .b = null, .limit = 35 } });
    defer legal.deinit();
    try testing.expectEqual(@as(usize, 0), legal.found.items.len);
}

test "edge width across a 45 degree bar is exact on a half unit square" {
    // Oracle: hand-derived (`bar`): the sides are `99/√2 ≈ 70.004` apart,
    // twice-squared 9801: a width under 71 (10082) reported floored, 70, at
    // the middle of the gap over the shared run (along `x + y` 1049.5,
    // across `y - x` 49.5: (500, 549.5), floored); legal at 70 (9800). Face
    // to face the
    // two sides are no spacing. Under every symmetry the value is the same.
    var w = try runOne(&bar, &.{}, &.{}, .{ .edge_width = .{ .layer = E, .limit = 71 } });
    defer w.deinit();
    try testing.expectEqualSlices(Found, &.{.{ .m = 70, .x = 500, .y = 549 }}, w.found.items);
    try testing.expectEqual(@as(u64, 1), w.row.examined);
    var at = try runOne(&bar, &.{}, &.{}, .{ .edge_width = .{ .layer = E, .limit = 70 } });
    defer at.deinit();
    try testing.expectEqual(@as(usize, 0), at.found.items.len);
    var space = try runOne(&bar, &.{}, &.{}, .{ .edge_facing_space = .{ .layer = E, .limit = 71, .prl = 0 } });
    defer space.deinit();
    try testing.expectEqual(@as(usize, 0), space.found.items.len);
    for (common.symmetries) |s| {
        const turned = [_]Seg{ moved(s, bar[0]), moved(s, bar[1]) };
        var t = try runOne(&turned, &.{}, &.{}, .{ .edge_width = .{ .layer = E, .limit = 71 } });
        defer t.deinit();
        var buf: [2]i64 = undefined;
        try testing.expectEqualSlices(i64, &.{70}, values(&t, &buf));
    }
}

test "edge facing space judges a 45 degree run against prl" {
    // Oracle: hand-derived. Two bars' facing sides `40/√2 ≈ 28.28` apart
    // ((0, 0)-(100, 100) with its shape above, and (140, 100)-(40, 0) one
    // with its shape below it, shifted 40 in x): face to face, spacing 28.
    // They share x + y from 40 to 200, a run of `160/√2 ≈ 113.1`: judged at
    // prl 113 (`160² = 25600` against `2·113² = 25538`), exempt at prl 114
    // (`2·114² = 25992`).
    const pair = [_]Seg{ seg(0, 0, 100, 100), seg(140, 100, 40, 0) };
    for ([_]struct { i64, bool }{ .{ 113, true }, .{ 114, false } }) |cs| {
        var r = try runOne(&pair, &.{}, &.{}, .{ .edge_facing_space = .{ .layer = E, .limit = 100, .prl = cs[0] } });
        defer r.deinit();
        var buf: [2]i64 = undefined;
        const want = [_]i64{28};
        try testing.expectEqualSlices(i64, want[0..@intFromBool(cs[1])], values(&r, &buf));
        try testing.expectEqual(@as(u64, @intFromBool(cs[1])), r.row.examined);
    }
}

test "edge enclosure measures a 45 degree strip straight out from the edge" {
    // Oracle: hand-derived. The edge (0, 0)-(100, 100) has its shape above,
    // so its strip runs down and right between `x + y = 0` and `x + y =
    // 200`. `sliver` covers it to `99/√2 ≈ 70.004` (twice-squared 9801):
    // under 71, reported 70 at the edge's middle (50, 50); legal at 70. The
    // axis box [0, 200] x [-100, 100] covers it to `100√2 ≈ 141.42` (the
    // box's corner (100, -100) and right side are that deep; 40000 against
    // 2·141² = 39762 and 2·142² = 40328). A box left of the edge's start
    // leaves its strip bare: 0.
    const e = [_]Seg{seg(0, 0, 100, 100)};
    const cases = [_]struct { []const []const [2]i64, i64, ?i64 }{
        .{ &.{&sliver}, 71, 70 },
        .{ &.{&sliver}, 70, null },
        .{ &.{&.{ .{ 0, -100 }, .{ 200, -100 }, .{ 200, 100 }, .{ 0, 100 } }}, 142, 141 },
        .{ &.{&.{ .{ 0, -100 }, .{ 200, -100 }, .{ 200, 100 }, .{ 0, 100 } }}, 141, null },
        .{ &.{&.{ .{ -300, -300 }, .{ -200, -300 }, .{ -200, -200 }, .{ -300, -200 } }}, 10, 0 },
    };
    for (cases) |cs| {
        var r = try runOne(&e, &.{}, cs[0], .{ .edge_enclosure = .{ .edges = E, .outer = outer_layer, .limit = cs[1] } });
        defer r.deinit();
        try testing.expectEqual(check.report.Outcome.ran, r.row.outcome);
        const want = [_]Found{.{ .m = cs[2] orelse 0, .x = 50, .y = 50 }};
        try testing.expectEqualSlices(Found, want[0..@intFromBool(cs[2] != null)], r.found.items);
    }
}

test "edge enclosure stops at the first gap in a 45 degree strip" {
    // Oracle: hand-derived. Under the edge (0, 0)-(100, 100), `sliver` less
    // a notch: the outer runs along y = x - 99 except where a bite between
    // x 60 and 80, up to y 20, reaches in; its corner (60, 20) is `40/√2 ≈
    // 28.28` from the edge (twice-squared 1600), the first gap: 28 at limit
    // 50.
    const notched = [_][2]i64{ .{ -50, -50 }, .{ 49, -50 }, .{ 60, -39 }, .{ 60, 20 }, .{ 80, 20 }, .{ 80, -19 }, .{ 249, 150 }, .{ 150, 150 } };
    var r = try runOne(&.{seg(0, 0, 100, 100)}, &.{}, &.{&notched}, .{ .edge_enclosure = .{ .edges = E, .outer = outer_layer, .limit = 50 } });
    defer r.deinit();
    try testing.expectEqualSlices(Found, &.{.{ .m = 28, .x = 50, .y = 50 }}, r.found.items);
}

test "edge enclosure on 45 degree geometry is the same under every symmetry" {
    // Oracle: the eight symmetries of the grid leave every depth unchanged
    // (each edge keeps its shape on its left, each ring its winding).
    const e = [_]Seg{ seg(0, 0, 100, 100), seg(400, 0, 500, 0) };
    const box = [_][2]i64{ .{ 380, -60 }, .{ 520, -60 }, .{ 520, 0 }, .{ 380, 0 } };
    for (common.symmetries) |s| {
        var rb: [2][9][2]i64 = undefined;
        const outer = [_][]const [2]i64{ movedRing(s, &sliver, &rb[0]), movedRing(s, &box, &rb[1]) };
        const edges = [_]Seg{ moved(s, e[0]), moved(s, e[1]) };
        var r = try runOne(&edges, &.{}, &outer, .{ .edge_enclosure = .{ .edges = E, .outer = outer_layer, .limit = 71 } });
        defer r.deinit();
        var buf: [2]i64 = undefined;
        try testing.expectEqualSlices(i64, &.{ 60, 70 }, values(&r, &buf));
    }
}

test "a far 45 degree edge leaves every axis edge's finding as it was" {
    // Oracle: the rectilinear path as the reference. On random axis edges
    // and boxes, each rule's findings are the same with and without one
    // diagonal edge far away, which sends the layer down the octilinear
    // path: on an axis edge both paths must read the same value at the same
    // point.
    var rng = Rng.init(0xD01);
    for (0..40) |_| {
        var edges: [24]Seg = undefined;
        for (&edges) |*e| {
            const x = rng.range(0, 600);
            const y = rng.range(0, 600);
            const l = rng.range(-150, 150);
            e.* = if (rng.below(2) == 0) seg(x, y, x + l, y) else seg(x, y, x, y + l);
        }
        var rings: [6][4][2]i64 = undefined;
        var outer: [6][]const [2]i64 = undefined;
        for (&rings, &outer) |*ring, *o| {
            const x = rng.range(-100, 600);
            const y = rng.range(-100, 600);
            const w = rng.range(1, 300);
            const h = rng.range(1, 300);
            ring.* = .{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } };
            o.* = ring;
        }
        const far = seg(10_000, 10_000, 10_100, 10_100);
        const rules = [_]Rule{
            .{ .edge_min_length = .{ .layer = E, .limit = 60 } },
            .{ .edge_spacing = .{ .a = E, .b = null, .limit = 40 } },
            .{ .edge_width = .{ .layer = E, .limit = 50 } },
            .{ .edge_facing_space = .{ .layer = E, .limit = 50, .prl = 20 } },
            .{ .edge_enclosure = .{ .edges = E, .outer = outer_layer, .limit = 80 } },
        };
        for (rules) |rule| {
            var plain = try runOne(&edges, &.{}, &outer, rule);
            defer plain.deinit();
            var with = try runOne(&(edges ++ [1]Seg{far}), &.{}, &outer, rule);
            defer with.deinit();
            // The far edge's own finding (bare: enclosure 0) is not compared.
            var kept: std.ArrayList(Found) = .empty;
            defer kept.deinit(gpa);
            for (with.found.items) |f| if (f.x < 5_000) try kept.append(gpa, f);
            try testing.expectEqualSlices(Found, plain.found.items, kept.items);
        }
    }
}
