//! Cell selections (`in_cells`, `not_in_cells`) per cell
//! (`hier_drc.select`): a cell's shapes are in or out by its own name and
//! every name above it, so its result depends on its placement path.
//! Worked by hand on a cell placed both under a matching cell (two levels
//! down) and not, across the two, and under a matching root; then random
//! hierarchies whose patterns name cells at every level, compared with
//! the flat run's rows and its report's bytes without the flat store.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const gds = testgen.gds;
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// `L` draws `a` 100 x 40 nm at the origin; `MID` places it, `SEL`
/// places `MID`: an `L` under `SEL` is two levels below the match.
const leaf = gds.Structure{ .name = "L", .rects = &.{.{ 1, 0, .{ 0, 0, 100, 40 } }} };
const mid = gds.Structure{ .name = "MID", .refs = &.{.{ .cell = "L", .at = .{ 0, 0 } }} };
const sel = gds.Structure{ .name = "SEL", .refs = &.{.{ .cell = "MID", .at = .{ 0, 0 } }} };

// ---- private ----

/// The random hierarchies' deck: selections naming cells `C<i>`, `C<j>`
/// and `C<k>`, read directly, under derived layers and beside a derived
/// layer stored before them (`ab`, whose figures their numbers count, and
/// which `in_ab`'s residues derive before appending `a_in`).
fn randomDeck(a: Allocator, i: usize, j: usize, k: usize) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer b = gds(2, 0)
        \\layer v = gds(3, 0)
        \\layer ab = a and b
        \\layer a_in = a.in_cells("C{d}", "C{d}")
        \\layer a_out = a.not_in_cells("C{d}", "C{d}")
        \\layer b_in = b.in_cells("C{d}")
        \\layer a_out_b = a_out not b
        \\layer mix = (a.not_in_cells("C{d}") not v) and b
        \\layer in_ab = a_in or ab
        \\rule a_in.width width(a_in) >= 50nm
        \\rule a_out.space space(a_out) >= 40nm
        \\rule a_in.b_in.enc enclosure(a_in, b_in) >= 10nm
        \\rule a_out_b.width width(a_out_b) >= 45nm
        \\rule ab.space space(ab) >= 30nm
        \\rule mix.forbidden forbidden(mix)
        \\rule v.a_in.enc enclosure(v, a_in) >= 5nm
        \\rule in_ab.width width(in_ab) >= 35nm
        \\
    , .{ i, j, i, j, k, k });
}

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

// ---- tests ----

test "a selection keeps a cell's shapes by the cells above it, two levels up" {
    // Oracle: spec, worked by hand, and the differential. TOP places `L`
    // directly at (0, 1000) and `SEL` at (0, 0) and (1000, 0), so two
    // `L`s sit under `SEL` (through `MID`) and one does not. Each `L` is
    // 40 wide: `width(a.in_cells("SEL")) >= 50nm` flags the two, the
    // `not_in_cells` twin the one. By the root's name every `L` is in.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const top = gds.Structure{ .name = "TOP", .refs = &.{ .{ .cell = "L", .at = .{ 0, 1000 } }, .{ .cell = "SEL", .at = .{ 0, 0 } }, .{ .cell = "SEL", .at = .{ 1000, 0 } } } };
    const cells = [_]gds.Structure{ leaf, mid, sel, top };
    const deck =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer a_in = a.in_cells("{s}")
        \\layer a_out = a.not_in_cells("{s}")
        \\rule a_in.width width(a_in) >= 50nm
        \\rule a_out.width width(a_out) >= 50nm
        \\
    ;
    const by_sel = try std.fmt.allocPrint(a, deck, .{ "SEL", "SEL" });
    try testing.expectEqualSlices(u32, &.{ 2, 1 }, try counts(a, &cells, by_sel));
    const by_root = try std.fmt.allocPrint(a, deck, .{ "TOP", "TOP" });
    try testing.expectEqualSlices(u32, &.{ 3, 0 }, try counts(a, &cells, by_root));
    const flat = try runJson(a, &cells, by_sel, .flat);
    const hier = try runJson(a, &cells, by_sel, .hierarchical);
    try testing.expect(hier.flatless);
    try testing.expectEqualStrings(flat.json, hier.json);
}

test "a pair across a selected and an unselected placement is the selection's only when both are in" {
    // Oracle: spec, worked by hand, and the differential. TOP places `L`
    // directly at x = 0 and `SEL` at x = 130 and x = 260: three `L`s in a
    // row, 30 apart. `space(a) >= 40nm` flags both gaps; the
    // `not_in_cells("SEL")` layer holds only the first `L`, so no pair;
    // the `in_cells` layer the two under `SEL`, so the second gap alone.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const top = gds.Structure{ .name = "TOP", .refs = &.{ .{ .cell = "L", .at = .{ 0, 0 } }, .{ .cell = "SEL", .at = .{ 130, 0 } }, .{ .cell = "SEL", .at = .{ 260, 0 } } } };
    const cells = [_]gds.Structure{ leaf, mid, sel, top };
    const deck =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer a_out = a.not_in_cells("SEL")
        \\layer a_in = a.in_cells("SEL")
        \\rule a.space space(a) >= 40nm
        \\rule a_out.space space(a_out) >= 40nm
        \\rule a_in.space space(a_in) >= 40nm
        \\
    ;
    try testing.expectEqualSlices(u32, &.{ 2, 0, 1 }, try counts(a, &cells, deck));
}

test "selections naming cells at every level run per cell and report what flat DRC reports" {
    // Oracle: differential against the flat run, row by row, on 42 random
    // hierarchies whose patterns name each of the seven cells in turn,
    // roots included; every rule runs per cell (no slanted edges).
    var findings: u64 = 0;
    for (0..42) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 9300 + seed, .cells = 7, .layers = &common.test_layers, .spread = if (seed % 2 == 0) 4 else 20 });
        const deck = try randomDeck(a, seed % 7, (seed / 7 + 3) % 7, 6 - seed % 4);
        const got = counts(a, cells, deck) catch |err| {
            std.debug.print("seed {d}\n", .{9300 + seed});
            return err;
        };
        for (got) |c| findings += c;
    }
    try testing.expect(findings >= 42);
}

test "selections build no flat store and report the flat run's bytes" {
    // Oracle: differential against the flat run, as JSON report bytes, on
    // 21 random hierarchies, every one of which the hierarchical run
    // checks without the flat store: each selection and each derived
    // layer above one is numbered from the hierarchy alone.
    for (0..21) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 9400 + seed, .cells = 7, .layers = &common.test_layers, .spread = if (seed % 2 == 0) 4 else 20 });
        const deck = try randomDeck(a, seed % 7, (seed + 4) % 7, 6 - seed % 3);
        const flat = try runJson(a, cells, deck, .flat);
        const hier = try runJson(a, cells, deck, .hierarchical);
        testing.expect(hier.flatless) catch |err| {
            std.debug.print("seed {d}\n", .{9400 + seed});
            return err;
        };
        try testing.expectEqualStrings(flat.json, hier.json);
    }
}
