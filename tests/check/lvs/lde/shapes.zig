//! `addLdeParams` (LVS-074, report L18) on the drawings the first port
//! refused: a gate that is no rectangle, a hole in the OD or in the well,
//! and gates in a row whose finger spacing `sd` is read.
//!
//! Oracles: BSIM4's laws evaluated over pixel rows 10 nm tall, each row a
//! slice of the gate read off the rectangles the drawing was made of, never
//! by the module's cuts at vertices (`W/L = Σ wᵢ/lᵢ`, `1/(SA + L/2) =
//! Σ wᵢ/W · 1/(saᵢ + lᵢ/2)`); Silvaco's closed forms written out again apart
//! from `lde.wpe`, over distances read off the drawing; the gaps between
//! gates by hand; and metamorphic laws: a hole drawn as a clockwise ring
//! and the same material drawn as rectangles around it read the same, and
//! every one of four placements (identity, transpose, mirror, quarter turn)
//! reads the same.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const Grid = geom.Grid;
const deck = @import("ingest").deck;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const topology = check.topology;
const LayoutBuilder = @import("testgen").shapes.LayoutBuilder;
const Ids = @import("testgen").shapes.Ids;
const gpa = testing.allocator;

/// One ring on a named layer, `n` vertices, counter-clockwise for material
/// and clockwise for a hole.
const Shape = struct { layer: []const u8, xs: [8]i64 = @splat(0), ys: [8]i64 = @splat(0), n: u8 };

/// One of four placements: identity, the transpose (channel along y), the
/// mirror in y, a quarter turn.
const Place = enum { identity, transpose, mirror, turn };
const all_places = [_]Place{ .identity, .transpose, .mirror, .turn };

/// The names a reference would intern.
const names = [_][]const u8{ "sa", "sb", "sd", "sca", "scb", "scc" };

/// One device's parameters by `names`, null where not written, and its
/// gate's lowest x before placement (which device it is).
const Got = struct { value: [names.len]?f64 = @splat(null), xlo: i64 = 0 };

/// A gate 150 long over the lower 600 of its width and 200 over the upper
/// 400, x from 500, in OD x 0..1150 by y 0..1000.
const stepped = [_]Shape{
    box("diff", .{ 0, 0, 1150, 1000 }),
    ring("gate", &.{ 500, 650, 650, 700, 700, 500 }, &.{ 0, 0, 600, 600, 1000, 1000 }),
    box("poly", .{ 500, -200, 700, 1200 }),
    box("sd", .{ 0, 0, 500, 1000 }),
    box("sd", .{ 650, 0, 1150, 600 }),
    box("sd", .{ 700, 600, 1150, 1000 }),
};

/// A rectangular gate x 500..650 in OD x 0..1150 by y 0..1000.
const plain = [_]Shape{
    box("diff", .{ 0, 0, 1150, 1000 }),
    box("gate", .{ 500, 0, 650, 1000 }),
    box("poly", .{ 500, -200, 650, 1200 }),
    box("sd", .{ 0, 0, 500, 1000 }),
    box("sd", .{ 650, 0, 1150, 1000 }),
};

/// A hole x 900..1000 by y 200..800 in the drain side's OD, as a ring.
const od_hole = [_]Shape{cut("diff", .{ 900, 200, 1000, 800 })};

/// The same OD material drawn as four rectangles around the hole.
const od_around = [_]Shape{
    box("diff", .{ 0, 0, 900, 1000 }),   box("diff", .{ 1000, 0, 1150, 1000 }),
    box("diff", .{ 900, 0, 1000, 200 }), box("diff", .{ 900, 800, 1000, 1000 }),
};

/// A well x -1500..2650 by y -2000..4000.
const well = [_]Shape{box("wellm", .{ -1500, -2000, 2650, 4000 })};

/// A hole in it x 1000..1500 by y -500..1500, across the drain end.
const well_hole = [_]Shape{cut("wellm", .{ 1000, -500, 1500, 1500 })};

/// The same well drawn as four rectangles around the hole.
const well_around = [_]Shape{
    box("wellm", .{ -1500, -2000, 1000, 4000 }), box("wellm", .{ 1500, -2000, 2650, 4000 }),
    box("wellm", .{ 1000, -2000, 1500, -500 }),  box("wellm", .{ 1000, 1500, 1500, 4000 }),
};

/// Three gates on one OD x 0..1950, 200 then 300 apart, and a fourth alone
/// on its own OD x 5000..6150.
const row_of_gates = [_]Shape{
    box("diff", .{ 0, 0, 1950, 1000 }),    box("diff", .{ 5000, 0, 6150, 1000 }),
    box("gate", .{ 500, 0, 650, 1000 }),   box("poly", .{ 500, -200, 650, 1200 }),
    box("gate", .{ 850, 0, 1000, 1000 }),  box("poly", .{ 850, -200, 1000, 1200 }),
    box("gate", .{ 1300, 0, 1450, 1000 }), box("poly", .{ 1300, -200, 1450, 1200 }),
    box("gate", .{ 5500, 0, 5650, 1000 }), box("poly", .{ 5500, -200, 5650, 1200 }),
    box("sd", .{ 0, 0, 500, 1000 }),       box("sd", .{ 650, 0, 850, 1000 }),
    box("sd", .{ 1000, 0, 1300, 1000 }),   box("sd", .{ 1450, 0, 1950, 1000 }),
    box("sd", .{ 5000, 0, 5500, 1000 }),   box("sd", .{ 5650, 0, 6150, 1000 }),
};

// ---- private ----

fn box(layer: []const u8, r: [4]i64) Shape {
    return ring(layer, &.{ r[0], r[2], r[2], r[0] }, &.{ r[1], r[1], r[3], r[3] });
}

/// A clockwise rectangle: a hole in `layer`'s material.
fn cut(layer: []const u8, r: [4]i64) Shape {
    return ring(layer, &.{ r[0], r[0], r[2], r[2] }, &.{ r[1], r[3], r[3], r[1] });
}

fn ring(layer: []const u8, xs: []const i64, ys: []const i64) Shape {
    var s: Shape = .{ .layer = layer, .n = @intCast(xs.len) };
    @memcpy(s.xs[0..xs.len], xs);
    @memcpy(s.ys[0..ys.len], ys);
    return s;
}

fn map(p: Place, x: i64, y: i64) [2]i64 {
    return switch (p) {
        .identity => .{ x, y },
        .transpose => .{ y, x },
        .mirror => .{ -x, y },
        .turn => .{ -y, x },
    };
}

/// Every device's parameters among `names`, `shapes` placed by `place`,
/// under `lvs lde "nmos" od diff max <max>nm`, with a well when `with_well`.
fn ldeOf(shapes: []const Shape, place: Place, max: i64, with_well: bool, out: *std.ArrayList(Got)) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var strings: StrTable = .empty;
    defer strings.deinit(gpa);
    for (names) |n| _ = try strings.intern(gpa, n);
    const text = try std.fmt.allocPrint(a,
        \\grid 1nm
        \\layer diff = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer gate = gds(3, 0)
        \\layer sd = gds(4, 0)
        \\layer wellm = gds(5, 0)
        \\connect conductors [sd, poly]
        \\connect touch_within_layer
        \\device mos gate model "nmos" terminals [poly, sd, sd]
        \\lvs lde "nmos" od diff max {d}nm{s}
        \\
    , .{ max, if (with_well) " well wellm scref 1000nm" else "" });
    const grid = try Grid.init(1000);
    var diag: deck.Diag = .{};
    const dk = try deck.parseDeck(a, gpa, text, grid, &strings, &diag);
    var lb = LayoutBuilder.init(@intCast(dk.layers.len()));
    defer lb.deinit(gpa);
    // A reflection reverses every ring, so each keeps its winding.
    const reflect = place == .transpose or place == .mirror;
    for (shapes) |s| {
        const xs = try a.alloc(i64, s.n);
        const ys = try a.alloc(i64, s.n);
        for (0..s.n) |i| {
            const at = if (reflect) s.n - 1 - i else i;
            const q = map(place, s.xs[i], s.ys[i]);
            xs[at] = q[0];
            ys[at] = q[1];
        }
        _ = try lb.push(gpa, @backingInt(dk.layers.id(&strings, s.layer).?), xs, ys);
    }
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var ids: Ids = .{};
    defer ids.deinit(gpa);
    try lb.finish(gpa, &store, &ids);
    var nets: topology.NetTable = .{};
    defer nets.deinit(gpa);
    try topology.extractNetsInto(gpa, gpa, &store, &dk.connectivity, &nets);
    var devices: topology.DeviceTable = .{};
    defer devices.deinit(gpa);
    try topology.recogniseInto(gpa, gpa, &store, &nets, &dk.devices, &devices);
    const ports: topology.PortTable = .{};
    var g: Graph = .{};
    defer g.deinit(gpa);
    try lvs.fromLayoutInto(gpa, &nets, &devices, &ports, &strings, grid, &g);
    try lvs.addLdeParams(gpa, &g, .{ .store = &store, .nets = &nets, .devices = &devices }, dk.lvs.lde, &dk.layers, &strings, grid);
    out.clearRetainingCapacity();
    for (0..g.deviceCount()) |d| {
        var got: Got = .{};
        for (g.paramsOf(@intCast(d))) |p| for (names, &got.value) |n, *v| {
            if (std.mem.eql(u8, strings.resolve(p.name), n)) v.* = p.value;
        };
        // The gate's lowest x before placement, from its placed box.
        const b = store.polyBbox(devices.marker.items[d]);
        got.xlo = switch (place) {
            .identity => b.xlo,
            .transpose => b.ylo,
            .mirror => -b.xhi,
            .turn => b.ylo,
        };
        try out.append(gpa, got);
    }
}

/// `got`'s one device's values are `want`'s, null for one not written,
/// relative 1e-9.
fn expectValues(got: Got, want: [names.len]?f64) !void {
    for (names, got.value, want) |n, g, w| {
        if (g == null and w == null) continue;
        if (g != null and w != null and @abs(g.? - w.?) <= 1e-9 * @abs(w.?)) continue;
        std.debug.print("{s}: got {?e}, want {?e}\n", .{ n, g, w });
        return error.TestParamDiffers;
    }
}

/// Silvaco's SCA, SCB, SCC from [SC1..SC4], w, l, scref, in metres.
fn silvacoWpe(sc: [4]f64, w: f64, l: f64, scref: f64) [3]f64 {
    const sca = scref * scref / (w * l) * (w * (1.0 / sc[0] - 1.0 / (sc[0] + l)) + l * (1.0 / sc[1] - 1.0 / (sc[1] + w)) + w * (1.0 / sc[2] - 1.0 / (sc[2] + l)) + l * (1.0 / sc[3] - 1.0 / (sc[3] + w)));
    const One = struct {
        fn f(n: f64, s: f64, e: f64, r: f64) f64 {
            return 1.0 / (e * r) * (r / n * s * @exp(-n * s / r) + r * r / (n * n) * @exp(-n * s / r) - r / n * (s + e) * @exp(-n * (s + e) / r) - r * r / (n * n) * @exp(-n * (s + e) / r));
        }
        fn integral(n: f64, c: [4]f64, wd: f64, ln: f64, r: f64) f64 {
            return f(n, c[1], wd, r) + f(n, c[3], wd, r) + f(n, c[0], ln, r) + f(n, c[2], ln, r);
        }
    };
    return .{ sca, One.integral(10.0, sc, w, l, scref), One.integral(20.0, sc, w, l, scref) };
}

/// A gate x `lo`..`hi(y)` over y 0..1000 in OD x 0..`od_hi(y)`, read by
/// pixel rows 10 tall: its slice-sum L, and BSIM4's sa, sb in metres,
/// smaller first.
fn rows(lo: i64, hi: *const fn (i64) i64, od_hi: *const fn (i64) i64) struct { l: f64, sa: f64, sb: f64 } {
    var conductance: f64 = 0.0;
    var inverse = [2]f64{ 0.0, 0.0 };
    var y: i64 = 5;
    while (y < 1000) : (y += 10) {
        const l: f64 = @floatFromInt(hi(y) - lo);
        conductance += 10.0 / l;
        const sides = [2]f64{ @floatFromInt(lo), @floatFromInt(od_hi(y) - hi(y)) };
        for (&inverse, sides) |*inv, d| inv.* += 10.0 / 1000.0 / (d + l / 2.0);
    }
    const length = 1000.0 / conductance;
    const s = [2]f64{ 1.0 / inverse[0] - length / 2.0, 1.0 / inverse[1] - length / 2.0 };
    return .{ .l = length, .sa = @min(s[0], s[1]) * 1e-9, .sb = @max(s[0], s[1]) * 1e-9 };
}

fn concat(parts: []const []const Shape) ![]Shape {
    return std.mem.concat(gpa, Shape, parts);
}

// ---- tests ----

test "a stepped gate reads the slice sum: W/L the sum of each slice's, each slice its own distances" {
    // Oracle: BSIM4's slice sum over 10 nm pixel rows (`rows`): the gate is
    // 150 long over 600 of its width and 200 over 400, so W/L = 600/150 +
    // 400/200 and every row reads its own distance to the OD's ends; and
    // the well's distances read off the drawing: SC1 2000 from the source
    // end at x 500, SC3 the width-weighted median of 2000 (over 600, from
    // x 650) and 1950 (over 400, from x 700), 2000; SC2 2000 and SC4 3000
    // beside it; Silvaco's forms at W 1000 and the slice-sum L. The same in
    // all four placements.
    const r = rows(500, &struct {
        fn f(y: i64) i64 {
            return if (y < 600) 650 else 700;
        }
    }.f, &struct {
        fn f(_: i64) i64 {
            return 1150;
        }
    }.f);
    const w = silvacoWpe(.{ 2000e-9, 2000e-9, 2000e-9, 3000e-9 }, 1000e-9, r.l * 1e-9, 1000e-9);
    const shapes = try concat(&.{ &stepped, &well });
    defer gpa.free(shapes);
    var got: std.ArrayList(Got) = .empty;
    defer got.deinit(gpa);
    for (all_places) |place| {
        try ldeOf(shapes, place, 5000, true, &got);
        try testing.expectEqual(@as(usize, 1), got.items.len);
        try expectValues(got.items[0], .{ r.sa, r.sb, null, w[0], w[1], w[2] });
    }
}

test "a hole in the OD ends the strips it crosses, as the OD drawn around it does" {
    // Oracle: BSIM4's law over pixel rows: rows y 200..800 see the drain
    // side's OD end at the hole, x 900, 250 from the gate; the rest 500;
    // and the law (metamorphic): the OD drawn as four rectangles around
    // the hole reads the same, in all four placements.
    const r = rows(500, &struct {
        fn f(_: i64) i64 {
            return 650;
        }
    }.f, &struct {
        fn f(y: i64) i64 {
            return if (y > 200 and y < 800) 900 else 1150;
        }
    }.f);
    const holed = try concat(&.{ &plain, &od_hole });
    defer gpa.free(holed);
    const around = try concat(&.{ plain[1..], &od_around });
    defer gpa.free(around);
    var got: std.ArrayList(Got) = .empty;
    defer got.deinit(gpa);
    for (all_places) |place| for ([_][]const Shape{ holed, around }) |shapes| {
        try ldeOf(shapes, place, 5000, false, &got);
        try testing.expectEqual(@as(usize, 1), got.items.len);
        try expectValues(got.items[0], .{ r.sa, r.sb, null, null, null, null });
    };
}

test "a hole in the well is the first well edge outward, as the well drawn around it is" {
    // Oracle: Silvaco's forms over distances read off the drawing: the
    // hole's edge at x 1000 is 350 from the drain end at x 650 over the
    // whole width, so SC3 is 350; SC1 2000, SC2 2000, SC4 3000; W 1000,
    // L 150; and the law (metamorphic): the well drawn as four rectangles
    // around the hole reads the same, in all four placements.
    const w = silvacoWpe(.{ 2000e-9, 2000e-9, 350e-9, 3000e-9 }, 1000e-9, 150e-9, 1000e-9);
    const holed = try concat(&.{ &plain, &well, &well_hole });
    defer gpa.free(holed);
    const around = try concat(&.{ &plain, &well_around });
    defer gpa.free(around);
    var got: std.ArrayList(Got) = .empty;
    defer got.deinit(gpa);
    for (all_places) |place| for ([_][]const Shape{ holed, around }) |shapes| {
        try ldeOf(shapes, place, 5000, true, &got);
        try testing.expectEqual(@as(usize, 1), got.items.len);
        try expectValues(got.items[0], .{ 500e-9, 500e-9, null, w[0], w[1], w[2] });
    };
}

test "sd is the gap to the nearest other gate in the same OD, the smaller side's" {
    // Oracle: the gaps by hand: the gates at x 500, 850 and 1300 are 200
    // and 300 apart, so sd is 200, 200 (the smaller of 200 and 300) and
    // 300; the gate alone on its own OD has no neighbour and no sd. sa and
    // sb still run to the OD's ends: 500 and 1300, 850 and 950, 500 and
    // 1300, 500 and 500. The same in all four placements.
    const want = [_]struct { i64, [names.len]?f64 }{
        .{ 500, .{ 500e-9, 1300e-9, 200e-9, null, null, null } },
        .{ 850, .{ 850e-9, 950e-9, 200e-9, null, null, null } },
        .{ 1300, .{ 500e-9, 1300e-9, 300e-9, null, null, null } },
        .{ 5500, .{ 500e-9, 500e-9, null, null, null, null } },
    };
    var got: std.ArrayList(Got) = .empty;
    defer got.deinit(gpa);
    for (all_places) |place| {
        try ldeOf(&row_of_gates, place, 5000, false, &got);
        try testing.expectEqual(want.len, got.items.len);
        for (want) |wv| {
            const g = for (got.items) |g| (if (g.xlo == wv[0]) break g) else return error.TestNoSuchGate;
            try expectValues(g, wv[1]);
        }
    }
}
