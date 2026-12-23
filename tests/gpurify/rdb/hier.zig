//! Markers under hierarchical DRC (gap report F02 with the hierarchy's
//! contract): the per-cell path gives every finding the marker the flat
//! run gives it, and the results database, in both formats, is the same
//! file in either mode. The flat run is the oracle: it reads the flattened
//! store and never the hierarchy. Measure rules run on the flat store in
//! both modes and draw no marker: their items are points.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const report = check.report;
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const common = @import("../hier_common.zig");
const gpa = testing.allocator;
const rdb = gpurify.@"export".rdb;

/// The hierarchy suite's deck plus two measure rules on `a`.
const measure_deck = common.test_deck ++
    \\rule m.area measure(figures(a), require: area >= 5000nm2)
    \\rule m.space measure(pairs(a; within: 50nm), require: space >= 50nm)
    \\
;

// ---- private ----

/// Both runs' marker tables, sorted canonically, are equal, the rows they
/// mark equal too; returns how many rules ran per cell and the markers.
fn expectSameMarkers(arena: Allocator, loaded: *const gpurify.Loaded) !struct { u32, usize } {
    const rs = &loaded.deck.drc;
    const device = common.cpu(1);
    var flat: report.Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    try check.drc.runWith(arena, device, null, rs, &loaded.store, null, .{ .markers = true }, &flat, &runs);
    try flat.sortCanonical(arena);
    var hier: report.Violations = .{};
    var trace: hier_drc.Trace = .{ .paths = try arena.alloc(hier_drc.Path, rs.len()) };
    // The run's own path: the hierarchy prepared once, then the rules.
    var hs: geom.hier.HierStore = .empty;
    defer hs.deinit(gpa);
    const usable = try hier_drc.prepare(gpa, loaded, &hs);
    try hier_drc.run(arena, gpa, device, null, rs, loaded, if (usable) &hs else null, null, .{ .markers = true }, &hier, &runs, &trace);
    try hier.sortCanonical(arena);
    try testing.expectEqual(flat.len(), hier.len());
    for (0..flat.len()) |row| try testing.expectEqualDeep(flat.get(@intCast(row)), hier.get(@intCast(row)));
    try testing.expectEqualSlices(u32, flat.marker_row.items, hier.marker_row.items);
    try testing.expectEqualSlices(report.MarkerShape, flat.marker_shape.items, hier.marker_shape.items);
    try testing.expectEqualSlices(u32, flat.marker_start.items, hier.marker_start.items);
    try testing.expectEqualSlices(@TypeOf(flat.marker_points.items[0]), flat.marker_points.items, hier.marker_points.items);
    var per_cell: u32 = 0;
    for (trace.paths) |p| per_cell += @intFromBool(p == .hierarchical);
    return .{ per_cell, flat.marker_row.items.len };
}

/// The results database of a DRC run in `mode`, markers asked for: the
/// `.lyrdb` then the ASCII file, and how many findings the measure rules
/// (ids `m.*`) gave; each must have no marker.
fn databases(arena: Allocator, loaded: *const gpurify.Loaded, mode: hier_drc.Mode) !struct { [2][]const u8, u32 } {
    var extract_diag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(gpa, arena, loaded, &extract_diag);
    var outputs: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(gpa, arena, loaded, &extracted, .{ .checks = .{ .drc = true }, .device = common.cpu(1), .drc_mode = mode, .markers = true }, &outputs);
    const rep: rdb.Report = .{ .top = "TOP", .grid = loaded.grid, .strings = &loaded.strings, .rules = &loaded.deck.deck.rules, .layers = &loaded.deck.deck.layers, .runs = outputs.runs.items, .violations = &outputs.violations };
    var w: [2]std.Io.Writer.Allocating = .{ .init(arena), .init(arena) };
    try rdb.writeLyrdb(arena, &w[0].writer, &rep, null);
    try rdb.writeAscii(arena, &w[1].writer, &rep);
    var measured: u32 = 0;
    const v = &outputs.violations;
    for (0..v.len()) |row| {
        if (!std.mem.startsWith(u8, loaded.strings.resolve(v.get(@intCast(row)).rule), "m.")) continue;
        try testing.expectEqual(null, v.markerOf(@intCast(row)));
        measured += 1;
    }
    return .{ .{ w[0].written(), w[1].written() }, measured };
}

/// Both checks on one layout; how many rules ran per cell, the markers,
/// and the measure rules' findings.
fn expectSameLayout(arena: Allocator, loaded: *const gpurify.Loaded) !struct { u32, usize, u32 } {
    const got = try expectSameMarkers(arena, loaded);
    const flat = try databases(arena, loaded, .flat);
    const hier = try databases(arena, loaded, .hierarchical);
    try testing.expectEqualStrings(flat[0][0], hier[0][0]);
    try testing.expectEqualStrings(flat[0][1], hier[0][1]);
    try testing.expectEqual(flat[1], hier[1]);
    return .{ got[0], got[1], flat[1] };
}

// ---- tests ----

test "hierarchical DRC marks every finding as flat DRC does, and writes the same database" {
    // Oracle: differential against the flat run, on 20 seeded hierarchies
    // (60 under -Dslow-tests)
    // under the hierarchy suite's deck (every orientation, magnification
    // 2, arrays, shapes crossing cell boundaries; half crowded, half
    // spread out) and on two synthetic benchmark layouts: the marker
    // tables are equal entry for entry, and the `.lyrdb` and ASCII files
    // byte for byte. Rules must have run per cell and drawn markers, or
    // the comparison proves nothing. The two measure rules added to the
    // deck find something and mark nothing, in either mode.
    var per_cell: u64 = 0;
    var marked: u64 = 0;
    var measured: u64 = 0;
    const seeds: u32 = if (paths.slow_tests) 60 else 20;
    for (0..seeds) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const spread: i32 = if (seed % 2 == 0) 4 else 20;
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = spread });
        const loaded = try common.loadCells(a, cells, measure_deck);
        const got = expectSameLayout(a, &loaded) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
        per_cell += got[0];
        marked += got[1];
        measured += got[2];
    }
    for ([_]u64{ 1, 2 }) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const s = try testgen.synth.generate(a, .{ .seed = seed, .shapes = if (paths.slow_tests) 20_000 else 5_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try testgen.synth.scripts.deckText(&deck.writer, s.window);
        const loaded = try common.loadCells(a, s.cells, deck.written());
        const got = try expectSameLayout(a, &loaded);
        // Width, space, enclosure and area ran per cell.
        try testing.expectEqual(@as(u32, 4), got[0]);
        marked += got[1];
    }
    try testing.expect(per_cell >= seeds * 15 / 2);
    try testing.expect(marked >= if (paths.slow_tests) 1000 else 300);
    try testing.expect(measured > 0);
}
