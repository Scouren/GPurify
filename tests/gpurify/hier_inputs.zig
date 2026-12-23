//! Hierarchical DRC on the inputs the corpus differential does not reach:
//! OASIS layouts (KLayout's, and GPurify's OASIS twins of the DRC corpus),
//! DEF layouts (an explicit flat fallback), staged decks (one hierarchy
//! for every stage), and allocation failure inside the evaluation. The
//! flat run is the oracle throughout.
//!
//! Contents:
//! - `pub const def_lef`, `pub const def_deck`, `pub const def_text`: the DEF case, shared with the reasons table
//! - tests

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const HierStore = geom.hier.HierStore;
const check = @import("check");
const Violations = check.report.Violations;
const RuleRun = check.report.RuleRun;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const hier_drc = gpurify.hier_drc;
const testgen = @import("testgen");
const fixtures = @import("fixtures.zig");
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Two metals and a cut for the DEF case, named as the deck names them.
pub const def_lef =
    \\VERSION 5.8 ;
    \\UNITS DATABASE MICRONS 1000 ; END UNITS
    \\LAYER met1 TYPE ROUTING ; DIRECTION HORIZONTAL ; WIDTH 0.2 ; END met1
    \\LAYER via1 TYPE CUT ; END via1
    \\LAYER met2 TYPE ROUTING ; DIRECTION VERTICAL ; WIDTH 0.4 ; END met2
    \\END LIBRARY
    \\
;

/// Local rules on the DEF's layers, so a hierarchy would have work to do.
pub const def_deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\rule m1.w width(met1) >= 300nm
    \\rule m1.s space(met1) >= 300nm
    \\rule m2.area area(met2) >= 1000000nm2
    \\connect conductors [met1, met2]
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\connect label met2 names met2
    \\
;

/// Three met1 wires 0.2 µm wide (width findings), two 0.1 µm apart
/// (a space finding), and a short met2 stub (an area finding).
pub const def_text =
    \\VERSION 5.8 ;
    \\DESIGN top ;
    \\UNITS DISTANCE MICRONS 1000 ;
    \\DIEAREA ( 0 0 ) ( 200000 200000 ) ;
    \\NETS 4 ;
    \\- a + ROUTED met1 ( 0 0 ) ( 100000 0 ) ;
    \\- b + ROUTED met1 ( 0 300 ) ( 100000 300 ) ;
    \\- c + ROUTED met1 ( 0 50000 ) ( 10000 50000 ) ;
    \\- d + ROUTED met2 ( 60000 60000 ) ( 60000 60500 ) ;
    \\END NETS
    \\END DESIGN
    \\
;

/// The test deck split into two stages: the hierarchy must serve both.
const staged_deck = blk: {
    @setEvalBranchQuota(100_000);
    const first = std.mem.indexOf(u8, common.test_deck, "rule ").?;
    const second = std.mem.indexOf(u8, common.test_deck, "rule a.area").?;
    break :blk common.test_deck[0..first] ++ "stage first\n" ++ common.test_deck[first..second] ++ "stage second\n" ++ common.test_deck[second..];
};

/// A small deck for the allocation-failure sweep: two local rules and one
/// that runs flat.
const small_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\rule a.width width(a) >= 40nm
    \\rule a.space space(a) >= 50nm
    \\rule a.eol eol_space(a; eol_width: 45nm) >= 40nm
    \\
;

// ---- private ----

/// The DRC JSON report of `loaded`, extracted and checked in `mode`, as a
/// run writes it.
fn jsonOf(arena: Allocator, loaded: *const gpurify.Loaded, mode: hier_drc.Mode) ![]const u8 {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    const ra = run_arena.allocator();
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(gpa, ra, loaded, &ediag);
    var outputs: gpurify.Outputs = .{};
    const summary = try gpurify.runChecks(gpa, ra, loaded, &extracted, .{ .checks = .{ .drc = true }, .drc_mode = mode }, &outputs);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "deck", .layout_path = "layout" };
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &loaded.strings, &loaded.deck.deck.layers, loaded.grid, &outputs.violations, &outputs.waived, outputs.runs.items, outputs.run_domain.items, outputs.refusals.items, summary);
    return out.written();
}

/// Rows and runs both ways on `bytes` (any layout format) under `deck`
/// (a file under `dir` or a shipped name); how many rules ran per cell.
fn expectSameBytes(dir: std.Io.Dir, name: []const u8, bytes: []const u8, deck: []const u8) !u32 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(gpa, a, io, dir, .{ .layout = name, .deck = deck }, bytes, &gpurify.pdks.decks, &diag);
    try testing.expect(loaded.library != null);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    return both.hierarchical();
}

/// One run through `hier_drc.run` on `allocator` alone, the hierarchy
/// included; on any error `out` and `runs` must be empty.
fn runOn(allocator: Allocator, loaded: *const gpurify.Loaded) !void {
    var hs: HierStore = .empty;
    defer hs.deinit(allocator);
    const usable = try hier_drc.prepare(allocator, loaded, &hs);
    try testing.expect(usable);
    var out: Violations = .{};
    defer out.deinit(allocator);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(allocator);
    hier_drc.run(allocator, allocator, common.cpu(1), null, &loaded.deck.drc, loaded, &hs, null, .{}, &out, &runs, null) catch |err| {
        try testing.expectEqual(@as(u32, 0), out.len());
        try testing.expectEqual(@as(usize, 0), runs.items.len);
        return err;
    };
    try testing.expectEqual(@as(usize, loaded.deck.drc.len()), runs.items.len);
}

// ---- tests ----

test "hierarchical DRC reports what flat DRC reports on OASIS layouts" {
    // Oracle: differential against the flat run, on KLayout's OASIS of the
    // conformance library, an ASAP7 cell and the sky130 diff pair (every
    // save mode: plain, packed repetitions, strict, properties), and on
    // GPurify's OASIS twin of every DRC corpus case. Each comes through
    // the OASIS reader's `Library`; rules must run per cell on them.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const stems = [_][2][]const u8{ .{ "conformance", "tests/fixtures/params.deck" }, .{ "NAND2x1_ASAP7_75t_R", "asap7" }, .{ "diffpair", "sky130" } };
    var hierarchical: u32 = 0;
    for (stems) |stem| for ([_][]const u8{ "plain", "packed", "strict", "props" }) |mode| {
        const name = try std.fmt.allocPrint(arena, "tests/fixtures/oasis/klayout/{s}.{s}.oas", .{ stem[0], mode });
        const bytes = try root.readFileAlloc(io, name, arena, .unlimited);
        hierarchical += expectSameBytes(root, name, bytes, stem[1]) catch |err| {
            std.debug.print("{s}\n", .{name});
            return err;
        };
    };
    try testing.expect(hierarchical >= 12);
    var twins: u32 = 0;
    for (try fixtures.cases(arena, root, "expectations.json")) |case| {
        if (!std.mem.eql(u8, case.domain, "drc")) continue;
        const layout = try std.fmt.allocPrint(arena, "tests/fixtures/drc/{s}.gds", .{case.id});
        var diag: ingest.gds.Diagnostic = .{};
        const oasis = try ingest.oasis.fromGds(arena, try root.readFileAlloc(io, layout, arena, .unlimited), &diag);
        hierarchical += expectSameBytes(root, "twin.oas", oasis, "tests/fixtures/params.deck") catch |err| {
            std.debug.print("{s} as OASIS\n", .{case.id});
            return err;
        };
        twins += 1;
    }
    try testing.expect(twins >= 90 and hierarchical >= 12 + twins);
}

test "a DEF layout runs flat under the hierarchical mode and reports the same bytes" {
    // Oracle: differential, and the fallback named: a DEF is flattened into
    // one cell by its reader, so `prepare` declines it, load keeps the flat
    // store (`def_layout`), every rule takes the flat path, and the JSON
    // report equals the flat run's byte for byte.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "top.def", .data = def_text });
    try tmp.dir.writeFile(io, .{ .sub_path = "tech.lef", .data = def_lef });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = def_deck });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.load(gpa, a, io, tmp.dir, .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"} }, &.{}, &diag);
    try testing.expect(loaded.design != null and loaded.library != null);
    var hs: HierStore = .empty;
    defer hs.deinit(gpa);
    try testing.expect(!try hier_drc.prepare(gpa, &loaded, &hs));
    // Asked to leave out the flat store, load builds it and says why.
    const asked = try gpurify.load(gpa, a, io, tmp.dir, .{ .layout = "top.def", .deck = "top.deck", .lef = &.{"tech.lef"}, .request = .{ .others = false, .mode = .hierarchical } }, &.{}, &diag);
    try testing.expect(asked.hierarchy == null and asked.flat_need.?.why == .def_layout);
    const both = try common.runBoth(a, &loaded, .cpu);
    try common.expectSame(&loaded.strings, &both);
    try testing.expectEqual(@as(u32, 0), both.hierarchical());
    const flat = try jsonOf(a, &loaded, .flat);
    try testing.expectEqualStrings(flat, try jsonOf(a, &loaded, .hierarchical));
    // The layout has findings, so equal reports are not two empty ones.
    try testing.expect(both.flat.len() >= 4);
}

test "a staged deck reports the same bytes flat and per cell" {
    // Oracle: differential through the stage loop (checks_drc.runDrc),
    // which builds the hierarchy once and runs every stage on it: the JSON
    // report of a two-stage deck on random hierarchies equals the flat
    // run's, a stage skipped after an error included.
    for (0..10) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 500 + seed, .cells = 7, .layers = &common.test_layers, .spread = 20 });
        const loaded = try common.loadCells(a, cells, staged_deck);
        try testing.expectEqual(@as(usize, 2), loaded.deck.deck.stages.name.len);
        testing.expectEqualStrings(try jsonOf(a, &loaded, .flat), try jsonOf(a, &loaded, .hierarchical)) catch |err| {
            std.debug.print("seed {d}\n", .{500 + seed});
            return err;
        };
    }
}

test "an allocation failure anywhere in a hierarchical run leaks nothing and leaves no partial report" {
    // Oracle: the testing allocator's failure sweep: every allocation of
    // `prepare` and `run` (the evaluation's arena included, since the
    // caller passes its backing allocator) fails once in turn; each must
    // return `OutOfMemory` with every byte freed and `out` and `runs` empty.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const gds = testgen.gds;
    const square = [_]struct { u16, u16, [4]i32 }{.{ 1, 0, .{ 0, 0, 100, 100 } }};
    const cells = [_]gds.Structure{
        .{ .name = "S", .rects = &square },
        .{ .name = "TOP", .rects = &.{.{ 1, 0, .{ 1000, 0, 1020, 100 } }}, .refs = &.{
            .{ .cell = "S", .at = .{ 0, 0 }, .array = .{ .cols = 3, .rows = 1, .col_step = .{ 140, 0 }, .row_step = .{ 0, 300 } } },
            .{ .cell = "S", .at = .{ 2000, 0 } },
            .{ .cell = "S", .at = .{ 3000, 0 }, .quarter_turns = 1 },
        } },
    };
    const loaded = try common.loadCells(a, &cells, small_deck);
    try testing.checkAllAllocationFailures(gpa, runOn, .{&loaded});
}
