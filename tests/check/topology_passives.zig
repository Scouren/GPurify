//! A resistor, a capacitor, a bipolar and a spiral inductor measured from
//! the drawing (`measure path`, `measure plate`, `measure emitters`,
//! `measure spiral`; catalog LVS-061, LVS-062, LVS-064, LVS-065, report
//! L13).
//!
//! Oracles: closed forms counted by hand on each drawing (a resistor's
//! squares, a straight run of the body one square per width, each bend
//! the deck's corner squares, Hall's 0.559 by default; a plate's sides;
//! emitters, base and collector rectangles' areas and perimeters, the
//! collector over the base as KLayout's extractor takes it; a spiral's
//! turns, diameters, width and spacing as it was drawn, and its
//! inductance by the paper's forms evaluated outside this code); and
//! metamorphic laws: the eight grid symmetries and the drawing order leave
//! every measure unchanged, and an emitter cut into abutting pieces is one
//! emitter. A drawing the rule does not cover (a slanted or holed body,
//! ends that are one region, a plate that is no rectangle) measures no `w`
//! or `l`, its `area` and `perim` kept.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const topology = @import("check").topology;
const lvs = @import("check").lvs;
const DeviceMeasure = topology.device.DeviceMeasure;
const DeviceParam = topology.device.DeviceParam;
const LayoutBuilder = @import("testgen").shapes.LayoutBuilder;
const Ids = @import("testgen").shapes.Ids;
const gpa = testing.allocator;

const deck_text =
    \\grid 1nm
    \\layer body = gds(1, 0)
    \\layer head = gds(2, 0)
    \\layer plate = gds(3, 0)
    \\layer top = gds(4, 0)
    \\layer bot = gds(5, 0)
    \\layer mark = gds(6, 0)
    \\layer base = gds(7, 0)
    \\layer emit = gds(8, 0)
    \\layer coll = gds(9, 0)
    \\layer cont = gds(10, 0)
    \\layer strap = gds(11, 0)
    \\layer coil = gds(12, 0)
    \\connect conductors [head, top, bot, base, emit, coll, strap]
    \\connect touch_within_layer
    \\connect via cont [emit, strap]
    \\device resistor body model "r" terminals [head, head] measure path
    \\device capacitor plate model "c" terminals [top, bot] measure plate
    \\device bjt mark model "npn" terminals [base, emit, coll] measure emitters
    \\device inductor coil model "l" terminals [head, head] inductance 1nH measure spiral
    \\
;

/// The layers of `deck_text`, by name.
const Layer = enum { body, head, plate, top, bot, mark, base, emit, coll, cont, strap, coil };

/// One drawn ring, counter-clockwise.
const Shape = struct { layer: Layer, xs: []const i64, ys: []const i64 };

/// Every parameter of one device, each the exact rational it stands for;
/// null where not measured.
const Got = std.EnumArray(DeviceParam, ?[2]i128);

/// A grid symmetry: `x' = a x + b y`, `y' = c x + d y`.
const Sym = [4]i64;

const symmetries = [8]Sym{
    .{ 1, 0, 0, 1 },  .{ 0, -1, 1, 0 }, .{ -1, 0, 0, -1 }, .{ 0, 1, -1, 0 },
    .{ -1, 0, 0, 1 }, .{ 1, 0, 0, -1 }, .{ 0, 1, 1, 0 },   .{ 0, -1, -1, 0 },
};

/// A straight body 2000 long and 200 wide, its heads abutting both ends.
const straight = [_]Shape{
    rect(.body, 0, 0, 2000, 200),
    rect(.head, -300, 0, 0, 200),
    rect(.head, 2000, 0, 2300, 200),
};

/// A body 200 wide with one bend: 800 along x before the corner square,
/// 800 along y after it.
const bent = [_]Shape{
    .{ .layer = .body, .xs = &.{ 0, 1000, 1000, 800, 800, 0 }, .ys = &.{ 0, 0, 1000, 1000, 200, 200 } },
    rect(.head, -300, 0, 0, 200),
    rect(.head, 800, 1000, 1000, 1300),
};

/// A body 200 wide with two bends: runs of 800, 800 and 1000 between and
/// after its two corner squares (the shape KLayout and Magic were probed
/// on: both read a 3000 path).
const snake = [_]Shape{
    .{ .layer = .body, .xs = &.{ 0, 1000, 1000, 2000, 2000, 800, 800, 0 }, .ys = &.{ 0, 0, 1000, 1000, 1200, 1200, 200, 200 } },
    rect(.head, -300, 0, 0, 200),
    rect(.head, 2000, 1000, 2300, 1200),
};

/// A body 200 wide folded once: two runs of 1000 with 300 between them, both
/// heads at the same side.
const hairpin = [_]Shape{
    .{ .layer = .body, .xs = &.{ 0, 200, 200, 500, 500, 700, 700, 0 }, .ys = &.{ 0, 0, 800, 800, 0, 0, 1000, 1000 } },
    rect(.head, 0, -300, 200, 0),
    rect(.head, 500, -300, 700, 0),
};

/// Folded twice: gaps of 300 and 400, its third run 1200 long.
const switchback = [_]Shape{
    .{ .layer = .body, .xs = &.{ 0, 200, 200, 500, 500, 1300, 1300, 1100, 1100, 700, 700, 0 }, .ys = &.{ 0, 0, 800, 800, 0, 0, 1200, 1200, 200, 200, 1000, 1000 } },
    rect(.head, 0, -300, 200, 0),
    rect(.head, 1100, 1200, 1300, 1500),
};

/// A plate 3000 by 2000 between its two terminal plates.
const plate = [_]Shape{
    rect(.plate, 0, 0, 3000, 2000),
    rect(.top, 0, 0, 3000, 2000),
    rect(.bot, -200, -200, 3200, 2200),
};

/// A slanted body: not Manhattan.
const slanted = [_]Shape{
    .{ .layer = .body, .xs = &.{ 0, 2000, 2200, 200 }, .ys = &.{ 0, 0, 200, 200 } },
    rect(.head, -300, 0, 0, 200),
    rect(.head, 2200, 0, 2500, 200),
};

/// Heads that overlap the body instead of abutting it.
const overlapping = [_]Shape{ rect(.body, 0, 0, 2000, 200), rect(.head, -300, 0, 100, 200), rect(.head, 1900, 0, 2300, 200) };

/// Both heads joined by a strap of head that never touches the body.
const joined = [_]Shape{ straight[0], straight[1], straight[2], rect(.head, -300, 200, -100, 600), rect(.head, -300, 600, 2300, 800), rect(.head, 2100, 200, 2300, 600) };

/// An L-shaped plate.
const l_plate = [_]Shape{
    .{ .layer = .plate, .xs = &.{ 0, 3000, 3000, 1000, 1000, 0 }, .ys = &.{ 0, 0, 1000, 1000, 2000, 2000 } },
    plate[1],
    plate[2],
};

/// The plate with a square hole.
const holed = [_]Shape{
    plate[0],
    .{ .layer = .plate, .xs = &.{ 1000, 1000, 2000, 2000 }, .ys = &.{ 500, 1500, 1500, 500 } },
    plate[1],
    plate[2],
};

/// A lateral bipolar: base 1200 x 2000, the collector beside it
/// overlapping it by 200.
const lateral = [_]Shape{
    rect(.mark, 0, 0, 1200, 2000),
    rect(.base, 0, 0, 1200, 2000),
    rect(.emit, 300, 500, 500, 1500),
    rect(.coll, 1000, 0, 3000, 2000),
};

/// A square spiral of two turns, 2000 wide and 1000 apart in a 20000
/// box, drawn inward counter-clockwise (spiral.zig's test generator, square
/// at d 20000, w 2000, s 1000), a head on each end.
const square_coil = [_]Shape{
    .{
        .layer = .coil,
        .xs = &.{ 1000, 20000, 20000, 0, 0, 17000, 17000, 3000, 3000, 5000, 5000, 15000, 15000, 2000, 2000, 18000, 18000, 1000 },
        .ys = &.{ 0, 0, 20000, 20000, 3000, 3000, 17000, 17000, 7000, 7000, 15000, 15000, 5000, 5000, 18000, 18000, 2000, 2000 },
    },
    rect(.head, 0, 0, 1000, 2000),
    rect(.head, 3000, 5500, 5000, 7000),
};

/// A bipolar whose emitter is one U-shaped region: two arms crossing the
/// marker's top edge, joined by a bridge above it that touches no marker.
const joined_emitter = [_]Shape{
    rect(.mark, 0, 0, 1200, 2000),     rect(.base, 0, 0, 1200, 2000),
    rect(.emit, 300, 500, 500, 2500),  rect(.emit, 700, 500, 900, 2500),
    rect(.emit, 300, 2300, 900, 2500), rect(.coll, -1000, -1000, 2200, 3000),
};

/// A solid coil marker: no spiral.
const plain_coil = [_]Shape{ rect(.coil, 0, 0, 20000, 20000), rect(.head, -1000, 0, 0, 2000), rect(.head, 20000, 0, 21000, 2000) };

/// The drawing, extracted and recognised under a deck.
const Run = struct {
    arena: std.heap.ArenaAllocator,
    strings: StrTable = .empty,
    store: GeometryStore = .empty,
    ids: Ids = .{},
    nets: topology.NetTable = .{},
    devices: topology.DeviceTable = .{},

    fn deinit(r: *Run) void {
        r.strings.deinit(gpa);
        r.store.deinit(gpa);
        r.ids.deinit(gpa);
        r.nets.deinit(gpa);
        r.devices.deinit(gpa);
        r.arena.deinit();
    }

    /// Draws `shapes` in the order `order` gives, each moved by `sym`
    /// (a mirror's rings reversed, so outers stay counter-clockwise).
    fn of(r: *Run, text: []const u8, shapes: []const Shape, order: []const usize, sym: Sym) !void {
        r.* = .{ .arena = .init(gpa) };
        const a = r.arena.allocator();
        var diag: deck.Diag = .{};
        const dk = try deck.parseDeck(a, gpa, text, try Grid.init(1000), &r.strings, &diag);
        var lb = LayoutBuilder.init(@intCast(dk.layers.len()));
        defer lb.deinit(gpa);
        const mirror = sym[0] * sym[3] - sym[1] * sym[2] < 0;
        for (order) |k| {
            const s = shapes[k];
            const xs = try a.alloc(i64, s.xs.len);
            const ys = try a.alloc(i64, s.xs.len);
            for (s.xs, s.ys, 0..) |x, y, i| {
                const at = if (mirror) s.xs.len - 1 - i else i;
                xs[at] = sym[0] * x + sym[1] * y;
                ys[at] = sym[2] * x + sym[3] * y;
            }
            _ = try lb.push(gpa, @backingInt(dk.layers.id(&r.strings, @tagName(s.layer)).?), xs, ys);
        }
        try lb.finish(gpa, &r.store, &r.ids);
        try topology.extractNetsInto(gpa, gpa, &r.store, &dk.connectivity, &r.nets);
        try topology.recogniseInto(gpa, gpa, &r.store, &r.nets, &dk.devices, &r.devices);
    }

    fn got(r: *const Run, d: u32) Got {
        var out: Got = .initFill(null);
        const p = r.devices.paramsOf(@fromBackingInt(d));
        for (p.names, p.measures) |name, m| out.set(name, rational(m));
        return out;
    }
};

// ---- private ----

fn rect(layer: Layer, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = &.{ xlo, xhi, xhi, xlo }, .ys = &.{ ylo, ylo, yhi, yhi } };
}

fn rational(m: DeviceMeasure) [2]i128 {
    return switch (m) {
        .length => |v| .{ v, 1 },
        .area => |v| .{ v, 1 },
        .count => |v| .{ v, 1 },
        .length_share => |s| .{ s.length, s.ways },
        .area_share => |s| .{ s.area, s.ways },
        .length_ratio => |q| .{ q.num, q.den },
    };
}

fn same(a: ?[2]i128, b: ?[2]i128) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?[0] * b.?[1] == b.?[0] * a.?[1];
}

fn identity(n: usize) ![]usize {
    const out = try gpa.alloc(usize, n);
    for (out, 0..) |*o, i| o.* = i;
    return out;
}

/// The one device `shapes` draws under `text`.
fn measured(text: []const u8, shapes: []const Shape) !Got {
    const order = try identity(shapes.len);
    defer gpa.free(order);
    var r: Run = undefined;
    try r.of(text, shapes, order, symmetries[0]);
    defer r.deinit();
    try testing.expectEqual(@as(u32, 1), r.devices.len());
    return r.got(0);
}

/// `want`'s named values equal `got`'s, a null wanting none.
fn expectValues(got: Got, want: []const struct { DeviceParam, ?[2]i128 }) !void {
    for (want) |w| {
        if (same(got.get(w[0]), w[1])) continue;
        std.debug.print("{t}: want {any}, got {any}\n", .{ w[0], w[1], got.get(w[0]) });
        return error.TestMeasuresDiffer;
    }
}

fn expectSame(want: Got, got: Got) !void {
    for (std.enums.values(DeviceParam)) |name| {
        if (same(want.get(name), got.get(name))) continue;
        std.debug.print("{t}: want {any}, got {any}\n", .{ name, want.get(name), got.get(name) });
        return error.TestMeasuresDiffer;
    }
}

/// A bipolar of `n` emitters 200 by 1000, 600 apart, strapped by a via
/// each; its base 600 n + 600 by 2000 under the marker, and a collector
/// enclosing it (KLayout's probe cells).
fn emitters(a: std.mem.Allocator, n: i64, pieced: bool) ![]const Shape {
    var out: std.ArrayList(Shape) = .empty;
    const w = 600 * n + 600;
    for ([_]struct { Layer, [4]i64 }{
        .{ .mark, .{ 0, 0, w, 2000 } },
        .{ .base, .{ 0, 0, w, 2000 } },
        .{ .coll, .{ -1000, -1000, w + 1000, 3000 } },
        .{ .strap, .{ 400, 1250, 600 * n + 500, 1450 } },
    }) |r| try out.append(a, try rectIn(a, r[0], r[1]));
    for (0..@intCast(n)) |k| {
        const x = 500 + 600 * @as(i64, @intCast(k));
        if (pieced) {
            try out.append(a, try rectIn(a, .emit, .{ x, 500, x + 200, 1000 }));
            try out.append(a, try rectIn(a, .emit, .{ x, 1000, x + 200, 1500 }));
        } else try out.append(a, try rectIn(a, .emit, .{ x, 500, x + 200, 1500 }));
        try out.append(a, try rectIn(a, .cont, .{ x + 50, 1300, x + 150, 1400 }));
    }
    return out.items;
}

/// A rectangle `{xlo, ylo, xhi, yhi}` whose rings live in `a`.
fn rectIn(a: std.mem.Allocator, layer: Layer, b: [4]i64) !Shape {
    return .{ .layer = layer, .xs = try a.dupe(i64, &.{ b[0], b[2], b[2], b[0] }), .ys = try a.dupe(i64, &.{ b[1], b[1], b[3], b[3] }) };
}

// ---- tests ----

test "a straight resistor: w its width, l its length" {
    // Oracle: closed form, 10 squares of 200 by 200.
    try expectValues(try measured(deck_text, &straight), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 2000, 1 } } });
}

test "a bent resistor counts its corner as Hall's 0.559 squares" {
    // Oracle: closed form, squares by hand: 4 along x, 4 along y and one
    // corner square at 0.559, so l = 8.559 x 200 = 1711.8.
    try expectValues(try measured(deck_text, &bent), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 17118, 10 } } });
}

test "a two-bend resistor: its squares corner-corrected, or its centre path at corner 1" {
    // Oracle: closed form, squares by hand: runs of 4, 4 and 5 squares and
    // two corners, so 13 + 2 x 0.559 = 14.118 squares, l = 2823.6; with
    // `corner 1` every square counts whole, the 3000 centre path KLayout
    // and Magic report on this shape.
    try expectValues(try measured(deck_text, &snake), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 28236, 10 } } });
    const whole = try std.mem.replaceOwned(u8, gpa, deck_text, "measure path", "measure path corner 1");
    defer gpa.free(whole);
    try expectValues(try measured(whole, &snake), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 3000, 1 } } });
}

test "a resistor the path rule does not cover measures no w or l and keeps its area" {
    // Oracle: the rule's own limits (measure/resistor.zig): a slanted body,
    // heads that overlap the body instead of abutting it, and heads joined
    // into one region give no w or l; the marker's area by hand.
    for ([_][]const Shape{ &slanted, &overlapping, &joined }, [_]i128{ 400_000, 400_000, 400_000 }) |shapes, area| {
        try expectValues(try measured(deck_text, shapes), &.{ .{ .width, null }, .{ .length, null }, .{ .area, .{ area, 1 } } });
    }
}

test "measure folds: the runs, the folds and the gap a serpentine's card states" {
    // Oracle: closed form on the drawn runs: a bar is one run and no fold;
    // the hairpin two of 800 straight, 1000 with the turn's 200, and a gap
    // of 300; the switchback 800, 600 and 1000 straight, 800 in the mean,
    // and the smaller of its gaps. IHP's cells of up to nine folds, against
    // their netlists: tests/foundry/ihp_lvs.zig. What is not runs folded back has none of the four.
    const text = try std.mem.replaceOwned(u8, gpa, deck_text, "measure path", "measure folds");
    defer gpa.free(text);
    try expectValues(try measured(text, &straight), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 2000, 1 } }, .{ .bends, .{ 0, 1 } }, .{ .fold_gap, .{ 0, 1 } } });
    try expectValues(try measured(text, &hairpin), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 1000, 1 } }, .{ .bends, .{ 1, 1 } }, .{ .fold_gap, .{ 300, 1 } } });
    try expectValues(try measured(text, &switchback), &.{ .{ .width, .{ 200, 1 } }, .{ .length, .{ 1000, 1 } }, .{ .bends, .{ 2, 1 } }, .{ .fold_gap, .{ 300, 1 } } });
    for ([_][]const Shape{ &bent, &snake, &slanted, &overlapping, &joined }) |shapes| {
        try expectValues(try measured(text, shapes), &.{ .{ .width, null }, .{ .length, null }, .{ .bends, null }, .{ .fold_gap, null } });
    }
}

test "without measure path a bent resistor still reads its box" {
    // Oracle: the deck's default, unchanged (catalog LVS-061's box rule):
    // the snake's box is 2000 along its first end's axis by 1200.
    const text = try std.mem.replaceOwned(u8, gpa, deck_text, " measure path", "");
    defer gpa.free(text);
    try expectValues(try measured(text, &snake), &.{ .{ .width, .{ 1200, 1 } }, .{ .length, .{ 2000, 1 } } });
}

test "a rectangular plate: w and l its sides, shorter first; any other plate none" {
    // Oracle: closed form, the plate's sides by hand; an L-shaped and a
    // holed plate keep only their area and perimeter, counted by hand.
    try expectValues(try measured(deck_text, &plate), &.{ .{ .width, .{ 2000, 1 } }, .{ .length, .{ 3000, 1 } }, .{ .area, .{ 6_000_000, 1 } } });
    try expectValues(try measured(deck_text, &l_plate), &.{ .{ .width, null }, .{ .length, null }, .{ .area, .{ 4_000_000, 1 } }, .{ .perimeter, .{ 10_000, 1 } } });
    try expectValues(try measured(deck_text, &holed), &.{ .{ .width, null }, .{ .length, null }, .{ .area, .{ 5_000_000, 1 } } });
}

test "a bipolar of 1, 2 and 4 emitters: ne, their summed area and perimeter, its base and collector" {
    // Oracle: closed form, rectangles by hand, the values KLayout's
    // BJT3 extractor gives these cells once `combine_devices` folds the
    // single-emitter devices: each emitter 200 x 1000 (0.2 um2, 2.4 um),
    // the base (600 n + 600) x 2000, the collector over the base the base.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for ([_]i64{ 1, 2, 4 }) |n| {
        const w: i128 = 600 * n + 600;
        const area: i128 = w * 2000;
        const perimeter: i128 = 2 * (w + 2000);
        const want = [_]struct { DeviceParam, ?[2]i128 }{
            .{ .emitters, .{ n, 1 } },
            .{ .emitter_area, .{ 200_000 * @as(i128, n), 1 } },
            .{ .emitter_perimeter, .{ 2400 * @as(i128, n), 1 } },
            .{ .base_area, .{ area, 1 } },
            .{ .base_perimeter, .{ perimeter, 1 } },
            .{ .collector_area, .{ area, 1 } },
            .{ .collector_perimeter, .{ perimeter, 1 } },
        };
        try expectValues(try measured(deck_text, try emitters(arena.allocator(), n, false)), &want);
        // Metamorphic: each emitter in two abutting pieces is one emitter.
        try expectValues(try measured(deck_text, try emitters(arena.allocator(), n, true)), &want);
    }
}

test "an emitter whose two arms under the marker join outside it is one emitter" {
    // Oracle: closed form: the emitter is one region, a U of two 200 x
    // 2000 arms and a 600 x 200 bridge sharing 200 x 200 with each, so ne
    // 1, ae 840000 and pe the U's outline 8800, counted edge by edge.
    try expectValues(try measured(deck_text, &joined_emitter), &.{ .{ .emitters, .{ 1, 1 } }, .{ .emitter_area, .{ 840_000, 1 } }, .{ .emitter_perimeter, .{ 8800, 1 } } });
}

test "a lateral collector counts only where it lies over the base" {
    // Oracle: closed form, KLayout's probe: base 1200 x 2000, collector
    // 2000 x 2000 overlapping it by 200, so ac 200 x 2000, pc 4400.
    try expectValues(try measured(deck_text, &lateral), &.{ .{ .emitters, .{ 1, 1 } }, .{ .collector_area, .{ 400_000, 1 } }, .{ .collector_perimeter, .{ 4400, 1 } } });
}

test "a square spiral: its sides, turns, diameters, width and spacing as drawn" {
    // Oracle: the drawing's own parameters (`square_coil`): 4 sides, 2
    // turns (8 quarters), 20000 across, the inner turn's inner faces
    // 20000 - 2 x 2000 - 2 x 3000 = 10000 apart, w 2000, s 1000.
    try expectValues(try measured(deck_text, &square_coil), &.{
        .{ .sides, .{ 4, 1 } },              .{ .quarter_turns, .{ 8, 1 } },  .{ .outer_diameter, .{ 20000, 1 } },
        .{ .inner_diameter, .{ 10000, 1 } }, .{ .trace_width, .{ 2000, 1 } }, .{ .spacing, .{ 1000, 1 } },
    });
}

test "a spiral's inductance by both of Mohan's forms, beside the deck's value; a plain marker gets none" {
    // Oracle: Mohan et al. 1999, eqs. (1) and (2) with Tables I and II for
    // a square coil of n = 2, d_out = 20 um, d_in = 10 um, evaluated once in
    // Python: 9.2051e-11 H and 9.0997e-11 H; the deck's 1 nH stays `ind`,
    // and `ind_delta` is the current-sheet value less it. A solid marker
    // is no spiral: only `ind`.
    const names = [_][]const u8{ "nturns", "nsides", "dout", "din", "w", "s", "ind", "ind_wheeler", "ind_sheet", "ind_delta" };
    const want = [_]f64{ 2, 4, 20e-6, 10e-6, 2e-6, 1e-6, 1e-9, 9.2051e-11, 9.0997e-11, 9.0997e-11 - 1e-9 };
    for ([_][]const Shape{ &square_coil, &plain_coil }, [_]usize{ names.len, 0 }) |shapes, first_missing| {
        const order = try identity(shapes.len);
        defer gpa.free(order);
        var r: Run = undefined;
        try r.of(deck_text, shapes, order, symmetries[0]);
        defer r.deinit();
        for (names) |n| _ = try r.strings.intern(gpa, n);
        const ports: topology.PortTable = .{};
        var g: lvs.Graph = .{};
        defer g.deinit(gpa);
        try lvs.fromLayoutInto(gpa, &r.nets, &r.devices, &ports, &r.strings, try Grid.init(1000), &g);
        try testing.expectEqual(@as(u32, 1), g.deviceCount());
        for (names, want, 0..) |n, v, k| {
            const got: ?f64 = for (g.paramsOf(0)) |p| (if (std.mem.eql(u8, r.strings.resolve(p.name), n)) break p.value) else null;
            const expected: ?f64 = if (k < first_missing or std.mem.eql(u8, n, "ind")) v else null;
            if (expected == null and got == null) continue;
            if (expected != null and got != null and @abs(got.? - expected.?) <= 1e-4 * @abs(expected.?)) continue;
            std.debug.print("{s}: want {?e}, got {?e}\n", .{ n, expected, got });
            return error.TestInductanceDiffers;
        }
    }
}

test "the eight grid symmetries and the drawing order leave every measure unchanged" {
    // Oracle: metamorphic, a rotation or a mirror of the whole drawing,
    // and any order of drawing its shapes, is the same device.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var rng = std.Random.DefaultPrng.init(0x4c3133);
    const cases = [_][]const Shape{ &straight, &bent, &snake, &plate, try emitters(arena.allocator(), 2, true), &square_coil };
    for (cases) |shapes| {
        const want = try measured(deck_text, shapes);
        const order = try identity(shapes.len);
        defer gpa.free(order);
        for (symmetries) |sym| {
            rng.random().shuffle(usize, order);
            var r: Run = undefined;
            try r.of(deck_text, shapes, order, sym);
            defer r.deinit();
            try testing.expectEqual(@as(u32, 1), r.devices.len());
            try expectSame(want, r.got(0));
        }
    }
}
