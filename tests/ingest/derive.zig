//! Deck-declared derived layers, materialised into the store the reader
//! hands back: every operation through the deck text and the flattener,
//! `with_text`, `in_cells`, a store built in memory, and base layouts
//! written out as GDSII and read back. Ported from crates/ingest/src/layout.rs's
//! in-file tests and tests/derived_layers.rs; the GDS writer's round trip
//! from crates/testgen/src/gds.rs.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const testgen = @import("testgen");
const paths = @import("paths");
const fx = @import("store_fixture.zig");
const fixture = ingest.gds.fixture;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const gpa = testing.allocator;

/// `STRANS` bit 0, from the spec.
const reflect: u16 = 0x8000;

/// A deck declaring `diff_active = diff NOT poly` over two base layers.
const subtraction_deck =
    \\grid 1nm
    \\layer diff = gds(2, 0)
    \\layer poly = gds(3, 0)
    \\layer diff_active = diff not poly
    \\
;

/// A parsed deck, its strings and its arena.
const Deck = struct {
    state: *std.heap.ArenaAllocator,
    strings: geom.StrTable = .empty,
    deck: ingest.deck.Deck,

    fn init(text: []const u8) !Deck {
        const state = try gpa.create(std.heap.ArenaAllocator);
        state.* = .init(gpa);
        var d: Deck = .{ .state = state, .deck = undefined };
        d.deck = try fx.parseDeck(state.allocator(), text, &d.strings);
        return d;
    }

    fn deinit(d: *Deck) void {
        d.strings.deinit(gpa);
        d.state.deinit();
        gpa.destroy(d.state);
    }

    fn id(d: *const Deck, name: []const u8) LayerId {
        return d.deck.layers.id(&d.strings, name).?;
    }

    /// Reads `cells` against this deck into `r`.
    fn read(d: *const Deck, r: *fx.Read, cells: []const fixture.Cell) !void {
        const bytes = try fixture.library(gpa, cells, 1e-9);
        defer gpa.free(bytes);
        try r.run(bytes, &d.deck.layers, .reject);
    }

    /// Writes a base-layer store out as GDSII and reads it back into `r`.
    fn roundTrip(d: *const Deck, r: *fx.Read, store: *const GeometryStore) !void {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        try testgen.gds.writeStore(gpa, store, &d.deck.layers, "TOP", &bytes);
        try r.run(bytes.items, &d.deck.layers, .reject);
    }
};

/// A store of `rects` (`layer, xlo, ylo, xhi, yhi`) over `layer_count` layers.
const Base = struct {
    store: GeometryStore = .empty,

    fn init(layer_count: u32, rects: []const struct { LayerId, i64, i64, i64, i64 }) !Base {
        var lb: testgen.shapes.LayoutBuilder = .init(@intCast(layer_count));
        defer lb.deinit(gpa);
        for (rects) |r| _ = try lb.rect(gpa, @backingInt(r[0]), r[1], r[2], r[3], r[4]);
        var b: Base = .{};
        var ids: testgen.shapes.Ids = .{};
        defer ids.deinit(gpa);
        try lb.finish(gpa, &b.store, &ids);
        return b;
    }

    fn deinit(b: *Base) void {
        b.store.deinit(gpa);
    }
};

const merged_or_drawn_deck =
    \\grid 1nm
    \\layer p = gds(2, 0)
    \\layer q = gds(3, 0)
    \\layer slant = gds(5, 0)
    \\layer p_first = p.interacting(q)
    \\layer q_first = q.interacting(p)
    \\layer both = p and q
    \\layer either = p or q
    \\layer rest = p not q
    \\layer other_rest = q not p
    \\layer all = p or q or slant
    \\layer slant_too = slant or p
    \\layer slant_first = slant not q
    \\layer on_slant = p and slant
    \\layer off_slant = q not slant
    \\layer p_last = p.interacting(q)
    \\layer q_last = q.interacting(p)
    \\
;

/// A deck whose layers are each read by several later ones, at both ends of
/// the forms a pass keeps: as drawn, merged, and of another layer's result.
const shared_deck =
    \\grid 1nm
    \\layer a = gds(2, 0)
    \\layer b = gds(3, 0)
    \\layer c = gds(4, 0)
    \\layer slant = gds(5, 0)
    \\layer crossed = gds(6, 0)
    \\layer ab = a or b
    \\layer a_not_b = a not b
    \\layer a_big = a.sized(7nm)
    \\layer a_on_c = a.interacting(c)
    \\layer ab_and_c = ab and c
    \\layer ab_small = ab.sized(-5nm)
    \\layer ab_holes = ab.holes()
    \\layer ab_boxes = ab.extents()
    \\layer boxes_or_c = ab_boxes or c
    \\layer boxes_in_b = ab_boxes.interacting(b)
    \\layer c_not_boxes = c not ab_boxes
    \\layer cut = a_not_b.inside(ab_boxes)
    \\layer slant_or_a = slant or a
    \\layer slant_on_a = slant.interacting(a)
    \\layer slanted_or_b = slant_or_a or b
    \\layer slanted_on_b = slant_or_a.interacting(b)
    \\layer slanted_small = slant_or_a.sized(-3nm)
    \\layer rims = ab.edges().extended(begin: 0nm, end: 0nm, out: 0nm, in: 4nm)
    \\layer rims_on_c = ab_and_c.edges().interacting(c).extended(begin: 0nm, end: 0nm, out: 0nm, in: 4nm)
    \\layer refused = slant.edges().extended(begin: 0nm, end: 0nm, out: 9nm, in: 0nm)
    \\layer refused_or_a = refused or a
    \\layer refused_and_b = refused and b
    \\layer a_not_refused = a not refused
    \\layer refused_on_a = refused.interacting(a)
    \\layer a_on_refused = a.interacting(refused)
    \\layer crossed_or_a = crossed or a
    \\layer crossed_and_b = crossed and b
    \\layer a_not_crossed = a not crossed
    \\layer crossed_on_a = crossed.interacting(a)
    \\layer a_on_crossed = a.interacting(crossed)
    \\layer sides = ab.edges()
    \\layer long = sides.with_length(>= 25nm)
    \\layer short = sides not long
    \\layer long_flat = long.horizontal()
    \\layer some = long_flat or short
    \\layer some_on_c = some.interacting(c)
    \\layer some_in_b = sides.inside_part(b)
    \\layer bands = some_on_c.extended(begin: 0nm, end: 0nm, out: 0nm, in: 4nm)
    \\layer refused_sides = refused.edges()
    \\layer refused_long = refused_sides.with_length(>= 25nm)
    \\
;

// ---- private ----

fn lid(i: u16) LayerId {
    return @fromBackingInt(i);
}

/// Twice-area sum over a layer's rows, halved: the layer's area, holes
/// (clockwise rows) subtracted.
fn area(store: *const GeometryStore, layer: LayerId) i128 {
    var twice: i128 = 0;
    const rows = store.polysOnLayer(layer);
    for (rows.start..rows.end) |row| {
        const v = store.polyVerts(@fromBackingInt(@intCast(row)));
        twice += geom.ops.area2(v.xs, v.ys);
    }
    return @divExact(twice, 2);
}

/// Every row's box on one layer as `xlo ylo xhi yhi`, ascending by row (or
/// sorted), in `a`.
fn boxes(a: std.mem.Allocator, store: *const GeometryStore, layer: LayerId, sorted: bool) ![]const [4]i64 {
    const rows = store.polysOnLayer(layer);
    const out = try a.alloc([4]i64, rows.len());
    for (out, rows.start..) |*o, row| {
        const b = store.polyBbox(@fromBackingInt(@intCast(row)));
        o.* = .{ b.xlo, b.ylo, b.xhi, b.yhi };
    }
    if (sorted) std.mem.sortUnstable([4]i64, out, {}, struct {
        fn less(_: void, p: [4]i64, q: [4]i64) bool {
            return std.mem.lessThan(i64, &p, &q);
        }
    }.less);
    return out;
}

fn expectBoxes(want: []const [4]i64, got: []const [4]i64) !void {
    try testing.expectEqualSlices([4]i64, want, got);
}

fn square(comptime half: i32) fixture.Boundary {
    return .{ .layer = 1, .datatype = 0, .xs = &.{ -half, half, half, -half }, .ys = &.{ -half, -half, half, half } };
}

/// Every derived layer of `d` made by one pass over `stores[0]` is, ring for
/// ring, the layer made alone over `stores[1]`, which holds the same shapes.
fn expectAsAlone(d: *Deck, stores: *[2]GeometryStore) !void {
    const layers = &d.deck.layers;
    try ingest.layout.deriveLayersInto(gpa, &stores[0], layers, &.{}, &d.strings, &.{});
    for (layers.derived_start..layers.len()) |i| {
        const id = lid(@intCast(i));
        try ingest.layout.deriveLayerInto(gpa, &stores[1], layers, id);
        errdefer std.debug.print("layer {s}\n", .{d.strings.resolve(layers.name(id))});
        try testing.expect(!stores[1].isUncomputed(id));
        const rows = stores[1].polysOnLayer(id);
        try testing.expectEqual(rows, stores[0].polysOnLayer(id));
        for (rows.start..rows.end) |row| {
            const want = stores[1].polyVerts(@fromBackingInt(@intCast(row)));
            const got = stores[0].polyVerts(@fromBackingInt(@intCast(row)));
            try testing.expectEqualSlices(i64, want.xs, got.xs);
            try testing.expectEqualSlices(i64, want.ys, got.ys);
        }
    }
}

/// The seeded shapes of the test of booleans beside slanted edges.
fn slantedInto(d: *Deck, seed: u64, store: *GeometryStore) !void {
    var rng: testgen.Rng = .init(seed);
    var builder: geom.GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    for ([_][]const u8{ "p", "q" }, [_]i64{ 0, 100 }) |name, up| {
        for ([_][4]i64{ .{ 400, 0, 440, 10 }, .{ 440, 0, 480, 10 }, .{ 400, 10, 410, 50 }, .{ 470, 10, 480, 50 }, .{ 400, 50, 480, 60 } }) |b| {
            _ = try builder.push(gpa, d.id(name), &.{ b[0], b[2], b[2], b[0] }, &.{ up + b[1], up + b[1], up + b[3], up + b[3] });
        }
        for (0..8) |_| {
            const x: i64 = @intCast(10 * rng.below(20));
            const y: i64 = @intCast(10 * rng.below(14));
            const w: i64 = @intCast(10 * (1 + rng.below(6)));
            const h: i64 = @intCast(10 * (1 + rng.below(6)));
            _ = try builder.push(gpa, d.id(name), &.{ x, x + w, x + w, x }, &.{ y, y, y + h, y + h });
        }
    }
    for (0..8) |_| {
        const x: i64 = @intCast(5 * rng.below(40));
        const y: i64 = @intCast(5 * rng.below(28));
        const w: i64 = @intCast(10 * (1 + rng.below(4)));
        const h: i64 = @intCast(20 + 5 * rng.below(5));
        const by: i64 = @intCast(7 + 3 * rng.below(4));
        _ = try builder.push(gpa, d.id("slant"), &.{ x, x + w, x + w + by, x + by }, &.{ y, y, y + h, y + h });
    }
    for (0..8) |_| {
        const x: i64 = @intCast(10 * rng.below(20));
        const y: i64 = @intCast(10 * rng.below(14));
        const w: i64 = @intCast(10 * (3 + rng.below(6)));
        const h: i64 = @intCast(10 * (1 + rng.below(5)));
        const cut: i64 = @intCast(10 + rng.below(10));
        _ = try builder.push(gpa, d.id("pieces"), &.{ x, x + cut + 7, x + cut, x }, &.{ y, y, y + h, y + h });
        _ = try builder.push(gpa, d.id("pieces"), &.{ x + cut, x + w, x + w, x + cut - 3 }, &.{ y, y, y + h, y + h });
    }
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try builder.finish(gpa, @intCast(d.deck.layers.len()), store, &perm);
}

test "every derived operation reads through the deck into the store" {
    // Oracle: hand-derived. `met1` is an L: a 4 um arm [0,4]x[0,10] and a 2 um
    // arm [0,10]x[0,2] (um); `met2` holds s1 inside the L, s2 touching its 4 um
    // arm from outside, s3 far away, and s4 straddling the 2 um arm's end. Each
    // derived layer's areas and lengths are worked out from those coordinates
    // under the operation's definition in docs/src/reference/deck/layers.md
    // (Operations on polygon layers).
    var d: Deck = try .init(
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer met2 = gds(69, 20)
        \\layer huge = met1.sized(-1um).sized(1um)
        \\layer near = met2.interacting(met1)
        \\layer apart = met2.not_interacting(met1)
        \\layer inner = met2.inside(met1)
        \\layer out = met2.outside(met1)
        \\layer big = met2.with_area(>= 4um2)
        \\layer small = met2.with_area(< 4um2)
        \\layer narrow = met1.with_width(< 3um)
        \\layer box = met1.extents()
        \\layer gaps = met1.holes()
        \\layer e = met1.edges()
        \\layer e_in = e.inside_part(met2)
        \\layer long = e.with_length(>= 10um)
        \\rule huge.w width(huge) >= 1um
        \\
    );
    defer d.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.read(&r, &.{.{ .name = "TOP", .boundaries = &.{
        .{ .layer = 68, .datatype = 20, .xs = &.{ 0, 10000, 10000, 4000, 4000, 0 }, .ys = &.{ 0, 0, 2000, 2000, 10000, 10000 } },
        .{ .layer = 69, .datatype = 20, .xs = &.{ 1000, 3000, 3000, 1000 }, .ys = &.{ 5000, 5000, 7000, 7000 } },
        .{ .layer = 69, .datatype = 20, .xs = &.{ 4000, 6000, 6000, 4000 }, .ys = &.{ 3000, 3000, 5000, 5000 } },
        .{ .layer = 69, .datatype = 20, .xs = &.{ 20000, 21000, 21000, 20000 }, .ys = &.{ 0, 0, 1000, 1000 } },
        .{ .layer = 69, .datatype = 20, .xs = &.{ 8000, 12000, 12000, 8000 }, .ys = &.{ -1000, -1000, 1000, 1000 } },
    } }});
    const s = &r.store;
    const um2: i128 = 1_000_000;
    const count = struct {
        fn of(st: *const GeometryStore, l: LayerId) u32 {
            return st.polysOnLayer(l).len();
        }
    }.of;
    try testing.expectEqual(40 * um2, area(s, d.id("huge")));
    try testing.expectEqual(3, count(s, d.id("near")));
    try testing.expectEqual(16 * um2, area(s, d.id("near")));
    try testing.expectEqual(1, count(s, d.id("apart")));
    try testing.expectEqual(um2, area(s, d.id("apart")));
    try testing.expectEqual(1, count(s, d.id("inner")));
    try testing.expectEqual(4 * um2, area(s, d.id("inner")));
    try testing.expectEqual(2, count(s, d.id("out")));
    try testing.expectEqual(5 * um2, area(s, d.id("out")));
    try testing.expectEqual(3, count(s, d.id("big")));
    try testing.expectEqual(1, count(s, d.id("small")));
    try testing.expectEqual(52 * um2, area(s, d.id("narrow")));
    try testing.expectEqual(100 * um2, area(s, d.id("box")));
    try testing.expectEqual(0, count(s, d.id("gaps")));

    const length = struct {
        fn of(st: *const GeometryStore, l: LayerId) i64 {
            var total: i64 = 0;
            for (st.edgesOnLayer(l)) |e| total += @intCast(@abs(e.b.x - e.a.x) + @abs(e.b.y - e.a.y));
            return total;
        }
    }.of;
    try testing.expect(d.deck.layers.isEdges(d.id("e")) and d.deck.layers.isEdges(d.id("long")));
    try testing.expect(!d.deck.layers.isEdges(d.id("huge")));
    try testing.expectEqual(6, s.edgesOnLayer(d.id("e")).len);
    try testing.expectEqual(40_000, length(s, d.id("e")));
    try testing.expectEqual(2000 + 1000, length(s, d.id("e_in")));
    try testing.expectEqual(2, s.edgesOnLayer(d.id("long")).len);
    try testing.expectEqual(0, count(s, d.id("e")));
    const rule = d.deck.rules.spec[0];
    try testing.expectEqualSlices(LayerId, &.{d.id("huge")}, d.deck.rules.layersOf(rule));
}

test "with_text keeps the shapes holding a matching text" {
    // Oracle: construct-from-answer, under `with_text` as
    // docs/src/reference/deck/layers.md (Operations on polygon layers) defines
    // it (`*` any run, `?` one character, a text on the edge counts, `T` a
    // drawn layer): the squares at 0 and 200 hold a match, the others do not;
    // an L's notch is inside its box but off the shape, and a matching string
    // on another text layer is not read.
    var d: Deck = try .init(
        \\grid 5nm
        \\layer activ = gds(1, 0)
        \\layer text = gds(63, 0)
        \\layer other = gds(63, 25)
        \\layer npn = activ.with_text(text, "npn13G2*")
        \\layer rest = activ.without_text(text, "npn13G2*")
        \\
    );
    defer d.deinit();
    const sq = struct {
        fn at(comptime x: i32) fixture.Boundary {
            return .{ .layer = 1, .datatype = 0, .xs = &.{ x, x + 100, x + 100, x }, .ys = &.{ 0, 0, 100, 100 } };
        }
    };
    const l_shape: fixture.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 600, 900, 900, 700, 700, 600 }, .ys = &.{ 0, 0, 100, 100, 400, 400 } };
    var r: fx.Read = .{};
    defer r.deinit();
    try d.read(&r, &.{.{ .name = "TOP", .boundaries = &.{ sq.at(0), sq.at(200), sq.at(400), l_shape, sq.at(1_000) }, .texts = &.{
        .{ .layer = 63, .texttype = 0, .x = 50, .y = 50, .string = "npn13G2" },
        .{ .layer = 63, .texttype = 0, .x = 300, .y = 50, .string = "npn13G2L" },
        .{ .layer = 63, .texttype = 0, .x = 450, .y = 50, .string = "pnpMPA" },
        .{ .layer = 63, .texttype = 0, .x = 800, .y = 300, .string = "npn13G2" },
        .{ .layer = 63, .texttype = 25, .x = 1_050, .y = 50, .string = "npn13G2" },
    } }});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try expectBoxes(&.{ .{ 0, 0, 100, 100 }, .{ 200, 0, 300, 100 } }, try boxes(a, &r.store, d.id("npn"), false));
    try expectBoxes(&.{ .{ 400, 0, 500, 100 }, .{ 600, 0, 900, 400 }, .{ 1_000, 0, 1_100, 100 } }, try boxes(a, &r.store, d.id("rest"), false));
}

test "in_cells keeps the shapes under a matching cell in every orientation" {
    // Oracle: construct-from-answer under `in_cells`'s definition: the
    // `INNER` under a `PAD_A` is in `PAD_*`, the one `TOP` places is not;
    // `TOP` matching makes every shape in; the glob is case-sensitive, so
    // `pad_*` holds nothing. `PAD_A` is placed in all eight orientations and
    // once magnified (the per-element path rather than the per-placement
    // one); every square is centred on its cell's origin.
    var d: Deck = try .init(
        \\grid 1nm
        \\layer m = gds(1, 0)
        \\layer pad = m.in_cells("PAD_*")
        \\layer rest = m.not_in_cells("PAD_*")
        \\layer every = m.in_cells("core", "T?P")
        \\layer nothing = m.in_cells("pad_*")
        \\
    );
    defer d.deinit();
    var refs: [11]fixture.Ref = undefined;
    for (0..8) |i| refs[i] = .{ .cell = "PAD_A", .strans = if (i < 4) 0 else reflect, .angle = @floatFromInt((i % 4) * 90), .x = @intCast(1_000 * (i + 1)) };
    refs[8] = .{ .cell = "PAD_A", .x = 9_000, .mag = 2 };
    refs[9] = .{ .cell = "core", .y = 3_000 };
    refs[10] = .{ .cell = "INNER", .y = 6_000 };
    const top_square: fixture.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 4_990, 5_010, 5_010, 4_990 }, .ys = &.{ 4_990, 4_990, 5_010, 5_010 } };
    var r: fx.Read = .{};
    defer r.deinit();
    try d.read(&r, &.{
        .{ .name = "TOP", .boundaries = &.{top_square}, .refs = &refs },
        .{ .name = "PAD_A", .boundaries = &.{square(50)}, .refs = &.{.{ .cell = "INNER" }} },
        .{ .name = "core", .boundaries = &.{square(30)} },
        .{ .name = "INNER", .boundaries = &.{square(20)} },
    });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const at = struct {
        fn box(x: i64, y: i64, half: i64) [4]i64 {
            return .{ x - half, y - half, x + half, y + half };
        }
    }.box;
    var pad: std.ArrayList([4]i64) = .empty;
    for (1..9) |i| try pad.appendSlice(a, &.{ at(@intCast(1_000 * i), 0, 50), at(@intCast(1_000 * i), 0, 20) });
    try pad.appendSlice(a, &.{ at(9_000, 0, 100), at(9_000, 0, 40) });
    const rest = [_][4]i64{ at(5_000, 5_000, 10), at(0, 3_000, 30), at(0, 6_000, 20) };
    var all: std.ArrayList([4]i64) = .empty;
    try all.appendSlice(a, pad.items);
    try all.appendSlice(a, &rest);
    const lessBox = struct {
        fn less(_: void, p: [4]i64, q: [4]i64) bool {
            return std.mem.lessThan(i64, &p, &q);
        }
    }.less;
    std.mem.sortUnstable([4]i64, pad.items, {}, lessBox);
    var rest_sorted = rest;
    std.mem.sortUnstable([4]i64, &rest_sorted, {}, lessBox);
    std.mem.sortUnstable([4]i64, all.items, {}, lessBox);
    try expectBoxes(pad.items, try boxes(a, &r.store, d.id("pad"), true));
    try expectBoxes(&rest_sorted, try boxes(a, &r.store, d.id("rest"), true));
    try expectBoxes(all.items, try boxes(a, &r.store, d.id("every"), true));
    try expectBoxes(&.{}, try boxes(a, &r.store, d.id("nothing"), true));
}

test "a store built in memory is in no cell" {
    // Oracle: `DerivedOp.in_cells`'s doc and `deriveLayersInto`'s, which
    // state this case: a row past the tags is in no cell, so `in_cells`
    // selects nothing and `not_in_cells` the whole layer.
    var d: Deck = try .init("grid 1nm\nlayer m = gds(1, 0)\nlayer sel = m.in_cells(\"*\")\nlayer unsel = m.not_in_cells(\"*\")\n");
    defer d.deinit();
    var base: Base = try .init(d.deck.layers.len(), &.{.{ lid(0), 0, 0, 100, 100 }});
    defer base.deinit();
    const nothing: ingest.Provenance = .{};
    try ingest.layout.deriveLayersInto(gpa, &base.store, &d.deck.layers, &nothing, &d.strings, &.{});
    try testing.expectEqual(0, base.store.polysOnLayer(d.id("sel")).len());
    try testing.expectEqual(1, base.store.polysOnLayer(d.id("unsel")).len());
}

test "a deck-declared subtraction lands in the store as real polygons" {
    // Oracle: construct-from-answer. One diffusion rectangle crossed by one
    // gate is two source/drain regions: `(0,0)-(500,200)` minus
    // `(200,-50)-(250,750)` is `(0,0)-(200,200)` and `(250,0)-(500,200)`.
    var d: Deck = try .init(subtraction_deck);
    defer d.deinit();
    try testing.expectEqual(3, d.deck.layers.len());
    try testing.expect(d.deck.layers.isDerived(lid(2)));
    try testing.expect(!d.deck.layers.isDerived(lid(0)) and !d.deck.layers.isDerived(lid(1)));
    var base: Base = try .init(3, &.{ .{ lid(0), 0, 0, 500, 200 }, .{ lid(1), 200, -50, 250, 750 } });
    defer base.deinit();
    try testing.expectEqual(0, base.store.polysOnLayer(lid(2)).len());
    var r: fx.Read = .{};
    defer r.deinit();
    try d.roundTrip(&r, &base.store);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    try expectBoxes(&.{.{ 0, 0, 500, 200 }}, try boxes(a, &r.store, lid(0), false));
    try expectBoxes(&.{.{ 200, -50, 250, 750 }}, try boxes(a, &r.store, lid(1), false));
    try expectBoxes(&.{ .{ 0, 0, 200, 200 }, .{ 250, 0, 500, 200 } }, try boxes(a, &r.store, lid(2), false));
}

test "a derived layer may be built on an earlier derived layer" {
    // Oracle: construct-from-answer. Base layers ascending by name: diff 0,
    // poly 1, window 2; derived after them: diff_active 3, sd_in_window 4,
    // which reads diff_active, not the base layer it was built from.
    var d: Deck = try .init(
        \\grid 1nm
        \\layer diff = gds(2, 0)
        \\layer poly = gds(3, 0)
        \\layer window = gds(4, 0)
        \\layer diff_active = diff not poly
        \\layer sd_in_window = diff_active and window
        \\
    );
    defer d.deinit();
    var base: Base = try .init(d.deck.layers.len(), &.{ .{ lid(0), 0, 0, 500, 200 }, .{ lid(1), 200, -50, 250, 750 }, .{ lid(2), 100, 0, 400, 200 } });
    defer base.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.roundTrip(&r, &base.store);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try expectBoxes(&.{ .{ 0, 0, 200, 200 }, .{ 250, 0, 500, 200 } }, try boxes(arena.allocator(), &r.store, lid(3), false));
    try expectBoxes(&.{ .{ 100, 0, 200, 200 }, .{ 250, 0, 400, 200 } }, try boxes(arena.allocator(), &r.store, lid(4), false));
}

test "a shrink reads the shapes that meet as one" {
    // Oracle: hand-derived. Two drawn boxes side by side are one 40 x 10, and
    // the boxes round an L and a square beside its open side, 40 x 40 and
    // 10 x 10, meet over 20..30: shrunk by 2 the first is 36 x 6, the second
    // keeps a neck 6 high through the line where they meet. A 30 x 8 box fits
    // in the first pair and in neither box of it.
    var d: Deck = try .init(
        \\grid 1nm
        \\layer a = gds(2, 0)
        \\layer b = gds(3, 0)
        \\layer a_small = a.sized(-2nm)
        \\layer around = b.extents()
        \\layer around_small = around.sized(-2nm)
        \\layer a_fits = a.with_rect(30nm x 8nm)
        \\
    );
    defer d.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.read(&r, &.{.{ .name = "TOP", .boundaries = &.{
        .{ .layer = 2, .datatype = 0, .xs = &.{ 0, 20, 20, 0 }, .ys = &.{ 0, 0, 10, 10 } },
        .{ .layer = 2, .datatype = 0, .xs = &.{ 20, 40, 40, 20 }, .ys = &.{ 0, 0, 10, 10 } },
        .{ .layer = 3, .datatype = 0, .xs = &.{ 0, 40, 40, 10, 10, 0 }, .ys = &.{ 0, 0, 10, 10, 40, 40 } },
        .{ .layer = 3, .datatype = 0, .xs = &.{ 40, 50, 50, 40 }, .ys = &.{ 20, 20, 30, 30 } },
    } }});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const s = &r.store;
    try expectBoxes(&.{.{ 2, 2, 38, 8 }}, try boxes(arena.allocator(), s, d.id("a_small"), true));
    try expectBoxes(&.{.{ 2, 2, 48, 38 }}, try boxes(arena.allocator(), s, d.id("around_small"), true));
    try testing.expectEqual(36 * 36 + 10 * 6, area(s, d.id("around_small")));
    try expectBoxes(&.{.{ 0, 0, 40, 10 }}, try boxes(arena.allocator(), s, d.id("a_fits"), true));
}

test "a derived layer with nothing under it is empty rather than absent" {
    // Oracle: construct-from-answer. A derived layer over a layer the layout
    // does not draw is a layer with no polygons, never a missing layer.
    var d: Deck = try .init(subtraction_deck);
    defer d.deinit();
    var base: Base = try .init(3, &.{.{ lid(1), 200, -50, 250, 750 }});
    defer base.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.roundTrip(&r, &base.store);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try expectBoxes(&.{.{ 200, -50, 250, 750 }}, try boxes(arena.allocator(), &r.store, lid(1), false));
    try testing.expectEqual(0, r.store.polysOnLayer(lid(0)).len());
    try testing.expectEqual(0, r.store.polysOnLayer(lid(2)).len());
}

test "no gds stream pair maps onto a derived layer" {
    // Oracle: construct-from-answer. A derived layer has no GDS stream pair,
    // so no record in a layout file may map onto one, not even its
    // placeholder pair.
    var d: Deck = try .init(subtraction_deck);
    defer d.deinit();
    const layers = &d.deck.layers;
    try testing.expectEqual(lid(0), layers.ofStream(2, 0).?);
    try testing.expectEqual(lid(1), layers.ofStream(3, 0).?);
    for (0..9) |l| for (0..9) |dt| {
        try testing.expect(layers.ofStream(@intCast(l), @intCast(dt)) != lid(2));
    };
    try testing.expectEqual(null, layers.ofStream(std.math.maxInt(u16), std.math.maxInt(u16)));
}

test "a ring on a derived layer keeps its hole" {
    // Oracle: construct-from-answer. Four diffusion bands closing into a guard
    // ring become one derived polygon with a hole; the two islands drawn
    // inside the hole touch nothing, so the layer is three polygons, the
    // ring's hole a clockwise row, and no island on the ring's material.
    // The net half of Rust's test (three nets) is tests/check/derived_layers.zig.
    var d: Deck = try .init(
        \\grid 1nm
        \\layer diff = gds(2, 0)
        \\layer poly = gds(3, 0)
        \\layer sd = diff not poly
        \\connect conductors [sd]
        \\connect touch_within_layer
        \\
    );
    defer d.deinit();
    var base: Base = try .init(d.deck.layers.len(), &.{
        .{ lid(0), 0, 0, 2000, 200 },    .{ lid(0), 0, 1800, 2000, 2000 },
        .{ lid(0), 0, 200, 200, 1800 },  .{ lid(0), 1800, 200, 2000, 1800 },
        .{ lid(0), 500, 500, 700, 700 }, .{ lid(0), 1200, 1200, 1400, 1400 },
    });
    defer base.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.roundTrip(&r, &base.store);
    var valid: geom.ValidatedLayer = .empty;
    defer valid.deinit(gpa);
    try testing.expectEqual(null, try geom.view.validateLayer(gpa, &r.store, lid(2), .rectilinear, &valid));
    try testing.expectEqual(3, valid.len());
    var holed: u32 = 0;
    for (0..valid.len()) |i| {
        const p = valid.get(@intCast(i));
        if (p.ringCount() == 1) continue;
        holed += 1;
        try testing.expectEqual(2, p.ringCount());
        try testing.expectEqual(2000 * 2000 - 1600 * 1600, testgen.shapes.polygonArea(p));
    }
    try testing.expectEqual(1, holed);
}

test "a sky130 diode's layers derive as the shipped deck states" {
    // Oracle: construct-from-answer, on the shipped sky130 deck: a 1 um x 1 um
    // n+ diffusion is `nsd`, the p-tap beside it is `ptap` and `psub_tie`
    // (joining the substrate), and the p-tap inside deep n-well is `ptap`
    // and `pwell_iso_tie` but not `psub_tie`: an isolated p-well. The device
    // half of Rust's `a_sky130_pw2nd_diode_has_its_anode_on_the_substrate`
    // (the diode's terminals, area and perimeter) is
    // tests/check/derived_layers.zig.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const path = try std.fmt.allocPrint(arena.allocator(), "{s}/pdks/sky130.deck", .{paths.root});
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena.allocator(), .unlimited);
    var d: Deck = try .init(text);
    defer d.deinit();
    var base: Base = try .init(d.deck.layers.len(), &.{
        .{ d.id("diff"), 0, 0, 1_000, 1_000 },          .{ d.id("nsdm"), -200, -200, 1_200, 1_200 },
        .{ d.id("areaid_diode"), 0, 0, 1_000, 1_000 },  .{ d.id("tap"), 2_000, 0, 2_500, 1_000 },
        .{ d.id("psdm"), 1_900, -100, 2_600, 1_100 },   .{ d.id("dnwell"), 10_000, 0, 16_000, 6_000 },
        .{ d.id("tap"), 12_000, 2_000, 12_500, 3_000 }, .{ d.id("psdm"), 11_900, 1_900, 12_600, 3_100 },
    });
    defer base.deinit();
    var r: fx.Read = .{};
    defer r.deinit();
    try d.roundTrip(&r, &base.store);
    const a = arena.allocator();
    try expectBoxes(&.{.{ 0, 0, 1_000, 1_000 }}, try boxes(a, &r.store, d.id("nsd"), true));
    try expectBoxes(&.{ .{ 2_000, 0, 2_500, 1_000 }, .{ 12_000, 2_000, 12_500, 3_000 } }, try boxes(a, &r.store, d.id("ptap"), true));
    try expectBoxes(&.{.{ 2_000, 0, 2_500, 1_000 }}, try boxes(a, &r.store, d.id("psub_tie"), true));
    try expectBoxes(&.{.{ 12_000, 2_000, 12_500, 3_000 }}, try boxes(a, &r.store, d.id("pwell_iso_tie"), true));
}

test "extent() is one box around every drawn layer's shapes in the top cell" {
    // Oracle: hand-derived boxes under `extent()`'s definition in
    // docs/src/reference/deck/layers.md. TOP draws met1 [0,4000]x[0,10000]
    // and places LEAF at (20000, -1000), whose met2 square [0,1000]^2 lands
    // at [20000,21000]x[-1000,0]; a shape on gds(50, 0), which the deck does
    // not declare and the read drops, lies at x = 90000 and does not count.
    // The extent is [0,21000]x[-1000,10000], 21 um by 11 um = 231 um2, and
    // `free` is that less met1 (40 um2) and met2 (1 um2): 190 um2. A layout
    // with no shape on a declared layer has an empty extent.
    var d: Deck = try .init(
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer met2 = gds(69, 20)
        \\layer poly = gds(66, 20)
        \\layer all = extent()
        \\layer free = extent() not met1 not met2
        \\
    );
    defer d.deinit();
    const stray: fixture.Boundary = .{ .layer = 50, .datatype = 0, .xs = &.{ 90_000, 91_000, 91_000, 90_000 }, .ys = &.{ 0, 0, 1_000, 1_000 } };
    const cells = [_]fixture.Cell{
        .{ .name = "TOP", .boundaries = &.{
            .{ .layer = 68, .datatype = 20, .xs = &.{ 0, 4_000, 4_000, 0 }, .ys = &.{ 0, 0, 10_000, 10_000 } },
            stray,
        }, .refs = &.{.{ .cell = "LEAF", .x = 20_000, .y = -1_000 }} },
        .{ .name = "LEAF", .boundaries = &.{.{ .layer = 69, .datatype = 20, .xs = &.{ 0, 1_000, 1_000, 0 }, .ys = &.{ 0, 0, 1_000, 1_000 } }} },
    };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var r: fx.Read = .{};
    defer r.deinit();
    const bytes = try fixture.library(gpa, &cells, 1e-9);
    defer gpa.free(bytes);
    try r.run(bytes, &d.deck.layers, .drop);
    try expectBoxes(&.{.{ 0, -1_000, 21_000, 10_000 }}, try boxes(a, &r.store, d.id("all"), false));
    try testing.expectEqual(190 * 1_000_000, area(&r.store, d.id("free")));

    var empty: fx.Read = .{};
    defer empty.deinit();
    const none = try fixture.library(gpa, &.{.{ .name = "TOP", .boundaries = &.{stray} }}, 1e-9);
    defer gpa.free(none);
    try empty.run(none, &d.deck.layers, .drop);
    try testing.expectEqual(0, empty.store.polysOnLayer(d.id("all")).len());
    try testing.expect(!empty.store.isUncomputed(d.id("all")));
}

test "a pass that keeps its layers' forms gives what each layer gives alone" {
    // Oracle: the same layers derived one at a time (`deriveLayerInto`),
    // which reads every operand anew: ring for ring, and the same layers
    // uncomputed. Two layers refuse every layer over them, the later as the
    // first: `refused`, which cannot be computed where `slant` holds a slanted
    // edge and is marked, and `crossed`, a drawn ring that crosses itself,
    // which only its own validation finds. A pass told that nothing but
    // other layers reads some of them, drawn at random, keeps the rest as
    // they are and those not at all.
    var d: Deck = try .init(shared_deck);
    defer d.deinit();
    const layers = &d.deck.layers;
    var freed: usize = 0;
    var freed_edges: usize = 0;
    for (0..60) |seed| {
        var rng: testgen.Rng = .init(seed);
        var stores: [3]GeometryStore = @splat(.empty);
        defer for (&stores) |*s| s.deinit(gpa);
        for (&stores) |*store| {
            rng = .init(seed);
            var builder: geom.GeometryStoreBuilder = .empty;
            defer builder.deinit(gpa);
            for ([_][]const u8{ "a", "b", "c", "slant" }) |name| for (0..12) |_| {
                const x: i64 = @intCast(10 * rng.below(20));
                const y: i64 = @intCast(10 * rng.below(20));
                const w: i64 = @intCast(10 * (1 + rng.below(6)));
                const h: i64 = @intCast(10 * (1 + rng.below(6)));
                const cut: i64 = if (name.len > 1) 10 else 0;
                if (cut == 0) {
                    _ = try builder.push(gpa, d.id(name), &.{ x, x + w, x + w, x }, &.{ y, y, y + h, y + h });
                } else _ = try builder.push(gpa, d.id(name), &.{ x, x + w, x + w + cut, x + cut }, &.{ y, y, y + cut, y + cut });
            };
            _ = try builder.push(gpa, d.id("crossed"), &.{ 0, 90, 90, 0 }, &.{ 0, 90, 0, 80 });
            var perm: std.ArrayList(u32) = .empty;
            defer perm.deinit(gpa);
            try builder.finish(gpa, @intCast(layers.len()), store, &perm);
        }
        try ingest.layout.deriveLayersInto(gpa, &stores[0], layers, &.{}, &d.strings, &.{});
        const uses = try gpa.alloc(ingest.deck.LayerTable.Use, layers.len());
        defer gpa.free(uses);
        for (uses, 0..) |*u, i| u.* = if (i >= layers.derived_start and rng.below(2) == 0) .operand else .check;
        var told = layers.*;
        told.uses = uses;
        try ingest.layout.deriveLayersInto(gpa, &stores[2], &told, &.{}, &d.strings, &.{});
        for (layers.derived_start..layers.len()) |i| {
            const id = lid(@intCast(i));
            try ingest.layout.deriveLayerInto(gpa, &stores[1], layers, id);
            errdefer std.debug.print("seed {d}, layer {s}\n", .{ seed, d.strings.resolve(layers.name(id)) });
            try testing.expectEqual(stores[1].isUncomputed(id), stores[0].isUncomputed(id));
            const rows = stores[1].polysOnLayer(id);
            try testing.expectEqual(rows, stores[0].polysOnLayer(id));
            for (rows.start..rows.end) |row| {
                const want = stores[1].polyVerts(@fromBackingInt(@intCast(row)));
                const got = stores[0].polyVerts(@fromBackingInt(@intCast(row)));
                try testing.expectEqualSlices(i64, want.xs, got.xs);
                try testing.expectEqualSlices(i64, want.ys, got.ys);
            }
            try testing.expectEqualSlices(geom.Seg, stores[1].edgesOnLayer(id), stores[0].edgesOnLayer(id));
            try testing.expectEqual(stores[1].isUncomputed(id), stores[2].isUncomputed(id));
            if (stores[2].isSkipped(id)) {
                freed += 1;
                freed_edges += @intFromBool(layers.isEdges(id));
                try testing.expect(uses[i] == .operand);
                continue;
            }
            try testing.expectEqualSlices(geom.Seg, stores[1].edgesOnLayer(id), stores[2].edgesOnLayer(id));
            const kept = stores[2].polysOnLayer(id);
            try testing.expectEqual(rows.len(), kept.len());
            for (rows.start..rows.end, kept.start..) |row, at| {
                const want = stores[1].polyVerts(@fromBackingInt(@intCast(row)));
                const got = stores[2].polyVerts(@fromBackingInt(@intCast(at)));
                try testing.expectEqualSlices(i64, want.xs, got.xs);
                try testing.expectEqualSlices(i64, want.ys, got.ys);
            }
        }
        for ([_][]const u8{ "refused", "refused_or_a", "refused_and_b", "a_not_refused", "refused_on_a", "a_on_refused", "crossed_or_a", "crossed_and_b", "a_not_crossed", "crossed_on_a", "a_on_crossed", "refused_sides", "refused_long" }) |name| {
            try testing.expect(stores[0].isUncomputed(d.id(name)));
        }
        try testing.expect(!stores[0].isUncomputed(d.id("slanted_small")));
    }
    try testing.expect(freed > 60);
    try testing.expect(freed_edges > 60);
}

test "beside a slanted edge a boolean reads the drawn layer" {
    // Oracle: as the test below. `p` is a frame whose bottom is drawn as two
    // boxes: the hole's ring starts at the cut between them, which the
    // merged form no longer has.
    var d: Deck = try .init(merged_or_drawn_deck);
    defer d.deinit();
    var stores: [2]GeometryStore = @splat(.empty);
    defer for (&stores) |*s| s.deinit(gpa);
    for (&stores) |*store| {
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        for ([_][4]i64{ .{ 0, 0, 40, 10 }, .{ 40, 0, 80, 10 }, .{ 0, 10, 10, 50 }, .{ 70, 10, 80, 50 }, .{ 0, 50, 80, 60 } }) |b| {
            _ = try builder.push(gpa, d.id("p"), &.{ b[0], b[2], b[2], b[0] }, &.{ b[1], b[1], b[3], b[3] });
        }
        _ = try builder.push(gpa, d.id("q"), &.{ 0, 5, 5, 0 }, &.{ 0, 0, 5, 5 });
        _ = try builder.push(gpa, d.id("slant"), &.{ 200, 220, 240, 220 }, &.{ 0, 0, 20, 20 });
        var perm: std.ArrayList(u32) = .empty;
        defer perm.deinit(gpa);
        try builder.finish(gpa, @intCast(d.deck.layers.len()), store, &perm);
    }
    try expectAsAlone(&d, &stores);
}

test "a boolean beside slanted edges gives the same rings after its operands were merged as before" {
    // Oracle: the same layer derived alone, from the drawn shapes. One deck
    // per boolean: the first one that reads an operand as drawn keeps that
    // form for the next. `p` and `q` hold boxes and a frame whose bottom is
    // two boxes, `slant` shapes off 45 degrees, where a crossing is rounded,
    // and `pieces` boxes drawn as two slanted halves that overlap.
    const booleans = [_][]const u8{
        "p and slant",       "p or slant",       "p not slant",       "slant and p",
        "slant or p",        "slant not p",      "pieces and p",      "pieces or p",
        "pieces not p",      "p and pieces",     "p or pieces",       "p not pieces",
        "pieces and slant",  "slant not pieces", "p and slant and q", "slant or p or q",
        "p not slant not q", "p or q or slant",  "q or pieces or p",  "p and pieces and slant",
    };
    for (booleans) |expression| {
        var text: [512]u8 = undefined;
        var d: Deck = try .init(try std.fmt.bufPrint(&text,
            \\grid 1nm
            \\layer p = gds(2, 0)
            \\layer q = gds(3, 0)
            \\layer slant = gds(5, 0)
            \\layer pieces = gds(6, 0)
            \\layer p_first = p.interacting(q)
            \\layer q_first = q.interacting(p)
            \\layer pieces_first = pieces.interacting(q)
            \\layer slant_first = slant.interacting(q)
            \\layer result = {s}
            \\
        , .{expression}));
        defer d.deinit();
        for (0..60) |seed| {
            var stores: [2]GeometryStore = @splat(.empty);
            defer for (&stores) |*s| s.deinit(gpa);
            for (&stores) |*store| try slantedInto(&d, seed, store);
            errdefer std.debug.print("{s}, seed {d}\n", .{ expression, seed });
            try expectAsAlone(&d, &stores);
        }
    }
}

test "a boolean reads a merged layer as it reads the drawn one" {
    // Oracle: the same layer derived alone, from the drawn shapes: ring for
    // ring, first vertex and all. The first two steps merge `p` and `q`, the
    // last two keep them until then, so every boolean between reads what the
    // pass kept. The shapes have more than one way to be drawn, or to be
    // walked: boxes that meet at a corner or lie on each other, a box twice,
    // a hole at a concave corner of its outer, a ring through one point
    // twice, and rings that cross or lie on themselves as a reader retraces
    // them.
    var d: Deck = try .init(merged_or_drawn_deck);
    defer d.deinit();
    const layers = &d.deck.layers;
    const Drawn = struct { []const i64, []const i64 };
    const odd = [_]Drawn{
        // A hole whose corner is the L's concave one.
        .{ &.{ 0, 60, 60, 30, 30, 0 }, &.{ 0, 0, 30, 30, 60, 60 } },
        .{ &.{ 10, 10, 30, 30 }, &.{ 10, 30, 30, 10 } },
        // Two squares walked as one ring through their corner.
        .{ &.{ 100, 120, 120, 140, 140, 120, 120, 100 }, &.{ 0, 0, 20, 20, 40, 40, 20, 20 } },
    };
    const retraced = [_]Drawn{
        // A square with a hole, drawn with a slit to it.
        .{ &.{ 0, 0, 10, 10, 40, 40, 0, 0, 50, 50 }, &.{ 100, 130, 130, 110, 110, 130, 130, 150, 150, 100 } },
        // Two arms that cross.
        .{ &.{ 100, 160, 160, 120, 120, 140, 140, 100 }, &.{ 100, 100, 140, 140, 80, 80, 120, 120 } },
    };
    for (0..80) |seed| {
        var rng: testgen.Rng = .init(seed);
        var stores: [2]GeometryStore = @splat(.empty);
        defer for (&stores) |*s| s.deinit(gpa);
        for (&stores) |*store| {
            rng = .init(seed);
            var builder: geom.GeometryStoreBuilder = .empty;
            defer builder.deinit(gpa);
            for ([_][]const u8{ "p", "q" }) |name| {
                const id = d.id(name);
                const dx: i64 = @intCast(10 * rng.below(8));
                const dy: i64 = @intCast(10 * rng.below(8));
                for (odd) |ring| {
                    var xs: [10]i64 = undefined;
                    var ys: [10]i64 = undefined;
                    const n = ring[0].len;
                    for (xs[0..n], ys[0..n], ring[0], ring[1]) |*x, *y, rx, ry| {
                        x.* = rx + dx;
                        y.* = ry + dy;
                    }
                    _ = try builder.push(gpa, id, xs[0..n], ys[0..n]);
                }
                for (retraced) |ring| {
                    var rings: geom.boolean.Rings = .{};
                    defer rings.deinit(gpa);
                    try geom.boolean.canonicalRingsInto(gpa, ring[0], ring[1], &rings);
                    for (0..rings.count()) |k| {
                        const lo, const hi = rings.range(k);
                        _ = try builder.push(gpa, id, rings.xs.items[lo..hi], rings.ys.items[lo..hi]);
                    }
                }
                for (0..8) |_| {
                    const x: i64 = @intCast(200 + 10 * rng.below(12));
                    const y: i64 = @intCast(10 * rng.below(12));
                    const w: i64 = @intCast(10 * (1 + rng.below(4)));
                    const h: i64 = @intCast(10 * (1 + rng.below(4)));
                    for (0..1 + rng.below(2)) |_| _ = try builder.push(gpa, id, &.{ x, x + w, x + w, x }, &.{ y, y, y + h, y + h });
                }
            }
            for (0..10) |_| {
                const x: i64 = @intCast(5 * rng.below(60));
                const y: i64 = @intCast(5 * rng.below(30));
                const w: i64 = @intCast(10 * (1 + rng.below(4)));
                _ = try builder.push(gpa, d.id("slant"), &.{ x, x + w, x + w + 20, x + 20 }, &.{ y, y, y + 20, y + 20 });
            }
            var perm: std.ArrayList(u32) = .empty;
            defer perm.deinit(gpa);
            try builder.finish(gpa, @intCast(layers.len()), store, &perm);
        }
        errdefer std.debug.print("seed {d}\n", .{seed});
        try expectAsAlone(&d, &stores);
    }
}

test "a chain of edge steps holds as much memory however long it is" {
    // Oracle: metamorphic: a step after the first hands on the same segments,
    // so with only the band read by a check, 24 steps need what 3 do. The
    // slack is half a step's segments; keeping every step takes 21 times one.
    const squares = 2000;
    const one_step = squares * 4 * @sizeOf(geom.Seg);
    var peaks: [2]usize = undefined;
    for (&peaks, [_]usize{ 3, 24 }) |*peak, steps| {
        var text: std.Io.Writer.Allocating = .init(gpa);
        defer text.deinit();
        try text.writer.writeAll("grid 1nm\nlayer a = gds(2, 0)\nlayer s0 = a.edges()\n");
        for (1..steps) |k| try text.writer.print("layer s{d} = s{d}.with_length(>= 1nm)\n", .{ k, k - 1 });
        try text.writer.print("layer band = s{d}.extended(begin: 0nm, end: 0nm, out: 0nm, in: 2nm)\n", .{steps - 1});
        var d: Deck = try .init(text.written());
        defer d.deinit();
        const uses = try gpa.alloc(ingest.deck.LayerTable.Use, d.deck.layers.len());
        defer gpa.free(uses);
        for (uses, 0..) |*u, l| u.* = if (d.deck.layers.isEdges(lid(@intCast(l)))) .operand else .check;
        d.deck.layers.uses = uses;

        var counting: testgen.Counting = .{ .child = gpa };
        const counted = counting.allocator();
        var store: GeometryStore = .empty;
        defer store.deinit(counted);
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        for (0..squares) |k| {
            const x: i64 = @intCast(100 * k);
            _ = try builder.push(gpa, d.id("a"), &.{ x, x + 50, x + 50, x }, &.{ 0, 0, 50, 50 });
        }
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try builder.finish(counted, @intCast(d.deck.layers.len()), &store, &order);
        try ingest.layout.deriveLayersInto(counted, &store, &d.deck.layers, &.{}, &d.strings, &.{});
        try testing.expectEqual(4 * squares, store.polysOnLayer(d.id("band")).len());
        peak.* = counting.peak;
    }
    errdefer std.debug.print("peaks {any}, one step {d}\n", .{ peaks, one_step });
    try testing.expect(peaks[1] < peaks[0] + one_step / 2);
}
