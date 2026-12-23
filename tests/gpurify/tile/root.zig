//! Tiled DRC (`--hierarchy tiled`, src/gpurify/tile): the untiled run's
//! report, byte for byte, whatever the tile edge and the thread count; a
//! finding planted at the reach across a tile seam; the findings of a
//! translated layout translated; a layout past the old flat cap checked
//! tile by tile against its generator's answer (slow.zig, under
//! `-Dslow-tests`); and the run's peak memory held to the tile, not the
//! layout.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Dbu = geom.Dbu;
const check = @import("check");
const Violations = check.report.Violations;
const RuleRun = check.report.RuleRun;
const gpurify = @import("gpurify");
const tile = gpurify.tile;
const testgen = @import("testgen");
const gds = testgen.gds;
const synth = testgen.synth;
const common = @import("../hier_common.zig");
const paths = @import("paths");
const gpa = testing.allocator;
const io = testing.io;

/// A tiled run's report sorted, its runs, and what it did.
const Tiled = struct { found: Violations, runs: []const RuleRun, trace: tile.Trace };

/// Counts the bytes live through it and their peak.
const Peak = struct {
    backing: Allocator,
    live: std.atomic.Value(usize) = .init(0),
    peak: std.atomic.Value(usize) = .init(0),

    fn allocator(p: *Peak) Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grow(p: *Peak, from: usize, to: usize) void {
        const now = if (to >= from) p.live.fetchAdd(to - from, .monotonic) + (to - from) else p.live.fetchSub(from - to, .monotonic) - (from - to);
        _ = p.peak.fetchMax(now, .monotonic);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const out = p.backing.rawAlloc(len, alignment, ra) orelse return null;
        p.grow(0, len);
        return out;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        if (!p.backing.rawResize(memory, alignment, new_len, ra)) return false;
        p.grow(memory.len, new_len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const out = p.backing.rawRemap(memory, alignment, new_len, ra) orelse return null;
        p.grow(memory.len, new_len);
        return out;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        p.backing.rawFree(memory, alignment, ra);
        p.grow(memory.len, 0);
    }
};

// ---- private ----

/// The deck's DRC over `loaded`, tiled with `edge` on `threads` workers,
/// sorted canonically; in `a`, computed on the testing allocator.
fn runTiled(a: Allocator, loaded: *const gpurify.Loaded, edge: ?Dbu, threads: u16) !Tiled {
    const rs = &loaded.deck.drc;
    var hs: geom.hier.HierStore = .empty;
    defer hs.deinit(gpa);
    try testing.expect(try gpurify.hier_drc.prepare(gpa, loaded, &hs));
    var trace: tile.Trace = .{ .paths = try a.alloc(tile.Path, rs.len()) };
    var out: Violations = .{};
    defer out.deinit(gpa);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(gpa);
    try tile.run(gpa, common.cpu(threads), null, rs, loaded, &hs, null, .{}, .{ .size = edge }, &out, &runs, &trace);
    var found: Violations = .{};
    try found.extend(a, &out);
    try found.sortCanonical(a);
    return .{ .found = found, .runs = try a.dupe(RuleRun, runs.items), .trace = trace };
}

/// Fails unless `t` is the untiled run of `loaded` row for row and run for
/// run, and returns how many rules took the tiled path.
fn expectUntiled(a: Allocator, loaded: *const gpurify.Loaded, t: *const Tiled) !u32 {
    var flat: Violations = .{};
    var runs: std.ArrayList(RuleRun) = .empty;
    try check.drc.run(a, common.cpu(1), null, &loaded.deck.drc, &loaded.store, null, &flat, &runs);
    try flat.sortCanonical(a);
    const b: common.Both = .{ .flat = flat, .flat_runs = runs.items, .hier = t.found, .hier_runs = t.runs, .paths = &.{}, .reused = 0, .expanded = 0 };
    try common.expectSame(&loaded.strings, &b);
    var tiled: u32 = 0;
    for (t.trace.paths) |p| tiled += @intFromBool(p == .tiled);
    return tiled;
}

/// `cells` and `deck` written under `dir` as `t.gds` and `t.deck`.
fn writeCase(a: Allocator, dir: std.Io.Dir, cells: []const gds.Structure, deck: []const u8) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
}

/// The case under `dir` run as the CLI runs it, in `mode` with tile edge
/// `tile_um`: its findings as names against `s`'s local markers, whether
/// it left out the flat store, and its JSON report.
fn runSynth(a: Allocator, dir: std.Io.Dir, s: *const synth.Synth, mode: gpurify.hier_drc.Mode, tile_um: ?f64, threads: u16) !struct { got: []const []const u8, expected: []const []const u8, flatless: bool, json: []const u8 } {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = mode, .tile_um = tile_um, .device = common.cpu(threads) }, &.{}, &diag);
    const v = &r.outputs.violations;
    const rules = try a.alloc([]const u8, v.len());
    const at = try a.alloc([2]i64, v.len());
    for (rules, at, v.rule.items, v.at.items) |*name, *p, id, point| {
        name.* = try a.dupe(u8, r.loaded.strings.resolve(id));
        p.* = .{ point.x, point.y };
    }
    for (r.outputs.runs.items) |run| try testing.expect(run.outcome == .ran);
    const local = try synth.answer.localOnly(a, s.kind, s.box);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = "t.deck", .layout_path = "t.gds" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return .{
        .got = try synth.answer.foundNames(a, local.kind, local.box, .{ .rule = rules, .at = at }),
        .expected = try synth.answer.expectedNames(a, local.kind, local.box),
        .flatless = r.loaded.hierarchy != null,
        .json = out.written(),
    };
}

/// Fails, printing both lists, unless they are equal.
fn expectSameNames(expected: []const []const u8, got: []const []const u8) !void {
    const same = expected.len == got.len and for (expected, got) |e, g| {
        if (!std.mem.eql(u8, e, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("expected {d}, got {d}\n", .{ expected.len, got.len });
    for (got) |g| std.debug.print("  got {s}\n", .{g});
    return error.TestExpectedEqual;
}

/// The tiled run's peak bytes over an `n` x `n` array of a clean cell (a
/// 400 nm metal square, its via inside), with 4000 nm tiles; the load is
/// not counted.
fn arrayPeak(n: u16) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "T", .rects = &.{ .{ 1, 0, .{ 300, 300, 700, 700 } }, .{ 2, 0, .{ 400, 400, 600, 600 } } } },
        .{ .name = "TOP", .refs = &.{.{ .cell = "T", .array = .{ .cols = n, .rows = n, .col_step = .{ 1000, 0 }, .row_step = .{ 0, 1000 } } }} },
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    try writeCase(a, tmp.dir, &cells, deck.written());
    var diag: gpurify.LoadDiagnostic = .{};
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .request = .{ .others = false, .mode = .tiled } };
    const loaded = try gpurify.load(gpa, a, io, tmp.dir, inputs, &.{}, &diag);
    try testing.expect(loaded.hierarchy != null);
    var peak: Peak = .{ .backing = gpa };
    const counted = peak.allocator();
    var out: Violations = .{};
    defer out.deinit(counted);
    var runs: std.ArrayList(RuleRun) = .empty;
    defer runs.deinit(counted);
    var trace: tile.Trace = .{ .paths = try a.alloc(tile.Path, loaded.deck.drc.len()) };
    try tile.run(counted, common.cpu(1), null, &loaded.deck.drc, &loaded, &loaded.hierarchy.?, null, .{}, .{ .size = 4000 }, &out, &runs, &trace);
    for (trace.paths) |p| try testing.expectEqual(tile.Path.tiled, p);
    try testing.expectEqual(@as(u32, 0), out.len());
    for (runs.items) |r| try testing.expect(r.outcome == .ran);
    return peak.peak.load(.monotonic);
}

// ---- tests ----

test "a tiled run reports the untiled run's rows and runs, whatever the tile edge" {
    // Oracle: differential against the flat run (check.drc.run over the
    // flat store, which reads no tile), row for row after the canonical
    // sort and run for run, on 10 random hierarchies (24 slow) under the
    // whole test deck (global, net and unproven kinds among it, which run
    // untiled), for four tile edges: a fortieth of the layout's side
    // (51 to 204 nm; the largest reach is 90), 333, past the layout and
    // the default; the slow tier adds 64 and 7 (below every reach but
    // one), whose tiles are up to a million a layer. The fine edges must
    // pass clusters across seams, so the coarser levels run.
    var passed: u64 = 0;
    for (0..if (paths.slow_tests) 24 else 10) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 9100 + seed, .cells = 7, .layers = &common.test_layers, .spread = if (seed % 2 == 0) 4 else 20 });
        const loaded = try common.loadCells(a, cells, common.test_deck);
        const side = tile.edgeUsed(1, &(blk: {
            var hs: geom.hier.HierStore = .empty;
            _ = try gpurify.hier_drc.prepare(a, &loaded, &hs);
            break :blk hs;
        })).? * 1024;
        const edges = [_]?Dbu{ 333, 100_000_000, null, @max(7, @divFloor(side, 40)), 64, 7 };
        for (if (paths.slow_tests) &edges else edges[0..4]) |edge| {
            const t = try runTiled(a, &loaded, edge, 1);
            const tiled = expectUntiled(a, &loaded, &t) catch |err| {
                std.debug.print("seed {d} edge {?d}\n", .{ 9100 + seed, edge });
                return err;
            };
            try testing.expect(tiled >= 20);
            passed += t.trace.stats.passed;
        }
    }
    try testing.expect(passed > 0);
}

test "a tiled run on one worker and on four gives the same rows and runs" {
    // Oracle: law (determinism). The same layout tiled on 1 and on 4
    // workers, each held to the flat run, on synthetic layouts under their
    // whole deck.
    for ([_]u64{ 3, 0xBE7C4 }) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = if (paths.slow_tests) 20_000 else 5_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try synth.scripts.deckText(&deck.writer, s.window);
        const loaded = try common.loadCells(a, s.cells, deck.written());
        const one = try runTiled(a, &loaded, 5000, 1);
        const four = try runTiled(a, &loaded, 5000, 4);
        try testing.expect(try expectUntiled(a, &loaded, &one) >= 4);
        _ = try expectUntiled(a, &loaded, &four);
        try testing.expectEqual(one.trace.stats.tiles, four.trace.stats.tiles);
    }
}

test "a finding planted at the reach across a tile seam is found, and one past it is not" {
    // Oracle: hand-worked. With 1000 nm tiles the seam is x = 1000. Two
    // metal squares 49 nm apart across it (the spacing limit is 50 nm,
    // the reach) are one finding; two 50 nm apart are none; a 39 nm neck (width limit 40 nm) whose figure crosses
    // the seam is one width finding. Every count is the flat run's too.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{.{ .name = "TOP", .rects = &.{
        .{ 1, 0, .{ 800, 0, 976, 200 } },       .{ 1, 0, .{ 1025, 0, 1200, 200 } },
        .{ 1, 0, .{ 800, 600, 975, 800 } },     .{ 1, 0, .{ 1025, 600, 1200, 800 } },
        .{ 1, 0, .{ 900, 1500, 990, 1700 } },   .{ 1, 0, .{ 990, 1580, 1100, 1619 } },
        .{ 1, 0, .{ 1100, 1500, 1190, 1700 } },
    } }};
    const loaded = try common.loadCells(a, &cells, common.local_deck);
    const t = try runTiled(a, &loaded, 1000, 1);
    _ = try expectUntiled(a, &loaded, &t);
    var space: u32 = 0;
    var width: u32 = 0;
    for (t.found.rule.items) |id| {
        const name = loaded.strings.resolve(id);
        space += @intFromBool(std.mem.eql(u8, name, "a.space"));
        width += @intFromBool(std.mem.eql(u8, name, "a.width"));
    }
    try testing.expectEqual(@as(u32, 1), space);
    try testing.expectEqual(@as(u32, 1), width);
    // The two pairs and the neck cross the seam: passed on, then closed.
    try testing.expect(t.trace.stats.passed >= 3);
}

test "a ring larger than a tile, and one closed across two cells, have their hole under every run" {
    // Oracle: hand-worked, and the differential against the flat run. A rule
    // on a derived layer is never cut into tiles: a tiled run runs it per
    // cell, so a tile cannot cut a ring open. The tiles are 1000 nm. A ring of four 100 nm bars 5000 nm across fills no
    // one tile. A cell drawing half a ring placed twice, once turned by 180
    // degrees, closes a 300 nm ring no cell holds; the same two halves 1 nm
    // apart close none. So two shapes have a hole, 1900 nm apart, and the
    // two open halves have none.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "HALF", .rects = &.{ .{ 1, 0, .{ 0, 0, 100, 300 } }, .{ 1, 0, .{ 100, 0, 150, 100 } }, .{ 1, 0, .{ 100, 200, 150, 300 } } } },
        .{
            .name = "TOP",
            .rects = &.{ .{ 1, 0, .{ 0, 0, 5000, 100 } }, .{ 1, 0, .{ 0, 4900, 5000, 5000 } }, .{ 1, 0, .{ 0, 100, 100, 4900 } }, .{ 1, 0, .{ 4900, 100, 5000, 4900 } } },
            .refs = &.{ .{ .cell = "HALF", .at = .{ 6900, 0 } }, .{ .cell = "HALF", .at = .{ 7200, 300 }, .quarter_turns = 2 }, .{ .cell = "HALF", .at = .{ 8900, 0 } }, .{ .cell = "HALF", .at = .{ 9201, 300 }, .quarter_turns = 2 } },
        },
    };
    const loaded = try common.loadCells(a, &cells,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\layer holed = a.with_holes(>= 1)
        \\layer solid = a.with_holes(< 1)
        \\rule holed forbidden(holed)
        \\rule solid forbidden(solid)
        \\rule apart space(holed) >= 2000nm
        \\
    );
    const both = try common.runBoth(a, &loaded, common.cpu(1));
    try common.expectSame(&loaded.strings, &both);
    for (both.paths) |p| try testing.expectEqual(gpurify.hier_drc.Path.hierarchical, p);
    const t = try runTiled(a, &loaded, 1000, 1);
    try testing.expectEqual(@as(u32, 0), try expectUntiled(a, &loaded, &t));
    for ([_]u32{ 2, 2, 1 }, both.flat_runs, t.runs) |want, flat, tiled| {
        try testing.expectEqual(want, flat.violations);
        try testing.expectEqual(want, tiled.violations);
    }
}

test "a gap a tile's edge cuts is one gap under every run" {
    // Oracle: hand-worked, and the differential against the flat run. The
    // tiles are 1000 nm. Two shapes 60 long face each other 49 apart across
    // the edge at x = 1000, two more across y = 1000, and two stand 50 apart
    // across x = 2000: two gaps under 50, and none at 50.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{.{ .name = "TOP", .rects = &.{
        .{ 1, 0, .{ 900, 100, 980, 160 } },   .{ 1, 0, .{ 1029, 100, 1100, 160 } },
        .{ 1, 0, .{ 100, 900, 160, 980 } },   .{ 1, 0, .{ 100, 1029, 160, 1100 } },
        .{ 1, 0, .{ 1900, 500, 1980, 560 } }, .{ 1, 0, .{ 2030, 500, 2100, 560 } },
    } }};
    const loaded = try common.loadCells(a, &cells,
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\rule gap forbidden(a.gaps(< 50nm))
        \\
    );
    const both = try common.runBoth(a, &loaded, common.cpu(1));
    try common.expectSame(&loaded.strings, &both);
    try testing.expectEqual(gpurify.hier_drc.Path.hierarchical, both.paths[0]);
    for ([_]u16{ 1, 8 }) |threads| {
        const t = try runTiled(a, &loaded, 1000, threads);
        try testing.expectEqual(@as(u32, 0), try expectUntiled(a, &loaded, &t));
        try testing.expectEqual(@as(u32, 2), t.runs[0].violations);
    }
}

test "translating the layout by a non-multiple of the tile edge translates the findings" {
    // Oracle: metamorphic. The synthetic layout moved by (1234, -567) nm
    // under a new root, tiled at 3000 nm: every finding moved by the same,
    // and each run held to the generator's injected list both times.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try synth.generate(a, .{ .seed = 2, .shapes = if (paths.slow_tests) 20_000 else 5_000 });
    const moved = try synth.transformed(a, &s, .{ .offset = .{ 1234, -567 } });
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeCase(a, tmp.dir, s.cells, deck.written());
    const before = try runSynth(a, tmp.dir, &s, .tiled, 3, 1);
    try expectSameNames(before.expected, before.got);
    try writeCase(a, tmp.dir, moved.cells, deck.written());
    const after = try runSynth(a, tmp.dir, &moved, .tiled, 3, 1);
    try expectSameNames(after.expected, after.got);
    try testing.expect(before.expected.len >= 4);
    try testing.expectEqual(before.got.len, after.got.len);
}

test "a DRC-only tiled run builds no flat store and gives the flat run's JSON bytes" {
    // Oracle: differential, as the CLI runs it: the flat run's JSON
    // report against the tiled one's, which left out the flat store, on
    // synthetic layouts under their local deck, for a fine and a default
    // edge.
    for ([_]u64{ 1, 0xBE7C4 }) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = if (paths.slow_tests) 20_000 else 5_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try synth.scripts.localDeckText(&deck.writer);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try writeCase(a, tmp.dir, s.cells, deck.written());
        const flat = try runSynth(a, tmp.dir, &s, .flat, null, 1);
        try testing.expect(!flat.flatless);
        for ([_]?f64{ 0.9, null }) |um| {
            const tiled = try runSynth(a, tmp.dir, &s, .tiled, um, 2);
            try testing.expect(tiled.flatless);
            try testing.expectEqualStrings(flat.json, tiled.json);
        }
    }
}

test "a tiled run's peak memory follows the tile, not the layout" {
    // Oracle: a counting allocator. An array of 40 x 40 and of 160 x 160
    // cells (16 times the shapes), 4000 nm tiles: the tiled
    // run's peak grows by less than a quarter.
    const small = try arrayPeak(40);
    const large = try arrayPeak(160);
    std.debug.print("tiled peak: {d} bytes at 40 x 40, {d} at 160 x 160\n", .{ small, large });
    try testing.expect(large * 4 < small * 5);
}

test "the tiling table is printed in the docs" {
    // Oracle: the docs page's table against the table the code holds,
    // line for line.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var table: std.Io.Writer.Allocating = .init(a);
    try tile.reach.writeTable(&table.writer);
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const page = try root.readFileAlloc(io, "docs/src/reference/drc/tiling.md", a, .unlimited);
    var lines = std.mem.splitScalar(u8, table.written(), '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var cols = std.mem.splitScalar(u8, line, ' ');
        const row = try std.fmt.allocPrint(a, "| `{s}` | {s} |", .{ cols.next().?, cols.next().? });
        if (std.mem.indexOf(u8, page, row) == null) {
            std.debug.print("missing from the docs: {s}\n", .{row});
            return error.TestExpectedEqual;
        }
    }
}

test {
    if (paths.slow_tests) _ = @import("slow.zig");
}
