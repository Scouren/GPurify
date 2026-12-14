//! Derived figures numbered without the flat store
//! (`hier_drc.numbering`), worked by hand: a figure with holes beside
//! derived layers below it; ihp_sg13g2's tie rules, whose chain is the
//! deepest a rule reads per cell; and a frame that cannot compute a
//! derived layer, which fails closed.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const LayerId = geom.LayerId;
const check = @import("check");
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

// ---- private ----

/// One DRC-only run of `cells` under `deck` as the CLI runs it: its JSON
/// report, and whether it left out the flat store.
fn runJson(a: Allocator, cells: []const gds.Structure, deck: []const u8, mode: hier_drc.Mode) !struct { json: []const u8, flatless: bool } {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &.{}, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return .{ .json = out.written(), .flatless = r.loaded.hierarchy != null };
}

/// Rule `name`'s row in `loaded`'s deck.
fn ruleAt(loaded: *const gpurify.Loaded, name: []const u8) u32 {
    for (loaded.deck.drc.id.items, 0..) |id, at| {
        if (std.mem.eql(u8, loaded.strings.resolve(id), name)) return @intCast(at);
    }
    unreachable;
}

// ---- tests ----

test "a derived figure with a hole is numbered without the flat store as the flat store numbers it" {
    // Oracle: spec, worked by hand, and the differential (JSON bytes). Cell
    // RING draws a 200 x 200 square ring of `a`, 50 wide, as four
    // rectangles, under one `b` square, so `ab` (`a and b`) has one figure
    // of two rings, an outer and a hole; TOP places it three times, the
    // last 20 right of the second, under the 30 of `ab.space`, which pairs
    // their facing sides. Every derived polygon layer below `ab` is empty
    // or counted, and those above it come after the hole's row, so the
    // shape numbers in both findings are found cell by cell; the run must
    // leave the flat store out and report the flat run's bytes.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "RING", .rects = &.{ .{ 1, 0, .{ 0, 0, 200, 50 } }, .{ 1, 0, .{ 0, 150, 200, 200 } }, .{ 1, 0, .{ 0, 50, 50, 150 } }, .{ 1, 0, .{ 150, 50, 200, 150 } }, .{ 2, 0, .{ 0, 0, 200, 200 } } } },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "RING", .at = .{ 0, 0 } }, .{ .cell = "RING", .at = .{ 1000, 0 } }, .{ .cell = "RING", .at = .{ 1220, 0 } } } },
    };
    const flat = try runJson(a, &cells, common.local_deck, .flat);
    const hier = try runJson(a, &cells, common.local_deck, .hierarchical);
    try testing.expect(!flat.flatless and hier.flatless);
    try testing.expectEqualStrings(flat.json, hier.json);
    // The pair is there to be named.
    try testing.expect(std.mem.indexOf(u8, flat.json, "\"ab.space\"") != null);
}

test "an arrayed figure below the numbered ones is counted per element from the result tree" {
    // Oracle: spec, worked by hand, and the differential (JSON bytes).
    // TOP arrays RING (one `ab_counted` figure of two rings, an outer and
    // a hole) four times at a pitch of 400, isolated, so its elements
    // reuse RING's result, and places T, a 30-wide bar of `a` alone, far
    // away. `ab_counted` is read by no rule, so it is counted from the
    // result tree: 4 elements of 2 rings, 8 rows, before every derived
    // figure above it. The bar's `a_not_b` figure, under the 40 of
    // `anb.width`, is named after them.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "RING", .rects = &.{ .{ 1, 0, .{ 0, 0, 200, 50 } }, .{ 1, 0, .{ 0, 150, 200, 200 } }, .{ 1, 0, .{ 0, 50, 50, 150 } }, .{ 1, 0, .{ 150, 50, 200, 150 } }, .{ 2, 0, .{ 0, 0, 200, 200 } } } },
        .{ .name = "T", .rects = &.{.{ 1, 0, .{ 0, 0, 30, 100 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "RING", .array = .{ .cols = 4, .rows = 1, .col_step = .{ 400, 0 }, .row_step = .{ 0, 400 } } }, .{ .cell = "T", .at = .{ 3000, 0 } } } },
    };
    const flat = try runJson(a, &cells, common.local_deck, .flat);
    const hier = try runJson(a, &cells, common.local_deck, .hierarchical);
    try testing.expect(!flat.flatless and hier.flatless);
    try testing.expectEqualStrings(flat.json, hier.json);
    try testing.expect(std.mem.indexOf(u8, flat.json, "\"anb.width\"") != null);
}

test "ihp_sg13g2's tie rules run per cell over a chain deeper than seven layers and report what flat DRC reports" {
    // Oracle: spec, worked by hand, and the differential. On ihp_sg13g2
    // (`Activ` 1/0, `pSD` 14/0, `NWell` 31/0): cell NT is an Activ bar
    // 400 x 100 in NWell whose right half is under pSD, so its left half
    // is an n-tap abutting a p+ diffusion (`ntap_abutted`), 200 x 100 =
    // 0.02 um2, under the 0.09 of pSD.g.NWellTie; cell ST is the same
    // without NWell and its left half under pSD, so its left half is a
    // p-tap abutting an n+ diffusion (`ptap_abutted`), also 0.02 um2.
    // Cell A is a bare Activ bar 300 x 100 in NWell and cell P a pSD
    // square, placed over A's right half: the abutted tie of 150 x 100
    // exists only where they meet. TOP places NT twice, ST once and A with
    // P once: NWellTie finds 3, SubstrateTie 1, each rule per cell.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const nwell = .{ 31, 0, .{ -500, -500, 900, 600 } };
    const cells = [_]gds.Structure{
        .{ .name = "NT", .rects = &.{ .{ 1, 0, .{ 0, 0, 400, 100 } }, .{ 14, 0, .{ 200, -50, 450, 150 } }, nwell } },
        .{ .name = "ST", .rects = &.{ .{ 1, 0, .{ 0, 0, 400, 100 } }, .{ 14, 0, .{ -50, -50, 200, 150 } } } },
        .{ .name = "A", .rects = &.{ .{ 1, 0, .{ 0, 0, 300, 100 } }, nwell } },
        .{ .name = "P", .rects = &.{.{ 14, 0, .{ 0, -50, 200, 150 } }} },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "NT", .at = .{ 0, 0 } }, .{ .cell = "NT", .at = .{ 5000, 0 } }, .{ .cell = "ST", .at = .{ 0, 5000 } }, .{ .cell = "A", .at = .{ 10000, 0 } }, .{ .cell = "P", .at = .{ 10150, 0 } } } },
    };
    const loaded = try common.loadCells(a, &cells, gpurify.pdks.ihp_sg13g2);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    for ([_][]const u8{ "pSD.g.NWellTie", "pSD.g.SubstrateTie" }, [_]u32{ 3, 1 }) |name, want| {
        const at = ruleAt(&loaded, name);
        try testing.expectEqual(hier_drc.Path.hierarchical, both.paths[at]);
        try testing.expectEqual(want, both.flat_runs[at].violations);
    }
}

test "a frame that cannot compute a derived layer stops the evaluation, as the flat run refuses the rule" {
    // Oracle: spec. `ext` extends `a`'s edges into boxes, which a slanted
    // edge cannot make (`NotRectilinear`). Cell S has a 45-degree triangle
    // on `a`, cell R a square; TOP places them far apart. The flat run
    // leaves `ext` uncomputed and refuses `ext.space`; an evaluation of it
    // per cell computes `ext` in R's frame but not in S's, and must stop
    // (`FallBack`) rather than report R's frame alone. With S gone it
    // runs, and finds as many as the flat run.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const deck =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer ext = a.edges().extended(begin: 0nm, end: 0nm, out: 10nm, in: 0nm)
        \\rule ext.space space(ext) >= 30nm
        \\
    ;
    const square = gds.Structure{ .name = "R", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 100 } }} };
    const slanted = gds.Structure{ .name = "S", .polys = &.{.{ 1, 0, &.{ .{ 0, 0 }, .{ 100, 0 }, .{ 0, 100 } } }} };
    const with_s = [_]gds.Structure{ square, slanted, .{ .name = "TOP", .refs = &.{ .{ .cell = "R", .at = .{ 0, 0 } }, .{ .cell = "S", .at = .{ 5000, 0 } } } } };
    const without_s = [_]gds.Structure{ square, .{ .name = "TOP", .refs = &.{.{ .cell = "R", .at = .{ 0, 0 } }} } };
    for ([_][]const gds.Structure{ &with_s, &without_s }, [_]bool{ true, false }) |cells, uncomputed| {
        const loaded = try common.loadCells(a, cells, deck);
        const rs = &loaded.deck.drc;
        const table = &loaded.deck.deck.layers;
        const at = ruleAt(&loaded, "ext.space");
        const ext = check.drc.rule_layers.layersOf(rs.get(at)).main[0].?;
        try testing.expectEqual(uncomputed, loaded.store.isUncomputed(ext));
        var hs: geom.hier.HierStore = .empty;
        defer hs.deinit(gpa);
        try testing.expect(try hier_drc.prepare(gpa, &loaded, &hs));
        var one: check.drc.RuleSet = .{ .first_derived = rs.first_derived };
        try one.push(a, rs.id.items[at], rs.get(at), .@"error");
        const edges = table.operands(ext)[0];
        const derived = [_]LayerId{ edges, ext };
        const drawn = table.operands(edges);
        var e = try hier_drc.cells.Eval.init(a, &hs, common.cpu(1), &one, hs.layer_count, drawn, 30);
        e.deriving(&derived, table);
        const top = e.top();
        if (uncomputed) {
            try testing.expectError(error.FallBack, top);
        } else {
            const both = try common.runBoth(a, &loaded, .cpu);
            try testing.expectEqual(e.results.items[try top].total, both.flat_runs[at].violations);
        }
    }
}
