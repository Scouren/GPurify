//! Short isolation on drawn layouts (catalog LVS-005, DRC-086; gap report
//! L02, L03): the routes, the single fixes and the cut of a drawn short;
//! the certificate on random layouts, by a flood fill over rectangles that
//! never reads the extraction; and the selection (by net, window, layer,
//! supplies first, the caps). The shape graph's own oracle, exhaustive on
//! small graphs, is shorts/graph.zig.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const Connectivity = ingest.deck.Connectivity;
const Label = ingest.provenance.Label;
const check = @import("check");
const lvs = check.lvs;
const shorts = lvs.shorts;
const report = check.report;
const Violations = report.Violations;
const Violation = report.Violation;
const RuleRun = report.RuleRun;
const topology = check.topology;
const testgen = @import("testgen");
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Handle = testgen.shapes.Handle;
const Ids = testgen.shapes.Ids;
const gpa = testing.allocator;

const m1: u16 = 0;
const v1: u16 = 1;
const m2: u16 = 2;
const conductors = [_]LayerId{ @fromBackingInt(m1), @fromBackingInt(m2) };
const cuts = [_]LayerId{@fromBackingInt(v1)};
const connects = [_][2]LayerId{.{ @fromBackingInt(m1), @fromBackingInt(m2) }};
const connectivity: Connectivity = .{ .conductors = &conductors, .via_cut = &cuts, .via_connects = &connects, .intra_layer_touch = true };

/// One drawn layout, its nets, labels and the last run's rows.
const Lay = struct {
    store: GeometryStore = .empty,
    ids: Ids = .{},
    nets: topology.NetTable = .{},
    devices: topology.DeviceTable = .{},
    strings: StrTable = .empty,
    /// Rectangle `i` of the drawing is `polys[i]`.
    polys: std.ArrayList(PolyId) = .empty,
    labels: std.ArrayList(Label) = .empty,
    out: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,

    fn deinit(l: *Lay) void {
        l.store.deinit(gpa);
        l.ids.deinit(gpa);
        l.nets.deinit(gpa);
        l.devices.deinit(gpa);
        l.strings.deinit(gpa);
        l.polys.deinit(gpa);
        l.labels.deinit(gpa);
        l.out.deinit(gpa);
        l.runs.deinit(gpa);
    }

    /// Draws `rects` (layer, xlo, ylo, xhi, yhi), extracts the nets.
    fn draw(l: *Lay, rects: []const [5]i64) !void {
        var lb = LayoutBuilder.init(3);
        defer lb.deinit(gpa);
        var handles: std.ArrayList(Handle) = .empty;
        defer handles.deinit(gpa);
        for (rects) |r| try handles.append(gpa, try lb.rect(gpa, @intCast(r[0]), r[1], r[2], r[3], r[4]));
        try lb.finish(gpa, &l.store, &l.ids);
        for (handles.items) |h| try l.polys.append(gpa, l.ids.of(h));
        try topology.extractNetsInto(gpa, gpa, &l.store, &connectivity, &l.nets);
        try lvs.internRuleIds(gpa, &l.strings);
    }

    fn label(l: *Lay, rect: usize, text: []const u8) !void {
        try l.labels.append(gpa, .{ .poly = l.polys.items[rect], .name = try l.strings.intern(gpa, text) });
    }

    fn name(l: *const Lay, text: []const u8) StrId {
        return l.strings.get(text).?;
    }

    /// Runs the isolation afresh into `out` and `runs`.
    fn isolate(l: *Lay, options: shorts.Options, supplies: []const StrId) !void {
        l.out.deinit(gpa);
        l.out = .{};
        l.runs.clearRetainingCapacity();
        const design: lvs.Design = .{ .store = &l.store, .nets = &l.nets, .devices = &l.devices };
        try lvs.isolateShorts(gpa, gpa, design, .{ .connectivity = &connectivity, .labels = l.labels.items, .supplies = supplies }, &l.strings, options, &l.out, &l.runs);
    }

    /// The last run's rows of `id`, in order.
    fn rows(l: *const Lay, id: []const u8, buf: []Violation) []Violation {
        const rule = l.name(id);
        var n: usize = 0;
        for (0..l.out.len()) |row| {
            const v = l.out.get(@intCast(row));
            if (v.rule != rule) continue;
            buf[n] = v;
            n += 1;
        }
        return buf[0..n];
    }

    fn count(l: *const Lay, id: []const u8) usize {
        var buf: [256]Violation = undefined;
        return l.rows(id, &buf).len;
    }
};

/// Two pads, VDD (0) and VSS (1), joined twice: over the top by an m1 strap
/// (2), and along the bottom by an m1 stub (3), a via (4), an m2 strap (5)
/// and a via (6) down onto VSS's pad.
const two_routes = [_][5]i64{
    .{ m1, 0, 0, 100, 300 },    .{ m1, 500, 0, 600, 300 },
    .{ m1, 90, 200, 510, 300 }, .{ m1, 90, 0, 200, 80 },
    .{ v1, 150, 20, 190, 60 },  .{ m2, 140, 10, 590, 70 },
    .{ v1, 540, 20, 580, 60 },
};

// ---- private ----

fn drawTwoRoutes(l: *Lay) !void {
    try l.draw(&two_routes);
    try l.label(0, "VDD");
    try l.label(1, "VSS");
}

/// Every deferred row gives `why`, in its place and in words.
fn expectWhy(l: *const Lay, why: report.Place.Deferral) !void {
    for (l.out.rule.items, 0..) |rule, row| {
        if (rule != l.name("lvs.short_deferred")) continue;
        const place = l.out.placeOf(@intCast(row));
        try testing.expectEqual(why, place.deferred);
        const r = l.out.get(@intCast(row));
        var buf: [128]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try place.write(&w, r.measured.exact(), r.limit.exact());
        var want: [128]u8 = undefined;
        const cause = switch (why) {
            .net_pairs => "past the pairs of one net",
            .supplies_first => "behind the supplies",
            .run_work => "past the work of one run",
        };
        try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "{d} of {d} pairs of names not searched, {s}; shorted all the same", .{ r.measured.exact(), r.limit.exact(), cause }), w.buffered());
    }
}

fn expectCount(m: report.Measurement, n: u32) !void {
    try testing.expect(m.eql(.count(n)));
}

test "a short with two routes: the count, the cut with a via in it, each route" {
    // Oracle: construct-from-answer. The drawing has exactly two routes
    // sharing no shape (over the top strap; along stub, via, m2, via), so
    // the fewest shapes breaking both is two: the top strap (no via on its
    // route) and, of the bottom's four, a via, the one nearest VDD (the
    // documented source-side frontier). No shape and no join is on every
    // route. The routes' steps: 2 over the top, 5 along the bottom.
    var l: Lay = .{};
    defer l.deinit();
    try drawTwoRoutes(&l);
    try l.isolate(.{}, &.{});
    var buf: [32]Violation = undefined;
    const routes = l.rows("lvs.short_routes", &buf);
    try testing.expectEqual(@as(usize, 1), routes.len);
    try expectCount(routes[0].measured, 2);
    try expectCount(routes[0].limit, shorts.routes_max);
    try testing.expectEqual(l.polys.items[0], routes[0].shape_a);
    try testing.expectEqual(l.polys.items[1], routes[0].shape_b);
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_articulation"));
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_bridge"));
    var cut_buf: [4]Violation = undefined;
    const cut = l.rows("lvs.short_cut", &cut_buf);
    try testing.expectEqual(@as(usize, 2), cut.len);
    const want = [2]PolyId{ l.polys.items[2], l.polys.items[4] };
    for (cut, 1..) |c, i| {
        try testing.expect(c.shape_a == want[0] or c.shape_a == want[1]);
        try expectCount(c.measured, @intCast(i));
        try expectCount(c.limit, 2);
    }
    try testing.expect(cut[0].shape_a != cut[1].shape_a);
    const steps = l.rows("lvs.short_route", &buf);
    try testing.expectEqual(@as(usize, 2 + 5), steps.len);
    // Every row names the pair, VDD then VSS.
    for (0..l.out.len()) |row| try testing.expectEqual([2]StrId{ l.name("VDD"), l.name("VSS") }, l.out.labelsOf(@intCast(row)).?);
    for (l.runs.items) |r| try testing.expect(r.outcome == .ran and r.examined == 1);
}

test "a power to ground short in three places: three routes and a cut of three" {
    // Oracle: construct-from-answer. VDD's rail (0) and VSS's rail (1) are
    // joined by an m1 strap (2) and by two via, m2, via bridges (3..5,
    // 6..8): three routes sharing no shape, so three shapes break them all,
    // the strap and one via of each bridge (a cut with a conductor only
    // where its route has no via).
    var l: Lay = .{};
    defer l.deinit();
    try l.draw(&.{
        .{ m1, 0, 0, 1000, 100 },    .{ m1, 0, 500, 1000, 600 },
        .{ m1, 100, 90, 150, 510 },  .{ v1, 400, 20, 440, 60 },
        .{ m2, 390, 10, 450, 590 },  .{ v1, 400, 540, 440, 580 },
        .{ v1, 800, 20, 840, 60 },   .{ m2, 790, 10, 850, 590 },
        .{ v1, 800, 540, 840, 580 },
    });
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    const supplies = [_]StrId{l.name("VDD")};
    try l.isolate(.{}, &supplies);
    var buf: [32]Violation = undefined;
    try expectCount(l.rows("lvs.short_routes", &buf)[0].measured, 3);
    const cut = l.rows("lvs.short_cut", &buf);
    try testing.expectEqual(@as(usize, 3), cut.len);
    var conductors_cut: u32 = 0;
    for (cut) |c| conductors_cut += @intFromBool(l.store.polyLayer(c.shape_a) != @as(LayerId, @fromBackingInt(v1)));
    try testing.expectEqual(@as(u32, 1), conductors_cut);
    try testing.expectEqual(@as(usize, 2 + 4 + 4), l.count("lvs.short_route"));
}

test "one route: its shapes and joins are the single fixes, and no cut is listed" {
    // Oracle: construct-from-answer. VDD (0) and VSS (1) joined only through
    // a neck (2): the neck is the one shape on every route, the two joins
    // either side of it the joins on every route; one route, so no cut and
    // no route rows (short_path already traces it).
    var l: Lay = .{};
    defer l.deinit();
    try l.draw(&.{ .{ m1, 0, 0, 100, 100 }, .{ m1, 300, 0, 400, 100 }, .{ m1, 90, 40, 310, 60 } });
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    try l.isolate(.{}, &.{});
    var buf: [8]Violation = undefined;
    try expectCount(l.rows("lvs.short_routes", &buf)[0].measured, 1);
    const art = l.rows("lvs.short_articulation", &buf);
    try testing.expectEqual(@as(usize, 1), art.len);
    try testing.expectEqual(l.polys.items[2], art[0].shape_a);
    try testing.expectEqual(@as(usize, 2), l.count("lvs.short_bridge"));
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_cut"));
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_route"));
}

test "touching labelled shapes, and two names on one shape, cannot be cut" {
    // Oracle: construct-from-answer. VDD's pad touches VSS's: one route of
    // one step crossing no other shape, so no cut can break it. Both names
    // on one shape: one row, measured 1 against 1. Neither has a count row.
    var l: Lay = .{};
    defer l.deinit();
    try l.draw(&.{ .{ m1, 0, 0, 100, 100 }, .{ m1, 90, 0, 200, 100 } });
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    try l.isolate(.{}, &.{});
    var buf: [8]Violation = undefined;
    const steps = l.rows("lvs.short_uncuttable", &buf);
    try testing.expectEqual(@as(usize, 1), steps.len);
    try testing.expectEqual(l.polys.items[0], steps[0].shape_a);
    try testing.expectEqual(l.polys.items[1], steps[0].shape_b);
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_routes"));
    l.labels.items[1].poly = l.polys.items[0];
    try l.isolate(.{}, &.{});
    const one = l.rows("lvs.short_uncuttable", &buf);
    try testing.expectEqual(@as(usize, 1), one.len);
    try testing.expectEqual(report.no_shape, one[0].shape_b);
    try expectCount(one[0].measured, 1);
}

test "selecting by net is the full run filtered to the rows naming it" {
    // Oracle: metamorphic, as name lists: two shorts on two nets (the two
    // routes drawing, and a copy shifted right naming A and B); the run
    // selecting VDD gives exactly the full run's rows naming VDD, in order.
    var l: Lay = .{};
    defer l.deinit();
    var rects: [2 * two_routes.len][5]i64 = undefined;
    for (two_routes, 0..) |r, i| {
        rects[i] = r;
        rects[two_routes.len + i] = .{ r[0], r[1] + 2000, r[2], r[3] + 2000, r[4] };
    }
    try l.draw(&rects);
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    try l.label(two_routes.len, "A");
    try l.label(two_routes.len + 1, "B");
    try l.isolate(.{}, &.{});
    var full: std.ArrayList(Violation) = .empty;
    defer full.deinit(gpa);
    const vdd = l.name("VDD");
    for (0..l.out.len()) |row| {
        if (std.mem.indexOfScalar(StrId, &l.out.labelsOf(@intCast(row)).?, vdd) != null) try full.append(gpa, l.out.get(@intCast(row)));
    }
    try testing.expect(full.items.len > 0 and full.items.len < l.out.len());
    const selected = [_]StrId{vdd};
    try l.isolate(.{ .nets = &selected }, &.{});
    try testing.expectEqual(full.items.len, l.out.len());
    for (full.items, 0..) |v, row| try testing.expectEqualDeep(v, l.out.get(@intCast(row)));
}

test "a window over the whole net changes nothing; one leaving a route out sees one route" {
    // Oracle: metamorphic, with the pinned difference: a window meeting
    // every shape of the net gives the full run's rows; a window below the
    // top strap (y < 150) leaves that route out, so the pair has one route
    // (the bottom one) and its shapes are single fixes. Ignoring m2, or
    // allowing cuts on m1 only, are the same check by layer.
    var l: Lay = .{};
    defer l.deinit();
    try drawTwoRoutes(&l);
    try l.isolate(.{}, &.{});
    var full: Violations = .{};
    defer full.deinit(gpa);
    try full.extend(gpa, &l.out);
    try l.isolate(.{ .scope = .{ .window = .{ .xlo = -10, .ylo = -10, .xhi = 700, .yhi = 400 } } }, &.{});
    try testing.expectEqual(full.len(), l.out.len());
    for (0..full.len()) |row| try testing.expectEqualDeep(full.get(@intCast(row)), l.out.get(@intCast(row)));

    var buf: [16]Violation = undefined;
    try l.isolate(.{ .scope = .{ .window = .{ .xlo = -10, .ylo = -10, .xhi = 700, .yhi = 150 } } }, &.{});
    try expectCount(l.rows("lvs.short_routes", &buf)[0].measured, 1);
    try testing.expectEqual(@as(usize, 4), l.count("lvs.short_articulation"));

    try l.isolate(.{ .scope = .{ .ignore = &.{@fromBackingInt(m2)} } }, &.{});
    try expectCount(l.rows("lvs.short_routes", &buf)[0].measured, 1);
    try testing.expectEqual(l.polys.items[2], l.rows("lvs.short_articulation", &buf)[0].shape_a);

    // Cuts on m1 only: the vias and the m2 strap are fixed; the stub is cut.
    try l.isolate(.{ .cut_layers = &.{@fromBackingInt(m1)} }, &.{});
    const cut = l.rows("lvs.short_cut", &buf);
    try testing.expectEqual(@as(usize, 2), cut.len);
    for (cut) |c| try testing.expect(c.shape_a == l.polys.items[2] or c.shape_a == l.polys.items[3]);
}

test "supplies first holds the other shorts back, counted" {
    // Oracle: construct-from-answer. Two shorts, VDD-VSS and A-B; VDD is a
    // deck supply. Supplies first: VDD's pair is analysed, A-B's net gets
    // one short_deferred row, 1 pair held of 1. Without it, none.
    var l: Lay = .{};
    defer l.deinit();
    var rects: [2 * two_routes.len][5]i64 = undefined;
    for (two_routes, 0..) |r, i| {
        rects[i] = r;
        rects[two_routes.len + i] = .{ r[0], r[1] + 2000, r[2], r[3] + 2000, r[4] };
    }
    try l.draw(&rects);
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    try l.label(two_routes.len, "A");
    try l.label(two_routes.len + 1, "B");
    const supplies = [_]StrId{l.name("VDD")};
    try l.isolate(.{ .supplies_first = true }, &supplies);
    var buf: [8]Violation = undefined;
    try testing.expectEqual(@as(usize, 1), l.count("lvs.short_routes"));
    const held = l.rows("lvs.short_deferred", &buf);
    try testing.expectEqual(@as(usize, 1), held.len);
    try expectCount(held[0].measured, 1);
    try expectCount(held[0].limit, 1);
    try expectWhy(&l, .supplies_first);
    try testing.expectEqual(l.polys.items[two_routes.len], held[0].shape_a);
    try l.isolate(.{}, &supplies);
    try testing.expectEqual(@as(usize, 2), l.count("lvs.short_routes"));
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_deferred"));
}

test "past the route cap the count is a lower bound and no cut is claimed" {
    // Oracle: construct-from-answer. `routes_max + 4` parallel straps join
    // VDD's rail to VSS's: the search stops at the cap with a route left,
    // so it says `routes_max + 1` against `routes_max` (at least that many)
    // and lists no cut, but the routes it found.
    var l: Lay = .{};
    defer l.deinit();
    const straps = shorts.routes_max + 4;
    var rects: std.ArrayList([5]i64) = .empty;
    defer rects.deinit(gpa);
    try rects.append(gpa, .{ m1, 0, 0, 100 * straps, 100 });
    try rects.append(gpa, .{ m1, 0, 500, 100 * straps, 600 });
    for (0..straps) |i| try rects.append(gpa, .{ m1, @intCast(100 * i + 20), 90, @intCast(100 * i + 60), 510 });
    try l.draw(rects.items);
    try l.label(0, "VDD");
    try l.label(1, "VSS");
    try l.isolate(.{}, &.{});
    var buf: [4]Violation = undefined;
    const routes = l.rows("lvs.short_routes", &buf);
    try expectCount(routes[0].measured, shorts.routes_max + 1);
    try expectCount(routes[0].limit, shorts.routes_max);
    try testing.expectEqual(@as(usize, 0), l.count("lvs.short_cut"));
    try testing.expectEqual(@as(usize, 2 * shorts.routes_max), l.count("lvs.short_route"));
}

test "past the pair cap the pairs left are counted on the net" {
    // Oracle: construct-from-answer. Seven names on one rail are 21 pairs;
    // `pairs_max` are analysed and one short_deferred row counts the rest
    // against all 21.
    var l: Lay = .{};
    defer l.deinit();
    var rects: [7][5]i64 = undefined;
    rects[0] = .{ m1, 0, 0, 1000, 100 };
    for (rects[1..], 0..) |*r, i| r.* = .{ m1, @intCast(100 * i), 90, @intCast(100 * i + 50), 200 };
    try l.draw(&rects);
    const names = [_][]const u8{ "N0", "N1", "N2", "N3", "N4", "N5", "N6" };
    for (names, 0..) |n, i| try l.label(i, n);
    try l.isolate(.{}, &.{});
    var buf: [4]Violation = undefined;
    const held = l.rows("lvs.short_deferred", &buf);
    try testing.expectEqual(@as(usize, 1), held.len);
    try expectCount(held[0].measured, 21 - shorts.pairs_max);
    try expectCount(held[0].limit, 21);
    try expectWhy(&l, .net_pairs);
    try testing.expectEqual(@as(usize, shorts.pairs_max), l.count("lvs.short_routes") + l.count("lvs.short_uncuttable"));
}

test "the run's work parts the pairs searched whole from those counted" {
    // Oracle: construct-from-answer and a filter. Two shorted nets of a rail
    // and three named stubs: 4 shapes and 3 joins, each read from both ends,
    // so a pair costs 10. The pairs begun before the work is spent are
    // searched whole, their rows the full run's first ones, and the rest are
    // counted on their nets: at every work the two add up to the 6 pairs.
    var l: Lay = .{};
    defer l.deinit();
    var rects: [8][5]i64 = undefined;
    for ([_]i64{ 0, 1000 }, 0..) |y, net| {
        rects[4 * net] = .{ m1, 0, y, 1000, y + 100 };
        for (rects[4 * net + 1 ..][0..3], 0..) |*r, i| r.* = .{ m1, @intCast(100 * i), y + 90, @intCast(100 * i + 50), y + 200 };
    }
    try l.draw(&rects);
    for ([_][]const u8{ "A0", "A1", "A2", "B0", "B1", "B2" }, [_]usize{ 1, 2, 3, 5, 6, 7 }) |text, rect| try l.label(rect, text);
    var full: [8]Violation = undefined;
    try l.isolate(.{}, &.{});
    const all = l.rows("lvs.short_routes", &full);
    try testing.expectEqual(@as(usize, 6), all.len);
    const cases = [_]struct { work: u64, searched: usize, held: []const u32 }{
        .{ .work = 0, .searched = 1, .held = &.{ 2, 3 } },
        .{ .work = 10, .searched = 1, .held = &.{ 2, 3 } },
        .{ .work = 11, .searched = 2, .held = &.{ 1, 3 } },
        .{ .work = 20, .searched = 2, .held = &.{ 1, 3 } },
        .{ .work = 21, .searched = 3, .held = &.{3} },
        .{ .work = 50, .searched = 5, .held = &.{1} },
        .{ .work = 51, .searched = 6, .held = &.{} },
    };
    for (cases) |c| {
        errdefer std.debug.print("work {d}\n", .{c.work});
        try l.isolate(.{ .work = c.work }, &.{});
        var buf: [8]Violation = undefined;
        try testing.expectEqualSlices(Violation, all[0..c.searched], l.rows("lvs.short_routes", &buf));
        const held = l.rows("lvs.short_deferred", &buf);
        try testing.expectEqual(c.held.len, held.len);
        for (held, c.held) |row, count| {
            try expectCount(row.measured, count);
            try expectCount(row.limit, 3);
        }
        try expectWhy(&l, .run_work);
    }
}

test "the rows are all that is left, however many shapes the net has" {
    // Oracle: metamorphic. Stubs on VDD's pad lie on no route, so a net with
    // 600 of them has the rows of a net with none, and must leave as many
    // bytes with the results' allocator and take as many from it.
    var left: [2]usize = undefined;
    for ([_]usize{ 0, 600 }, &left) |stubs, *bytes| {
        var l: Lay = .{};
        defer l.deinit();
        var rects: std.ArrayList([5]i64) = .empty;
        defer rects.deinit(gpa);
        try rects.appendSlice(gpa, &two_routes);
        for (0..stubs) |i| {
            const at = -10 * @as(i64, @intCast(i + 1));
            try rects.append(gpa, .{ m1, at, 100, at + 10, 200 });
        }
        try l.draw(rects.items);
        for ([_][]const u8{ "VDD", "VSS", "A", "B" }, [_]usize{ 0, 1, 3, 5 }) |text, rect| try l.label(rect, text);
        var results: std.testing.FailingAllocator = .init(gpa, .{});
        const kept = results.allocator();
        var out: Violations = .{};
        defer out.deinit(kept);
        var runs: std.ArrayList(RuleRun) = .empty;
        defer runs.deinit(kept);
        const design: lvs.Design = .{ .store = &l.store, .nets = &l.nets, .devices = &l.devices };
        try lvs.isolateShorts(gpa, kept, design, .{ .connectivity = &connectivity, .labels = l.labels.items, .supplies = &.{} }, &l.strings, .{}, &out, &runs);
        try testing.expect(out.len() > 6);
        // Nothing but the rows went through it: what a table outgrew is all
        // that was ever freed.
        bytes.* = results.allocated_bytes - results.freed_bytes;
        try testing.expect(results.allocated_bytes < 4 * bytes.*);
    }
    try testing.expectEqual(left[0], left[1]);
}
