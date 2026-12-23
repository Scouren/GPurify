//! LVS read by cell (`Inputs.lvs_by_cell`; report ids L22, S02; catalog
//! LVS-010): load reads the layout's hierarchy and keeps the reference as
//! read, flattening neither, and the run compares cell pair by cell pair,
//! past the flat readers' 2^28 cap; where the deck cannot be compared cell
//! by cell, load reads flat and says why.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const lvs = @import("check").lvs;
const gen = @import("hier_lvs_gen.zig");
const compare_test = @import("hier_lvs_compare.zig");
const gpa = testing.allocator;
const io = testing.io;

// ---- private ----

/// `gds` against `spice` under the generator's deck and `extra`, LVS
/// alone, read by cell when `by_cell`.
fn runLvs(arena: Allocator, gds: []const u8, spice: []const u8, extra: []const u8, by_cell: bool) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.spice", .data = spice });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = try std.mem.concat(arena, u8, &.{ gen.deck, extra }) });
    var diag: gpurify.RunDiagnostic = .{};
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .reference = &.{"t.spice"}, .lvs_by_cell = by_cell };
    return gpurify.run(gpa, arena, io, tmp.dir, inputs, .{ .checks = .{ .lvs = true } }, &.{}, &diag);
}

fn verdictOf(r: *const gpurify.Run) std.meta.Tag(lvs.Verdict) {
    return r.outputs.lvs.?.verdict;
}

/// The rule names of `r`'s rule runs, sorted.
fn runNames(arena: Allocator, r: *const gpurify.Run) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (r.outputs.runs.items) |run| try out.append(arena, r.loaded.strings.resolve(run.rule));
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return out.items;
}

/// `r`'s `lvs.unplaced_label` rows, each as text.
fn strays(arena: Allocator, r: *const gpurify.Run) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const v = &r.outputs.violations;
    for (0..v.len()) |row| {
        const x = v.get(@intCast(row));
        if (!std.mem.eql(u8, r.loaded.strings.resolve(x.rule), "lvs.unplaced_label")) continue;
        const subject = v.subjectOf(@intCast(row)).?;
        try out.append(arena, try std.fmt.allocPrint(arena, "{s} {s} {d} {d} {f}", .{ r.loaded.strings.resolve(subject.name), r.loaded.strings.resolve(subject.cell.?), x.at.x, x.at.y, x.measured }));
    }
    return out.items;
}

// ---- tests ----

test "read by cell, a random hierarchy gets the verdict and the pair table of the run that flattens" {
    // Oracle: the same run with load flattening both sides, whose
    // comparison `lvs hierarchical` then makes cell by cell on the
    // flattened load's hierarchy, and the flat deck's comparison: the same
    // verdict, the same pair rows with the same verdicts. Read by cell,
    // load built no flat store and the reference recorded no placement
    // (flattening records one per instance it expands).
    for (0..6) |seed| for ([_]bool{ false, true }) |overlaps| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const d = try gen.generate(arena, .{ .seed = seed, .overlaps = overlaps });
        const bytes = try gen.layout(arena, &d);
        const spice = try gen.spice(arena, &d);
        const by = try runLvs(arena, bytes, spice, "lvs hierarchical\n", true);
        const usual = try runLvs(arena, bytes, spice, "lvs hierarchical\n", false);
        const flat = try runLvs(arena, bytes, spice, "", false);
        try testing.expect(by.loaded.hierarchy != null);
        try testing.expectEqual(null, by.loaded.by_cell_because);
        try testing.expectEqual(0, by.loaded.store.polyCount());
        try testing.expectEqual(0, by.loaded.reference.?.placements.items.len);
        try testing.expect(usual.loaded.reference.?.placements.items.len > 0);
        try testing.expectEqual(verdictOf(&flat), verdictOf(&by));
        try testing.expectEqual(verdictOf(&usual), verdictOf(&by));
        const a = by.outputs.lvs_cells.?;
        const b = usual.outputs.lvs_cells.?;
        try testing.expectEqual(b.traced.len, a.traced.len);
        for (a.traced, b.traced) |x, y| try testing.expectEqual(@as(std.meta.Tag(lvs.Verdict), y.verdict), @as(std.meta.Tag(lvs.Verdict), x.verdict));
        if (!overlaps) try testing.expectEqual(.match, verdictOf(&by));
    };
}

test "read by cell, every layout check the deck enables is a refused rule run by name, and the stage says why" {
    // Oracle: the run that flattens, which runs the layout checks: the
    // rule runs it records for LVS are, by name, the ones the run read by
    // cell refuses, each refused and examining nothing, floating nets
    // among them; the stage is refused naming them, and the comparison's
    // verdict is the same.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try gen.generate(arena, .{ .seed = 3, .overlaps = false });
    const bytes = try gen.layout(arena, &d);
    const spice = try gen.spice(arena, &d);
    const by = try runLvs(arena, bytes, spice, "lvs hierarchical\n", true);
    const usual = try runLvs(arena, bytes, spice, "lvs hierarchical\n", false);
    const refused = try runNames(arena, &by);
    try testing.expectEqualDeep(try runNames(arena, &usual), refused);
    for (by.outputs.runs.items) |r| try testing.expectEqual(.refused, std.meta.activeTag(r.outcome));
    try testing.expect(by.outputs.runs.items.len > 0);
    var floating = false;
    for (refused) |name| floating = floating or std.mem.eql(u8, name, "lvs.floating_net");
    try testing.expect(floating);
    const why = by.summary.lvs.refused;
    try testing.expect(std.mem.indexOf(u8, why, "lvs.floating_net") != null);
    try testing.expect(std.mem.endsWith(u8, why, "need the flat extraction; read by cell"));
    try testing.expectEqual(verdictOf(&usual), verdictOf(&by));
    try testing.expect(!by.summary.passed());
}

test "read by cell, nested arrays past 2^28 transistors compare through the run in bounded memory" {
    // Oracle: arithmetic on the drawing (compare_test.nestedArrays: 2^29
    // transistors, a reference the flat reader refuses as too large) and
    // the run that flattens, which refuses the layout's 2^31 polygons. Read by cell, the run
    // compares each of the 15 pairs once, all matching, under 128 MiB.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const nested = try compare_test.nestedArrays(arena);
    const r = try runLvs(arena, nested.gds, nested.spice, "lvs hierarchical\n", true);
    try testing.expectEqual(.match, verdictOf(&r));
    const c = r.outputs.lvs_cells.?;
    try testing.expectEqual(compare_test.nested_levels + 1, c.traced.len);
    for (c.traced) |t| try testing.expectEqual(.match, @as(std.meta.Tag(lvs.Verdict), t.verdict));
    try testing.expect(arena_state.queryCapacity() < 128 << 20);
    var flat_state: std.heap.ArenaAllocator = .init(gpa);
    defer flat_state.deinit();
    try testing.expectError(error.TooManyPolygons, runLvs(flat_state.allocator(), nested.gds, nested.spice, "lvs hierarchical\n", false));
}

test "asked by cell, a deck the comparison cannot honour cell by cell loads flat and says why" {
    // Oracle: the deck language's spec for `lvs hierarchical`
    // (docs/src/reference/deck/lvs-controls.md): without it, or with a
    // statement that reads across cells, the comparison is flat, so load
    // reads flat as unasked, and the run's verdict is the flat one.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try gen.generate(arena, .{ .seed = 1, .overlaps = false });
    const bytes = try gen.layout(arena, &d);
    const spice = try gen.spice(arena, &d);
    for ([_]struct { []const u8, []const u8 }{
        .{ "", "the deck does not state `lvs hierarchical`" },
        .{ "lvs hierarchical\nlvs ports_by_name\n", "lvs ports_by_name" },
        .{ "lvs hierarchical\nlayer bare = diff not (nsdm or psdm)\nunwritten d.unread bare devices [\"d\"]\n", "names a derived layer, which only the flat layout holds" },
    }) |c| {
        const r = try runLvs(arena, bytes, spice, c[0], true);
        try testing.expectEqual(null, r.loaded.hierarchy);
        try testing.expect(std.mem.indexOf(u8, r.loaded.by_cell_because.?, c[1]) != null);
        try testing.expect(r.loaded.store.polyCount() > 0);
        try testing.expectEqual(.match, verdictOf(&r));
    }
}

test "read by cell, a label on no shape gives the rows and the lost name of the flat run" {
    // Oracle: the flat run of the same layout, reference and deck, which
    // binds the root's texts on its flat shapes: the same warnings and the
    // same names no net carries. The verdict, each way, is that of the
    // layout without those texts. One stray text repeats a placed name, one
    // is a port's only text, moved off its net.
    var lost: usize = 0;
    var compared: u32 = 0;
    for (0..12) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const d = try gen.generate(arena, .{ .seed = seed, .overlaps = false });
        const spice = try gen.spice(arena, &d);
        const texts = &d.cells[d.cells.len - 1].texts;
        if (texts.items.len < 2) continue;
        compared += 1;
        const first = texts.items[0];
        if (seed % 2 == 0) _ = texts.orderedRemove(0);
        const without = try gen.layout(arena, &d);
        try texts.append(arena, .{ first[0], first[1], -900_000, -900_000, texts.items[texts.items.len - 1][4] });
        if (seed % 2 == 0) try texts.append(arena, .{ first[0], first[1], -800_000, -900_000, first[4] });
        const bytes = try gen.layout(arena, &d);
        const by = try runLvs(arena, bytes, spice, "lvs hierarchical\n", true);
        const flat = try runLvs(arena, bytes, spice, "", false);
        try testing.expect(by.loaded.hierarchy != null);
        try testing.expectEqual(verdictOf(&try runLvs(arena, without, spice, "lvs hierarchical\n", true)), verdictOf(&by));
        try testing.expectEqual(verdictOf(&try runLvs(arena, without, spice, "", false)), verdictOf(&flat));
        const want = try strays(arena, &flat);
        try testing.expectEqual(@as(usize, if (seed % 2 == 0) 2 else 1), want.len);
        try testing.expectEqualDeep(want, try strays(arena, &by));
        try testing.expectEqual(flat.outputs.lost.len, by.outputs.lost.len);
        for (flat.outputs.lost, by.outputs.lost) |w, g| {
            try testing.expectEqualStrings(flat.loaded.strings.resolve(w.name), by.loaded.strings.resolve(g.name));
            try testing.expectEqualStrings(w.why, g.why);
        }
        lost += flat.outputs.lost.len;
    }
    try testing.expect(compared >= 4 and lost >= 2);
}
