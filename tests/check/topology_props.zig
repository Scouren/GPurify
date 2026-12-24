//! Device property programs (L11) over recognised devices.
//!
//! Oracles: closed forms worked by hand (a marker with a hole, a source
//! drawn in abutting pieces, a fin layer of abutting and separate shapes);
//! a reference recursive interpreter, in this file, over random expression
//! trees generated here, never the deck compiler's table (the deck text is
//! rendered from the tree; the code under test parses, compiles and runs
//! it in batches); and the metamorphic relation over every shipped deck:
//! each recogniser's fixed measures re-expressed as a program give the
//! same device table, measure for measure, on a layout drawing one device
//! per recogniser.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const check = @import("check");
const topology = check.topology;
const DeviceMeasure = topology.DeviceMeasure;
const paths = @import("paths");
const LayoutBuilder = @import("testgen").shapes.LayoutBuilder;
const Ids = @import("testgen").shapes.Ids;
const gpa = testing.allocator;
const reExpressed = @import("../props_deck.zig").reExpressed;

const geometry_deck =
    \\grid 1nm
    \\layer gate = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer sd = gds(3, 0)
    \\layer fin = gds(4, 0)
    \\connect conductors [poly, sd]
    \\connect touch_within_layer
    \\device mos gate model "nmos" terminals [poly, sd, sd] fins fin properties (ga = area(seed), gp = perimeter(seed), sa = area(source), da = area(drain), dp = perimeter(drain), xa = area(sd), xp = perimeter(sd), e = shared_edge(seed, sd), es = shared_edge(drain, seed), fa = area(fin), fp = perimeter(fin), fc = count(fin), sh = shared(drain), half = area(seed) / 2 / perimeter(drain), pick = if area(seed) > 40000nm2 then 1nm else 2nm)
    \\
;

/// A four-vertex shape on a deck layer, by name.
const Shape = struct { layer: []const u8, xs: [4]i64, ys: [4]i64 };

/// A drawing extracted and recognised under a deck.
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

    fn of(r: *Run, text: []const u8, shapes: []const Shape) !void {
        r.* = .{ .arena = .init(gpa) };
        errdefer r.deinit();
        const a = r.arena.allocator();
        var diag: deck.Diag = .{};
        const dk = deck.parseDeck(a, gpa, text, try Grid.init(1000), &r.strings, &diag) catch |err| {
            for (diag.diagnostics) |d| std.debug.print("{d}:{d}: {s}\n", .{ d.line, d.col, d.message });
            std.debug.print("malformed: {s}\n", .{diag.malformed});
            return err;
        };
        var lb = LayoutBuilder.init(@intCast(dk.layers.len()));
        defer lb.deinit(gpa);
        for (shapes) |s| _ = try lb.push(gpa, @backingInt(dk.layers.id(&r.strings, s.layer).?), &s.xs, &s.ys);
        try lb.finish(gpa, &r.store, &r.ids);
        try topology.extractNetsInto(gpa, gpa, &r.store, &dk.connectivity, &r.nets);
        try topology.recogniseInto(gpa, gpa, &r.store, &r.nets, &dk.devices, &r.devices);
    }

    /// Device `d`'s named measure `name`, as a number in grid units.
    fn named(r: *const Run, d: u32, name: []const u8) ?f64 {
        const n = r.devices.named.of(@fromBackingInt(d));
        for (n.names, n.measures) |k, m| if (std.mem.eql(u8, k, name)) return number(m);
        return null;
    }
};

/// What a generated expression is: its type, its text, and its value by
/// the reference (null where it reads an absent place).
const Kind = enum { len, area, count };
const Val = struct { text: []const u8, v: ?f64 };

/// The leaves of `geometry_deck`'s device, with their hand-worked values.
const leaves = std.EnumArray(Kind, []const struct { []const u8, ?f64 }).init(.{
    .len = &.{ .{ "perimeter(seed)", 1160 }, .{ "perimeter(drain)", 1400 }, .{ "shared_edge(seed, sd)", 800 }, .{ "perimeter(fin)", 1372 }, .{ "7nm", 7 } },
    .area = &.{ .{ "area(seed)", 38400 }, .{ "area(drain)", 120000 }, .{ "area(fin)", 40600 }, .{ "300nm2", 300 } },
    .count = &.{ .{ "count(fin)", 2 }, .{ "shared(drain)", 1 }, .{ "3", 3 } },
});

/// The absent leaves (the source is drawn in pieces), drawn 1 time in 16
/// so most properties are present.
const absent = std.EnumArray(Kind, []const u8).init(.{ .len = "perimeter(source)", .area = "area(source)", .count = "shared(source)" });

/// Random typed expressions over `leaves` and earlier properties, each
/// evaluated as it is built: the reference interpreter.
const Gen = struct {
    rng: std.Random,
    a: Allocator,
    props: std.ArrayList(struct { name: []const u8, kind: Kind, v: ?f64 }) = .empty,

    fn leaf(g: *Gen, kind: Kind) Val {
        // An earlier property of the kind, one time in four.
        if (g.props.items.len > 0 and g.rng.uintLessThan(u8, 4) == 0) {
            const p = g.props.items[g.rng.uintLessThan(usize, g.props.items.len)];
            if (p.kind == kind) return .{ .text = p.name, .v = p.v };
        }
        if (g.rng.uintLessThan(u8, 16) == 0) return .{ .text = absent.get(kind), .v = null };
        const all = leaves.get(kind);
        const l = all[g.rng.uintLessThan(usize, all.len)];
        return .{ .text = l[0], .v = l[1] };
    }

    /// A geometry leaf, never a literal: a divisor no constant folds to 0.
    fn measured(g: *Gen) Val {
        const all = leaves.get(.len)[0..4];
        const l = all[g.rng.uintLessThan(usize, all.len)];
        return .{ .text = l[0], .v = l[1] };
    }

    fn bin(g: *Gen, a: Val, op: []const u8, b: Val, v: fn (f64, f64) f64) !Val {
        return .{ .text = try std.fmt.allocPrint(g.a, "({s} {s} {s})", .{ a.text, op, b.text }), .v = if (a.v != null and b.v != null) v(a.v.?, b.v.?) else null };
    }

    fn call(g: *Gen, name: []const u8, a: Val, b: Val, v: fn (f64, f64) f64) !Val {
        return .{ .text = try std.fmt.allocPrint(g.a, "{s}({s}, {s})", .{ name, a.text, b.text }), .v = if (a.v != null and b.v != null) v(a.v.?, b.v.?) else null };
    }

    fn gen(g: *Gen, kind: Kind, depth: u32) anyerror!Val {
        if (depth >= 4) return g.leaf(kind);
        const d = depth + 1;
        const pick = g.rng.uintLessThan(u8, 12);
        return switch (kind) {
            .len => switch (pick) {
                0, 1 => g.leaf(.len),
                2 => g.bin(try g.gen(.len, d), "+", try g.gen(.len, d), add),
                3 => g.bin(try g.gen(.len, d), "-", try g.gen(.len, d), sub),
                4 => g.call("min", try g.gen(.len, d), try g.gen(.len, d), min),
                5 => g.call("max", try g.gen(.len, d), try g.gen(.len, d), max),
                6 => blk: {
                    const x = try g.gen(.len, d);
                    break :blk .{ .text = try std.fmt.allocPrint(g.a, "abs(-{s})", .{x.text}), .v = if (x.v) |v| @abs(-v) else null };
                },
                7 => g.bin(try g.gen(.count, d), "*", try g.gen(.len, d), mul),
                8 => g.bin(try g.gen(.len, d), "/", try g.gen(.count, d), div),
                9 => g.bin(try g.gen(.area, d), "/", g.measured(), div),
                10 => blk: {
                    const x = try g.gen(.area, d);
                    break :blk .{ .text = try std.fmt.allocPrint(g.a, "sqrt(abs({s}))", .{x.text}), .v = if (x.v) |v| @sqrt(@abs(v)) else null };
                },
                else => g.select(.len, d),
            },
            .area => switch (pick) {
                0, 1 => g.leaf(.area),
                2 => g.bin(try g.gen(.area, d), "+", try g.gen(.area, d), add),
                3 => g.bin(try g.gen(.area, d), "-", try g.gen(.area, d), sub),
                4, 5 => g.bin(try g.gen(.len, d), "*", try g.gen(.len, d), mul),
                6 => g.bin(try g.gen(.count, d), "*", try g.gen(.area, d), mul),
                7 => g.bin(try g.gen(.area, d), "/", try g.gen(.count, d), div),
                8 => g.call("max", try g.gen(.area, d), try g.gen(.area, d), max),
                else => g.select(.area, d),
            },
            .count => switch (pick) {
                0, 1, 2, 3 => g.leaf(.count),
                4, 5 => g.bin(try g.gen(.count, d), "+", try g.gen(.count, d), add),
                6, 7 => g.bin(try g.gen(.count, d), "*", try g.gen(.count, d), mul),
                8 => g.call("min", try g.gen(.count, d), try g.gen(.count, d), min),
                else => g.select(.count, d),
            },
        };
    }

    /// `if <comparison> then a else b`; a condition reading an absent
    /// place makes the whole absent, as any load does.
    fn select(g: *Gen, kind: Kind, d: u32) anyerror!Val {
        const on: Kind = @fromBackingInt(@intCast(g.rng.uintLessThan(u8, 3)));
        const x = try g.gen(on, d);
        const y = try g.gen(on, d);
        const ops = [_][]const u8{ "<", "<=", ">", ">=", "==", "!=" };
        const k = g.rng.uintLessThan(usize, ops.len);
        const negate = g.rng.boolean();
        const a = try g.gen(kind, d);
        const b = try g.gen(kind, d);
        const text = try std.fmt.allocPrint(g.a, "(if {s}{s} {s} {s}{s} then {s} else {s})", .{ if (negate) "not (" else "", x.text, ops[k], y.text, if (negate) ")" else "", a.text, b.text });
        if (x.v == null or y.v == null or a.v == null or b.v == null) return .{ .text = text, .v = null };
        const c = switch (k) {
            0 => x.v.? < y.v.?,
            1 => x.v.? <= y.v.?,
            2 => x.v.? > y.v.?,
            3 => x.v.? >= y.v.?,
            4 => x.v.? == y.v.?,
            else => x.v.? != y.v.?,
        };
        return .{ .text = text, .v = if (c != negate) a.v else b.v };
    }

    fn add(x: f64, y: f64) f64 {
        return x + y;
    }
    fn sub(x: f64, y: f64) f64 {
        return x - y;
    }
    fn mul(x: f64, y: f64) f64 {
        return x * y;
    }
    fn div(x: f64, y: f64) f64 {
        return x / y;
    }
    fn min(x: f64, y: f64) f64 {
        return @min(x, y);
    }
    fn max(x: f64, y: f64) f64 {
        return @max(x, y);
    }
};

// ---- private ----

fn rect(layer: []const u8, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = .{ xlo, xhi, xhi, xlo }, .ys = .{ ylo, ylo, yhi, yhi } };
}

/// Clockwise: a hole in the shape of its layer it lies in.
fn hole(layer: []const u8, xlo: i64, ylo: i64, xhi: i64, yhi: i64) Shape {
    return .{ .layer = layer, .xs = .{ xlo, xlo, xhi, xhi }, .ys = .{ ylo, yhi, yhi, ylo } };
}

/// A measure as the number it stands for, in grid units.
fn number(m: DeviceMeasure) f64 {
    return switch (m) {
        .length => |v| @floatFromInt(v),
        .area => |v| @floatFromInt(v),
        .count => |v| @floatFromInt(v),
        .length_share => |s| @as(f64, @floatFromInt(s.length)) / @as(f64, @floatFromInt(s.ways)),
        .area_share => |s| @as(f64, @floatFromInt(s.area)) / @as(f64, @floatFromInt(s.ways)),
        .length_ratio => |s| @as(f64, @floatFromInt(s.num)) / @as(f64, @floatFromInt(s.den)),
    };
}

/// One device per recogniser of `dk`, each `stride` apart: its marker,
/// and each terminal (a MOS's gate across it, source and drain either
/// side, bulk under all; any other kind's to its left, right, below and
/// above; one on the marker's own layer is the marker), and three fins where
/// it names a fin layer.
fn drawRecognisers(a: Allocator, dk: *const deck.Deck, strings: *const StrTable) ![]const Shape {
    var out: std.ArrayList(Shape) = .empty;
    const rec = &dk.devices;
    const stride = 20000;
    for (rec.kind, 0..) |kind, row| {
        const x: i64 = @as(i64, @intCast(row)) * stride;
        const name = struct {
            fn of(d: *const deck.Deck, s: *const StrTable, l: geom.LayerId) []const u8 {
                return s.resolve(d.layers.name(l));
            }
        }.of;
        try out.append(a, moved(rect(name(dk, strings, rec.marker[row]), 0, 0, 200, 1000), x));
        const terminals = rec.terminal[rec.terminal_start[row]..rec.terminal_start[row + 1]];
        const mos = [_][4]i64{ .{ 0, -200, 200, 1200 }, .{ -500, 0, 0, 1000 }, .{ 200, 0, 700, 1000 }, .{ -700, -400, 900, 1400 } };
        const other = [_][4]i64{ .{ -500, 0, 0, 1000 }, .{ 200, 0, 700, 1000 }, .{ 0, -300, 200, 0 }, .{ 0, 1000, 200, 1300 } };
        for (terminals, 0..) |t, k| {
            if (t == rec.marker[row]) continue; // drawn: a second shape would be a marker too
            const b = if (kind == .mos) mos[k] else other[k];
            try out.append(a, moved(rect(name(dk, strings, t), b[0], b[1], b[2], b[3]), x));
        }
        if (row < rec.fins.len) if (rec.fins[row]) |f| {
            for ([_][2]i64{ .{ 20, 60 }, .{ 60, 100 }, .{ 140, 180 } }) |span| try out.append(a, moved(rect(name(dk, strings, f), span[0], -100, span[1], 1100), x));
        };
    }
    return out.items;
}

fn moved(s: Shape, dx: i64) Shape {
    var out = s;
    for (&out.xs) |*x| x.* += dx;
    return out;
}

// ---- tests ----

test "the geometry functions measure a holed marker, pieced terminals and abutting fins as worked by hand" {
    // Oracle: closed forms. Gate 100 x 400 with a 40 x 40 hole: area
    // 40000 - 1600 = 38400, perimeter 1000 + 160 = 1160. Source two
    // abutting rectangles (no lone polygon: no `sa`); drain 300 x 400:
    // 120000, 1400. sd sharing a point with the gate: the source piece
    // abutting it (100 x 400) and the drain, not the far piece, which
    // touches only the near one: 40000 + 120000 = 160000, perimeters
    // 1000 + 1400 = 2400 (the two do not touch); the gate shares 400 with
    // each. Fins: two abutting 40 x 500
    // (one region 80 x 500: 40000, 1160) and a separate 6 x 100 (600,
    // 212): area 40600, perimeter 1372, two shapes. The drain serves one
    // transistor. 38400 / 2 / 1400 = 13.714.. grid units.
    var r: Run = undefined;
    try r.of(geometry_deck, &.{
        rect("gate", 0, 0, 100, 400),
        hole("gate", 20, 20, 60, 60),
        rect("poly", 0, -100, 100, 500),
        rect("sd", -300, 0, -100, 400),
        rect("sd", -100, 0, 0, 400),
        rect("sd", 100, 0, 400, 400),
        rect("fin", 10, -50, 50, 450),
        rect("fin", 50, -50, 90, 450),
        rect("fin", 92, 100, 98, 200),
    });
    defer r.deinit();
    try testing.expectEqual(@as(u32, 1), r.devices.len());
    const want = [_]struct { []const u8, ?f64 }{
        .{ "ga", 38400 },  .{ "gp", 1160 }, .{ "sa", null }, .{ "da", 120000 }, .{ "dp", 1400 },
        .{ "xa", 160000 }, .{ "xp", 2400 }, .{ "e", 800 },   .{ "es", 400 },    .{ "fa", 40600 },
        .{ "fp", 1372 },   .{ "fc", 2 },    .{ "sh", 1 },    .{ "pick", 2 },
    };
    for (want) |w| {
        const got = r.named(0, w[0]);
        if (w[1] == null and got == null) continue;
        if (got == null or w[1] == null or got.? != w[1].?) {
            std.debug.print("{s}: got {?d}, want {?d}\n", .{ w[0], got, w[1] });
            return error.TestUnexpectedResult;
        }
    }
    // A ratio no power of two divides is kept exact as its division.
    const half = r.named(0, "half").?;
    try testing.expectEqual(@as(f64, 38400.0 / 2.0) / 1400.0, half);
    // `count(fin)` is the recogniser's own `nfin`.
    const p = r.devices.paramsOf(@fromBackingInt(0));
    for (p.names, p.measures) |n, m| if (n == .fins) try testing.expectEqual(@as(f64, 2), number(m));
}

test "random programs give what a recursive interpreter of the same expressions gives" {
    // Oracle: `Gen`, which evaluates each expression tree as it draws it,
    // over the hand-worked leaf values of the geometry test, with absence
    // (a terminal no lone polygon) taking the whole property; the code
    // under test reads only the rendered text. A value no power of two up
    // to 2^31 divides is stored rounded there: the tolerance is that
    // quantum (or 2^-52 relative past 2^22).
    const head = geometry_deck[0..std.mem.indexOf(u8, geometry_deck, "device").?];
    var compared: u32 = 0;
    for (0..60) |seed| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var prng: std.Random.DefaultPrng = .init(seed);
        var g: Gen = .{ .rng = prng.random(), .a = a };
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "{s}device mos gate model \"nmos\" terminals [poly, sd, sd] fins fin properties (", .{head});
        for (0..16) |k| {
            const kind: Kind = @fromBackingInt(@intCast(g.rng.uintLessThan(u8, 3)));
            const e = try g.gen(kind, 0);
            const name = try std.fmt.allocPrint(a, "p{d}", .{k});
            try text.print(a, "{s}{s} = {s}", .{ if (k == 0) "" else ", ", name, e.text });
            // Kept as computed, NaN included: a later property reads it so.
            try g.props.append(a, .{ .name = name, .kind = kind, .v = e.v });
        }
        try text.appendSlice(a, ")\n");
        var r: Run = undefined;
        try r.of(text.items, &.{
            rect("gate", 0, 0, 100, 400),
            hole("gate", 20, 20, 60, 60),
            rect("poly", 0, -100, 100, 500),
            rect("sd", -300, 0, -100, 400),
            rect("sd", -100, 0, 0, 400),
            rect("sd", 100, 0, 400, 400),
            rect("fin", 10, -50, 50, 450),
            rect("fin", 50, -50, 90, 450),
            rect("fin", 92, 100, 98, 200),
        });
        defer r.deinit();
        for (g.props.items) |p| {
            const got = r.named(0, p.name);
            // Stored only where finite, within 2^53, and a count where one is due.
            const want: ?f64 = if (p.v) |v| (if (std.math.isFinite(v) and @abs(v) < 0x1p53 and (p.kind != .count or (v >= 0 and @floor(v) == v and v <= std.math.maxInt(u32)))) v else null) else null;
            const ok = if (want) |want_v| got != null and @abs(got.? - want_v) <= @max(0x1p-32, @abs(want_v) * 0x1p-52) else got == null;
            if (!ok) {
                std.debug.print("seed {d} {s}: got {?d}, want {?d}\n{s}\n", .{ seed, p.name, got, want, text.items });
                return error.TestUnexpectedResult;
            }
            compared += @intFromBool(want != null);
        }
    }
    // Most properties read no absent place: the comparison is not vacuous.
    if (compared <= 300) std.debug.print("{d} of 960 properties compared\n", .{compared});
    try testing.expect(compared > 300);
}

test "every shipped deck's fixed measures, re-expressed as programs, give the same devices" {
    // Oracle: the metamorphic relation of the brief's main oracle: a deck
    // and the same deck with each recogniser's fixed measures written as
    // a program (`fixed_macros`) recognise the same devices with the same
    // measures, name for name and variant for variant, on a drawing of one device
    // per recogniser; none of them refused, so no recogniser is skipped.
    for ([_][]const u8{ "asap7", "gf180mcu", "ihp_sg13g2", "sky130" }) |pdk| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, pdk });
        const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .unlimited);
        const programmed = try reExpressed(a, text);
        try testing.expect(std.mem.indexOf(u8, programmed, "properties fixed_") != null);
        var strings: StrTable = .empty;
        defer strings.deinit(gpa);
        var diag: deck.Diag = .{};
        const dk = try deck.parseDeck(a, gpa, text, try Grid.init(1000), &strings, &diag);
        const shapes = try drawRecognisers(a, &dk, &strings);
        var fixed: Run = undefined;
        try fixed.of(text, shapes);
        defer fixed.deinit();
        var program: Run = undefined;
        try program.of(programmed, shapes);
        defer program.deinit();
        const f = &fixed.devices;
        const p = &program.devices;
        if (f.len() != dk.devices.kind.len or f.refused_marker.items.len != 0) {
            std.debug.print("{s}: {d} devices of {d} recognisers, {d} refused\n", .{ pdk, f.len(), dk.devices.kind.len, f.refused_marker.items.len });
            return error.TestUnexpectedResult;
        }
        try testing.expectEqual(f.len(), p.len());
        try testing.expectEqualSlices(geom.PolyId, f.marker.items, p.marker.items);
        for (0..f.len()) |d| {
            const id: topology.DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
            const fp = f.paramsOf(id);
            const pp = p.paramsOf(id);
            try testing.expectEqualSlices(topology.device.DeviceParam, fp.names, pp.names);
            // The stored form too (a share, a ratio, a whole), not only its number.
            for (fp.measures, pp.measures, fp.names) |x, y, n| if (!std.meta.eql(x, y)) {
                std.debug.print("{s} device {d} {t}: fixed {any}, program {any}\n", .{ pdk, d, n, x, y });
                return error.TestUnexpectedResult;
            };
            try testing.expectEqual(@as(usize, 0), p.named.of(id).names.len);
        }
    }
}
