//! Hierarchical DRC against flat DRC: the same report, row for row and run
//! for run, on every corpus layout, the shipped-deck fixtures, the
//! synthetic benchmark layouts and random hierarchies; and end to end, the
//! JSON report of a run byte for byte. The flat run is the oracle: it reads
//! the flattened store and never the hierarchy.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const fixtures = @import("fixtures.zig");
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

// ---- private ----

/// A run's JSON report, DRC only, in `mode`, as the CLI writes it.
fn jsonReport(arena: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, mode: hier_drc.Mode) ![]const u8 {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, dir, inputs, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &gpurify.pdks.decks, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = inputs.deck, .layout_path = inputs.layout };
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

/// Both comparisons on one layout: rows and runs directly, then the JSON
/// report end to end. Returns how many rules ran per cell.
fn expectSameLayout(dir: std.Io.Dir, inputs: gpurify.Inputs) !u32 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.load(gpa, a, io, dir, inputs, &gpurify.pdks.decks, &diag);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    try testing.expectEqualStrings(try jsonReport(a, dir, inputs, .flat), try jsonReport(a, dir, inputs, .hierarchical));
    return both.hierarchical();
}

// ---- tests ----

test "hierarchical DRC reports what flat DRC reports on every corpus layout" {
    // Oracle: differential against the flat run (module doc), on all 167
    // corpus layouts under the fixture deck; and some rule must have taken
    // the hierarchical path, or the comparison proves nothing.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const cases = try fixtures.cases(arena_state.allocator(), root, "expectations.json");
    var hierarchical: u32 = 0;
    for (cases) |case| {
        const layout = try std.fmt.allocPrint(arena_state.allocator(), "tests/fixtures/{s}/{s}.gds", .{ case.domain, case.id });
        hierarchical += expectSameLayout(root, .{ .layout = layout, .deck = "tests/fixtures/params.deck" }) catch |err| {
            std.debug.print("case {s}\n", .{case.id});
            return err;
        };
    }
    try testing.expect(hierarchical >= cases.len);
}

test "hierarchical DRC reports what flat DRC reports on the shipped-deck fixtures" {
    // Oracle: differential, the ASAP7 cells under the shipped ASAP7 deck.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var dir = try root.openDir(io, "tests/fixtures/asap7", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var hierarchical: u32 = 0;
    var seen: u32 = 0;
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".gds")) continue;
        hierarchical += expectSameLayout(dir, .{ .layout = entry.name, .deck = "asap7" }) catch |err| {
            std.debug.print("cell {s}\n", .{entry.name});
            return err;
        };
        seen += 1;
    }
    try testing.expect(seen >= 8 and hierarchical >= seen);
}

test "hierarchical DRC reports what flat DRC reports on random hierarchies" {
    // Oracle: differential on seeded hierarchies under the test deck (every
    // hierarchical kind), half crowded and half spread out: every
    // orientation, magnification 2, arrays abutting, overlapping, gapped
    // and skewed, shapes crossing cell boundaries. 40 seeds by default,
    // 300 under -Dslow-tests. Every local rule of the deck must take the
    // hierarchical path on most of them.
    var hierarchical: u32 = 0;
    var reused: u64 = 0;
    var expanded: u64 = 0;
    const seeds: u32 = if (paths.slow_tests) 300 else 40;
    for (0..seeds) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        // Half crowded, half spread out, so both reuse and expansion are common.
        const spread: i32 = if (seed % 2 == 0) 4 else 20;
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = spread });
        const loaded = try common.loadCells(a, cells, common.test_deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        common.expectSame(&loaded.strings, &both) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
        hierarchical += both.hierarchical();
        reused += both.reused;
        expanded += both.expanded;
    }
    // 56 local rules in the deck and most seeds fall back on none, so ten
    // a seed is a loose floor. Both paths of the evaluation, reuse and
    // expansion, are taken often.
    try testing.expect(hierarchical >= seeds * 20 / 2);
    try testing.expect(reused >= 10 * seeds and expanded >= 10 * seeds);
}

test "hierarchical DRC reports what flat DRC reports on random hierarchies with 45-degree edges" {
    // Oracle: differential against the flat run, on seeded hierarchies
    // where about a third of the rectangles lose a corner at 45 degrees,
    // so a layer is slanted in some cells and rectilinear in others. A
    // kind whose kernel picks its method by the whole layer's angles runs
    // flat there (`need.ruleNeed`); spacing, which measures any angle
    // alike (`kinds.anyAngle`), runs per cell beside the slanted shapes
    // and must still give the flat run's rows. 40 seeds by default, 300
    // under -Dslow-tests.
    const seeds: u32 = if (paths.slow_tests) 300 else 40;
    // Seeds where `a.width` went flat (its layer slanted) while `a.space`
    // on the same layer ran per cell.
    var beside: u32 = 0;
    for (0..seeds) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const spread: i32 = if (seed % 2 == 0) 4 else 20;
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = spread, .slanted = true });
        const loaded = try common.loadCells(a, cells, common.test_deck);
        const both = try common.runBoth(a, &loaded, .cpu);
        common.expectSame(&loaded.strings, &both) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
        const ids = loaded.deck.drc.id.items;
        const width = std.mem.findScalar(geom.StrId, ids, loaded.strings.get("a.width").?).?;
        const space = std.mem.findScalar(geom.StrId, ids, loaded.strings.get("a.space").?).?;
        beside += @intFromBool(both.paths[width] == .flat and both.paths[space] == .hierarchical);
    }
    try testing.expect(beside >= seeds / 4);
}

test "a slanted crossing between two layers in a cell drawn below its origin is marked where the flat run marks it" {
    // Oracle: spec, worked by hand, and the differential. Cell S draws on
    // `a` the box (-100, -100)..(-40, -40) cut at 45 degrees from
    // (-40, -70) to (-70, -40), and on `b` the box (-61, -70)..(-50, -59),
    // whose corner (-50, -59) lies one unit past the cut; TOP places S at
    // (1000, 1000). `a.b.space` marks the crossing at the midpoint of that
    // corner and its foot on the cut, doubled (1900, 1882) and
    // (1899, 1881) on the die, floored: (949, 940). In S's own frame the
    // same midpoint floors to (-51, -60), the die's point moved by the
    // placement (rounding toward zero gave (-50, -59), one unit off), so
    // the rule runs per cell on the slanted layer and marks it there too.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const cut = [_][2]i32{ .{ -100, -100 }, .{ -40, -100 }, .{ -40, -70 }, .{ -70, -40 }, .{ -100, -40 } };
    const cells = [_]gds.Structure{
        .{ .name = "S", .rects = &.{.{ 2, 0, .{ -61, -70, -50, -59 } }}, .polys = &.{.{ 1, 0, &cut }} },
        .{ .name = "TOP", .refs = &.{.{ .cell = "S", .at = .{ 1000, 1000 } }} },
    };
    const loaded = try common.loadCells(a, &cells, common.test_deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    for ([_]*const check.report.Violations{ &both.flat, &both.hier }) |found| {
        var marked: std.ArrayList(geom.Point) = .empty;
        for (0..found.len()) |row| {
            const v = found.get(@intCast(row));
            if (std.mem.eql(u8, loaded.strings.resolve(v.rule), "a.b.space")) try marked.append(a, v.at);
        }
        try testing.expectEqualSlices(geom.Point, &.{.{ .x = 949, .y = 940 }}, marked.items);
    }
    for (loaded.deck.drc.id.items, both.paths) |id, path| {
        if (std.mem.eql(u8, loaded.strings.resolve(id), "a.b.space")) try testing.expectEqual(hier_drc.Path.hierarchical, path);
    }
}

test "hierarchical DRC reports what flat DRC reports on synthetic benchmark layouts" {
    // Oracle: differential on the benchmark's layouts (a tile arrayed into
    // blocks, blocks into the top, injected defects), plus their name-list
    // answer: every local rule of the deck ran per cell.
    for ([_]u64{ 1, 2, 3, 0xBE7C4 }) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const s = try testgen.synth.generate(a, .{ .seed = seed, .shapes = if (paths.slow_tests) 20_000 else 5_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try testgen.synth.scripts.deckText(&deck.writer, s.window);
        const loaded = try common.loadCells(a, s.cells, deck.written());
        const both = try common.runBoth(a, &loaded, .cpu);
        try common.expectSame(&loaded.strings, &both);
        // width, space, enclosure and area: four local rules, and the tile
        // arrays reused, not expanded.
        try testing.expectEqual(@as(u32, 4), both.hierarchical());
        try testing.expect(both.reused > 10 * both.expanded);
    }
}

test "planted violations are each found once, inside cells, across boundaries and between placements" {
    // Oracle: spec, hand-placed. On layer `a` (width >= 40, space >= 50):
    // a 20-wide rect in cell W placed three times apart (one width finding
    // each); a 30-wide half in cell H beside a 30-wide half in the parent
    // (one 60-wide figure: none) and H alone (one); a 4 x 1 array of 100
    // squares 40 apart (three spacing findings, one per neighbour pair);
    // two sibling cells 30 apart (one); a parent rect 45 from a child's
    // (one). Each site is counted by report point in a box around it, so
    // a finding lost, doubled or misplaced fails; the flat run must agree.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const square = [_]struct { u16, u16, [4]i32 }{.{ 1, 0, .{ 0, 0, 100, 100 } }};
    const cells = [_]gds.Structure{
        .{ .name = "W", .rects = &.{.{ 1, 0, .{ 0, 0, 20, 100 } }} },
        .{ .name = "H", .rects = &.{.{ 1, 0, .{ 0, 0, 30, 100 } }} },
        .{ .name = "S", .rects = &square },
        .{ .name = "S2", .rects = &square },
        .{
            .name = "TOP",
            .rects = &.{ .{ 1, 0, .{ 5030, 0, 5060, 100 } }, .{ 1, 0, .{ 30000, 0, 30100, 100 } } },
            .refs = &.{
                .{ .cell = "W", .at = .{ 0, 0 } },
                .{ .cell = "W", .at = .{ 1000, 0 } },
                .{ .cell = "W", .at = .{ 2000, 0 } },
                .{ .cell = "H", .at = .{ 5000, 0 } },
                .{ .cell = "H", .at = .{ 7000, 0 } },
                .{ .cell = "S", .at = .{ 10000, 0 }, .array = .{ .cols = 4, .rows = 1, .col_step = .{ 140, 0 }, .row_step = .{ 0, 300 } } },
                .{ .cell = "S", .at = .{ 20000, 0 } },
                .{ .cell = "S2", .at = .{ 20130, 0 } },
                .{ .cell = "S", .at = .{ 30145, 0 } },
            },
        },
    };
    const loaded = try common.loadCells(a, &cells, common.test_deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    const Site = struct { rule: []const u8, x: i64, want: u32 };
    const sites = [_]Site{
        .{ .rule = "a.width", .x = 10, .want = 1 },    .{ .rule = "a.width", .x = 1010, .want = 1 },
        .{ .rule = "a.width", .x = 2010, .want = 1 },  .{ .rule = "a.width", .x = 5030, .want = 0 },
        .{ .rule = "a.width", .x = 7015, .want = 1 },  .{ .rule = "a.space", .x = 10120, .want = 1 },
        .{ .rule = "a.space", .x = 10260, .want = 1 }, .{ .rule = "a.space", .x = 10400, .want = 1 },
        .{ .rule = "a.space", .x = 20115, .want = 1 }, .{ .rule = "a.space", .x = 30122, .want = 1 },
    };
    var total: [2]u32 = .{ 0, 0 };
    for (sites) |site| {
        var got: u32 = 0;
        for (0..both.hier.len()) |row| {
            const v = both.hier.get(@intCast(row));
            if (!std.mem.eql(u8, loaded.strings.resolve(v.rule), site.rule)) continue;
            got += @intFromBool(@abs(v.at.x - site.x) <= 60 and v.at.y >= -10 and v.at.y <= 110);
        }
        if (got != site.want) std.debug.print("{s} at x {d}: {d} findings, want {d}\n", .{ site.rule, site.x, got, site.want });
        try testing.expectEqual(site.want, got);
        total[@intFromBool(std.mem.eql(u8, site.rule, "a.space"))] += got;
    }
    // Nothing else on either rule, and both ran per cell with reuse.
    var all: [2]u32 = .{ 0, 0 };
    for (0..both.hier.len()) |row| {
        const name = loaded.strings.resolve(both.hier.get(@intCast(row)).rule);
        if (std.mem.eql(u8, name, "a.width")) all[0] += 1;
        if (std.mem.eql(u8, name, "a.space")) all[1] += 1;
    }
    try testing.expectEqual(total, all);
    for (loaded.deck.drc.id.items, both.paths) |id, path| {
        const name = loaded.strings.resolve(id);
        if (std.mem.eql(u8, name, "a.width") or std.mem.eql(u8, name, "a.space")) try testing.expectEqual(hier_drc.Path.hierarchical, path);
    }
    try testing.expect(both.reused > 0);
}

test "a hole is found once per placement, inside a cell and between placements" {
    // Oracle: spec, hand-placed. On layer `a` (hole_area >= 20000 nm2): a
    // 300 nm frame RING around a 100 x 100 hole (10000 nm2: one finding at
    // the hole's centre) placed as drawn, turned a quarter, reflected, and
    // as a 3 x 1 array 1000 apart; a frame BIG around a 200 x 200 hole
    // (none); a hole closed only between a U-shaped cell and a bar cell
    // placed on it (one). Seven findings, each counted by report point
    // in a box around the hole; the flat run must agree, and the rule
    // must run per cell with reuse.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const ring = [_]struct { u16, u16, [4]i32 }{ .{ 1, 0, .{ 0, 0, 300, 100 } }, .{ 1, 0, .{ 0, 200, 300, 300 } }, .{ 1, 0, .{ 0, 100, 100, 200 } }, .{ 1, 0, .{ 200, 100, 300, 200 } } };
    const cells = [_]gds.Structure{
        .{ .name = "RING", .rects = &ring },
        .{ .name = "BIG", .rects = &.{ .{ 1, 0, .{ 0, 0, 400, 100 } }, .{ 1, 0, .{ 0, 300, 400, 400 } }, .{ 1, 0, .{ 0, 100, 100, 300 } }, .{ 1, 0, .{ 300, 100, 400, 300 } } } },
        .{ .name = "U", .rects = ring[0..1] ++ ring[2..4] },
        .{ .name = "CAP", .rects = &.{.{ 1, 0, .{ 0, 0, 300, 100 } }} },
        .{
            .name = "TOP",
            .refs = &.{
                .{ .cell = "RING", .at = .{ 0, 0 } },
                .{ .cell = "RING", .at = .{ 1300, 0 }, .quarter_turns = 1 },
                .{ .cell = "RING", .at = .{ 2000, 0 }, .array = .{ .cols = 3, .rows = 1, .col_step = .{ 1000, 0 }, .row_step = .{ 0, 1000 } } },
                .{ .cell = "BIG", .at = .{ 10000, 0 } },
                .{ .cell = "U", .at = .{ 20000, 0 } },
                .{ .cell = "CAP", .at = .{ 20000, 200 } },
                .{ .cell = "RING", .at = .{ 30000, 300 }, .reflect = true },
            },
        },
    };
    const loaded = try common.loadCells(a, &cells, common.test_deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    const sites = [_]struct { x: i64, want: u32 }{ .{ .x = 150, .want = 1 }, .{ .x = 1150, .want = 1 }, .{ .x = 2150, .want = 1 }, .{ .x = 3150, .want = 1 }, .{ .x = 4150, .want = 1 }, .{ .x = 10200, .want = 0 }, .{ .x = 20150, .want = 1 }, .{ .x = 30150, .want = 1 } };
    var total: u32 = 0;
    for (sites) |site| {
        var got: u32 = 0;
        for (0..both.hier.len()) |row| {
            const v = both.hier.get(@intCast(row));
            if (!std.mem.eql(u8, loaded.strings.resolve(v.rule), "a.hole")) continue;
            got += @intFromBool(@abs(v.at.x - site.x) <= 60 and v.at.y >= 100 and v.at.y <= 200);
        }
        try testing.expectEqual(site.want, got);
        total += got;
    }
    var all: u32 = 0;
    for (0..both.hier.len()) |row| all += @intFromBool(std.mem.eql(u8, loaded.strings.resolve(both.hier.get(@intCast(row)).rule), "a.hole"));
    try testing.expectEqual(@as(u32, 7), total);
    try testing.expectEqual(total, all);
    for (loaded.deck.drc.id.items, both.paths) |id, path| {
        if (std.mem.eql(u8, loaded.strings.resolve(id), "a.hole")) try testing.expectEqual(hier_drc.Path.hierarchical, path);
    }
    try testing.expect(both.reused > 0);
}

test "a merged derived figure's box reaches a placement none of its pieces comes near" {
    // Oracle: spec, worked by hand, and the differential. On `a`: cell P
    // draws (0, 0)..(100, 40), cell Q (0, 0)..(40, 400), cell R
    // (0, 0)..(40, 40); TOP places P at the origin, Q at (100, 0), where
    // it touches P, and R at (0, 200): 160 above P and 60 left of Q, past
    // the 50 of `aov.space` from both. `a_or_v` merges P and Q into one L
    // whose box (0, 0)..(140, 400) holds R's, so the flat run examines
    // exactly one pair and finds nothing; the rule must run per cell and
    // examine that pair too, though R's placement alone is isolated.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const cells = [_]gds.Structure{
        .{ .name = "P", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} },
        .{ .name = "Q", .rects = &.{.{ 1, 0, .{ 0, 0, 40, 400 } }} },
        .{ .name = "R", .rects = &.{.{ 1, 0, .{ 0, 0, 40, 40 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "P", .at = .{ 0, 0 } }, .{ .cell = "Q", .at = .{ 100, 0 } }, .{ .cell = "R", .at = .{ 0, 200 } } } },
    };
    const loaded = try common.loadCells(a, &cells, common.test_deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    for (loaded.deck.drc.id.items, both.paths, both.flat_runs) |id, path, run| {
        if (!std.mem.eql(u8, loaded.strings.resolve(id), "aov.space")) continue;
        try testing.expectEqual(hier_drc.Path.hierarchical, path);
        try testing.expectEqual(@as(u64, 1), run.examined);
        try testing.expectEqual(@as(u32, 0), run.violations);
    }
}

test "an edge pairs with an enclosing edge of another placement within the Euclidean limit" {
    // Oracle: spec, worked by hand, and the differential. Cell X draws `a`
    // (0, 0)..(40, 100), cell Y draws `b` (0, 0)..(20, 100); TOP places X
    // at the origin and Y at (-80, 0), 60 apart. KLayout's edge relation
    // pairs X's left edge (x = 0, `a` on its right) with Y's left edge
    // (x = -80, `b` on its right) 80 apart, under the 90 of
    // `e.euclid.far`: exactly one finding, and no other pair runs the
    // same way. The two placements are within the rule's halo but not
    // half of it, so the rule must run per cell and still see the pair.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const cells = [_]gds.Structure{
        .{ .name = "X", .rects = &.{.{ 1, 0, .{ 0, 0, 40, 100 } }} },
        .{ .name = "Y", .rects = &.{.{ 2, 0, .{ 0, 0, 20, 100 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "X", .at = .{ 0, 0 } }, .{ .cell = "Y", .at = .{ -80, 0 } } } },
    };
    const loaded = try common.loadCells(a, &cells, common.test_deck);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    var seen = false;
    for (loaded.deck.drc.id.items, both.paths, both.flat_runs) |id, path, run| {
        if (!std.mem.eql(u8, loaded.strings.resolve(id), "e.euclid.far")) continue;
        try testing.expectEqual(hier_drc.Path.hierarchical, path);
        try testing.expectEqual(@as(u32, 1), run.violations);
        seen = true;
    }
    try testing.expect(seen);
}

test "hierarchical DRC gives the same report on one thread and on four" {
    // Oracle: determinism. The same layouts on 1 and 4 CPU workers give
    // identical rows and runs.
    for (0..20) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 1000 + seed, .cells = 7, .layers = &common.test_layers });
        const loaded = try common.loadCells(a, cells, common.test_deck);
        const one = try common.runHier(a, &loaded, common.cpu(1));
        const four = try common.runHier(a, &loaded, common.cpu(4));
        const mixed: common.Both = .{ .flat = one.hier, .flat_runs = one.hier_runs, .hier = four.hier, .hier_runs = four.hier_runs, .paths = four.paths, .reused = 0, .expanded = 0 };
        try common.expectSame(&loaded.strings, &mixed);
        try testing.expectEqualSlices(hier_drc.Path, one.paths, four.paths);
    }
}

test "the route table sends exactly the local kinds per cell" {
    // Oracle: spec. The kinds the brief names local (width, spacing, notch,
    // area, enclosure, extension, overlap and their variants), the hole
    // area HIER-2 moved, the kinds HIER-2B moved (forbidden, wide,
    // attached and corner spacing, angle), the Euclidean enclosure D-A1
    // ported, the kinds on edge layers, the width table D-W added (its
    // maximal rectangles lie in one figure), its separation twin, and no other take a
    // hierarchical route; the table prints one line per kind.
    const local = [_][]const u8{ "min_width", "max_width", "cut_size", "notch", "min_spacing", "min_spacing_diff", "min_area", "min_enclosed_area", "min_enclosure", "noncoincident_enclosure", "full_width", "asymmetric_enclosure", "adjacent_enclosure", "min_extension", "overlap", "forbidden", "wide_dependent_spacing", "corner_to_corner", "attached_wide_spacing", "angle", "enclosure_euclidean", "edge_min_length", "edge_spacing", "edge_enclosure", "edge_width", "edge_facing_space", "edge_enclosure_euclidean", "width_table", "separation_euclidean" };
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try hier_drc.kinds.writeTable(&out.writer);
    var lines = std.mem.splitScalar(u8, out.written(), '\n');
    var count: u32 = 0;
    var per_cell: u32 = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        count += 1;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const name = words.next().?;
        const route = words.next().?;
        const is_local = for (local) |l| {
            if (std.mem.eql(u8, l, name)) break true;
        } else false;
        const runs_per_cell = std.mem.eql(u8, route, "figure") or std.mem.eql(u8, route, "reach");
        try testing.expectEqual(is_local, runs_per_cell);
        per_cell += @intFromBool(runs_per_cell);
    }
    try testing.expectEqual(@as(u32, @intCast(std.enums.values(@import("check").drc.Kind).len)), count);
    try testing.expectEqual(@as(u32, local.len), per_cell);
}
