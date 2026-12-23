//! Marker geometry and the results-database writers (gap report F02, F19,
//! F21) on hand-drawn layouts: each DRC kind's marker against the gap or
//! the figure it was measured on, the `.lyrdb` and ASCII writers against
//! hand-written files, the derived-layer dump read back through the real
//! reader, and every output the same bytes on one thread and on eight.
//!
//! Contents: tests only.

const std = @import("std");
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const testing = std.testing;
const report = check.report;
const gpa = testing.allocator;
const io = testing.io;
const Allocator = std.mem.Allocator;
const Dbu = geom.Dbu;
const Point = geom.Point;
const Layout = harness.Layout;
const rdb = gpurify.@"export".rdb;

/// A strip 100 wide (width), a block 200 from it (spacing), a 150 square
/// (area 22500), a via 20 inside the block's right side (enclosure), met2
/// over the block and over the square's right 30 (overlap).
const deck =
    \\grid 1nm
    \\layer met1 = gds(68, 20)
    \\layer via1 = gds(68, 44)
    \\layer met2 = gds(69, 20)
    \\layer both = met1 and met2
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1) >= 250nm
    \\rule m1.a area(met1) >= 30000nm2
    \\rule v.e enclosure(via1, met1) >= 50nm
    \\rule m1.d density(met1; window: 2um, step: 2um) >= 0.9
    \\rule ov overlap(met1, met2) >= 50nm
    \\
;

/// The first three rules only: one finding each.
const three_deck =
    \\grid 1nm
    \\layer met1 = gds(68, 20)
    \\rule m1.w width(met1) >= 140nm
    \\rule m1.s space(met1) >= 250nm
    \\rule m1.a area(met1) >= 30000nm2
    \\
;

/// One run and the GDSII it read.
const Ran = struct { run: gpurify.Run, gds: []const u8 };

// ---- private ----

/// The strip, the block and the square on met1; with `extra`, the via in
/// the block and met2 over the block.
fn layout(arena: Allocator, extra: bool) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 100, 1000);
    try l.rect(arena, "met1", 300, 0, 1300, 1000);
    try l.rect(arena, "met1", 5000, 0, 5150, 150);
    if (extra) {
        try l.rect(arena, "via1", 1200, 450, 1280, 550);
        try l.rect(arena, "met2", 300, 0, 1300, 1000);
        try l.rect(arena, "met2", 5120, 0, 5200, 150);
    }
    return l;
}

fn runAt(arena: Allocator, text: []const u8, drawn: Layout, threads: u16, options: gpurify.RunOptions) !Ran {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gds = try harness.written(arena, text, &drawn);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = text });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = gds });
    var diag: gpurify.RunDiagnostic = .{};
    var asked = options;
    asked.device = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    const r = try gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, asked, &.{}, &diag);
    return .{ .run = r, .gds = gds };
}

/// `gds` loaded with `text`, no check run.
fn loadBytes(arena: Allocator, text: []const u8, gds: []const u8) !Ran {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = text });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = gds });
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .reads_layout = true }, &.{}, &diag);
    return .{ .run = r, .gds = gds };
}

fn reportOf(r: *const gpurify.Run, top: []const u8) rdb.Report {
    return .{ .top = top, .grid = r.loaded.grid, .strings = &r.loaded.strings, .rules = &r.loaded.deck.deck.rules, .layers = &r.loaded.deck.deck.layers, .runs = r.outputs.runs.items, .violations = &r.outputs.violations };
}

fn layerNamed(layers: *const gpurify.@"export".LayerTable, strings: *const geom.StrTable, name: []const u8) geom.LayerId {
    for (layers.names.items, 0..) |n, i| {
        if (std.mem.eql(u8, strings.resolve(n), name)) return @fromBackingInt(@as(u16, @intCast(i)));
    }
    std.debug.panic("no layer {s}", .{name});
}

/// The two edges of an axis-parallel facing pair, floored to grid units:
/// for parallel edges overlapping in projection, the gap between their
/// lines; else the nearest endpoints. Worked from the points alone.
fn pairDistance(p: []const Point) i128 {
    std.debug.assert(p.len == 4);
    if (p[0].x == p[1].x and p[2].x == p[3].x) return @abs(p[0].x - p[2].x);
    if (p[0].y == p[1].y and p[2].y == p[3].y) return @abs(p[0].y - p[2].y);
    var best: f64 = std.math.inf(f64);
    for (p[0..2]) |a| for (p[2..4]) |b| {
        const dx: f64 = @floatFromInt(a.x - b.x);
        const dy: f64 = @floatFromInt(a.y - b.y);
        best = @min(best, @sqrt(dx * dx + dy * dy));
    };
    return @intFromFloat(@floor(best));
}

/// The pair is these two edges, in either order.
fn expectEdges(p: []const Point, a: [2]Point, b: [2]Point) !void {
    const got = [2][2]Point{ .{ p[0], p[1] }, .{ p[2], p[3] } };
    if (std.meta.eql(got, .{ a, b }) or std.meta.eql(got, .{ b, a })) return;
    std.debug.print("edge pair {any}, expected {any} and {any}\n", .{ p, a, b });
    return error.TestUnexpectedEdgePair;
}

/// Every marker point lies in the bounding box of the finding's shapes.
fn expectWithinShapes(store: *const geom.GeometryStore, r: report.Violation, m: report.Marker) !void {
    var box: geom.Bbox = .empty;
    for ([_]geom.PolyId{ r.shape_a, r.shape_b }) |s| {
        if (s != report.no_shape) box = box.merge(store.polyBbox(s));
    }
    if (box.isEmpty()) return; // a window or die finding names no shape
    for (m.points) |p| if (p.x < box.xlo or p.x > box.xhi or p.y < box.ylo or p.y > box.yhi) {
        std.debug.print("marker point ({d}, {d}) outside the shapes' box {any}\n", .{ p.x, p.y, box });
        return error.TestMarkerOutsideShapes;
    };
}

/// Twice a ring's signed area, halved: the shoelace formula.
fn ringArea(ring: geom.ops.Ring) i128 {
    var twice: i128 = 0;
    for (0..ring.xs.len) |i| {
        const j = (i + 1) % ring.xs.len;
        twice += @as(i128, ring.xs[i]) * ring.ys[j] - @as(i128, ring.xs[j]) * ring.ys[i];
    }
    return @divExact(twice, 2);
}

// ---- tests ----

test "each kind's marker is the gap or figure it measured" {
    // Oracle: hand-worked geometry, recomputed here without the engine.
    // The strip's width pair is its two long sides; the strip-to-block gap
    // is the strip's right side and the block's left one, 200 apart; the
    // via's enclosure gap is its right side and the block's, 20 apart; the
    // square's area marker is the square; each density window is a box
    // holding the finding's point; the overlap's marker is the 30 x 150
    // the square shares with met2. For every edge pair the distance between its two edges, worked from
    // the points, floors to the measured value, and every other marker
    // point lies in the bounding box of the shapes the finding names.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runAt(arena, deck, try layout(arena, true), 1, .{ .checks = .{ .drc = true }, .markers = true });
    const v = &ran.run.outputs.violations;
    const strings = &ran.run.loaded.strings;
    var seen: [6]u32 = @splat(0);
    for (0..v.len()) |i| {
        const row: u32 = @intCast(i);
        const r = v.get(row);
        const id = strings.resolve(r.rule);
        const m = v.markerOf(row) orelse {
            std.debug.print("{s} at ({d}, {d}) has no marker\n", .{ id, r.at.x, r.at.y });
            return error.TestMissingMarker;
        };
        // A window's box holds the finding's point; any other marker lies
        // on the shapes the finding names.
        if (m.shape == .box) try testing.expect(r.at.x >= m.points[0].x and r.at.x <= m.points[1].x and r.at.y >= m.points[0].y and r.at.y <= m.points[1].y) else try expectWithinShapes(&ran.run.loaded.store, r, m);
        const k = for ([_][]const u8{ "m1.w", "m1.s", "m1.a", "v.e", "m1.d", "ov" }, 0..) |name, k| {
            if (std.mem.eql(u8, name, id)) break k;
        } else return error.TestUnexpectedRule;
        seen[k] += 1;
        switch (k) {
            0, 1, 3 => {
                try testing.expectEqual(report.MarkerShape.edge_pair, m.shape);
                try testing.expectEqual(r.measured.exact(), pairDistance(m.points));
            },
            2, 5 => try testing.expectEqual(report.MarkerShape.polygon, m.shape),
            4 => try testing.expectEqual(report.MarkerShape.box, m.shape),
            else => unreachable,
        }
        const pts = m.points;
        switch (k) {
            0 => try expectEdges(pts, .{ .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 1000 } }, .{ .{ .x = 0, .y = 1000 }, .{ .x = 0, .y = 0 } }),
            1 => try expectEdges(pts, .{ .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 1000 } }, .{ .{ .x = 300, .y = 1000 }, .{ .x = 300, .y = 0 } }),
            2 => try testing.expectEqual(geom.Bbox{ .xlo = 5000, .ylo = 0, .xhi = 5150, .yhi = 150 }, geom.Bbox.ofPoints(&.{ pts[0].x, pts[1].x, pts[2].x, pts[3].x }, &.{ pts[0].y, pts[1].y, pts[2].y, pts[3].y })),
            3 => try expectEdges(pts, .{ .{ .x = 1280, .y = 450 }, .{ .x = 1280, .y = 550 } }, .{ .{ .x = 1300, .y = 450 }, .{ .x = 1300, .y = 550 } }),
            4 => try testing.expect(pts[0].x < pts[1].x and pts[0].y < pts[1].y),
            5 => try testing.expectEqual(geom.Bbox{ .xlo = 5120, .ylo = 0, .xhi = 5150, .yhi = 150 }, geom.Bbox.ofPoints(&.{ pts[0].x, pts[1].x, pts[2].x, pts[3].x }, &.{ pts[0].y, pts[1].y, pts[2].y, pts[3].y })),
            else => unreachable,
        }
    }
    try testing.expectEqual([6]u32{ 1, 1, 1, 1, seen[4], 1 }, seen);
    try testing.expect(seen[4] > 0);
}

test "a corner-to-corner gap whose squared length is no square draws its edge pair" {
    // Oracle: hand arithmetic. Two squares whose nearest corners are 30
    // across and 41 up: 30^2 + 41^2 = 2581, between 50^2 and 51^2, so the
    // rule measures 50 and the pair is farther apart than 50. Regression
    // for an audit fault: a pair search that reached `measured` and not
    // `measured + 1` left this finding a point, and no test failed.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: Layout = .{};
    try l.rect(arena, "met1", 0, 0, 1000, 1000);
    try l.rect(arena, "met1", 1030, 1041, 2030, 2041);
    const ran = try runAt(arena, three_deck, l, 1, .{ .checks = .{ .drc = true }, .markers = true });
    const v = &ran.run.outputs.violations;
    try testing.expectEqual(1, v.len());
    const r = v.get(0);
    try testing.expectEqualStrings("m1.s", ran.run.loaded.strings.resolve(r.rule));
    try testing.expectEqual(50, r.measured.exact());
    const m = v.markerOf(0) orelse return error.TestMissingMarker;
    try testing.expectEqual(report.MarkerShape.edge_pair, m.shape);
    try testing.expectEqual(50, pairDistance(m.points));
    // Each edge ends at its own square's near corner, in either order.
    const low: Point = .{ .x = 1000, .y = 1000 };
    const high: Point = .{ .x = 1030, .y = 1041 };
    var at_low: u32 = 0;
    var at_high: u32 = 0;
    for (m.points, 0..) |p, k| {
        if (std.meta.eql(p, low)) at_low |= @as(u32, 1) << @intCast(k / 2);
        if (std.meta.eql(p, high)) at_high |= @as(u32, 1) << @intCast(k / 2);
    }
    try testing.expect((at_low == 1 and at_high == 2) or (at_low == 2 and at_high == 1));
}

test "a run that did not ask for markers computes and stores none" {
    // Oracle: the request's contract (run.zig `RunOptions.markers`): the
    // same layout and deck run with and without it give the same findings,
    // row for row, and only the run that asked has a marker table; the
    // asking run marks every kind here (each draws a marker).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try layout(arena, true);
    const without = try runAt(arena, deck, drawn, 1, .{ .checks = .{ .drc = true }, .markers = false });
    const with = try runAt(arena, deck, drawn, 1, .{ .checks = .{ .drc = true }, .markers = true });
    const a = &without.run.outputs.violations;
    const b = &with.run.outputs.violations;
    try testing.expectEqual(b.len(), a.len());
    try testing.expect(a.len() > 0);
    for (0..a.len()) |i| try testing.expectEqualDeep(b.get(@intCast(i)), a.get(@intCast(i)));
    try testing.expectEqual(0, a.marker_row.items.len);
    try testing.expectEqual(0, a.marker_points.items.len);
    try testing.expectEqual(b.len(), b.marker_row.items.len);
}

test "the lyrdb and ascii writers write the hand-written files" {
    // Oracle: two hand-written files for the three-finding layout: the
    // strip's width pair, the strip-to-block gap and the square, in
    // micrometres on the 1 nm grid for `.lyrdb` and in grid units for
    // ASCII, categories in deck order with each rule's engine kind. The
    // store keeps a rectangle counter-clockwise from its upper-left corner,
    // so the square starts there and, of the width's two equally near
    // pairs, the left side (met first in ring order) leads.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runAt(arena, three_deck, try layout(arena, false), 1, .{ .checks = .{ .drc = true }, .markers = true });
    const rep = reportOf(&ran.run, "TOP");
    var lyrdb: std.Io.Writer.Allocating = .init(arena);
    try rdb.writeLyrdb(arena, &lyrdb.writer, &rep, null);
    try testing.expectEqualStrings(@embedFile("rdb/three.lyrdb"), lyrdb.written());
    var ascii: std.Io.Writer.Allocating = .init(arena);
    try rdb.writeAscii(arena, &ascii.writer, &rep);
    try testing.expectEqualStrings(@embedFile("rdb/three.db"), ascii.written());
}

test "the heat map sums to the findings and the dump reads back as the derived layer" {
    // Oracle: conservation (the windows' counts sum to the finding count,
    // per rule and in total) and a round trip through the real reader: the
    // dumped `met1 and met2` (met1's block, which met2 covers, and the
    // square's right 30) read back on the pair the map names covers
    // exactly 1000 x 1000 + 30 x 150, and `both not back` and `back not
    // both` are empty.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ran = try runAt(arena, deck, try layout(arena, true), 1, .{ .checks = .{ .drc = true }, .markers = true, .reads_layout = true });
    const v = &ran.run.outputs.violations;
    var heat: rdb.HeatMap = .{};
    try rdb.heatMapInto(arena, v, gpurify.designExtent(&ran.run.loaded), null, &heat);
    var total: u64 = 0;
    for (heat.total.items) |n| total += n;
    try testing.expectEqual(@as(u64, v.len()), total);
    var per_rule: u64 = 0;
    for (heat.rule_count.items) |n| per_rule += n;
    try testing.expectEqual(total, per_rule);

    const layers = &ran.run.loaded.deck.deck.layers;
    var diag: rdb.dump.Diagnostic = .{};
    const first = try rdb.dump.firstFreeLayer(arena, ran.gds, layers, &diag);
    try testing.expectEqual(@as(u16, 70), first);
    const dumped = try rdb.dump.dumpLayers(arena, ran.gds, &ran.run.loaded.store, layers, first, &diag);
    var map: std.Io.Writer.Allocating = .init(arena);
    try rdb.dump.writeLayerMap(&map.writer, layers, &ran.run.loaded.strings, first);
    try testing.expectEqualStrings("70/0 : both\n", map.written());
    const back_deck =
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer via1 = gds(68, 44)
        \\layer met2 = gds(69, 20)
        \\layer back = gds(70, 0)
        \\layer both = met1 and met2
        \\layer lost = both not back
        \\layer extra = back not both
        \\
    ;
    const back = try loadBytes(arena, back_deck, dumped);
    const store = &back.run.loaded.store;
    const ids = &back.run.loaded.deck.deck.layers;
    try testing.expectEqual(@as(u32, 0), store.polysOnLayer(layerNamed(ids, &back.run.loaded.strings, "lost")).len());
    try testing.expectEqual(@as(u32, 0), store.polysOnLayer(layerNamed(ids, &back.run.loaded.strings, "extra")).len());
    const rows = store.polysOnLayer(layerNamed(ids, &back.run.loaded.strings, "back"));
    var area: i128 = 0;
    for (rows.start..rows.end) |p| area += ringArea(store.polyVerts(@fromBackingInt(@as(u32, @intCast(p)))));
    try testing.expectEqual(@as(i128, 1000 * 1000 + 30 * 150), area);
}

test "every marker output is the same on one thread and on eight" {
    // Oracle: determinism. The lyrdb (with its heat map), the ASCII file,
    // the heat map's JSON and the dump, from runs on 1 and 8 threads, are
    // byte for byte equal.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try layout(arena, true);
    var outs: [2][4][]const u8 = undefined;
    for ([_]u16{ 1, 8 }, &outs) |threads, *got| {
        const ran = try runAt(arena, deck, drawn, threads, .{ .checks = .{ .drc = true }, .markers = true, .reads_layout = true });
        const rep = reportOf(&ran.run, "TOP");
        var heat: rdb.HeatMap = .{};
        try rdb.heatMapInto(arena, &ran.run.outputs.violations, gpurify.designExtent(&ran.run.loaded), 500, &heat);
        var w: [3]std.Io.Writer.Allocating = .{ .init(arena), .init(arena), .init(arena) };
        try rdb.writeLyrdb(arena, &w[0].writer, &rep, &heat);
        try rdb.writeAscii(arena, &w[1].writer, &rep);
        try rdb.writeHeatMapJson(&w[2].writer, &heat, &ran.run.loaded.strings, ran.run.loaded.grid);
        var diag: rdb.dump.Diagnostic = .{};
        const layers = &ran.run.loaded.deck.deck.layers;
        got.* = .{ w[0].written(), w[1].written(), w[2].written(), try rdb.dump.dumpLayers(arena, ran.gds, &ran.run.loaded.store, layers, 70, &diag) };
    }
    for (outs[0], outs[1]) |one, eight| try testing.expectEqualSlices(u8, one, eight);
}
