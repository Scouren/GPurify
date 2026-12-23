//! An OASIS layout checks as its GDSII source does: every DRC corpus case,
//! written as OASIS by GPurify, gives the same `all --format json` report
//! bytes as the case's GDSII, and `fill` writes a layout OASIS or GDSII by
//! its output's name and runs on either. With `-Dcomparison-tests=true`,
//! klayout.zig compares GPurify's OASIS with KLayout's both ways.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const fixtures = @import("../fixtures.zig");
const gpa = testing.allocator;
const io = testing.io;

const deck = "tests/fixtures/params.deck";

/// A 10 um die, density over met1 and its fill, and the fill line.
const fill_deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer fill1 = gds(1, 1)
    \\layer die = gds(3, 0)
    \\layer m1all = met1 or fill1
    \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3
    \\rule f.s space(fill1) >= 1um
    \\fill fill1 for m1all size 1um space 1um keep 1um avoid [met1]
    \\
;

// ---- private ----

/// The JSON report of every check of `deck_path` on the layout `bytes`,
/// named `layout` in its header whatever its format, so two formats
/// compare byte for byte.
fn report(arena: Allocator, root: std.Io.Dir, deck_path: []const u8, layout: []const u8, bytes: []const u8) ![]const u8 {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    const ra = run_arena.allocator();
    const inputs: gpurify.Inputs = .{ .layout = layout, .deck = deck_path };
    var diag: gpurify.RunDiagnostic = .{};
    const loaded = try gpurify.loadBytes(gpa, ra, io, root, inputs, bytes, &.{}, &diag.load);
    const extracted = try gpurify.extract(gpa, ra, &loaded, &diag.extract);
    var outputs: gpurify.Outputs = .{};
    const summary = try gpurify.runChecks(gpa, ra, &loaded, &extracted, .{ .checks = .all }, &outputs);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = deck_path, .layout_path = layout };
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &loaded.strings, &loaded.deck.deck.layers, loaded.grid, &outputs.violations, &outputs.waived, outputs.runs.items, outputs.run_domain.items, outputs.refusals.items, summary);
    return out.written();
}

// ---- tests ----

test {
    if (paths.comparison_tests) _ = @import("klayout.zig");
}

test "every DRC case reports the same bytes from its OASIS as from its GDSII" {
    // Oracle: round trip with the GDSII reader as the reference: the report
    // is a function of the flattened store, so GDSII → GPurify's OASIS
    // writer → the OASIS reader must give the GDSII run's report byte for
    // byte (PolyIds, rule order, string ids and all).
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var checked: usize = 0;
    for (try fixtures.cases(arena, root, "expectations.json")) |case| {
        if (!std.mem.eql(u8, case.domain, "drc")) continue;
        const layout = try std.fmt.allocPrint(arena, "tests/fixtures/drc/{s}.gds", .{case.id});
        const stream = try root.readFileAlloc(io, layout, arena, .unlimited);
        var diag: ingest.gds.Diagnostic = .{};
        const oasis = try ingest.oasis.fromGds(arena, stream, &diag);
        const want = try report(arena, root, deck, layout, stream);
        const got = try report(arena, root, deck, layout, oasis);
        if (!std.mem.eql(u8, want, got)) {
            std.debug.print("{s}: the OASIS report differs\n--- GDSII\n{s}\n--- OASIS\n{s}\n", .{ case.id, want, got });
            return error.TestExpectedEqual;
        }
        checked += 1;
    }
    try testing.expect(checked >= 90);
}

test "fill writes OASIS for an .oas output and keeps an OASIS input OASIS" {
    // Oracle: the output's name rule (layout_file.zig) with the GDSII path
    // as the reference: a fill written as `.oas` is OASIS and reports what
    // the same fill written as `.gds` reports; the OASIS file filled again
    // stays OASIS, and naming a `.gds` output for it is refused.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = ingest.gds.fixture;
    const die: fixture.Boundary = .{ .layer = 3, .datatype = 0, .xs = &.{ 0, 10_000, 10_000, 0 }, .ys = &.{ 0, 0, 10_000, 10_000 } };
    const met1: fixture.Boundary = .{ .layer = 1, .datatype = 0, .xs = &.{ 0, 2_000, 2_000, 0 }, .ys = &.{ 0, 0, 10_000, 10_000 } };
    try tmp.dir.writeFile(io, .{ .sub_path = "in.gds", .data = try fixture.library(arena, &.{.{ .name = "TOP", .boundaries = &.{ die, met1 } }}, 1e-9) });
    try tmp.dir.writeFile(io, .{ .sub_path = "test.deck", .data = fill_deck });
    var counts: std.ArrayList(gpurify.fill.Filled) = .empty;
    var diag: gpurify.fill.Diagnostic = .{};
    const filled = try gpurify.fill.fillGds(gpa, arena, io, tmp.dir, .{ .layout = "in.gds", .deck = "test.deck" }, &.{}, .{}, &counts, &diag);
    try testing.expect(counts.items[0].squares.len > 0);
    var gdiag: ingest.gds.Diagnostic = .{};
    const as_gds = try gpurify.layout_file.encode(arena, filled, "out.gds", &gdiag);
    const as_oas = try gpurify.layout_file.encode(arena, filled, "out.oas", &gdiag);
    try testing.expect(!ingest.oasis.isOasis(as_gds) and ingest.oasis.isOasis(as_oas));
    try testing.expectEqualStrings(try report(arena, tmp.dir, "test.deck", "out", as_gds), try report(arena, tmp.dir, "test.deck", "out", as_oas));
    try tmp.dir.writeFile(io, .{ .sub_path = "out.oas", .data = as_oas });
    const again = try gpurify.fill.fillGds(gpa, arena, io, tmp.dir, .{ .layout = "out.oas", .deck = "test.deck" }, &.{}, .{}, &counts, &diag);
    try testing.expect(ingest.oasis.isOasis(again));
    try testing.expectError(error.OasisAsGds, gpurify.layout_file.encode(arena, again, "again.gds", &gdiag));
}
