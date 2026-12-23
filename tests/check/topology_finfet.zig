//! A finned MOS's fin measures (`device mos ... fins <layer>`, catalog
//! LVS-060, report L14): `w` its fins times the row's `fin_pitch`, and
//! under `fin_width` and `measure edges` the BSIM-CMG junction terms
//! `asej`, `adej` (area) and `psej`, `pdej` (perimeter).
//!
//! Oracles: closed forms worked by hand from each drawing's rectangles,
//! FreePDK3's definitions (its IC Validator runset,
//! `dev_func_MY_FET_PROPERTIES`) applied to the fin length read off the
//! drawing as the diffusion's extent away from its gate, never from a
//! perimeter: area NFIN x fin width x LFIN, perimeter NFIN x (2 LFIN + fin
//! width); on a diffusion two gates share, FreePDK3's own rule for it,
//! which halves the longer side and drops its end term; and metamorphic
//! laws: the eight grid symmetries and the drawing order leave every
//! measure unchanged. A side sharing no edge with its gate has no junction.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const topology = @import("check").topology;
const DeviceMeasure = topology.device.DeviceMeasure;
const DeviceParam = topology.device.DeviceParam;
const LayoutBuilder = @import("testgen").shapes.LayoutBuilder;
const Ids = @import("testgen").shapes.Ids;
const gpa = testing.allocator;

const deck_text =
    \\grid 1nm
    \\layer gate = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer sd = gds(3, 0)
    \\layer fin = gds(4, 0)
    \\connect conductors [poly, sd]
    \\connect touch_within_layer
    \\device mos gate model "nfet" terminals [poly, sd, sd] fins fin measure edges fin_width 7nm fin_pitch 27nm
    \\
;

/// The layers of `deck_text`, by name.
const Layer = enum { gate, poly, sd, fin };

/// One drawn ring, counter-clockwise.
const Shape = struct { layer: Layer, xs: []const i64, ys: []const i64 };

/// Every parameter of one device, each the exact value it stands for;
/// null where not measured.
const Got = std.EnumArray(DeviceParam, ?f64);

/// A grid symmetry: `x' = a x + b y`, `y' = c x + d y`.
const Sym = [4]i64;

const symmetries = [8]Sym{
    .{ 1, 0, 0, 1 },  .{ 0, -1, 1, 0 }, .{ -1, 0, 0, -1 }, .{ 0, 1, -1, 0 },
    .{ -1, 0, 0, 1 }, .{ 1, 0, 0, -1 }, .{ 0, 1, 1, 0 },   .{ 0, -1, -1, 0 },
};

/// Three fins 7 wide at a 27 pitch under a gate 20 long and 81 wide; its
/// source runs 60 away from the gate, its drain 80.
const single = [_]Shape{
    rect(.gate, 0, 0, 20, 81),    rect(.poly, 0, -20, 20, 101),
    rect(.sd, -60, 0, 0, 81),     rect(.sd, 20, 0, 100, 81),
    rect(.fin, -60, 10, 100, 17), rect(.fin, -60, 37, 100, 44),
    rect(.fin, -60, 64, 100, 71),
};

/// Two such gates in series sharing a diffusion 80 long between them;
/// each outer diffusion runs 60 away from its gate.
const stack = [_]Shape{
    rect(.gate, 0, 0, 20, 81),    rect(.poly, 0, -20, 20, 101),
    rect(.gate, 100, 0, 120, 81), rect(.poly, 100, -20, 120, 101),
    rect(.sd, -60, 0, 0, 81),     rect(.sd, 20, 0, 100, 81),
    rect(.sd, 120, 0, 180, 81),   rect(.fin, -60, 10, 180, 17),
    rect(.fin, -60, 37, 180, 44), rect(.fin, -60, 64, 180, 71),
};

/// The single gate with its drain overlapping the gate by 10 instead of
/// abutting it: the drain shares no edge with the gate.
const overlapped = [_]Shape{
    single[0], single[1], single[2], rect(.sd, 10, 0, 100, 81), single[4], single[5], single[6],
};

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
        for (p.names, p.measures) |name, m| out.set(name, valueOf(m));
        return out;
    }
};

/// One side as the test reads it: its diffusion's `as` (fixing which
/// drawn diffusion it is), its junction area and perimeter.
const Junction = struct { diffusion: ?f64, area: ?f64, perimeter: ?f64 };

// ---- private ----

fn rect(layer: Layer, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = &.{ xlo, xhi, xhi, xlo }, .ys = &.{ ylo, ylo, yhi, yhi } };
}

fn valueOf(m: DeviceMeasure) f64 {
    const f = struct {
        fn of(x: anytype) f64 {
            return @floatFromInt(x);
        }
    }.of;
    return switch (m) {
        .length => |v| f(v),
        .area => |v| f(v),
        .count => |v| f(v),
        .length_share => |s| f(s.length) / f(s.ways),
        .area_share => |s| f(s.area) / f(s.ways),
        .length_ratio => |q| f(q.num) / f(q.den),
    };
}

fn identity(n: usize) ![]usize {
    const out = try gpa.alloc(usize, n);
    for (out, 0..) |*o, i| o.* = i;
    return out;
}

/// Each device `shapes` draws under `text`, in device order.
fn measured(text: []const u8, shapes: []const Shape, out: []Got) !void {
    const order = try identity(shapes.len);
    defer gpa.free(order);
    var r: Run = undefined;
    try r.of(text, shapes, order, symmetries[0]);
    defer r.deinit();
    try testing.expectEqual(@as(u32, @intCast(out.len)), r.devices.len());
    for (out, 0..) |*o, d| o.* = r.got(@intCast(d));
}

/// A device's two sides, source then drain.
fn sidesOf(g: Got) [2]Junction {
    return .{
        .{ .diffusion = g.get(.source_area), .area = g.get(.source_junction_area), .perimeter = g.get(.source_junction_perimeter) },
        .{ .diffusion = g.get(.drain_area), .area = g.get(.drain_junction_area), .perimeter = g.get(.drain_junction_perimeter) },
    };
}

/// `got`'s sides are `want`'s, in either order (a recogniser binds either
/// diffusion first), each side's junction with its own diffusion.
fn expectSides(want: [2]Junction, got: [2]Junction) !void {
    const fits = struct {
        fn same(a: Junction, b: Junction) bool {
            return std.meta.eql(a, b);
        }
    }.same;
    if (fits(want[0], got[0]) and fits(want[1], got[1])) return;
    if (fits(want[0], got[1]) and fits(want[1], got[0])) return;
    std.debug.print("want {any}\n got {any}\n", .{ want, got });
    return error.TestJunctionsDiffer;
}

/// A side running `lfin` away from its gate, 81 tall, three fins 7 wide,
/// its diffusion of `area` shared `ways` ways, its fins with a free end
/// or not.
fn side(area: f64, ways: f64, lfin: f64, free_end: bool) Junction {
    return .{
        .diffusion = area / ways,
        .area = 3 * 7 * lfin,
        .perimeter = 3 * (2 * lfin + @as(f64, if (free_end) 7 else 0)),
    };
}

// ---- tests ----

test "a finned transistor's w is its fins at the pitch, and each junction its fins' strips" {
    // Oracle: closed form from the drawing: three fins at a 27 pitch make
    // w = 81; l = 20 the gate's length. The source runs 60 from the gate:
    // asej = 3 x 7 x 60 = 1260, psej = 3 x (2 x 60 + 7) = 381; the drain
    // runs 80: adej = 1680, pdej = 3 x 167 = 501 (FreePDK3's definitions on
    // the extent away from the gate). Each junction is paired with its own
    // diffusion, whose `as` or `ad` is its extent times 81.
    var got: [1]Got = undefined;
    try measured(deck_text, &single, &got);
    try testing.expectEqual(@as(?f64, 3), got[0].get(.fins));
    try testing.expectEqual(@as(?f64, 81), got[0].get(.width));
    try testing.expectEqual(@as(?f64, 20), got[0].get(.length));
    try expectSides(.{ side(60 * 81, 1, 60, true), side(80 * 81, 1, 80, true) }, sidesOf(got[0]));
}

test "a diffusion two gates share is halved between them and has no free end" {
    // Oracle: FreePDK3's rule, applied by hand: each transistor's shared
    // side runs 80, longer than its outer side's 60, so FreePDK3 halves it
    // to 40 and drops its end term: area 3 x 7 x 40 = 840, perimeter
    // 2 x 40 x 3 = 240; the outer side is whole: 1260 and 381.
    var got: [2]Got = undefined;
    try measured(deck_text, &stack, &got);
    for (got) |g| {
        try testing.expectEqual(@as(?f64, 3), g.get(.fins));
        try expectSides(.{ side(60 * 81, 1, 60, true), side(80 * 81, 2, 40, false) }, sidesOf(g));
    }
}

test "a row without fin_width measures no junction, and one without fin_pitch no w" {
    // Oracle: the deck grammar (docs/src/reference/deck/devices.md): the
    // junctions need `fin_width`, a finned `w` needs `fin_pitch`; without
    // them the row measures what it did before (nfin, l, as, ad, ps, pd).
    const bare = try std.mem.replaceOwned(u8, gpa, deck_text, " fin_width 7nm fin_pitch 27nm", "");
    defer gpa.free(bare);
    var got: [1]Got = undefined;
    try measured(bare, &single, &got);
    try testing.expectEqual(@as(?f64, 3), got[0].get(.fins));
    try testing.expectEqual(@as(?f64, null), got[0].get(.width));
    try testing.expectEqual(@as(?f64, 20), got[0].get(.length));
    for ([_]DeviceParam{ .source_junction_area, .drain_junction_area, .source_junction_perimeter, .drain_junction_perimeter }) |p| {
        try testing.expectEqual(@as(?f64, null), got[0].get(p));
    }
    try testing.expect(got[0].get(.source_area) != null and got[0].get(.drain_area) != null);
}

test "a side sharing no edge with its gate has no junction" {
    // Oracle: the rule's own limit (measure/finfet.zig): a drain overlapping
    // the gate shares no edge with it, so no fin is known to leave the gate
    // into it; the source, abutting, keeps its 1260 and 381.
    var got: [1]Got = undefined;
    try measured(deck_text, &overlapped, &got);
    const sides = sidesOf(got[0]);
    const measured_sides = @as(u32, @intFromBool(sides[0].area != null)) + @intFromBool(sides[1].area != null);
    try testing.expectEqual(@as(u32, 1), measured_sides);
    const kept = if (sides[0].area != null) sides[0] else sides[1];
    try testing.expectEqual(@as(?f64, 1260), kept.area);
    try testing.expectEqual(@as(?f64, 381), kept.perimeter);
}

test "the eight grid symmetries and the drawing order leave every fin measure unchanged" {
    // Oracle: law (metamorphic): a rotated or mirrored drawing, in any
    // order, is the same transistors; each side is compared with its own
    // diffusion, whichever the recogniser binds first.
    var prng: std.Random.DefaultPrng = .init(14);
    for ([_][]const Shape{ &single, &stack }) |shapes| {
        var base: [2]Got = undefined;
        const n: usize = if (shapes.len == single.len) 1 else 2;
        try measured(deck_text, shapes, base[0..n]);
        const order = try identity(shapes.len);
        defer gpa.free(order);
        for (symmetries) |sym| {
            prng.random().shuffle(usize, order);
            var r: Run = undefined;
            try r.of(deck_text, shapes, order, sym);
            defer r.deinit();
            try testing.expectEqual(@as(u32, @intCast(n)), r.devices.len());
            for (0..n) |d| {
                const g = r.got(@intCast(d));
                // Devices may come in another order: match by their sides.
                const want = for (base[0..n]) |b| {
                    if (std.meta.eql(b.get(.fins), g.get(.fins)) and std.meta.eql(b.get(.width), g.get(.width))) {
                        if (expectSides(sidesOf(b), sidesOf(g))) |_| break b else |_| {}
                    }
                } else return error.TestNoSameDevice;
                try testing.expectEqual(want.get(.length), g.get(.length));
            }
        }
    }
}
