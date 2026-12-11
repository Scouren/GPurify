//! A hierarchical DRC-only run that never builds the flat store
//! (`hier_drc.need`): with every rule local it checks the hierarchy alone
//! and reports the flat run's JSON bytes, on random hierarchies and the
//! synthetic layouts; each reason the flat store is built is named and
//! keeps the flat run's bytes; past the flat cap, where no flat run
//! exists, the synthetic generator's injected answer is the oracle; and a
//! counting allocator shows the run's memory does not grow with an
//! isolated array's element count.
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
const Why = hier_drc.need.Why;
const testgen = @import("testgen");
const gds = testgen.gds;
const synth = testgen.synth;
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// One run's JSON report, whether it built the flat store, and why.
const Ran = struct { json: []const u8, flatless: bool, need: ?hier_drc.need.Need, need_text: []const u8, extent: geom.Bbox, read: bool };

/// Counts the bytes live through it and their peak.
const Peak = struct {
    backing: Allocator,
    live: usize = 0,
    peak: usize = 0,

    fn allocator(p: *Peak) Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grow(p: *Peak, from: usize, to: usize) void {
        p.live = p.live - from + to;
        p.peak = @max(p.peak, p.live);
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

/// Cells on the test deck's layers, small and fixed: a cell of one shape
/// per layer, arrayed three times in the top, and a cut away from both
/// metals (so a MOS marker on it overlaps nothing).
const base_cells = [_]gds.Structure{
    .{ .name = "CELL", .rects = &.{ .{ 1, 0, .{ 0, 0, 100, 100 } }, .{ 2, 0, .{ 200, 0, 300, 30 } }, .{ 3, 0, .{ 500, 500, 520, 530 } } } },
    .{ .name = "TOP", .rects = &.{.{ 1, 0, .{ 4000, 0, 4030, 100 } }}, .refs = &.{
        .{ .cell = "CELL", .at = .{ 0, 0 }, .array = .{ .cols = 3, .rows = 1, .col_step = .{ 1000, 0 }, .row_step = .{ 0, 1000 } } },
        .{ .cell = "CELL", .at = .{ 0, 3000 }, .quarter_turns = 1 },
    } },
};

// ---- private ----

/// `cells` and `deck` written under `dir` as `t.gds` and `t.deck`.
fn writeCase(a: Allocator, dir: std.Io.Dir, cells: []const gds.Structure, deck: []const u8) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(a, cells, &bytes);
    try dir.writeFile(io, .{ .sub_path = "t.gds", .data = bytes.items });
    try dir.writeFile(io, .{ .sub_path = "t.deck", .data = deck });
}

/// A run of `t.gds` and `t.deck` under `dir`, as the CLI runs it.
fn runCase(a: Allocator, dir: std.Io.Dir, checks: gpurify.Checks, mode: ?hier_drc.Mode, reads_layout: bool) !Ran {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck" };
    const r = try gpurify.run(gpa, run_arena.allocator(), io, dir, inputs, .{ .checks = checks, .drc_mode = mode, .reads_layout = reads_layout }, &gpurify.pdks.decks, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "0.1.0", .deck_path = inputs.deck, .layout_path = inputs.layout };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.summary);
    var why: std.Io.Writer.Allocating = .init(a);
    if (r.loaded.flat_need) |n| try n.write(&why.writer, &r.loaded.deck.drc, &r.loaded.strings);
    if (r.loaded.hierarchy != null) try testing.expectEqual(@as(u32, 0), r.loaded.store.polyCount());
    return .{ .json = out.written(), .flatless = r.loaded.hierarchy != null, .need = r.loaded.flat_need, .need_text = why.written(), .extent = gpurify.designExtent(&r.loaded), .read = r.loaded.read_hierarchy != null };
}

/// The run flat and hierarchical on the case under `dir`: equal JSON
/// bytes, the flat one built for `.flat_mode`; the hierarchical run.
fn expectBothWays(a: Allocator, dir: std.Io.Dir, checks: gpurify.Checks, reads_layout: bool) !Ran {
    const flat = try runCase(a, dir, checks, .flat, reads_layout);
    try testing.expect(!flat.flatless);
    try testing.expectEqual(Why.flat_mode, flat.need.?.why);
    const hier = try runCase(a, dir, checks, .hierarchical, reads_layout);
    try testing.expectEqualStrings(flat.json, hier.json);
    if (!hier.flatless) try testing.expectEqual(flat.extent, hier.extent);
    return hier;
}

/// The hierarchical local-deck DRC of synthetic layout `s`: whether it
/// left out the flat store, and its findings as names against the
/// layout's local markers.
fn synthLocal(a: Allocator, s: *const synth.Synth) !struct { flatless: bool, expected: []const []const u8, got: []const []const u8 } {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    try writeCase(a, tmp.dir, s.cells, deck.written());
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = .hierarchical }, &.{}, &diag);
    const v = &r.outputs.violations;
    const rules = try a.alloc([]const u8, v.len());
    const at = try a.alloc([2]i64, v.len());
    for (rules, at, v.rule.items, v.at.items) |*name, *p, id, point| {
        name.* = try a.dupe(u8, r.loaded.strings.resolve(id));
        p.* = .{ point.x, point.y };
    }
    for (r.outputs.runs.items) |run| try testing.expect(run.outcome == .ran);
    const local = try synth.answer.localOnly(a, s.kind, s.box);
    return .{
        .flatless = r.loaded.hierarchy != null,
        .expected = try synth.answer.expectedNames(a, local.kind, local.box),
        .got = try synth.answer.foundNames(a, local.kind, local.box, .{ .rule = rules, .at = at }),
    };
}

/// Whether `why` is decided before the layout is read (`need.deckNeed`).
fn deckLevel(why: Why) bool {
    return switch (why) {
        .flat_mode, .other_checks, .layout_output, .short_labels, .def_layout, .custom_rule, .measure_rule, .waiver, .black_box => true,
        .conducting_channel, .root_label, .hierarchy_refused, .flat_kind, .derived_layer, .slanted_layer, .no_layer => false,
    };
}

/// Fails, printing both lists, unless they are equal.
fn expectSameNames(expected: []const []const u8, got: []const []const u8) !void {
    const same = expected.len == got.len and for (expected, got) |e, g| {
        if (!std.mem.eql(u8, e, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("expected:\n", .{});
    for (expected) |e| std.debug.print("  {s}\n", .{e});
    std.debug.print("got:\n", .{});
    for (got) |g| std.debug.print("  {s}\n", .{g});
    return error.TestExpectedEqual;
}

/// The peak bytes of a hierarchical DRC of an `n` x `n` array of a clean
/// tile (a 400 nm square, its via inside): load and every rule's
/// evaluation counted on one allocator.
fn arrayPeak(n: u16) !usize {
    var peak: Peak = .{ .backing = gpa };
    const counted = peak.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(counted);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cells = [_]gds.Structure{
        .{ .name = "TILE", .rects = &.{ .{ 1, 0, .{ 300, 300, 700, 700 } }, .{ 2, 0, .{ 400, 400, 600, 600 } } } },
        .{ .name = "TOP", .refs = &.{.{ .cell = "TILE", .array = .{ .cols = n, .rows = n, .col_step = .{ 1000, 0 }, .row_step = .{ 0, 1000 } } }} },
    };
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    try writeCase(a, tmp.dir, &cells, deck.written());
    var diag: gpurify.LoadDiagnostic = .{};
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "t.deck", .request = .{ .others = false, .mode = .hierarchical } };
    const loaded = try gpurify.load(counted, a, io, tmp.dir, inputs, &.{}, &diag);
    try testing.expect(loaded.hierarchy != null);
    var out: check.report.Violations = .{};
    var runs: std.ArrayList(check.report.RuleRun) = .empty;
    try hier_drc.run(a, counted, common.cpu(1), null, &loaded.deck.drc, &loaded, &loaded.hierarchy.?, null, .{}, &out, &runs, null);
    try testing.expectEqual(@as(u32, 0), out.len());
    // Every rule ran, and the width rule over every tile, not just the one
    // evaluated (spacing examines candidate pairs, none here).
    for (runs.items) |r| try testing.expect(r.outcome == .ran);
    try testing.expect(runs.items[0].examined >= @as(u64, n) * n);
    return peak.peak;
}

// ---- tests ----

test "a DRC-only hierarchical run of local rules builds no flat store and reports the flat run's bytes" {
    // Oracle: differential against the flat run (which reads only the
    // flat store), as JSON report bytes, on 60 random hierarchies (every
    // orientation, magnification, arrays abutting, overlapping, gapped and
    // skewed) under the test deck's local rules and on four synthetic
    // layouts under their local deck; the hierarchical run must have left
    // the flat store out on nearly all of them.
    var flatless: u32 = 0;
    for (0..60) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const spread: i32 = if (seed % 2 == 0) 4 else 20;
        const cells = try testgen.hier.generate(a, .{ .seed = 7000 + seed, .cells = 7, .layers = &common.test_layers, .spread = spread });
        try writeCase(a, tmp.dir, cells, common.local_deck);
        const hier = expectBothWays(a, tmp.dir, .{ .drc = true }, false) catch |err| {
            std.debug.print("seed {d}\n", .{7000 + seed});
            return err;
        };
        flatless += @intFromBool(hier.flatless);
    }
    try testing.expect(flatless >= 57);
    for ([_]u64{ 1, 2, 3, 0xBE7C4 }) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const s = try synth.generate(a, .{ .seed = seed, .shapes = 20_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try synth.scripts.localDeckText(&deck.writer);
        try writeCase(a, tmp.dir, s.cells, deck.written());
        const hier = try expectBothWays(a, tmp.dir, .{ .drc = true }, false);
        try testing.expect(hier.flatless);
    }
}

test "each reason a hierarchical run builds the flat store is named, and the report stays the flat run's" {
    // Oracle: the condition stated in hier_drc/need.zig, one case per
    // reason read from the code that reads the flat store: the base case
    // (local rules only) leaves it out, and each addition below brings it
    // back with its reason, the rule named for a rule's reason; every case
    // reports the flat run's JSON bytes. A reason found after load read the
    // hierarchy keeps it for DRC (read once per run), one found before
    // does not.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Case = struct { extra: []const u8, checks: gpurify.Checks = .{ .drc = true }, reads_layout: bool = false, labelled: bool = false, why: ?Why, text: []const u8 = "" };
    const cases = [_]Case{
        .{ .extra = "", .why = null },
        .{ .extra = "", .checks = .{ .drc = true, .erc = true }, .why = .other_checks },
        // A heat map or a layer dump (`--heatmap`, `--dump-layers`): the
        // die and the layers come from the flat layout, the flat run's.
        .{ .extra = "", .reads_layout = true, .why = .layout_output },
        .{ .extra = "rule a.eol eol_space(a; eol_width: 45nm) >= 40nm\n", .why = .flat_kind, .text = "rule a.eol: its kind runs on the flat layout" },
        .{ .extra = "layer ab = a and b\nrule ab.space space(ab) >= 30nm\n", .why = .derived_layer, .text = "rule ab.space: it reads a derived layer" },
        .{ .extra = "rule m.area measure(figures(a), require: area >= 0.04um2, message: \"small\")\n", .why = .measure_rule },
        .{ .extra = "waive a.width a\n", .why = .waiver },
        .{ .extra = "lvs blackbox \"CELL\"\n", .why = .black_box },
        .{ .extra = "connect conductors [a, b]\ndevice mos v model \"n\" terminals [b, a, a]\n", .why = .conducting_channel },
        .{ .extra = "connect conductors [a]\nconnect label a names a\n", .labelled = true, .why = .root_label },
        // The same label layers, no label in the top: nothing binds.
        .{ .extra = "connect conductors [a]\nconnect label a names a\n", .why = null },
    };
    for (cases) |case| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var cells = base_cells;
        if (case.labelled) cells[1].texts = &.{.{ 1, 0, 50, 50, "n1" }};
        try writeCase(a, tmp.dir, &cells, try std.mem.concat(a, u8, &.{ common.local_deck, case.extra }));
        const hier = expectBothWays(a, tmp.dir, case.checks, case.reads_layout) catch |err| {
            std.debug.print("case {s}\n", .{case.extra});
            return err;
        };
        try testing.expectEqual(case.why == null, hier.flatless);
        if (case.why) |why| try testing.expectEqual(why, hier.need.?.why) else try testing.expect(hier.need == null);
        if (case.text.len != 0) try testing.expectEqualStrings(case.text, hier.need_text);
        // A reason found after the hierarchy was read hands it to DRC.
        try testing.expectEqual(case.why != null and !deckLevel(case.why.?), hier.read);
    }
}

test "the deck's whole-run hierarchy control selects the hierarchical run, and the command line wins" {
    // Oracle: the rule `hier_drc.modeOf` documents (the command line's
    // mode when given, else the deck's, else flat), observed through the
    // flat store: a hierarchical DRC-only run of local rules leaves it
    // out, a flat one builds it. Every combination reports the same bytes.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Case = struct { deck: []const u8, option: ?hier_drc.Mode, flatless: bool };
    const cases = [_]Case{
        .{ .deck = "", .option = null, .flatless = false },
        .{ .deck = "hierarchy hierarchical\n", .option = null, .flatless = true },
        .{ .deck = "hierarchy hierarchical\n", .option = .flat, .flatless = false },
        .{ .deck = "hierarchy flat\n", .option = .hierarchical, .flatless = true },
        .{ .deck = "hierarchy flat\n", .option = null, .flatless = false },
    };
    var first: ?[]const u8 = null;
    for (cases) |case| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try writeCase(a, tmp.dir, &base_cells, try std.mem.concat(a, u8, &.{ common.local_deck, case.deck }));
        const r = try runCase(a, tmp.dir, .{ .drc = true }, case.option, false);
        try testing.expectEqual(case.flatless, r.flatless);
        if (!case.flatless) try testing.expectEqual(Why.flat_mode, r.need.?.why);
        if (first) |f| try testing.expectEqualStrings(f, r.json) else first = r.json;
    }
    // The per-rule form still refuses, even under the hierarchical option.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeCase(a, tmp.dir, &base_cells, try std.mem.concat(a, u8, &.{ common.local_deck, "hierarchy rule a.width hierarchical\n" }));
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .checks = .{ .drc = true }, .drc_mode = .hierarchical }, &.{}, &diag);
    try testing.expect(r.summary.drc == .refused);
}

test "past the flat cap a hierarchical run reports the synthetic layout's injected violations" {
    // Oracle: the generator's injected list (testgen/synth: each marker is
    // where it drew a defect, never measured), for the four local rules,
    // on a layout of about 3 x 10^8 flat shapes: past 2^28, where the flat
    // run refuses before it allocates (the other side, checked here too).
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try synth.generate(a, .{ .seed = 1, .shapes = 300_000_000 });
    try testing.expect(s.flat_shapes > ingest.layout.max_flat_polygons);
    const r = try synthLocal(a, &s);
    try testing.expect(r.flatless);
    try testing.expect(r.expected.len >= 4);
    try expectSameNames(r.expected, r.got);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var deck: std.Io.Writer.Allocating = .init(a);
    try synth.scripts.localDeckText(&deck.writer);
    try writeCase(a, tmp.dir, s.cells, deck.written());
    try testing.expectError(error.TooManyPolygons, runCase(a, tmp.dir, .{ .drc = true }, .flat, false));
}

test "a hierarchical run's memory does not grow with an isolated array's element count" {
    // Oracle: model. With the flat store left out, what a run holds is the
    // library, the hierarchy and each rule's evaluation, none of which
    // grows with an array's element count when its elements are isolated:
    // a 1000 x 1000 array of a clean tile (2 x 10^6 flat shapes, whose
    // flat store alone would take over 100 MB) peaks within 64 KiB of a
    // 10 x 10 array of the same tile, counted on one allocator.
    const small = try arrayPeak(10);
    const big = try arrayPeak(1000);
    try testing.expect(small < 8 << 20);
    if (big > small + (64 << 10)) {
        std.debug.print("peak: 10 x 10 {d} bytes, 1000 x 1000 {d} bytes\n", .{ small, big });
        return error.TestExpectedEqual;
    }
}

test "the deck's mode joins the command line's by one rule" {
    // Oracle: hand-worked table of the rule in `modeOf`'s doc comment.
    const H = ingest.deck.hierarchy.Hierarchy;
    try testing.expectEqual(hier_drc.Mode.flat, hier_drc.modeOf(null, &H{}));
    try testing.expectEqual(hier_drc.Mode.hierarchical, hier_drc.modeOf(null, &H{ .mode = .hierarchical }));
    try testing.expectEqual(hier_drc.Mode.flat, hier_drc.modeOf(.flat, &H{ .mode = .hierarchical }));
    try testing.expectEqual(hier_drc.Mode.hierarchical, hier_drc.modeOf(.hierarchical, &H{ .mode = .flat }));
    try testing.expectEqual(hier_drc.Mode.flat, hier_drc.modeOf(null, &H{ .mode = .flat }));
}

test "the hierarchy's first flat id per layer is the flat store's" {
    // Oracle: the flat store's own rows (`polysOnLayer`), on 50 random
    // hierarchies: the id arithmetic without a store (`HierStore.firstId`,
    // the roots' counts summed over lower layers) lands on the store's
    // first row of every drawn layer, and the total on its row count.
    for (0..50) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = 9000 + seed, .cells = 7, .layers = &common.test_layers });
        const loaded = try common.loadCells(a, cells, common.local_deck);
        var hs: geom.hier.HierStore = .empty;
        var diag: ingest.gds.Diagnostic = .{};
        ingest.layout.hierarchyInto(a, &loaded.library.?, &loaded.deck.deck.layers, .reject, &hs, &diag) catch continue;
        for (0..loaded.store.layerCount()) |l| {
            const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            try testing.expectEqual(loaded.store.polysOnLayer(layer).start, hs.firstId(layer));
        }
        try testing.expectEqual(loaded.store.polyCount(), hs.idCount());
    }
}
