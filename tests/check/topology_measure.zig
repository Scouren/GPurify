//! A MOS measured by its edges (`device mos ... measure edges`, catalog
//! LVS-060): `w` the mean of the edge lengths the gate shares with its
//! source and its drain, `l` the gate's area over `w`, `as`, `ad`, `ps`,
//! `pd` the area and whole perimeter of each diffusion region, however it
//! is drawn, shared evenly by the transistors it serves.
//!
//! Oracles: closed forms worked by hand on a straight, an L-shaped and a
//! notched gate; a bitmap of the same device at 10 nm per pixel, exact for
//! these rectilinear shapes on a 10 nm grid (no pixel straddles an edge),
//! counting pixels and pixel edges with no geometry of the code's; and
//! metamorphic laws: the eight grid symmetries, the order shapes are drawn
//! in (source and drain trading places), and a diffusion cut into abutting
//! or overlapping pieces leave every measure unchanged; and the
//! fail-closed rule, a side sharing no edge measuring no w or l, end to
//! end through LVS. Also the memory a run of recognition leaves in an arena,
//! and what it does when memory runs out.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const check = @import("check");
const topology = check.topology;
const lvs = check.lvs;
const DeviceMeasure = topology.device.DeviceMeasure;
const DeviceParam = topology.device.DeviceParam;
const LayoutBuilder = @import("testgen").shapes.LayoutBuilder;
const Ids = @import("testgen").shapes.Ids;
const Counting = @import("testgen").Counting;
const gpa = testing.allocator;

const deck_text =
    \\grid 1nm
    \\layer gate = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer sd = gds(3, 0)
    \\connect conductors [poly, sd]
    \\connect touch_within_layer
    \\device mos gate model "nmos" terminals [poly, sd, sd] measure edges
    \\
;

/// `deck_text` measuring by the gate's box.
const plain = deck_text[0..std.mem.indexOf(u8, deck_text, " measure edges").?] ++ "\n";

/// The layers of `deck_text`, by name.
const Layer = enum { gate, poly, sd };

/// One drawn ring, counter-clockwise.
const Shape = struct { layer: Layer, xs: []const i64, ys: []const i64 };

/// The six measures, each the exact rational `{num, den}` it stands for,
/// null where not measured: w, l, then (area, perimeter) of the source
/// and of the drain.
const Got = struct {
    w: ?[2]i128 = null,
    l: ?[2]i128 = null,
    sides: [2]?[2][2]i128 = .{ null, null },
};

/// Far-apart copies of one transistor and the deck that reads them.
const Row = struct {
    deck: deck.Deck,
    store: GeometryStore = .empty,

    fn init(a: std.mem.Allocator, text: []const u8, shapes: []const Shape, count: usize) !Row {
        var strings: StrTable = .empty;
        var diag: deck.Diag = .{};
        var r: Row = .{ .deck = try deck.parseDeck(a, a, text, try Grid.init(1000), &strings, &diag) };
        var lb = LayoutBuilder.init(@intCast(r.deck.layers.len()));
        for (0..count) |k| for (shapes) |s| {
            const xs = try a.dupe(i64, s.xs);
            for (xs) |*x| x.* += 10_000 * @as(i64, @intCast(k));
            _ = try lb.push(a, @backingInt(r.deck.layers.id(&strings, @tagName(s.layer)).?), xs, s.ys);
        };
        var ids: Ids = .{};
        try lb.finish(a, &r.store, &ids);
        return r;
    }
};

/// A grid symmetry: `x' = a x + b y`, `y' = c x + d y`.
const Sym = [4]i64;

const symmetries = [8]Sym{
    .{ 1, 0, 0, 1 },  .{ 0, -1, 1, 0 }, .{ -1, 0, 0, -1 }, .{ 0, 1, -1, 0 },
    .{ -1, 0, 0, 1 }, .{ 1, 0, 0, -1 }, .{ 0, 1, 1, 0 },   .{ 0, -1, -1, 0 },
};

/// A straight gate, l 150 along x, w 1000, its source 500 to the left
/// and its drain 500 to the right.
const straight = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -500, 0, 0, 1000),
    rect(.sd, 150, 0, 650, 1000),
};

/// An L-shaped gate 150 thick: arms along x and y from the corner at the
/// origin, its source the L outside it, its drain the square inside it.
const bent = [_]Shape{
    .{ .layer = .gate, .xs = &.{ 0, 1000, 1000, 150, 150, 0 }, .ys = &.{ 0, 0, 150, 150, 1000, 1000 } },
    .{ .layer = .poly, .xs = &.{ 0, 1000, 1000, 150, 150, 0 }, .ys = &.{ 0, 0, 150, 150, 1000, 1000 } },
    .{ .layer = .sd, .xs = &.{ -300, 1000, 1000, 0, 0, -300 }, .ys = &.{ -300, -300, 0, 0, 1000, 1000 } },
    rect(.sd, 150, 150, 1000, 1000),
};

/// The straight gate with a notch 50 deep and 200 long cut into its drain
/// side, the drain filling it.
const notched = [_]Shape{
    .{ .layer = .gate, .xs = &.{ 0, 150, 150, 100, 100, 150, 150, 0 }, .ys = &.{ 0, 0, 400, 400, 600, 600, 1000, 1000 } },
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -500, 0, 0, 1000),
    .{ .layer = .sd, .xs = &.{ 150, 650, 650, 150, 150, 100, 100, 150 }, .ys = &.{ 0, 0, 1000, 1000, 600, 600, 400, 400 } },
};

/// A gate 150 thick across a diffusion 1000 wide, stepped 300 up its
/// middle: its source below it, its drain above.
const stepped = [_]Shape{
    .{ .layer = .gate, .xs = &.{ 0, 500, 500, 1000, 1000, 350, 350, 0 }, .ys = &.{ 0, 0, 300, 300, 450, 450, 150, 150 } },
    .{ .layer = .poly, .xs = &.{ 0, 500, 500, 1000, 1000, 350, 350, 0 }, .ys = &.{ 0, 0, 300, 300, 450, 450, 150, 150 } },
    .{ .layer = .sd, .xs = &.{ 0, 1000, 1000, 500, 500, 0 }, .ys = &.{ -400, -400, 300, 300, 0, 0 } },
    .{ .layer = .sd, .xs = &.{ 0, 350, 350, 1000, 1000, 0 }, .ys = &.{ 150, 150, 450, 450, 850, 850 } },
};

/// The straight gate, its source wrapped round its lower end and 100 along
/// it, short of the drain.
const wrapped = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, 0, 150, 1200),
    .{ .layer = .sd, .xs = &.{ -500, 100, 100, 0, 0, -500 }, .ys = &.{ -300, -300, 0, 0, 1000, 1000 } },
    rect(.sd, 150, 0, 650, 1000),
};

/// `wrapped` with its drain drawn first.
const wrapped_last = [_]Shape{ wrapped[0], wrapped[1], wrapped[3], wrapped[2] };

/// The straight gate, its drain a ring round it and its source, against
/// the gate on the drain's side alone.
const enclosed = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -500, 0, 0, 1000),
    rect(.sd, -1500, -800, 1200, 1800),
    hole(.sd, -700, -300, 150, 1300),
};

/// Resistor bodies 1000 along x and 200 across. Both ends inside the
/// body's box, against none of its sides.
const ends_inside = [_]Shape{ rect(.gate, 0, 0, 1000, 200), rect(.sd, 0, 50, 100, 150), rect(.sd, 900, 50, 1000, 150) };

/// One end abutting; the other turning back along 700 of the body's side,
/// drawn first.
const end_along_side = [_]Shape{
    rect(.gate, 0, 0, 1000, 200),
    .{ .layer = .sd, .xs = &.{ 1000, 1300, 1300, 300, 300, 1000 }, .ys = &.{ 0, 0, 600, 600, 200, 200 } },
    rect(.sd, -300, 0, 0, 200),
};

/// One end abutting; the other a frame 50 thick the body passes through,
/// against 100 of each long side and open between.
const end_frame = [_]Shape{
    rect(.gate, 0, 0, 1000, 200),
    rect(.sd, -500, -500, 700, 700),
    hole(.sd, 50, -300, 650, 500),
    rect(.sd, 1000, 0, 1300, 200),
};

/// The straight gate, its source drawn as three abutting rectangles (one
/// of which does not touch the gate) and its drain as two overlapping ones.
const pieced = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -200, 0, 0, 600),
    rect(.sd, -200, 600, 0, 1000),
    rect(.sd, -500, 0, -200, 1000),
    rect(.sd, 150, 0, 650, 700),
    rect(.sd, 150, 300, 650, 1000),
};

/// Two fingers sharing the diffusion between them: gates at x 0 and 650.
const fingers = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.gate, 650, 0, 800, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.poly, 650, -200, 800, 1200),
    rect(.sd, -500, 0, 0, 1000),
    rect(.sd, 150, 0, 650, 1000),
    rect(.sd, 800, 0, 1300, 1000),
};

/// The straight gate abutting its source while its drain overlaps it by
/// 50 instead of abutting it: the drain is bound but shares no edge.
const drain_unshared = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -500, 0, 0, 1000),
    rect(.sd, 100, 0, 650, 1000),
};

/// The mirror case: the source overlaps the gate, the drain abuts it.
const source_unshared = [_]Shape{
    rect(.gate, 0, 0, 150, 1000),
    rect(.poly, 0, -200, 150, 1200),
    rect(.sd, -500, 0, 50, 1000),
    rect(.sd, 150, 0, 650, 1000),
};

/// The drawing, extracted and recognised under `deck_text`.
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

    /// Device `d`'s measures.
    fn got(r: *const Run, d: u32) Got {
        const p = r.devices.paramsOf(@fromBackingInt(d));
        var out: Got = .{};
        var sides: [4]?[2]i128 = @splat(null);
        for (p.names, p.measures) |name, m| switch (name) {
            .width => out.w = rational(m),
            .length => out.l = rational(m),
            .source_area => sides[0] = rational(m),
            .source_perimeter => sides[1] = rational(m),
            .drain_area => sides[2] = rational(m),
            .drain_perimeter => sides[3] = rational(m),
            else => {},
        };
        for (0..2) |k| {
            if (sides[2 * k] != null and sides[2 * k + 1] != null) out.sides[k] = .{ sides[2 * k].?, sides[2 * k + 1].? };
        }
        return out;
    }
};

// ---- private ----

fn rect(layer: Layer, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = &.{ xlo, xhi, xhi, xlo }, .ys = &.{ ylo, ylo, yhi, yhi } };
}

/// A rectangular hole in the polygon of `layer` round it.
fn hole(layer: Layer, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = &.{ xlo, xlo, xhi, xhi }, .ys = &.{ ylo, yhi, yhi, ylo } };
}

/// A measure as the exact rational it stands for.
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

fn sameSide(a: ?[2][2]i128, b: ?[2][2]i128) bool {
    if (a == null or b == null) return a == null and b == null;
    return same(a.?[0], b.?[0]) and same(a.?[1], b.?[1]);
}

/// Whether two devices' measures agree, the source and drain in either
/// order when `either` (a drawing order decides which is which).
fn agree(a: Got, b: Got, either: bool) bool {
    if (!same(a.w, b.w) or !same(a.l, b.l)) return false;
    if (sameSide(a.sides[0], b.sides[0]) and sameSide(a.sides[1], b.sides[1])) return true;
    return either and sameSide(a.sides[0], b.sides[1]) and sameSide(a.sides[1], b.sides[0]);
}

fn expectAgree(want: Got, got: Got, either: bool) !void {
    if (agree(want, got, either)) return;
    std.debug.print("want {any}\ngot  {any}\n", .{ want, got });
    return error.TestMeasuresDiffer;
}

fn identity(n: usize) ![]usize {
    const out = try gpa.alloc(usize, n);
    for (out, 0..) |*o, i| o.* = i;
    return out;
}

/// The one device of `shapes` drawn as given.
fn measured(shapes: []const Shape) !Got {
    const order = try identity(shapes.len);
    defer gpa.free(order);
    var r: Run = undefined;
    try r.of(deck_text, shapes, order, symmetries[0]);
    defer r.deinit();
    try testing.expectEqual(@as(u32, 1), r.devices.len());
    return r.got(0);
}

/// Whether `p` lies inside the ring, by the crossing count (no point
/// tested is ever on an edge: pixel centres sit at odd multiples of 5).
fn inside(s: Shape, px: i64, py: i64) bool {
    var in = false;
    for (0..s.xs.len) |i| {
        const j = (i + 1) % s.xs.len;
        if (s.xs[i] != s.xs[j]) continue; // a horizontal edge crosses no rightward ray
        const lo = @min(s.ys[i], s.ys[j]);
        const hi = @max(s.ys[i], s.ys[j]);
        if (s.xs[i] > px and lo < py and py < hi) in = !in;
    }
    return in;
}

/// The bitmap oracle: each 10 nm pixel classed gate, source, drain or
/// empty by its centre; `w` half the pixel edges between gate and either
/// side, `l` the gate pixels over `w`, each side's pixels and its edges
/// to any other class, times the pixel's size. Asserts one gate and the
/// source shapes drawn as `source` lists them.
fn bitmap(shapes: []const Shape, source: []const usize, drain: []const usize) !Got {
    const pixel = 10;
    var xlo: i64 = std.math.maxInt(i64);
    var ylo: i64 = std.math.maxInt(i64);
    var xhi: i64 = std.math.minInt(i64);
    var yhi: i64 = std.math.minInt(i64);
    for (shapes) |s| for (s.xs, s.ys) |x, y| {
        xlo = @min(xlo, x - pixel);
        ylo = @min(ylo, y - pixel);
        xhi = @max(xhi, x + pixel);
        yhi = @max(yhi, y + pixel);
    };
    const nx: usize = @intCast(@divExact(xhi - xlo, pixel));
    const ny: usize = @intCast(@divExact(yhi - ylo, pixel));
    const class = try gpa.alloc(u8, nx * ny);
    defer gpa.free(class);
    for (0..ny) |j| for (0..nx) |i| {
        const px = xlo + @as(i64, @intCast(i)) * pixel + pixel / 2;
        const py = ylo + @as(i64, @intCast(j)) * pixel + pixel / 2;
        var c: u8 = 0;
        for (shapes) |s| if (s.layer == .gate and inside(s, px, py)) {
            c = 1;
        };
        for (source) |k| if (inside(shapes[k], px, py)) {
            c = 2;
        };
        for (drain) |k| if (inside(shapes[k], px, py)) {
            c = 3;
        };
        class[j * nx + i] = c;
    };
    var count: [4]i128 = @splat(0);
    var border: [4]i128 = @splat(0);
    var shared: [4]i128 = @splat(0);
    for (0..ny) |j| for (0..nx) |i| {
        const c = class[j * nx + i];
        count[c] += 1;
        // Each pixel's right and upper neighbour: every edge once.
        for ([2][2]usize{ .{ i + 1, j }, .{ i, j + 1 } }) |n| {
            if (n[0] >= nx or n[1] >= ny) continue;
            const d = class[n[1] * nx + n[0]];
            if (c == d) continue;
            border[c] += 1;
            border[d] += 1;
            if (c == 1) shared[d] += 1;
            if (d == 1) shared[c] += 1;
        }
    };
    const p2: i128 = pixel * pixel;
    const total = (shared[2] + shared[3]) * pixel;
    return .{
        .w = .{ total, 2 },
        .l = .{ 2 * count[1] * p2, total },
        .sides = .{ .{ .{ count[2] * p2, 1 }, .{ border[2] * pixel, 1 } }, .{ .{ count[3] * p2, 1 }, .{ border[3] * pixel, 1 } } },
    };
}

/// `straight` with its source drawn as six pieces, each touching the next
/// and the gate, with `teeth` teeth on the side away from it.
fn toothed(a: std.mem.Allocator, teeth: usize) ![9]Shape {
    var out: [9]Shape = undefined;
    out[0..3].* = .{ straight[0], straight[1], straight[3] };
    for (out[3..], 0..) |*piece, k| {
        const y = 160 * @as(i64, @intCast(k));
        var xs: std.ArrayList(i64) = .empty;
        var ys: std.ArrayList(i64) = .empty;
        try xs.appendSlice(a, &.{ -500, 0, 0, -500 });
        try ys.appendSlice(a, &.{ y, y, y + 160, y + 160 });
        for (0..teeth) |t| {
            const top = y + 156 - 8 * @as(i64, @intCast(t));
            try xs.appendSlice(a, &.{ -500, -520, -520, -500 });
            try ys.appendSlice(a, &.{ top, top, top - 4, top - 4 });
        }
        piece.* = .{ .layer = .sd, .xs = xs.items, .ys = ys.items };
    }
    return out;
}

/// The bytes of a table's rows, its lists' and its inner tables'.
fn rowBytes(table: anytype) usize {
    var sum: usize = 0;
    inline for (@typeInfo(@TypeOf(table)).@"struct".field_names) |name| {
        const f = @field(table, name);
        if (@typeInfo(@TypeOf(f)) != .@"struct") continue;
        sum += if (@hasField(@TypeOf(f), "items")) f.items.len * @sizeOf(std.meta.Elem(@TypeOf(f.items))) else rowBytes(f);
    }
    return sum;
}

/// Extraction's steps on `r` in the order `gpurify.extractLayout` takes
/// them, working in `scratch` and with an arena on it for the rows.
fn extractIn(scratch: std.mem.Allocator, r: *const Row) !void {
    var arena: std.heap.ArenaAllocator = .init(scratch);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: topology.channel.ChannelDiagnostic = .none;
    try topology.refuseConductingChannels(scratch, &r.store, &r.deck.connectivity, &r.deck.devices, &diag);
    var nets: topology.NetTable = .{};
    try topology.extractNetsInto(scratch, a, &r.store, &r.deck.connectivity, &nets);
    var devices: topology.DeviceTable = .{};
    try topology.recogniseInto(scratch, a, &r.store, &nets, &r.deck.devices, &devices);
}

test "a straight gate: w and l are the drawn rectangle's, each diffusion its own rectangle" {
    // Oracle: closed form by hand. The gate is 150 by 1000 between two
    // 500 by 1000 diffusions: w 1000, l 150, each side 500000 nm² and
    // 2 (500 + 1000) = 3000 nm, the edge along the gate included.
    try expectAgree(.{
        .w = .{ 1000, 1 },
        .l = .{ 150, 1 },
        .sides = .{ .{ .{ 500000, 1 }, .{ 3000, 1 } }, .{ .{ 500000, 1 }, .{ 3000, 1 } } },
    }, try measured(&straight), false);
}

test "an L-shaped gate: w the mean of its outer and inner edges, l its area over w" {
    // Oracle: closed form by hand. The source shares the outer edges,
    // 1000 + 1000; the drain the inner ones, 850 + 850: w = 3700 / 2 =
    // 1850. The gate's area 1000·150 + 850·150 = 277500, so l = 277500 /
    // 1850 = 150, the band's thickness (a box would read 1000 by 1000).
    // Source: 1300·300 + 300·1000 = 690000 nm², ring 1300 + 300 + 1000 +
    // 1000 + 300 + 1300 = 5200; drain 850² = 722500, 4·850 = 3400.
    try expectAgree(.{
        .w = .{ 1850, 1 },
        .l = .{ 150, 1 },
        .sides = .{ .{ .{ 690000, 1 }, .{ 5200, 1 } }, .{ .{ 722500, 1 }, .{ 3400, 1 } } },
    }, try measured(&bent), false);
}

test "a notched gate: l is no whole number of units and stays exact" {
    // Oracle: closed form by hand. The source shares 1000; the drain 400 +
    // 400 along x = 150 and the notch's 50 + 200 + 50: 1100, so w = 2100 /
    // 2 = 1050. The gate's area 150000 − 50·200 = 140000, so l = 140000 /
    // 1050 = 400 / 3. Drain: 500000 + 50·200 = 510000 nm², ring 500 +
    // 1000 + 500 + 400 + 50 + 200 + 50 + 400 = 3100.
    try expectAgree(.{
        .w = .{ 1050, 1 },
        .l = .{ 400, 3 },
        .sides = .{ .{ .{ 500000, 1 }, .{ 3000, 1 } }, .{ .{ 510000, 1 }, .{ 3100, 1 } } },
    }, try measured(&notched), false);
}

test "a diffusion drawn in abutting or overlapping pieces measures as one region" {
    // Oracle: metamorphic, a diffusion cut into pieces changes nothing:
    // `pieced` is `straight` with the source cut in three and the drain in
    // two overlapping halves.
    try expectAgree(try measured(&straight), try measured(&pieced), false);
}

test "two fingers share the diffusion between them evenly" {
    // Oracle: closed form by hand and KLayout's rule (a diffusion's area
    // and perimeter divided by the gates it touches): the middle diffusion
    // is 500 by 1000, 500000 nm² and 3000 nm, half to each finger; the
    // outer ones whole.
    const order = try identity(fingers.len);
    defer gpa.free(order);
    var r: Run = undefined;
    try r.of(deck_text, &fingers, order, symmetries[0]);
    defer r.deinit();
    try testing.expectEqual(@as(u32, 2), r.devices.len());
    for (0..2) |d| {
        const g = r.got(@intCast(d));
        try testing.expect(same(g.w, .{ 1000, 1 }));
        try testing.expect(same(g.l, .{ 150, 1 }));
        var halves: u32 = 0;
        for (g.sides) |side| {
            const s = side orelse return error.TestNotMeasured;
            if (same(s[0], .{ 250000, 1 }) and same(s[1], .{ 1500, 1 })) halves += 1 else {
                try testing.expect(same(s[0], .{ 500000, 1 }));
                try testing.expect(same(s[1], .{ 3000, 1 }));
            }
        }
        try testing.expectEqual(@as(u32, 1), halves);
    }
}

test "a gate that shares no edge with one of its sides gets no w or l, and a card stating them is undeclared" {
    // Oracle: the fail-closed rule (measure/root.zig): w and l need an
    // edge shared with each of two distinct sides, and an overlap shares
    // none (region.sharedLength); then LVS-020: a reference card's w and l
    // that the layout does not measure are each one lvs.undeclared_param.
    // The card is the straight gate's own projection (w 1 um, l 150 nm).
    var card: Run = undefined;
    const order = try identity(4);
    defer gpa.free(order);
    try card.of(deck_text, &straight, order, symmetries[0]);
    defer card.deinit();
    const names = [_][]const u8{ "w", "l" };
    for (names) |n| _ = try card.strings.intern(gpa, n);
    const ports: topology.PortTable = .{};
    var reference: lvs.Graph = .{};
    defer reference.deinit(gpa);
    try lvs.fromLayoutInto(gpa, &card.nets, &card.devices, &ports, &card.strings, try Grid.init(1000), &reference);
    for ([_][]const Shape{ &drain_unshared, &source_unshared }) |shapes| {
        const got = try measured(shapes);
        try testing.expectEqual(@as(?[2]i128, null), got.w);
        try testing.expectEqual(@as(?[2]i128, null), got.l);
        var r: Run = undefined;
        try r.of(deck_text, shapes, order, symmetries[0]);
        defer r.deinit();
        for (names) |n| try testing.expectEqual(card.strings.get(n), try r.strings.intern(gpa, n));
        var layout: lvs.Graph = .{};
        defer layout.deinit(gpa);
        try lvs.fromLayoutInto(gpa, &r.nets, &r.devices, &ports, &r.strings, try Grid.init(1000), &layout);
        var out: lvs.Traced = .{};
        defer out.deinit(gpa);
        try lvs.compare.compareTraced(gpa, &layout, &reference, .{ .max_rounds = 512, .param_tolerance = 1e-6 }, &.{}, &out);
        var want: [2]lvs.Discrepancy = undefined;
        for (names, &want) |n, *d| d.* = .{ .undeclared_param = .{ .side = .reference, .layout_device = 0, .ref_device = 0, .param = card.strings.get(n).? } };
        try testing.expect(out.verdict == .mismatch);
        try testing.expectEqual(@as(usize, 2), out.found.items.len);
        for (want) |d| {
            const hit = for (out.found.items) |f| (if (std.meta.eql(f, d)) break true) else false;
            if (!hit) {
                std.debug.print("want {any}\nfound {any}\n", .{ d, out.found.items });
                return error.TestNotUndeclared;
            }
        }
    }
}

test "every device agrees with its bitmap at 10 nm" {
    // Oracle: reference, the bitmap above (pixel and pixel-edge counts,
    // exact here: every coordinate a multiple of 10 nm).
    try expectAgree(try bitmap(&straight, &.{2}, &.{3}), try measured(&straight), false);
    try expectAgree(try bitmap(&bent, &.{2}, &.{3}), try measured(&bent), false);
    try expectAgree(try bitmap(&notched, &.{2}, &.{3}), try measured(&notched), false);
    try expectAgree(try bitmap(&pieced, &.{ 2, 3, 4 }, &.{ 5, 6 }), try measured(&pieced), false);
}

test "the eight grid symmetries and the drawing order leave every measure unchanged" {
    // Oracle: metamorphic, a rotation or a mirror of the whole drawing,
    // and any order of drawing its shapes, is the same transistor; the
    // order may trade its source and drain.
    var rng = std.Random.DefaultPrng.init(0x4c3132);
    for ([_][]const Shape{ &straight, &bent, &notched, &pieced }) |shapes| {
        const want = try measured(shapes);
        const order = try identity(shapes.len);
        defer gpa.free(order);
        for (symmetries) |sym| {
            rng.random().shuffle(usize, order);
            var r: Run = undefined;
            try r.of(deck_text, shapes, order, sym);
            defer r.deinit();
            try testing.expectEqual(@as(u32, 1), r.devices.len());
            try expectAgree(want, r.got(0), true);
        }
    }
}

test "without measure edges a gate that is no box between its diffusions has no w or l" {
    // Oracle: spec example (catalog LVS-060's box rule): the box of an L,
    // a notched or a stepped gate, or of one whose source wraps its end, is
    // not its channel, so its extents are no w and l; the straight gate's
    // is, a drain closed round it or not. The source and drain, one polygon
    // each, keep area and perimeter.
    const text = try std.mem.replaceOwned(u8, gpa, deck_text, " measure edges", "");
    defer gpa.free(text);
    const cases = [_]struct { []const Shape, bool }{ .{ &straight, true }, .{ &bent, false }, .{ &notched, false }, .{ &stepped, false }, .{ &wrapped, false }, .{ &wrapped_last, false }, .{ &enclosed, true } };
    for (cases) |case| {
        const order = try identity(case[0].len);
        defer gpa.free(order);
        for (symmetries) |sym| {
            var r: Run = undefined;
            try r.of(text, case[0], order, sym);
            defer r.deinit();
            try testing.expectEqual(@as(u32, 1), r.devices.len());
            const g = r.got(0);
            if (case[1]) {
                try testing.expect(same(g.w, .{ 1000, 1 }));
                try testing.expect(same(g.l, .{ 150, 1 }));
            } else {
                try testing.expectEqual(@as(?[2]i128, null), g.w);
                try testing.expectEqual(@as(?[2]i128, null), g.l);
            }
            try testing.expect(g.sides[0] != null and g.sides[1] != null);
        }
    }
}

test "a resistor's length runs between its ends, however they lie against its body" {
    // Oracle: by construction: the body is drawn 1000 from end to end and
    // 200 across, in each of the eight grid symmetries.
    const text = try std.mem.replaceOwned(u8, gpa, deck_text, "device mos gate model \"nmos\" terminals [poly, sd, sd] measure edges", "device resistor gate model \"res\" terminals [sd, sd]");
    defer gpa.free(text);
    for ([_][]const Shape{ &ends_inside, &end_along_side, &end_frame }) |shapes| {
        const order = try identity(shapes.len);
        defer gpa.free(order);
        for (symmetries) |sym| {
            var r: Run = undefined;
            try r.of(text, shapes, order, sym);
            defer r.deinit();
            try testing.expectEqual(@as(u32, 1), r.devices.len());
            const g = r.got(0);
            try testing.expect(same(g.w, .{ 200, 1 }));
            try testing.expect(same(g.l, .{ 1000, 1 }));
        }
    }
}

test "extraction leaves its rows in the arena and nothing it worked in" {
    // Oracle: the rows' own bytes, counted from the tables. An arena grows by
    // chunks half as large again as what it holds, so it may hold twice its
    // rows. Teeth and a measure by the edges change the work, not the rows.
    var drawing: std.heap.ArenaAllocator = .init(gpa);
    defer drawing.deinit();
    const a = drawing.allocator();
    const many = try toothed(a, 18);
    for ([_]struct { []const u8, []const Shape }{ .{ plain, &straight }, .{ deck_text, &straight }, .{ plain, &many } }) |case| {
        const r = try Row.init(a, case[0], case[1], 500);
        var counting: Counting = .{ .child = gpa };
        var held: std.heap.ArenaAllocator = .init(counting.allocator());
        defer held.deinit();
        var nets: topology.NetTable = .{};
        try topology.extractNetsInto(gpa, held.allocator(), &r.store, &r.deck.connectivity, &nets);
        try testing.expect(counting.live <= 2 * rowBytes(nets) + 4096);
        var devices: topology.DeviceTable = .{};
        try topology.recogniseInto(gpa, held.allocator(), &r.store, &nets, &r.deck.devices, &devices);
        try testing.expectEqual(500, devices.len());
        try testing.expect(counting.live <= 2 * (rowBytes(nets) + rowBytes(devices)) + 4096);
    }
}

test "extraction frees everything when memory runs out" {
    // Oracle: std's allocator that fails each request in turn, and the
    // testing allocator's leak check, for the scratch and for the arena.
    var drawing: std.heap.ArenaAllocator = .init(gpa);
    defer drawing.deinit();
    const a = drawing.allocator();
    const r = try Row.init(a, deck_text, &try toothed(a, 1), 2);
    try testing.checkAllAllocationFailures(gpa, extractIn, .{&r});
}
