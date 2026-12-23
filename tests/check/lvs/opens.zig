//! Open isolation on drawn layouts (catalog LVS-005; gap report L02): each
//! piece of a split name, and the least-gap links that would join them,
//! on a layout whose gaps are known by construction, unchanged under the
//! eight symmetries of the grid and any drawing order.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const Connectivity = ingest.deck.Connectivity;
const LvsControls = ingest.deck.LvsControls;
const Label = ingest.provenance.Label;
const check = @import("check");
const lvs = check.lvs;
const shorts = lvs.shorts;
const report = check.report;
const Violations = report.Violations;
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
const reach: i64 = 1000;

/// VDD drawn as four pieces: P0 and P1 on m1 with a diagonal gap of 50
/// (30 by 40); P2 on m2 over P0 with no via (a gap of 0 across layers);
/// P3 on m1 far past the reach. P1 to P2 is 78 (50 by 60, rounded down).
const pieces = [_][5]i64{
    .{ m1, 0, 0, 100, 100 },
    .{ m1, 130, 140, 230, 240 },
    .{ m2, 20, 20, 80, 80 },
    .{ m1, 5000, 0, 5100, 100 },
};

/// One link row: its gap and the two pieces it joins, lower first.
const Link = struct { gap: i128, pieces: [2]usize };

const Found = struct {
    piece_rows: usize = 0,
    links: [4]Link = undefined,
    link_count: usize = 0,
    unlinked: usize = 0,
    warnings: usize = 0,
};

// ---- private ----

/// Draws `rects` in `order` mapped by `sym`, labels every piece VDD, runs
/// the open isolation, and reads its rows back in piece numbers.
fn run(rects: []const [5]i64, order: []const usize, sym: u3, controls: *const LvsControls) !Found {
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: Ids = .{};
    defer ids.deinit(gpa);
    var nets: topology.NetTable = .{};
    defer nets.deinit(gpa);
    const devices: topology.DeviceTable = .{};
    var ports: topology.PortTable = .{};
    defer ports.deinit(gpa);
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    var lb = LayoutBuilder.init(3);
    defer lb.deinit(gpa);
    var handles: [8]Handle = undefined;
    for (order) |i| {
        const r = rects[i];
        const a = map(sym, r[1], r[2]);
        const b = map(sym, r[3], r[4]);
        handles[i] = try lb.rect(gpa, @intCast(r[0]), @min(a[0], b[0]), @min(a[1], b[1]), @max(a[0], b[0]), @max(a[1], b[1]));
    }
    try lb.finish(gpa, &store, &ids);
    var polys: [8]PolyId = undefined;
    for (rects, 0..) |_, i| polys[i] = ids.of(handles[i]);
    try topology.extractNetsInto(gpa, gpa, &store, &connectivity, &nets);
    try lvs.internRuleIds(gpa, &strings);
    const vdd = try strings.intern(gpa, "VDD");
    var labels: [8]Label = undefined;
    for (order, 0..) |i, at| labels[at] = .{ .poly = polys[i], .name = vdd };
    try topology.bindPortsInto(gpa, &nets, labels[0..rects.len], &ports);
    var out: Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    const design: lvs.Design = .{ .store = &store, .nets = &nets, .devices = &devices };
    const layout: shorts.OpenLayout = .{ .connectivity = &connectivity, .labels = labels[0..rects.len], .ports = &ports, .controls = controls };
    try lvs.isolateOpens(gpa, design, layout, &strings, .{ .reach = reach, .markers = true }, &out, &runs);
    try testing.expectEqual(@as(usize, 2), runs.items.len);
    for (runs.items) |r| try testing.expect(r.outcome == .ran and r.examined == 1);

    var found: Found = .{};
    const piece_rule = strings.get("lvs.open_piece").?;
    const gap_rule = strings.get("lvs.open_gap").?;
    for (0..out.len()) |row| {
        const v = out.get(@intCast(row));
        found.warnings += @intFromBool(v.severity == .warning);
        try testing.expect(out.markerOf(@intCast(row)) != null or v.rule == gap_rule and v.shape_b == report.no_shape);
        if (v.rule == piece_rule) {
            found.piece_rows += 1;
            continue;
        }
        try testing.expectEqual(gap_rule, v.rule);
        if (v.shape_b == report.no_shape) {
            try testing.expect(v.measured.eql(.length(reach)));
            found.unlinked += 1;
            continue;
        }
        const a = std.mem.indexOfScalar(PolyId, polys[0..rects.len], v.shape_a).?;
        const b = std.mem.indexOfScalar(PolyId, polys[0..rects.len], v.shape_b).?;
        found.links[found.link_count] = .{ .gap = v.measured.exact(), .pieces = .{ @min(a, b), @max(a, b) } };
        found.link_count += 1;
    }
    std.mem.sortUnstable(Link, found.links[0..found.link_count], {}, lessLink);
    return found;
}

fn lessLink(_: void, a: Link, b: Link) bool {
    if (a.gap != b.gap) return a.gap < b.gap;
    return a.pieces[0] < b.pieces[0];
}

/// The eight symmetries of the square grid: the four rotations, each
/// mirrored or not.
fn map(sym: u3, x: i64, y: i64) [2]i64 {
    const r: [2]i64 = switch (@as(u2, @truncate(sym))) {
        0 => .{ x, y },
        1 => .{ -y, x },
        2 => .{ -x, -y },
        3 => .{ y, -x },
    };
    return if (sym >= 4) .{ -r[0], r[1] } else r;
}

test "each piece of a split name, and the least gaps joining them, by construction" {
    // Oracle: construct-from-answer. Four pieces of VDD (`pieces`): the
    // least-gap links are P0-P2 at 0 (an overlap across layers with no
    // via) and P0-P1 at 50 (a 30 by 40 diagonal); P1-P2 at 78 is longer
    // and closes no new piece; P3 is past the reach: one row says so.
    const order = [_]usize{ 0, 1, 2, 3 };
    const found = try run(&pieces, &order, 0, &.{});
    try testing.expectEqual(@as(usize, 4), found.piece_rows);
    try testing.expectEqual(@as(usize, 2), found.link_count);
    try testing.expectEqual(Link{ .gap = 0, .pieces = .{ 0, 2 } }, found.links[0]);
    try testing.expectEqual(Link{ .gap = 50, .pieces = .{ 0, 1 } }, found.links[1]);
    try testing.expectEqual(@as(usize, 1), found.unlinked);
    try testing.expectEqual(@as(usize, 0), found.warnings);
}

test "the gaps are the same under the eight grid symmetries and any drawing order" {
    // Oracle: metamorphic: a rotation or mirror of the drawing, and the
    // order its shapes are drawn and labelled in, move no gap and change
    // no pair of pieces linked.
    const want = try run(&pieces, &.{ 0, 1, 2, 3 }, 0, &.{});
    var prng = std.Random.DefaultPrng.init(0x0be5);
    for (0..8) |sym| for (0..3) |_| {
        var order = [_]usize{ 0, 1, 2, 3 };
        prng.random().shuffle(usize, &order);
        const got = try run(&pieces, &order, @intCast(sym), &.{});
        try testing.expectEqual(want.piece_rows, got.piece_rows);
        try testing.expectEqual(want.link_count, got.link_count);
        try testing.expectEqualSlices(Link, want.links[0..want.link_count], got.links[0..got.link_count]);
        try testing.expectEqual(want.unlinked, got.unlinked);
    };
}

test "a must-connect name's open is a warning" {
    // Oracle: construct-from-answer, as `lvs.label_conflict` grades it: the
    // deck joins VDD implicitly for the comparison, so every row is a
    // warning.
    const controls: LvsControls = .{ .connect_implicit = &.{"VDD"} };
    const found = try run(&pieces, &.{ 0, 1, 2, 3 }, 0, &controls);
    try testing.expectEqual(found.piece_rows + found.link_count + found.unlinked, found.warnings);
}
