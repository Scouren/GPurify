//! `lde_limit` (catalog LVS-074, report D52): LVS's layout-dependent
//! distances held to deck limits, read from the same measures LVS writes
//! onto its devices. New in GPurify: no Rust original.
//!
//! Contents:
//! - tests: same distances as LVS, a model without an `lvs lde` row refused

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const Grid = geom.Grid;
const deck = @import("ingest").deck;
const check = @import("check");
const lvs = check.lvs;
const topology = check.topology;
const erc = check.erc;
const testgen = @import("testgen");
const LayoutBuilder = testgen.shapes.LayoutBuilder;
const common = @import("common.zig");
const gpa = common.gpa;
const lde_limit = erc.lde;

/// Three gates on one OD x 0..1950, 200 then 300 apart, and a fourth alone
/// on its own OD x 5000..6150, each 150 long across a 1000-wide OD, in a
/// well x -1500..7000 by y -2000..4000.
const gates = [_]struct { []const u8, [4]i64 }{
    .{ "diff", .{ 0, 0, 1950, 1000 } },          .{ "diff", .{ 5000, 0, 6150, 1000 } },
    .{ "gate", .{ 500, 0, 650, 1000 } },         .{ "poly", .{ 500, -200, 650, 1200 } },
    .{ "gate", .{ 850, 0, 1000, 1000 } },        .{ "poly", .{ 850, -200, 1000, 1200 } },
    .{ "gate", .{ 1300, 0, 1450, 1000 } },       .{ "poly", .{ 1300, -200, 1450, 1200 } },
    .{ "gate", .{ 5500, 0, 5650, 1000 } },       .{ "poly", .{ 5500, -200, 5650, 1200 } },
    .{ "sd", .{ 0, 0, 500, 1000 } },             .{ "sd", .{ 650, 0, 850, 1000 } },
    .{ "sd", .{ 1000, 0, 1300, 1000 } },         .{ "sd", .{ 1450, 0, 1950, 1000 } },
    .{ "sd", .{ 5000, 0, 5500, 1000 } },         .{ "sd", .{ 5650, 0, 6150, 1000 } },
    .{ "wellm", .{ -1500, -2000, 7000, 4000 } },
};

/// The LVS parameter names, in `Measure` order (`well` reads none: LVS
/// writes the integrals, so its check is against `single` below).
const lvs_names = [3][]const u8{ "sa", "sb", "sd" };

/// The layout under `lvs lde "nmos" od diff max 5000nm well wellm`, its
/// nets and devices.
const World = struct {
    arena: std.heap.ArenaAllocator,
    strings: StrTable,
    grid: Grid,
    dk: deck.Deck,
    store: GeometryStore,
    ids: testgen.shapes.Ids,
    nets: topology.NetTable,
    devices: topology.DeviceTable,
    /// LVS's measures (`measureInto`) as the ERC stage hands them to the kind.
    distances: []lde_limit.Distances,

    fn init(w: *World) !void {
        w.arena = .init(gpa);
        errdefer w.arena.deinit();
        const a = w.arena.allocator();
        w.strings = .empty;
        w.grid = try Grid.init(1000);
        for (lvs_names) |n| _ = try w.strings.intern(gpa, n);
        const text =
            \\grid 1nm
            \\layer diff = gds(1, 0)
            \\layer poly = gds(2, 0)
            \\layer gate = gds(3, 0)
            \\layer sd = gds(4, 0)
            \\layer wellm = gds(5, 0)
            \\connect conductors [sd, poly]
            \\connect touch_within_layer
            \\device mos gate model "nmos" terminals [poly, sd, sd]
            \\lvs lde "nmos" od diff max 5000nm well wellm scref 1000nm
            \\
        ;
        var diag: deck.Diag = .{};
        w.dk = try deck.parseDeck(a, gpa, text, w.grid, &w.strings, &diag);
        var lb = LayoutBuilder.init(@intCast(w.dk.layers.len()));
        defer lb.deinit(gpa);
        for (gates) |s| {
            const b = s[1];
            _ = try lb.rect(gpa, @backingInt(w.dk.layers.id(&w.strings, s[0]).?), b[0], b[1], b[2], b[3]);
        }
        w.store = .empty;
        w.ids = .{};
        try lb.finish(gpa, &w.store, &w.ids);
        w.nets = .{};
        try topology.extractNetsInto(gpa, gpa, &w.store, &w.dk.connectivity, &w.nets);
        w.devices = .{};
        try topology.recogniseInto(gpa, gpa, &w.store, &w.nets, &w.dk.devices, &w.devices);
        try testing.expectEqual(@as(usize, 4), w.devices.len());
        var measured: std.ArrayList(lvs.lde.Measured) = .empty;
        defer measured.deinit(gpa);
        try lvs.lde.measureInto(gpa, w.lvsDesign(), w.dk.lvs.lde, &w.dk.layers, &w.strings, &measured);
        w.distances = try a.alloc(lde_limit.Distances, measured.items.len);
        for (measured.items, w.distances) |m, *d| d.* = .{ .device = m.device, .sa = m.sa, .sb = m.sb, .sd = m.sd, .well = m.single() };
    }

    fn deinit(w: *World) void {
        w.devices.deinit(gpa);
        w.nets.deinit(gpa);
        w.ids.deinit(gpa);
        w.store.deinit(gpa);
        w.strings.deinit(gpa);
        w.arena.deinit();
    }

    fn design(w: *const World) erc.head.Design {
        return .{ .store = &w.store, .nets = &w.nets, .devices = &w.devices };
    }

    fn lvsDesign(w: *const World) lvs.Design {
        return .{ .store = &w.store, .nets = &w.nets, .devices = &w.devices };
    }

    fn inputs(w: *const World) lde_limit.Inputs {
        return .{ .rows = w.dk.lvs.lde, .measured = w.distances };
    }

    /// Rule 1 on model "nmos": `measure` at least `min`.
    fn table(w: *World, measure: u8, min: i64) !lde_limit.LdeLimitTable {
        var t: lde_limit.LdeLimitTable = .{ .head = try common.head(common.rule(1)) };
        try t.model_start.appendSlice(gpa, &.{ 0, 1 });
        try t.model.append(gpa, w.strings.get("nmos").?);
        try t.measure.append(gpa, @fromBackingInt(measure));
        try t.min.append(gpa, min);
        return t;
    }
};

// ---- private ----

// ---- tests ----

test "lde_limit reads the distances LVS writes on the same devices" {
    // Oracle: LVS (`lvs.addLdeParams`) on the same layout and deck: for
    // each of `sa`, `sb`, `sd`, the devices the kind flags are exactly
    // those whose LVS value, back in nanometres, is below the limit, each
    // measuring that value floored; a device LVS writes no value for (the
    // lone gate's `sd`) is not examined. `well` against LVS's own measure
    // `single`, called the same way.
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    var g: lvs.Graph = .{};
    defer g.deinit(gpa);
    try lvs.fromLayoutInto(gpa, &w.nets, &w.devices, &.{}, &w.strings, w.grid, &g);
    try lvs.addLdeParams(gpa, &g, w.lvsDesign(), w.dk.lvs.lde, &w.dk.layers, &w.strings, w.grid);
    const limits = [3]i64{ 600, 1000, 250 };
    for (lvs_names, limits, 0..) |name, min, k| {
        var sink: common.Sink = .{};
        defer sink.deinit();
        var t = try w.table(@intCast(k), min);
        defer erc.rule_set.deinitTable(gpa, &t);
        try lde_limit.checkLdeLimit(sink.record(), w.design(), w.inputs(), &t);
        var want: std.ArrayList(struct { u32, f64 }) = .empty;
        defer want.deinit(gpa);
        var reached: u64 = 0;
        for (0..g.deviceCount()) |d| for (g.paramsOf(@intCast(d))) |p| {
            if (!std.mem.eql(u8, w.strings.resolve(p.name), name)) continue;
            reached += 1;
            const nm = p.value * 1e9;
            if (nm < @as(f64, @floatFromInt(min))) try want.append(gpa, .{ @intCast(d), nm });
        };
        try testing.expectEqual(reached, (try testgen.assertRuleRan(sink.runs.items, common.rule(1))).examined);
        try testing.expectEqual(@as(u32, @intCast(want.items.len)), sink.out.len());
        for (want.items, 0..) |dv, row| {
            const v = sink.out.get(@intCast(row));
            try testing.expectEqual(w.devices.marker.items[dv[0]], v.shape_a);
            try testing.expectApproxEqAbs(dv[1], @as(f64, @floatFromInt(v.measured.exact())), 1.0);
        }
        try testing.expect(want.items.len > 0);
    }
    // `well`: LVS's nearest well edge per device, the same call.
    var measured: std.ArrayList(lvs.lde.Measured) = .empty;
    defer measured.deinit(gpa);
    try lvs.lde.measureInto(gpa, w.lvsDesign(), w.dk.lvs.lde, &w.dk.layers, &w.strings, &measured);
    var sink: common.Sink = .{};
    defer sink.deinit();
    var t = try w.table(3, 2_000);
    defer erc.rule_set.deinitTable(gpa, &t);
    try lde_limit.checkLdeLimit(sink.record(), w.design(), w.inputs(), &t);
    var flagged: u32 = 0;
    for (measured.items) |m| flagged += @intFromBool(m.single().? < 2_000);
    try testing.expectEqual(flagged, sink.out.len());
    try testing.expectEqual(@as(u64, 4), (try testgen.assertRuleRan(sink.runs.items, common.rule(1))).examined);
}

test "a model no lvs lde row places is refused, never clean" {
    // Oracle: the module's refusal (lde.zig): no `lvs lde` row names
    // "pmos", so nothing says where its OD is; and with nothing measured
    // every row refuses.
    var w: World = undefined;
    try w.init();
    defer w.deinit();
    var t: lde_limit.LdeLimitTable = .{ .head = try common.head(common.rule(1)) };
    defer erc.rule_set.deinitTable(gpa, &t);
    try t.model_start.appendSlice(gpa, &.{ 0, 1 });
    try t.model.append(gpa, try w.strings.intern(gpa, "pmos"));
    try t.measure.append(gpa, .sa);
    try t.min.append(gpa, 100);
    var sink: common.Sink = .{};
    defer sink.deinit();
    try lde_limit.checkLdeLimit(sink.record(), w.design(), w.inputs(), &t);
    try testing.expectEqual(check.report.Outcome.refused, (try common.runOf(sink.runs.items, common.rule(1))).outcome);
    var nmos = try w.table(0, 100);
    defer erc.rule_set.deinitTable(gpa, &nmos);
    var bare: common.Sink = .{};
    defer bare.deinit();
    try lde_limit.checkLdeLimit(bare.record(), w.design(), .{}, &nmos);
    try testing.expectEqual(check.report.Outcome.refused, (try common.runOf(bare.runs.items, common.rule(1))).outcome);
}
