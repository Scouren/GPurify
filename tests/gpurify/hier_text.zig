//! Figures holding a text (`with_text`, `without_text`) per cell
//! (`hier_drc.cells.Eval.texting`): the flat run places the roots' texts
//! only, so a text in a child or a sibling selects nothing, and a text in
//! a parent over a child's figure selects it, which the root frame sees
//! by isolating each text as a point. Worked by hand, then random
//! hierarchies with texts in every cell, compared with the flat run's
//! rows and its report's bytes without the flat store.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const gpa = testing.allocator;

/// `L` draws `a` 100 x 40 nm at the origin: 40 wide, under the decks' 50.
const leaf = gds.Structure{ .name = "L", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} };

/// The hand-worked cases' deck: `a`'s figures holding a `VDD` text on `t`,
/// and the others, each with a 50 nm width rule.
const hand_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer t = gds(9, 0)
    \\layer a_t = a.with_text(t, "VDD")
    \\layer a_nt = a.without_text(t, "VDD")
    \\rule a_t.width width(a_t) >= 50nm
    \\rule a_nt.width width(a_nt) >= 50nm
    \\
;

/// The random hierarchies' deck: texts selecting drawn and derived
/// figures (a sized one, whose figures reach past their rings), a pattern
/// in either case, a selection read under a boolean, and a derived layer
/// stored before them (`ab`, whose figures their numbers count).
const random_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer v = gds(3, 0)
    \\layer t = gds(9, 0)
    \\layer ab = a and b
    \\layer a_t = a.with_text(t, "VDD")
    \\layer a_nt = a.without_text(t, "VDD")
    \\layer bv_t = (b or v).with_text(t, "vdd", any_case)
    \\layer grow_t = a.sized(15nm).with_text(t, "G*")
    \\layer t_ab = a_t and b
    \\rule a_t.width width(a_t) >= 50nm
    \\rule a_nt.space space(a_nt) >= 40nm
    \\rule bv_t.forbidden forbidden(bv_t)
    \\rule grow_t.width width(grow_t) >= 100nm
    \\rule t_ab.space space(t_ab) >= 30nm
    \\rule ab.space space(ab) >= 30nm
    \\
;

// ---- private ----

/// `cells` under `deck`, both ways: checks the rows agree and every rule
/// ran per cell, and returns each rule's flat finding count.
fn counts(a: Allocator, cells: []const gds.Structure, deck: []const u8) ![]const u32 {
    const loaded = try common.loadCells(a, cells, deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    const out = try a.alloc(u32, both.paths.len);
    for (both.paths, both.flat_runs, out) |path, run, *c| {
        try testing.expectEqual(hier_drc.Path.hierarchical, path);
        c.* = run.violations;
    }
    return out;
}

/// `seed`'s random hierarchy with texts on `t` in every cell: names
/// `VDD`, `vdd`, `GND` and `X`, at points spread over the placements, so
/// some land on a figure of a cell placed below.
fn texted(a: Allocator, seed: u64, spread: i32) ![]const gds.Structure {
    const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = spread });
    const out = try a.dupe(gds.Structure, cells);
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const names = [_][]const u8{ "VDD", "vdd", "GND", "X" };
    const reach = 60 * (spread + 3);
    for (out) |*cell| {
        const texts = try a.alloc(@typeInfo(@FieldType(gds.Structure, "texts")).pointer.child, 10);
        for (texts) |*t| t.* = .{ 9, 0, random.intRangeAtMost(i32, -reach, reach), random.intRangeAtMost(i32, -reach, reach), names[random.uintLessThan(usize, names.len)] };
        cell.texts = texts;
    }
    return out;
}

// ---- tests ----

test "a text in the child or in a sibling selects nothing; one in the parent selects the child's figure" {
    // Oracle: spec, worked by hand, and the differential. The flat run
    // places the roots' texts alone (`layout text_depth top`). `L` is 40
    // wide, so each `L` in a layer gives one width finding.
    // - In the child: `L` holds `VDD` itself; no root text, so `a_t` holds
    //   nothing (0) and `a_nt` the `L` (1).
    // - In the parent: TOP places `L` at (0, 0) and (0, 1000) and holds
    //   `VDD` at (50, 20), on the first: 1 and 1.
    // - In a sibling: TOP places `L` and `S` at the origin, `S` holding
    //   `VDD` at (50, 20) over `L`'s figure; `S` is no root: 0 and 1.
    // - Over two abutting placements, `L` at (0, 0) and (100, 0), merged
    //   into one 200 x 40 figure, `VDD` in TOP at (150, 20) on the second:
    //   the merged figure is selected whole, 1 and 0.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const vdd = [_]@typeInfo(@FieldType(gds.Structure, "texts")).pointer.child{.{ 9, 0, 50, 20, "VDD" }};
    const in_child = [_]gds.Structure{
        .{ .name = "L", .rects = leaf.rects, .texts = &vdd },
        .{ .name = "TOP", .refs = &.{.{ .cell = "L", .at = .{ 0, 0 } }} },
    };
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, try counts(a, &in_child, hand_deck));
    const in_parent = [_]gds.Structure{ leaf, .{ .name = "TOP", .refs = &.{ .{ .cell = "L", .at = .{ 0, 0 } }, .{ .cell = "L", .at = .{ 0, 1000 } } }, .texts = &vdd } };
    try testing.expectEqualSlices(u32, &.{ 1, 1 }, try counts(a, &in_parent, hand_deck));
    const in_sibling = [_]gds.Structure{ leaf, .{ .name = "S", .texts = &vdd }, .{ .name = "TOP", .refs = &.{ .{ .cell = "L", .at = .{ 0, 0 } }, .{ .cell = "S", .at = .{ 0, 0 } } } } };
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, try counts(a, &in_sibling, hand_deck));
    const over_two = [_]gds.Structure{ leaf, .{ .name = "TOP", .refs = &.{ .{ .cell = "L", .at = .{ 0, 0 } }, .{ .cell = "L", .at = .{ 100, 0 } } }, .texts = &.{.{ 9, 0, 150, 20, "VDD" }} } };
    try testing.expectEqualSlices(u32, &.{ 1, 0 }, try counts(a, &over_two, hand_deck));
    const flat = try common.runJson(a, &in_parent, hand_deck, .flat);
    const hier = try common.runJson(a, &in_parent, hand_deck, .hierarchical);
    try testing.expect(hier.flatless);
    try testing.expectEqualStrings(flat.json, hier.json);
}

test "texts at every level run per cell and report what flat DRC reports" {
    // Oracle: differential against the flat run, row by row, on 40 random
    // hierarchies with texts in every cell (the roots' alone placed);
    // every rule runs per cell, and the text rules find something.
    var selected: u64 = 0;
    for (0..40) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try texted(a, 9500 + seed, if (seed % 2 == 0) 4 else 20);
        const got = counts(a, cells, random_deck) catch |err| {
            std.debug.print("seed {d}\n", .{9500 + seed});
            return err;
        };
        selected += got[0] + got[2] + got[3] + got[4];
    }
    try testing.expect(selected >= 10);
}

test "texts build no flat store and report the flat run's bytes" {
    // Oracle: differential against the flat run, as JSON report bytes, on
    // 20 random hierarchies with texts in every cell, every one of which
    // the hierarchical run checks without the flat store.
    for (0..20) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try texted(a, 9600 + seed, if (seed % 2 == 0) 4 else 20);
        const flat = try common.runJson(a, cells, random_deck, .flat);
        const hier = try common.runJson(a, cells, random_deck, .hierarchical);
        testing.expect(hier.flatless) catch |err| {
            std.debug.print("seed {d}\n", .{9600 + seed});
            return err;
        };
        try testing.expectEqualStrings(flat.json, hier.json);
    }
}

test "with every cell's text placed, text rules run flat and agree" {
    // Oracle: differential against the flat run, row by row, on 10 random
    // hierarchies under `layout text_depth all`, whose texts the roots'
    // frame does not hold: each rule reading one takes the flat path.
    for (0..10) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try texted(a, 9700 + seed, 4);
        const deck = try std.mem.concat(a, u8, &.{ random_deck, "layout text_depth all\n" });
        const loaded = try common.loadCells(a, cells, deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        try common.expectSame(&loaded.strings, &both);
        // Rules 0 to 4 read a text layer; `ab.space` does not.
        for (both.paths[0..5]) |p| try testing.expectEqual(hier_drc.Path.flat, p);
        try testing.expectEqual(hier_drc.Path.hierarchical, both.paths[5]);
    }
}

test "a text layer that is derived never reaches the hierarchical route: every deck refuses it" {
    // Oracle: spec. Texts are drawn on a GDS layer, so `with_text` over a
    // derived text layer is refused where a deck enters: by the parser
    // (a deck's text) and by the lowering (a `DeckBuilder` deck, which
    // skips the parser). `need` asserts the operand drawn on that ground.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    const grid: geom.Grid = try .init(1000);
    var diag: check.deck.compile.Diag = .{};
    const text =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer t = gds(9, 0)
        \\layer u = a or t
        \\layer a_u = a.with_text(u, "VDD")
        \\
    ;
    try testing.expectError(error.Invalid, check.deck.compile.compile(a, a, text, grid, &strings, &diag));
    try testing.expect(std.mem.indexOf(u8, diag.deck.diagnostics[0].message, "text is drawn on a GDS layer") != null);
    const l = check.deck.expr.layer;
    var b: check.deck.DeckBuilder = .init(a, grid, &strings);
    try b.layer("a", .{ 1, 0 });
    try b.layer("t", .{ 9, 0 });
    try b.derived("u", l("a").@"or"(l("t")));
    try b.derived("a_u", l("a").withText(l("u"), "VDD"));
    diag = .{};
    try testing.expectError(error.Malformed, b.finish(a, &diag));
    try testing.expectEqualStrings("layer a_u: text is drawn on a GDS layer, not a derived one", diag.deck.malformed);
}

test "a with_text over a derived text layer stays flat" {
    // Oracle: hand-worked. A table built without the deck's checks, drawn
    // `a` and `t`, derived `u = a or t`: `a.with_text(t, ..)` reads a drawn
    // text layer and is computed per cell; `a.with_text(u, ..)` reads
    // texts no frame places, so it is not.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var table: ingest.deck.LayerTable = try .build(a, &.{
        .{ .name = try strings.intern(gpa, "a"), .layer = 1, .datatype = 0 },
        .{ .name = try strings.intern(gpa, "t"), .layer = 9, .datatype = 0 },
    });
    const id = struct {
        fn of(i: u16) geom.LayerId {
            return @fromBackingInt(i);
        }
    }.of;
    try table.pushDerived(a, try strings.intern(gpa, "u"), .@"or", &.{ id(0), id(1) });
    try table.pushDerived(a, try strings.intern(gpa, "a_t"), .{ .with_text = .{ .keep = true, .text = 0 } }, &.{ id(0), id(1) });
    try table.pushDerived(a, try strings.intern(gpa, "a_u"), .{ .with_text = .{ .keep = true, .text = 0 } }, &.{ id(0), id(2) });
    try testing.expect(hier_drc.need.localDerived(&table, id(3), 2));
    try testing.expect(!hier_drc.need.localDerived(&table, id(4), 2));
}
