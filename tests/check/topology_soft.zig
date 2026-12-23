//! One-way soft vias in net extraction (catalog LVS-003, report L05):
//! hand-built layouts on an upper layer, a lower layer, a soft cut layer
//! and a global layer, each worked by hand from `connect soft_via`'s
//! definition (topology/soft.zig).

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const topology = check.topology;
const NetTable = topology.NetTable;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const Connectivity = @import("ingest").deck.Connectivity;
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const Ids = testgen.shapes.Ids;

const gpa = testing.allocator;

/// Layer 0 `met1` (upper), 1 `well` (lower), 2 `cut`, 3 `sub` (global).
const met1: u16 = 0;
const well: u16 = 1;
const cut: u16 = 2;
const sub: u16 = 3;

/// A drawn layout: its store, and the well's and each strap's polygon.
const Drawn = struct { store: geom.GeometryStore = .empty, ids: Ids = .{}, well: PolyId = undefined, straps: [2]PolyId = undefined };

// ---- private ----

fn lid(l: u16) LayerId {
    return @fromBackingInt(l);
}

/// `cut` joining `met1` down to `lower`, one way or (`two_way`) as a via.
fn joined(lower: u16, two_way: bool) Connectivity {
    const S = struct {
        const conductors = [_]LayerId{ lid(met1), lid(well) };
        const global = [_]LayerId{lid(sub)};
        const cuts = [_]LayerId{lid(cut)};
        const to_well = [_][2]LayerId{.{ lid(met1), lid(well) }};
        const to_sub = [_][2]LayerId{.{ lid(met1), lid(sub) }};
    };
    const ends: []const [2]LayerId = if (lower == well) &S.to_well else &S.to_sub;
    if (two_way) return .{ .conductors = &S.conductors, .global = &S.global, .via_cut = &S.cuts, .via_connects = ends };
    return .{ .conductors = &S.conductors, .global = &S.global, .soft_cut = &S.cuts, .soft_connects = ends };
}

/// A met1 strap over `[x, x + 400] x [0, 400]` with a cut inside it.
fn strap(lb: *LayoutBuilder, x: i64) !testgen.shapes.Handle {
    return strapAt(lb, x, 0);
}

/// `strap` raised to `[y, y + 400]`.
fn strapAt(lb: *LayoutBuilder, x: i64, y: i64) !testgen.shapes.Handle {
    const h = try lb.rect(gpa, met1, x, y, x + 400, y + 400);
    _ = try lb.rect(gpa, cut, x + 100, y + 100, x + 300, y + 300);
    return h;
}

/// The straps at `xs` over one well `[0, 3000] x [0, 1000]`, the well
/// drawn first or (`well_last`) last, into `d`.
fn drawWell(xs: [2]i64, well_last: bool, d: *Drawn) !void {
    var lb = LayoutBuilder.init(4);
    defer lb.deinit(gpa);
    var w: ?testgen.shapes.Handle = null;
    if (!well_last) w = try lb.rect(gpa, well, 0, 0, 3000, 1000);
    var hs: [2]testgen.shapes.Handle = undefined;
    for (xs, &hs) |x, *h| h.* = try strap(&lb, x);
    if (well_last) w = try lb.rect(gpa, well, 0, 0, 3000, 1000);
    try lb.finish(gpa, &d.store, &d.ids);
    d.well = d.ids.of(w.?);
    for (hs, &d.straps) |h, *p| p.* = d.ids.of(h);
}

fn deinitDrawn(d: *Drawn) void {
    d.store.deinit(gpa);
    d.ids.deinit(gpa);
}

// ---- tests ----

test "a piece one net reaches joins it, as a two-way via joins it" {
    // Oracle: metamorphic against the two-way via, the definition's one
    // agreeing case: a well only strap A reaches is on A's net either way,
    // with no conflict; strap B, off the well, is apart either way.
    var d: Drawn = .{};
    defer deinitDrawn(&d);
    try drawWell(.{ 0, 4000 }, false, &d);
    var soft: NetTable = .{};
    defer soft.deinit(gpa);
    var hard: NetTable = .{};
    defer hard.deinit(gpa);
    const one_way = joined(well, false);
    const two_way = joined(well, true);
    try topology.extractNetsInto(gpa, gpa, &d.store, &one_way, &soft);
    try topology.extractNetsInto(gpa, gpa, &d.store, &two_way, &hard);
    try testing.expect(soft.sameNet(d.well, d.straps[0]) and hard.sameNet(d.well, d.straps[0]));
    try testing.expect(!soft.sameNet(d.well, d.straps[1]) and !hard.sameNet(d.well, d.straps[1]));
    try testing.expectEqual(hard.netCount(), soft.netCount());
    try testing.expectEqual(@as(usize, 0), soft.soft_conflicts.items.len);
    try testing.expectEqual(@as(u32, 1), soft.soft_pieces);
}

test "two nets reaching one well stay apart; the leftmost cut wins, whatever the drawing order" {
    // Oracle: hand-derived from the winner rule (least cut `xlo`): straps
    // at x 0 and 2000 over one well; a two-way via shorts all three, the
    // soft via gives the well to the strap whose cut sits at x 100 and
    // records one conflict of 2 nets, on the well, naming the other
    // strap. Drawing the well first or last, or the straps the other way
    // round, moves no answer (metamorphic: shape order).
    const cases = [_]struct { [2]i64, bool, usize }{
        .{ .{ 0, 2000 }, false, 0 },
        .{ .{ 0, 2000 }, true, 0 },
        .{ .{ 2000, 0 }, false, 1 },
        .{ .{ 2000, 0 }, true, 1 },
    };
    for (cases) |case| {
        var d: Drawn = .{};
        defer deinitDrawn(&d);
        try drawWell(case[0], case[1], &d);
        const win = d.straps[case[2]];
        const lose = d.straps[1 - case[2]];
        var nets: NetTable = .{};
        defer nets.deinit(gpa);
        const one_way = joined(well, false);
        try topology.extractNetsInto(gpa, gpa, &d.store, &one_way, &nets);
        try testing.expect(nets.sameNet(d.well, win));
        try testing.expect(!nets.sameNet(d.well, lose) and !nets.sameNet(win, lose));
        try testing.expectEqual(@as(u32, 1), nets.soft_pieces);
        try testing.expectEqual(@as(usize, 1), nets.soft_conflicts.items.len);
        const c = nets.soft_conflicts.items[0];
        try testing.expectEqual(topology.soft.SoftConflict{ .piece = d.well, .winner = win, .loser = lose, .nets = 2 }, c);
        const two_way = joined(well, true);
        try topology.extractNetsInto(gpa, gpa, &d.store, &two_way, &nets);
        try testing.expect(nets.sameNet(win, lose) and nets.sameNet(d.well, lose));
        try testing.expectEqual(@as(usize, 0), nets.soft_conflicts.items.len);
    }
}

test "of two cuts equally far left, the lower wins the well, whatever the drawing order" {
    // Oracle: hand-derived from the winner rule's second key (least cut
    // `ylo` among equal `xlo`): two straps at x 0, one at y 0 (cut at
    // y 100) and one at y 2000 (cut at y 2100), over one well; the well
    // takes the lower strap's net, one conflict of 2 nets names the
    // upper strap. Drawing the upper strap first or last moves no answer
    // (metamorphic: shape order).
    for ([_]bool{ false, true }) |upper_first| {
        var lb = LayoutBuilder.init(4);
        defer lb.deinit(gpa);
        const w = try lb.rect(gpa, well, 0, 0, 3000, 3000);
        var low: testgen.shapes.Handle = undefined;
        var high: testgen.shapes.Handle = undefined;
        if (upper_first) {
            high = try strapAt(&lb, 0, 2000);
            low = try strapAt(&lb, 0, 0);
        } else {
            low = try strapAt(&lb, 0, 0);
            high = try strapAt(&lb, 0, 2000);
        }
        var store: geom.GeometryStore = .empty;
        defer store.deinit(gpa);
        var ids: Ids = .{};
        defer ids.deinit(gpa);
        try lb.finish(gpa, &store, &ids);
        var nets: NetTable = .{};
        defer nets.deinit(gpa);
        const one_way = joined(well, false);
        try topology.extractNetsInto(gpa, gpa, &store, &one_way, &nets);
        try testing.expect(nets.sameNet(ids.of(w), ids.of(low)));
        try testing.expect(!nets.sameNet(ids.of(w), ids.of(high)));
        try testing.expectEqual(@as(usize, 1), nets.soft_conflicts.items.len);
        try testing.expectEqual(topology.soft.SoftConflict{ .piece = ids.of(w), .winner = ids.of(low), .loser = ids.of(high), .nets = 2 }, nets.soft_conflicts.items[0]);
    }
}

test "a soft substrate takes one tie's net and joins no two ties" {
    // Oracle: hand-derived: two substrate shapes on a global layer are one
    // piece; ties A (x 0) and B (x 5000) reach it through soft cuts. A's
    // cut is leftmost, so the substrate is on A's net and B stays apart,
    // one conflict of 2 nets; a two-way via joins A and B through it.
    var lb = LayoutBuilder.init(4);
    defer lb.deinit(gpa);
    const left = try lb.rect(gpa, sub, 0, 0, 1000, 1000);
    const right = try lb.rect(gpa, sub, 5000, 0, 6000, 1000);
    const a = try strap(&lb, 0);
    const b = try strap(&lb, 5000);
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    var nets: NetTable = .{};
    defer nets.deinit(gpa);
    const one_way = joined(sub, false);
    try topology.extractNetsInto(gpa, gpa, &store, &one_way, &nets);
    try testing.expect(nets.sameNet(ids.of(left), ids.of(right)));
    try testing.expect(nets.sameNet(ids.of(right), ids.of(a)));
    try testing.expect(!nets.sameNet(ids.of(a), ids.of(b)));
    try testing.expectEqual(@as(usize, 1), nets.soft_conflicts.items.len);
    try testing.expectEqual(ids.of(b), nets.soft_conflicts.items[0].loser);
    try testing.expectEqual(ids.of(left), nets.soft_conflicts.items[0].piece);
    const two_way = joined(sub, true);
    try topology.extractNetsInto(gpa, gpa, &store, &two_way, &nets);
    try testing.expect(nets.sameNet(ids.of(a), ids.of(b)));
}
