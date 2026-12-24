//! Checkpoint and resume (src/gpurify/checkpoint/, catalog FLOW-014).
//! The oracle throughout is the uninterrupted run: the same inputs, run
//! once with no checkpoint. A run stopped after k units (the session's
//! test hook drops every unit stored past k, which is what a kill after
//! the k-th rename leaves) and then resumed must give its report byte for
//! byte, and its whole outputs (their codec digest), and the resume must
//! run exactly the units the stopped run did not write. Damaged units are
//! run again and named; a directory from another deck, layout, input set,
//! option set or tool is refused by code; and the directory's bytes do not
//! depend on the thread count.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const hier_text = @import("hier_text.zig");
const checkpoint = gpurify.checkpoint;
const gpa = testing.allocator;
const io = testing.io;
const params_deck = @embedFile("../fixtures/params.deck");

/// How one run is set up besides its inputs.
const Setup = struct {
    threads: u16 = 1,
    plan: gpurify.schedule.Plan = .{},
    checks: gpurify.Checks = .all,
    mode: ?gpurify.hier_drc.Mode = null,
    erc_mode: ?gpurify.hier_drc.Mode = null,
    markers: bool = false,
    deselect: []const []const u8 = &.{},
    tool: []const u8 = "test",
    /// The run also keeps an incremental state (refused with a checkpoint).
    incremental: bool = false,
    /// Changes one option once the inputs are loaded (`setOption`).
    change: ?*const fn (*gpurify.RunOptions) void = null,
};

/// Each keyed `RunOptions` field and a value other than the base run's:
/// a resume with any one of them changed must refuse with E4604.
/// (`deselected` and `markers` are varied by the cases' own setup.)
const changed_options = .{
    .{ "checks", @as(@FieldType(gpurify.RunOptions, "checks"), .{ .drc = true }) },
    .{ "lvs", @as(@FieldType(gpurify.RunOptions, "lvs"), .{ .max_rounds = 7 }) },
    .{ "quasistatic_nets", &[_][]const u8{"vdd"} },
    .{ "random_walk", 0.5 },
    .{ "loops", @as(@FieldType(gpurify.RunOptions, "loops"), .{ .ladder = true }) },
    .{ "drc_mode", .flat },
    .{ "erc_mode", .hierarchical },
    .{ "pex_hierarchical", true },
    .{ "tile_um", 2.0 },
    .{ "shorts", @as(@FieldType(gpurify.RunOptions, "shorts"), .{ .supplies_first = true }) },
    .{ "reads_layout", true },
    .{ "recipe", "x" },
    .{ "early", @as(@FieldType(gpurify.RunOptions, "early"), .{ .budget = 5 }) },
    .{ "lvs_report", true },
    .{ "lvs_mode", .early },
    .{ "dynamic_waves", true },
    .{ "noise_map", true },
    .{ "floorplan", true },
};

/// The `RunOptions` fields the key leaves out (checkpoint/key.zig), or
/// varied elsewhere: with `changed_options`, every field.
const unkeyed_options = [_][]const u8{ "device", "schedule", "stage", "simulator", "checkpoint", "incremental", "deselected", "markers", "groups" };

/// A checkpoint for one run: its directory under the test's, how it is
/// used, and where the test hook stops it.
const Ck = struct { path: []const u8, mode: checkpoint.Mode, stop_after: ?u32 = null };

/// What one run gave: its JSON report, the digest of its whole outputs and
/// summary, the units it stored, its notes; or the refusal.
const Ran = struct {
    report: []const u8 = "",
    digest: checkpoint.codec.Digest = @splat(0),
    stored: u32 = 0,
    notes: []const []const u8 = &.{},
    refusal: ?checkpoint.Refusal = null,
    failed: ?[]const u8 = null,
    /// What a hierarchical ERC did: why it ran flat, or its cells.
    erc_flat_because: ?[]const u8 = null,
    erc_cells: u32 = 0,
};

/// The layout and deck of a run, and its reference.
const Case = struct { layout: []const u8, deck: []const u8, reference: []const []const u8 = &.{} };

/// Every unit kind's file name stem, as checkpoint/drc.zig and stage.zig
/// name them.
const kinds = [_][]const u8{ "drc.rule.", "drc.custom.", "drc.measure.", "stage.erc", "stage.lvs", "stage.pex" };

// ---- private ----

/// Runs `case` under `setup`, with checkpoint `ck` when given, as the CLI
/// does (load, extract, the key, the session, the checks); the report and
/// outputs are copied into `a`.
fn runCase(a: Allocator, dir: std.Io.Dir, case: Case, decks: []const gpurify.NamedDeck, setup: Setup, ck: ?Ck) !Ran {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    const ra = run_arena.allocator();
    var options: gpurify.RunOptions = .{
        .checks = setup.checks,
        .device = .{ .backend = .cpu, .min_work = .never, .threads = setup.threads },
        .schedule = setup.plan,
        .drc_mode = setup.mode,
        .erc_mode = setup.erc_mode,
        .markers = setup.markers,
    };
    var inputs: gpurify.Inputs = .{ .layout = case.layout, .deck = case.deck, .reference = case.reference };
    inputs.request = gpurify.requestOf(options);
    var diag: gpurify.LoadDiagnostic = .{};
    var loaded = try gpurify.load(gpa, ra, io, dir, inputs, decks, &diag);
    if (setup.deselect.len != 0) {
        const ids = try ra.alloc(geom.StrId, setup.deselect.len);
        for (ids, setup.deselect) |*id, name| id.* = loaded.strings.get(name).?;
        std.mem.sort(geom.StrId, ids, {}, lessId);
        options.deselected = ids;
    }
    var ediag: gpurify.ExtractDiagnostic = .none;
    var extracted: gpurify.Extracted = if (loaded.hierarchy != null) .{} else try gpurify.extract(gpa, ra, &loaded, &ediag);
    try gpurify.deriveByNet(ra, &loaded, &extracted);
    var ran: Ran = .{};
    var session: ?checkpoint.Session = null;
    defer if (session) |*s| s.close();
    if (setup.change) |change| change(&options);
    var cache: gpurify.incremental.Session = .init(ra, null, .{});
    if (setup.incremental) options.incremental = &cache;
    if (ck) |c| {
        var refusal: checkpoint.Refusal = undefined;
        session = checkpoint.begin(ra, io, dir, c.path, c.mode, setup.tool, inputs, decks, &loaded, &options, &refusal) catch |e| switch (e) {
            error.Refused => return .{ .refusal = .{ .code = refusal.code, .text = try a.dupe(u8, refusal.text) } },
            else => |x| return x,
        };
        session.?.stop_after = c.stop_after;
        options.checkpoint = &session.?;
    }
    var out: gpurify.Outputs = .{};
    const summary = gpurify.runChecks(gpa, ra, &loaded, &extracted, options, &out) catch |e| {
        if (session) |*s| if (s.failed) |f| {
            ran.failed = try a.dupe(u8, f);
        };
        if (ran.failed != null) return ran;
        return e;
    };
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = case.deck, .layout_path = case.layout };
    var json: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&json.writer, &header, &loaded.strings, &loaded.deck.deck.layers, loaded.grid, &out.violations, &out.waived, out.runs.items, out.run_domain.items, out.refusals.items, summary);
    ran.report = json.written();
    if (out.erc_flat_because) |why| ran.erc_flat_because = try a.dupe(u8, why);
    ran.erc_cells = out.erc_trace.cells;
    const both: struct { gpurify.Outputs, gpurify.Summary } = .{ out, summary };
    ran.digest = try checkpoint.codec.digest(gpa, @TypeOf(both), &both);
    if (session) |*s| {
        ran.stored = s.writtenCount();
        var notes: std.ArrayList([]const u8) = .empty;
        for (s.notes.items) |n| try notes.append(a, try a.dupe(u8, n));
        ran.notes = notes.items;
    }
    return ran;
}

/// Sets `RunOptions` field `name` to `value`.
fn setOption(comptime name: []const u8, comptime value: anytype) *const fn (*gpurify.RunOptions) void {
    return struct {
        fn set(o: *gpurify.RunOptions) void {
            @field(o, name) = value;
        }
    }.set;
}

fn lessId(_: void, x: geom.StrId, y: geom.StrId) bool {
    return @backingInt(x) < @backingInt(y);
}

/// The uninterrupted run's report and digest equal `got`'s.
fn expectSame(want: Ran, got: Ran) !void {
    try testing.expectEqual(null, got.refusal);
    try testing.expectEqualStrings(want.report, got.report);
    try testing.expectEqualSlices(u8, &want.digest, &got.digest);
    try testing.expectEqualDeep(want.erc_flat_because, got.erc_flat_because);
    try testing.expectEqual(want.erc_cells, got.erc_cells);
}

/// For every k from 0 to the unit count (or, given a `seed`, for 0, the
/// count and three k drawn from it): a run stopped after k units, then
/// resumed, gives `reference`; the resume runs the units the stopped one
/// did not write and notes nothing. Returns the unit count.
fn expectEveryStop(a: Allocator, dir: std.Io.Dir, case: Case, decks: []const gpurify.NamedDeck, setup: Setup, reference: Ran, seed: ?u64) !u32 {
    var buf: [64]u8 = undefined;
    const whole = try runCase(a, dir, case, decks, setup, .{ .path = try std.fmt.bufPrint(&buf, "whole-{d}", .{setup.threads}), .mode = .fresh });
    try expectSame(reference, whole);
    const units = whole.stored;
    try testing.expect(units >= 1);
    var all: std.ArrayList(u32) = .empty;
    if (seed) |x| {
        var prng: std.Random.DefaultPrng = .init(x);
        try all.appendSlice(a, &.{ 0, units });
        for (0..3) |_| try all.append(a, prng.random().intRangeAtMost(u32, 1, units - 1));
    } else for (0..units + 1) |k| try all.append(a, @intCast(k));
    for (all.items, 0..) |k, i| {
        const path = try std.fmt.bufPrint(&buf, "stop{d}-{d}", .{ i, setup.threads });
        const stopped = try runCase(a, dir, case, decks, setup, .{ .path = path, .mode = .fresh, .stop_after = k });
        try expectSame(reference, stopped);
        const resumed = try runCase(a, dir, case, decks, setup, .{ .path = path, .mode = .@"resume" });
        expectSame(reference, resumed) catch |e| {
            std.debug.print("{s} under {s}: stopped after {d} of {d} units, {d} threads\n", .{ case.layout, case.deck, k, units, setup.threads });
            return e;
        };
        try testing.expectEqual(units - @min(k, units), resumed.stored);
        if (k != 0) try testing.expectEqual(0, resumed.notes.len);
    }
    return units;
}

/// The files of directory `path` under `dir`, sorted by name, each name
/// then its bytes.
fn listing(a: Allocator, dir: std.Io.Dir, path: []const u8) ![]const [2][]const u8 {
    var d = try dir.openDir(io, path, .{ .iterate = true });
    defer d.close(io);
    var files: std.ArrayList([2][]const u8) = .empty;
    var it = d.iterate();
    while (try it.next(io)) |e| try files.append(a, .{ try a.dupe(u8, e.name), try d.readFileAlloc(io, e.name, a, .unlimited) });
    std.mem.sort([2][]const u8, files.items, {}, struct {
        fn less(_: void, x: [2][]const u8, y: [2][]const u8) bool {
            return std.mem.lessThan(u8, x[0], y[0]);
        }
    }.less);
    return files.items;
}

/// The first unit file of `dir`/`path` whose name starts with `stem`.
fn unitNamed(a: Allocator, dir: std.Io.Dir, path: []const u8, stem: []const u8) !?[]const u8 {
    for (try listing(a, dir, path)) |f| if (std.mem.startsWith(u8, f[0], stem)) return try std.fmt.allocPrint(a, "{s}/{s}", .{ path, f[0] });
    return null;
}

/// Counts its call and flags every shape of its input.
fn flagsEvery(ctx: *const check.deck.custom.CustomCtx, out: *check.deck.custom.Findings) Allocator.Error!void {
    const rows = ctx.shapes(ctx.input(0));
    for (rows.start..rows.end) |r| try out.flag(ctx, @fromBackingInt(@as(u32, @intCast(r))), .count(1));
}

/// Fails as an allocation does when memory runs out.
fn outOfMemory(_: *const check.deck.custom.CustomCtx, _: *check.deck.custom.Findings) Allocator.Error!void {
    return error.OutOfMemory;
}

/// The fixture deck with two measure rules, plus four custom rules over
/// met1, each flagging every shape.
fn buildCustom(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    return customDeck(g, arena, grid, strings, diag, flagsEvery);
}

/// `buildCustom`, its second custom rule failing for memory.
fn buildFailing(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    return customDeck(g, arena, grid, strings, diag, outOfMemory);
}

fn customDeck(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag, second: check.deck.custom.CustomCheck) check.deck.compile.Error!check.deck.CompiledDeck {
    const text = params_deck ++ "rule m.area measure(figures(met1), require: area >= 40000nm2)\nrule m.space measure(pairs(met1; within: 100nm), require: space >= 100nm)\n";
    const base = try check.deck.compile.compile(g, arena, text, grid, strings, diag);
    var b = try check.deck.DeckBuilder.fromDeck(arena, &base, strings);
    for ([_][]const u8{ "c0", "c1", "c2", "c3" }, 0..) |name, k| try b.custom(name, &.{"met1"}, .@"error", if (k == 1) second else flagsEvery);
    return b.finish(g, diag);
}

// ---- tests ----

test "a run stopped after any number of units and resumed reports the uninterrupted run's bytes" {
    // Oracle: the uninterrupted run without a checkpoint (module doc), for
    // every k from 0 to the unit count, on the fixture deck plus custom and
    // measure rules (every unit kind) over a DRC, an ERC, an LVS (with its
    // reference) and a PEX fixture, all four checks, on 1 and 4 threads.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const decks = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    const lvs_ref = try std.fmt.allocPrint(a, "{s}/tests/fixtures/lvs_refs/LVS_DEVICE_MISMATCH.spice", .{paths.root});
    const cases = [_]Case{
        .{ .layout = "drc/DRC_MW_FAIL.gds", .deck = "custom" },
        .{ .layout = "erc/ERC_ESD_MISSING.gds", .deck = "custom" },
        .{ .layout = "lvs/LVS_DEVICE_MISMATCH.gds", .deck = "custom", .reference = &.{lvs_ref} },
        .{ .layout = "pex/PEX_MET2_COUPLING.gds", .deck = "custom" },
    };
    for (cases, 0..) |c, n| {
        var case = c;
        case.layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/{s}", .{ paths.root, c.layout });
        var sub = try tmp.dir.createDirPathOpen(io, try std.fmt.allocPrint(a, "case{d}", .{n}), .{});
        defer sub.close(io);
        const reference = try runCase(a, sub, case, &decks, .{}, null);
        try testing.expect(std.mem.count(u8, reference.report, "\"outcome\":\"ran\"") >= 10);
        // One unit per DRC rule the report lists, and one per other stage.
        const drc_rules = std.mem.count(u8, reference.report, "\"domain\":\"drc\"");
        try testing.expect(drc_rules >= 6);
        for ([_]u16{ 1, 4 }) |threads| {
            const units = try expectEveryStop(a, sub, case, &decks, .{ .threads = threads }, reference, null);
            try testing.expectEqual(drc_rules + 3, units);
        }
    }
}

test "a shipped deck, hierarchical and tiled runs, and a staged deck resume to the same bytes" {
    // Oracle: the uninterrupted run without a checkpoint (module doc), at
    // k = 0, every unit, and three k drawn from a fixed seed: asap7 over a
    // standard cell flat (1 and 4 threads), hierarchical and tiled (the
    // rule-at-a-time path), and a two-stage deck that stops at its dirty
    // first stage; a deck selecting by texts below the top, flat and
    // hierarchical; ERC hierarchical with it, its cells' trace and any
    // reason it ran flat restored with the stage.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cell = try std.fmt.allocPrint(a, "{s}/tests/fixtures/asap7/AOI21x1_ASAP7_75t_R.gds", .{paths.root});
    const fail = try std.fmt.allocPrint(a, "{s}/tests/fixtures/drc/DRC_MW_FAIL.gds", .{paths.root});
    // The fixture deck's drawn layers, then two stages of met1 rules.
    var staged: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, params_deck, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "grid ") or (std.mem.startsWith(u8, line, "layer ") and std.mem.indexOf(u8, line, "gds(") != null)) {
        try staged.appendSlice(a, line);
        try staged.append(a, '\n');
    };
    try staged.appendSlice(a, "stage gross\nrule w width(met1) >= 400nm\nrule n width(met1) >= 5nm\nstage fine\nrule s space(met1) >= 500nm\n");
    // Shapes named by the texts of the cells drawing them.
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, try hier_text.texted(a, 9400, 4), &bytes);
    const runs = [_]struct { Case, Setup }{
        .{ .{ .layout = "texted.gds", .deck = "texted.deck" }, .{ .checks = .{ .drc = true } } },
        .{ .{ .layout = "texted.gds", .deck = "texted.deck" }, .{ .mode = .hierarchical, .checks = .{ .drc = true } } },
        .{ .{ .layout = cell, .deck = "asap7" }, .{ .threads = 1 } },
        .{ .{ .layout = cell, .deck = "asap7" }, .{ .threads = 4 } },
        .{ .{ .layout = cell, .deck = "asap7" }, .{ .mode = .hierarchical, .checks = .{ .drc = true } } },
        .{ .{ .layout = cell, .deck = "asap7" }, .{ .mode = .tiled, .checks = .{ .drc = true } } },
        .{ .{ .layout = cell, .deck = "asap7" }, .{ .mode = .hierarchical, .erc_mode = .hierarchical, .checks = .{ .drc = true, .erc = true } } },
        .{ .{ .layout = fail, .deck = "staged.deck" }, .{ .threads = 2 } },
    };
    for (runs, 0..) |r, n| {
        var sub = try tmp.dir.createDirPathOpen(io, try std.fmt.allocPrint(a, "run{d}", .{n}), .{});
        defer sub.close(io);
        try sub.writeFile(io, .{ .sub_path = "staged.deck", .data = staged.items });
        try sub.writeFile(io, .{ .sub_path = "texted.gds", .data = bytes.items });
        try sub.writeFile(io, .{ .sub_path = "texted.deck", .data = hier_text.random_deck });
        const reference = try runCase(a, sub, r[0], &gpurify.pdks.decks, r[1], null);
        if (r[1].erc_mode != null) try testing.expect(reference.erc_cells != 0 or reference.erc_flat_because != null);
        const units = try expectEveryStop(a, sub, r[0], &gpurify.pdks.decks, r[1], reference, 0xC4EC_0014 + n);
        try testing.expect(units >= 3);
    }
}

test "a damaged, cut, misnamed or mislabeled unit of each kind runs again, named, and is rewritten" {
    // Oracle: the uninterrupted run's bytes; the damaged file's own first
    // bytes, which the resume must write again (the encoding is a function
    // of the unit); and the unit's name in the one note. A mislabeled unit
    // is whole and valid, its own payload under another unit's label: a
    // unit name that maps to another rule than the run asks for.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const decks = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    const case: Case = .{ .layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/drc/DRC_MW_FAIL.gds", .{paths.root}), .deck = "custom" };
    const reference = try runCase(a, tmp.dir, case, &decks, .{}, null);
    for (kinds, 0..) |stem, n| for ([_][]const u8{ "flip", "cut", "swap", "relabel" }) |damage| {
        const path = try std.fmt.allocPrint(a, "{s}-{d}", .{ damage, n });
        const whole = try runCase(a, tmp.dir, case, &decks, .{}, .{ .path = path, .mode = .fresh });
        try expectSame(reference, whole);
        const file = (try unitNamed(a, tmp.dir, path, stem)).?;
        const good = try tmp.dir.readFileAlloc(io, file, a, .unlimited);
        const bad = try a.dupe(u8, good);
        const written = if (std.mem.eql(u8, damage, "flip")) blk: {
            bad[bad.len / 3] ^= 1;
            break :blk bad;
        } else if (std.mem.eql(u8, damage, "cut")) bad[0 .. bad.len / 2] else if (std.mem.eql(u8, damage, "relabel")) blk: {
            // This unit's own payload under the next kind's label, its
            // checksum valid.
            const other = (try unitNamed(a, tmp.dir, path, kinds[(n + 1) % kinds.len])).?;
            const own = (try checkpoint.file.verify(a, good)).unit;
            var header = own.header;
            header.label = (try checkpoint.file.verify(a, try tmp.dir.readFileAlloc(io, other, a, .unlimited))).unit.header.label;
            try testing.expect(!std.mem.eql(u8, header.label, own.header.label));
            var relabeled: std.Io.Writer.Allocating = .init(a);
            try checkpoint.file.encodeInto(a, &relabeled, &header, own.payload);
            break :blk relabeled.written();
        } else blk: {
            // Another unit's whole, valid file under this unit's name.
            const other = (try unitNamed(a, tmp.dir, path, kinds[(n + 1) % kinds.len])).?;
            break :blk try tmp.dir.readFileAlloc(io, other, a, .unlimited);
        };
        try tmp.dir.writeFile(io, .{ .sub_path = file, .data = written });
        const resumed = try runCase(a, tmp.dir, case, &decks, .{}, .{ .path = path, .mode = .@"resume" });
        try expectSame(reference, resumed);
        try testing.expectEqual(1, resumed.stored);
        try testing.expectEqual(1, resumed.notes.len);
        const name = std.fs.path.basename(file);
        try testing.expect(std.mem.indexOf(u8, resumed.notes[0], name[0 .. name.len - ".unit".len]) != null);
        try testing.expect(std.mem.endsWith(u8, resumed.notes[0], "it runs again"));
        try testing.expectEqualSlices(u8, good, try tmp.dir.readFileAlloc(io, file, a, .unlimited));
    };
}

test "a directory from another deck, layout, input set, option set or tool refuses by code" {
    // Oracle: the codes the reference page lists for each mismatch (E4601
    // to E4607; E4604 for every keyed option field in turn, the table
    // checked against the struct's fields), each from a run that changes
    // that one input, and E4608 for a run that also keeps an incremental
    // state; the refusal comes before any check, so the directory is
    // unchanged and no other is made.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = struct {
        fn at(arena: Allocator, rel: []const u8) ![]const u8 {
            return std.fmt.allocPrint(arena, "{s}/tests/fixtures/{s}", .{ paths.root, rel });
        }
    }.at;
    try tmp.dir.writeFile(io, .{ .sub_path = "d.deck", .data = params_deck });
    const decks = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    const base: Case = .{ .layout = try fixture(a, "drc/DRC_MW_FAIL.gds"), .deck = "d.deck" };
    const first = try runCase(a, tmp.dir, base, &decks, .{}, .{ .path = "ck", .mode = .fresh });
    try testing.expectEqual(null, first.refusal);
    const before = try listing(a, tmp.dir, "ck");
    var other_layout = base;
    other_layout.layout = try fixture(a, "drc/DRC_VALID_ZERO.gds");
    var other_deck = base;
    other_deck.deck = "custom";
    var with_reference = base;
    with_reference.reference = &.{try fixture(a, "lvs_refs/LVS_DEVICE_MISMATCH.spice")};
    const resume_ck: Ck = .{ .path = "ck", .mode = .@"resume" };
    const cases = [_]struct { checkpoint.Code, Case, Setup, Ck }{
        .{ .E4601, other_deck, .{}, resume_ck },
        .{ .E4602, other_layout, .{}, resume_ck },
        .{ .E4603, with_reference, .{}, resume_ck },
        .{ .E4604, base, .{ .markers = true }, resume_ck },
        .{ .E4604, base, .{ .deselect = &.{"met1.min_width"} }, resume_ck },
        .{ .E4605, base, .{ .tool = "other" }, resume_ck },
        .{ .E4606, base, .{}, .{ .path = "ck", .mode = .fresh } },
        .{ .E4607, base, .{}, .{ .path = "d.deck", .mode = .@"resume" } },
        .{ .E4608, base, .{ .incremental = true }, resume_ck },
        .{ .E4608, base, .{ .incremental = true }, .{ .path = "fresh", .mode = .fresh } },
    };
    for (cases) |c| {
        const got = try runCase(a, tmp.dir, c[1], &decks, c[2], c[3]);
        const refusal = got.refusal orelse {
            std.debug.print("wanted {t}, the run went ahead\n", .{c[0]});
            return error.TestExpectedRefusal;
        };
        try testing.expectEqual(c[0], refusal.code);
        try testing.expect(std.mem.startsWith(u8, refusal.text, @tagName(c[0])));
    }
    // A unit as an earlier file format wrote it (whole, its checksum right)
    // is refused, never read: its findings lack the layers of their shapes.
    const unit = (try checkpoint.file.verify(a, before[0][1])).unit;
    var earlier = unit.header;
    earlier.format -= 1;
    try tmp.dir.createDirPath(io, "old");
    var old = try tmp.dir.openDir(io, "old", .{});
    defer old.close(io);
    try checkpoint.file.write(gpa, io, old, &earlier, unit.payload);
    const refused = (try runCase(a, tmp.dir, base, &decks, .{}, .{ .path = "old", .mode = .@"resume" })).refusal orelse return error.TestExpectedRefusal;
    try testing.expectEqual(.E4605, refused.code);
    // Every keyed option, changed alone; the table names every field.
    comptime for (@typeInfo(gpurify.RunOptions).@"struct".field_names) |f| {
        @setEvalBranchQuota(100_000);
        var named = false;
        for (unkeyed_options) |u| named = named or std.mem.eql(u8, u, f);
        for (changed_options) |c| named = named or std.mem.eql(u8, c[0], f);
        if (!named) @compileError("RunOptions." ++ f ++ " is neither in changed_options nor in unkeyed_options");
    };
    inline for (changed_options) |c| {
        const got = try runCase(a, tmp.dir, base, &decks, .{ .change = setOption(c[0], c[1]) }, resume_ck);
        const refusal = got.refusal orelse {
            std.debug.print("RunOptions.{s} changed: wanted E4604, the run went ahead\n", .{c[0]});
            return error.TestExpectedRefusal;
        };
        try testing.expectEqualStrings("E4604", @tagName(refusal.code));
    }
    // A deck file changed by one comment line is another deck.
    try tmp.dir.writeFile(io, .{ .sub_path = "d.deck", .data = params_deck ++ "# edited\n" });
    try testing.expectEqual(.E4601, (try runCase(a, tmp.dir, base, &decks, .{}, resume_ck)).refusal.?.code);
    const after = try listing(a, tmp.dir, "ck");
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "fresh", .{}));
    try testing.expectEqual(before.len, after.len);
    for (before, after) |x, y| for (x, y) |p, q| try testing.expectEqualStrings(p, q);
}

test "the checkpoint directory is the same bytes for 1 and N workers, any task order, split or not" {
    // Oracle: law (determinism): each unit is a function of the run's
    // inputs and the unit, never of which worker ran it or when.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const decks = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    const case: Case = .{ .layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/drc/DRC_MW_FAIL.gds", .{paths.root}), .deck = "custom" };
    const setups = [_]Setup{ .{ .threads = 1 }, .{ .threads = 4 }, .{ .threads = 4, .plan = .{ .order = .{ .shuffled = 7 } } }, .{ .threads = 3, .plan = .{ .split_rows = 1, .regions = 3 } } };
    const reference = try runCase(a, tmp.dir, case, &decks, .{}, null);
    var want: []const [2][]const u8 = &.{};
    for (setups, 0..) |s, n| {
        const path = try std.fmt.allocPrint(a, "d{d}", .{n});
        const ran = try runCase(a, tmp.dir, case, &decks, s, .{ .path = path, .mode = .fresh });
        try expectSame(reference, ran);
        const got = try listing(a, tmp.dir, path);
        if (n == 0) {
            want = got;
            try testing.expect(want.len >= 10);
            continue;
        }
        try testing.expectEqual(want.len, got.len);
        for (want, got) |x, y| for (x, y) |p, q| try testing.expectEqualStrings(p, q);
    }
}

test "a unit that fails in one worker stops the run naming it, and the others' units resume" {
    // Oracle: the uninterrupted run of the deck whose custom rule does not
    // fail; the failing run's error and the unit it names (c1); the
    // directory lacks c1's unit and holds the units that finished.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const good = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildCustom }};
    const failing = [_]gpurify.NamedDeck{.{ .name = "custom", .build = buildFailing }};
    const case: Case = .{ .layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/drc/DRC_MW_FAIL.gds", .{paths.root}), .deck = "custom" };
    const reference = try runCase(a, tmp.dir, case, &good, .{}, null);
    for ([_]u16{ 1, 4 }) |threads| {
        const path = try std.fmt.allocPrint(a, "f{d}", .{threads});
        const failed = try runCase(a, tmp.dir, case, &failing, .{ .threads = threads }, .{ .path = path, .mode = .fresh });
        try testing.expectEqualStrings("c1", failed.failed orelse return error.TestExpectedFailure);
        const kept = try listing(a, tmp.dir, path);
        try testing.expect(kept.len >= 1);
        for (kept) |f| try testing.expect(!std.mem.startsWith(u8, f[0], "drc.custom.1."));
        const resumed = try runCase(a, tmp.dir, case, &good, .{ .threads = threads }, .{ .path = path, .mode = .@"resume" });
        try expectSame(reference, resumed);
        try testing.expectEqual(0, resumed.notes.len);
    }
}
