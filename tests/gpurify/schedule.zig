//! The rule scheduler (src/gpurify/schedule.zig) against the sequential
//! DRC stage. The oracle throughout is the sequential run: one thread,
//! rules in deck order, one at a time (`checks_drc.rulesInto`'s path that
//! never calls the scheduler). Every other schedule, at several worker
//! counts and in seeded random orders, must give its report byte for
//! byte, on every corpus layout, on every shipped deck, and on decks with
//! stages, custom rules and measure rules. A job that fails must fail the
//! run as the sequential stage fails it, after the other jobs ran.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const fixtures = @import("fixtures.zig");
const gpa = testing.allocator;
const io = testing.io;
const params_deck = @embedFile("../fixtures/params.deck");

/// One schedule: the worker threads and the plan they follow.
const Schedule = struct { threads: u16, plan: gpurify.schedule.Plan = .{} };

/// The reference, then every other schedule a layout is run under: two,
/// three and four workers in deck order; seeded random orders on one
/// worker (order alone) and on four (order and concurrency); and every
/// local rule split into regions however few its rows, on one worker
/// (the split alone) and on three and four, the grid shifted.
const schedules = [_]Schedule{
    .{ .threads = 1 },
    .{ .threads = 2 },
    .{ .threads = 3 },
    .{ .threads = 4 },
    .{ .threads = 1, .plan = .{ .order = .{ .shuffled = 0x5eed } } },
    .{ .threads = 4, .plan = .{ .order = .{ .shuffled = 0xc0ffee } } },
    .{ .threads = 1, .plan = .{ .split_rows = 0, .regions = 3 } },
    .{ .threads = 3, .plan = .{ .split_rows = 0, .shift = 2 } },
    .{ .threads = 4, .plan = .{ .order = .{ .shuffled = 0xbeef }, .split_rows = 0, .regions = 5, .shift = 1 } },
};

/// The planted-row deck: width, space, area and enclosure on one metal
/// and one cut layer, every kind the region split takes.
const planted_deck =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\rule m1.width width(m1) >= 100nm
    \\rule m1.space space(m1) >= 100nm
    \\rule m1.area area(m1) >= 40000nm2
    \\rule v1.m1.enclosure enclosure(v1, m1) >= 20nm
    \\
;

/// The benchmark deck's layers, with no rules.
const synth_head =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer boundary = gds(3, 0)
    \\
;

/// How many custom rules of the failing deck ran to their end.
var custom_calls: std.atomic.Value(u32) = .init(0);

// ---- private ----

/// A DRC run's JSON report, as the CLI writes it, under `s`.
fn jsonReport(arena: Allocator, dir: std.Io.Dir, inputs: gpurify.Inputs, decks: []const gpurify.NamedDeck, s: Schedule) ![]const u8 {
    var run_arena: std.heap.ArenaAllocator = .init(gpa);
    defer run_arena.deinit();
    const device: geom.Device = .{ .backend = .cpu, .min_work = .never, .threads = s.threads };
    var diag: gpurify.RunDiagnostic = .{};
    const r = try gpurify.run(gpa, run_arena.allocator(), io, dir, inputs, .{ .checks = .{ .drc = true }, .device = device, .schedule = s.plan }, decks, &diag);
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = inputs.deck, .layout_path = inputs.layout };
    var out: std.Io.Writer.Allocating = .init(arena);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

/// Every schedule's report on one layout equals the reference's. Returns
/// how many rules the reference ran, so a caller can tell the deck ran.
fn expectEverySchedule(dir: std.Io.Dir, inputs: gpurify.Inputs, decks: []const gpurify.NamedDeck) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const reference = try jsonReport(a, dir, inputs, decks, schedules[0]);
    for (schedules[1..]) |s| {
        const got = try jsonReport(a, dir, inputs, decks, s);
        testing.expectEqualStrings(reference, got) catch |err| {
            std.debug.print("{s} under {s}: {d} threads, {any}\n", .{ inputs.layout, inputs.deck, s.threads, s.plan });
            return err;
        };
    }
    return std.mem.count(u8, reference, "\"outcome\":\"ran\"");
}

/// A seeded layout over every drawn layer of the shipped deck `deck`:
/// `per_layer` rectangles each, 20 nm to 2 µm a side, in a 12 µm square,
/// so every rule kind sees overlaps, gaps and off-grid edges.
fn randomLayout(a: Allocator, deck: []const u8, seed: u64, per_layer: u32) ![]const u8 {
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    const d = try ingest.deck.parseDeck(a, a, deck, try .init(1000), &strings, &diag);
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    for (0..d.layers.len()) |l| {
        const layer: geom.LayerId = @fromBackingInt(@as(u16, @intCast(l)));
        if (d.layers.isDerived(layer)) continue;
        const stream = d.layers.streamOf(layer);
        for (0..per_layer) |_| {
            const x = random.intRangeLessThan(i32, 0, 12_000);
            const y = random.intRangeLessThan(i32, 0, 12_000);
            const w = random.intRangeLessThan(i32, 20, 2_000);
            const h = random.intRangeLessThan(i32, 20, 2_000);
            try rects.append(a, .{ stream[0], stream[1], .{ x, y, x + w, y + h } });
        }
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    return bytes.items;
}

/// A row of 400 nm met1 squares along x, the gap after square `k` cycling
/// through 99 (a spacing finding), 100 (clean, at the limit, inside the
/// halo), 101 (clean, outside it) and 600 nm; every fifth square 90 nm
/// wide (a width and an area finding), every third holding a via 10 nm
/// from its edge (an enclosure finding). `squares` squares; the counts of
/// each planted finding by hand: returned with the bytes.
fn plantedRow(a: Allocator, squares: u32) !struct { gds: []const u8, space: u32, width: u32, enclosure: u32 } {
    var rects: std.ArrayList(struct { u16, u16, [4]i32 }) = .empty;
    const gaps = [_]i32{ 99, 100, 101, 600 };
    var x: i32 = 0;
    var space: u32 = 0;
    var width: u32 = 0;
    var enclosure: u32 = 0;
    for (0..squares) |k| {
        const w: i32 = if (k % 5 == 0) 90 else 400;
        width += @intFromBool(k % 5 == 0);
        try rects.append(a, .{ 1, 0, .{ x, 0, x + w, 400 } });
        if (k % 3 == 0 and w == 400) {
            try rects.append(a, .{ 2, 0, .{ x + 10, 100, x + 210, 300 } });
            enclosure += 1;
        }
        const gap = gaps[k % gaps.len];
        space += @intFromBool(gap < 100 and k + 1 < squares);
        x += w + gap;
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .rects = rects.items }}, &bytes);
    return .{ .gds = bytes.items, .space = space, .width = width, .enclosure = enclosure };
}

/// How many findings of rule `rule` a JSON report holds.
fn countOf(json: []const u8, rule: []const u8) u32 {
    var buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "\"rule\":\"{s}\",\"layer\"", .{rule}) catch unreachable;
    return @intCast(std.mem.count(u8, json, key));
}

// ---- tests ----

test "every corpus layout reports the sequential run's bytes under every schedule" {
    // Oracle: the sequential run (module doc), on all 167 corpus layouts
    // under the fixture deck, against 2, 3 and 4 workers and two seeded
    // random orders and three region splits; the deck must have run its
    // rules, or equal reports prove nothing.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const cases = try fixtures.cases(arena_state.allocator(), root, "expectations.json");
    try testing.expectEqual(167, cases.len);
    var ran: usize = 0;
    for (cases) |case| {
        const layout = try std.fmt.allocPrint(arena_state.allocator(), "tests/fixtures/{s}/{s}.gds", .{ case.domain, case.id });
        ran += try expectEverySchedule(root, .{ .layout = layout, .deck = "tests/fixtures/params.deck" }, &.{});
    }
    try testing.expect(ran >= 10 * cases.len);
}

test "every shipped deck reports the sequential run's bytes under every schedule" {
    // Oracle: the sequential run, on the ASAP7 cells under the shipped
    // ASAP7 deck and on a seeded random layout over every drawn layer of
    // each shipped deck (sky130, gf180mcu, ihp_sg13g2, asap7).
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var cells = try root.openDir(io, "tests/fixtures/asap7", .{ .iterate = true });
    defer cells.close(io);
    var it = cells.iterate();
    var seen: u32 = 0;
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".gds")) continue;
        try testing.expect(try expectEverySchedule(cells, .{ .layout = entry.name, .deck = "asap7" }, &gpurify.pdks.decks) >= 10);
        seen += 1;
    }
    try testing.expectEqual(9, seen);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    for (gpurify.pdks.all, 0..) |deck, k| {
        try tmp.dir.writeFile(io, .{ .sub_path = "random.gds", .data = try randomLayout(arena_state.allocator(), deck.text, k + 1, 6) });
        const rules = try expectEverySchedule(tmp.dir, .{ .layout = "random.gds", .deck = deck.name }, &gpurify.pdks.decks);
        try testing.expect(rules >= 50);
    }
}

test "a region's store that memory fails is empty, for its owner to free" {
    // Oracle: std.testing.checkAllAllocationFailures, every allocation of
    // `subStore` failed in turn under a caller that frees the store on every
    // path, as each of its callers does: nothing is freed twice or kept.
    var builder: geom.GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    for (0..6) |k| {
        const x: i64 = @intCast(100 * k);
        _ = try builder.push(gpa, @fromBackingInt(@as(u16, @intCast(k % 2))), &.{ x, x + 50, x + 50, x }, &.{ 0, 0, 50, 50 });
    }
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try builder.finish(gpa, 4, &store, &perm);
    try store.markUncomputed(gpa, @fromBackingInt(2));
    try store.skip(gpa, @fromBackingInt(3), "left_out");
    try testing.checkAllAllocationFailures(gpa, struct {
        fn region(a: Allocator, whole: *const geom.GeometryStore) !void {
            var part: geom.GeometryStore = .empty;
            defer part.deinit(a);
            try gpurify.regions.subStore(a, whole, &.{ @fromBackingInt(1), @fromBackingInt(4) }, &part);
            try testing.expectEqual(2, part.polyCount());
        }
    }.region, .{&store});
}

test "the any-angle kinds and a tolerance report the sequential run's bytes under every schedule" {
    // Oracle: the sequential run (1 thread, deck order), on three seeded
    // layouts whose every edge is diagonal: each schedule, 1 to 4 threads,
    // shuffled, split into regions, writes the same JSON bytes, and every
    // rule ran and some found.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "any.deck", .data = any_angle_deck });
    for (0..3) |k| {
        try tmp.dir.writeFile(io, .{ .sub_path = "turned.gds", .data = try turnedLayout(a, k + 7, 60) });
        const rules = try expectEverySchedule(tmp.dir, .{ .layout = "turned.gds", .deck = "any.deck" }, &.{});
        try testing.expectEqual(7, rules);
        const json = try jsonReport(a, tmp.dir, .{ .layout = "turned.gds", .deck = "any.deck" }, &.{}, schedules[0]);
        for ([_][]const u8{ "dw", "ds", "de", "er", "wt", "st" }) |rule| try testing.expect(countOf(json, rule) > 0);
    }
}

test "a staged deck with measure rules reports the sequential run's bytes under every schedule" {
    // Oracle: the sequential run, on the fixture deck split into two
    // stages with measure rules in each: on DRC_ANG_FAIL the first stage
    // finds an error and holds the second back (recipe.zig's hand-worked
    // case); on DRC_MW_PASS both stages run.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const first = std.mem.indexOf(u8, params_deck, "\nrule ").? + 1;
    const second = std.mem.indexOf(u8, params_deck, "\nrule angle ").? + 1;
    const early = "rule m.area measure(figures(met1), require: area >= 40000nm2)\nrule m.space measure(pairs(met1; within: 100nm), require: space >= 100nm)\n";
    const late = "rule m.late measure(figures(met1), require: area >= 90000nm2)\n";
    const deck = try std.mem.concat(a, u8, &.{ params_deck[0..first], "stage s1\n", early, params_deck[first..second], "stage s2\n", params_deck[second..], late });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "staged.deck", .data = deck });
    for ([_][]const u8{ "drc/DRC_ANG_FAIL.gds", "drc/DRC_MW_PASS.gds" }) |name| {
        const layout = try std.fmt.allocPrint(a, "{s}/tests/fixtures/{s}", .{ paths.root, name });
        const rules = try expectEverySchedule(tmp.dir, .{ .layout = layout, .deck = "staged.deck" }, &.{});
        try testing.expect(rules >= 10);
    }
}

/// D02-D04's any-angle kinds and a tolerance, over `turnedLayout`.
const any_angle_deck =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer m2 = gds(3, 0)
    \\layer e = m1.edges()
    \\rule dw diag_width(m1) >= 300nm
    \\rule ds diag_space(m1) >= 400nm
    \\rule de diag_edge_length(m1) >= 500nm
    \\rule er enclosure(e, m2, round) >= 200nm
    \\rule el length(e) >= 500nm
    \\rule wt tolerance 5nm width(m1) >= 300nm
    \\rule st tolerance 5nm space(m1) >= 400nm
    \\
;

/// Seeded rectangles on m1 (`per_layer`, 20 to 400 nm a side) and m2
/// (a quarter as many, up to 1.2 µm), in a 4 µm square, each turned by
/// `(x, y) → (3x − 4y, 4x + 3y)`: every edge diagonal at 3-4-5.
fn turnedLayout(a: Allocator, seed: u64, per_layer: u32) ![]const u8 {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var polys: std.ArrayList(struct { u16, u16, []const [2]i32 }) = .empty;
    for ([_]struct { u16, u32, i32 }{ .{ 1, per_layer, 400 }, .{ 3, per_layer / 4, 1200 } }) |l| {
        for (0..l[1]) |_| {
            const x = random.intRangeLessThan(i32, 0, 4_000);
            const y = random.intRangeLessThan(i32, 0, 4_000);
            const w = random.intRangeLessThan(i32, 20, l[2]);
            const h = random.intRangeLessThan(i32, 20, l[2]);
            const box = [4][2]i32{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } };
            const ring = try a.alloc([2]i32, 4);
            for (ring, box) |*q, p| q.* = .{ 3 * p[0] - 4 * p[1], 4 * p[0] + 3 * p[1] };
            try polys.append(a, .{ l[0], 0, ring });
        }
    }
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{.{ .name = "TOP", .polys = polys.items }}, &bytes);
    return bytes.items;
}

/// Counts its call and flags every shape of its input.
fn countsAndFlags(ctx: *const check.deck.custom.CustomCtx, out: *check.deck.custom.Findings) Allocator.Error!void {
    _ = custom_calls.fetchAdd(1, .monotonic);
    const rows = ctx.shapes(ctx.input(0));
    for (rows.start..rows.end) |r| try out.flag(ctx, @fromBackingInt(@as(u32, @intCast(r))), .count(1));
}

/// Fails as an allocation does when memory runs out.
fn outOfMemory(_: *const check.deck.custom.CustomCtx, _: *check.deck.custom.Findings) Allocator.Error!void {
    return error.OutOfMemory;
}

/// The fixture deck plus eight custom rules over met1, the third and the
/// sixth failing.
fn buildFailing(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    const base = try check.deck.compile.compile(g, arena, params_deck, grid, strings, diag);
    var b = try check.deck.DeckBuilder.fromDeck(arena, &base, strings);
    const names = [_][]const u8{ "c0", "c1", "c2", "c3", "c4", "c5", "c6", "c7" };
    for (names, 0..) |name, k| try b.custom(name, &.{"met1"}, .@"error", if (k == 2 or k == 5) outOfMemory else countsAndFlags);
    return b.finish(g, diag);
}

test "a failing rule fails the run as the sequential stage does, after every other rule ran" {
    // Oracle: hand-worked. Eight custom rules after the fixture deck's,
    // the third and the sixth failing for memory. The sequential stage
    // stops at the third: two counted. Four workers run every other rule
    // to its end (six counted) and the run fails with the same error, no
    // buffer leaked (the testing allocator checks).
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const decks = [_]gpurify.NamedDeck{.{ .name = "failing", .build = buildFailing }};
    const inputs: gpurify.Inputs = .{ .layout = "tests/fixtures/drc/DRC_MW_FAIL.gds", .deck = "failing" };
    for ([_]Schedule{ schedules[0], schedules[3], schedules[5] }, [_]u32{ 2, 6, 6 }) |s, counted| {
        custom_calls.store(0, .monotonic);
        var run_arena: std.heap.ArenaAllocator = .init(gpa);
        defer run_arena.deinit();
        const device: geom.Device = .{ .backend = .cpu, .min_work = .never, .threads = s.threads };
        var diag: gpurify.RunDiagnostic = .{};
        const r = gpurify.run(gpa, run_arena.allocator(), io, root, inputs, .{ .checks = .{ .drc = true }, .device = device, .schedule = s.plan }, &decks, &diag);
        try testing.expectError(error.OutOfMemory, r);
        try testing.expectEqual(counted, custom_calls.load(.monotonic));
    }
}

/// The peak bytes `runChecks` holds through its `gpa` for a DRC of the
/// 20,000-shape synthetic layout under `deck` on `threads` workers.
fn drcPeak(deck: []const u8, threads: u16) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const s = try testgen.synth.generate(arena, .{ .seed = 1, .shapes = 20_000 });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "synth.deck", .data = deck });
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.synth.writeGds(arena, &s, &bytes);
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(gpa, arena, io, tmp.dir, .{ .layout = "synth.gds", .deck = "synth.deck" }, bytes.items, &.{}, &diag);
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(gpa, arena, &loaded, &ediag);
    var counting: testgen.Counting = .{ .child = gpa };
    var out: gpurify.Outputs = .{};
    const device: geom.Device = .{ .backend = .cpu, .min_work = .never, .threads = threads };
    const summary = try gpurify.runChecks(counting.allocator(), arena, &loaded, &extracted, .{ .checks = .{ .drc = true }, .device = device }, &out);
    try testing.expectEqual(0, counting.live);
    try testing.expectEqual(0, summary.rules_skipped);
    return counting.peak;
}

test "w workers hold at most the w largest rules' working memory at once" {
    // Oracle: a count of live bytes over every thread, not RSS. Each rule
    // of the benchmark deck alone on one thread, then the deck with two
    // rules repeated on two and on three workers: at most w rules run at
    // once and a worker frees all of a rule's memory before its next, so
    // the stage's peak is at most the sum of the w largest single-rule
    // peaks plus a hundredth (findings and run rows). Scratch kept across
    // a worker's rules, or held per rule until the stage ends, raises it
    // past that bound.
    const rules = [_][]const u8{
        "rule m1.width width(m1) >= 100nm\n",
        "rule m1.space space(m1) >= 100nm\n",
        "rule v1.m1.enclosure enclosure(v1, m1) >= 20nm\n",
        "rule m1.area area(m1) >= 40000nm2\n",
        "rule m1.density.min density(m1, boundary; window: 100000nm, step: 100000nm) >= 0.08\n",
        "rule m1.density.max density(m1, boundary; window: 100000nm, step: 100000nm) <= 0.5\n",
        "rule again.area area(m1) >= 40000nm2\n",
        "rule again.width width(m1) >= 100nm\n",
    };
    var alone: [rules.len]usize = undefined;
    var deck: std.ArrayList(u8) = .empty;
    defer deck.deinit(gpa);
    try deck.appendSlice(gpa, synth_head);
    for (rules, &alone) |rule, *peak| {
        var one: std.ArrayList(u8) = .empty;
        defer one.deinit(gpa);
        try one.print(gpa, "{s}{s}", .{ synth_head, rule });
        peak.* = try drcPeak(one.items, 1);
        try testing.expect(peak.* > 0);
        try deck.appendSlice(gpa, rule);
    }
    std.mem.sort(usize, &alone, {}, std.sort.desc(usize));
    for ([_]u16{ 2, 3 }) |w| {
        var bound: usize = 0;
        for (alone[0..w]) |p| bound += p;
        const peak = try drcPeak(deck.items, w);
        testing.expect(peak <= bound + bound / 100) catch |err| {
            std.debug.print("{d} workers: peak {d} bytes, bound {d}\n", .{ w, peak, bound + bound / 100 });
            return err;
        };
    }
}

test "a planted row reports each finding once under every region grid" {
    // Oracle: hand count and the sequential run. A row of squares with
    // spacing findings, gaps at and past the limit, narrow squares and
    // poorly enclosed vias (`plantedRow`) is split into 2 to 7 regions,
    // each at four shifts of the region cuts (the metamorphic grid shift),
    // on one worker and on four: every report equals the unsplit one, and
    // the unsplit one counts what was planted.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const row = try plantedRow(a, 64);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "row.gds", .data = row.gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "row.deck", .data = planted_deck });
    const inputs: gpurify.Inputs = .{ .layout = "row.gds", .deck = "row.deck" };
    const reference = try jsonReport(a, tmp.dir, inputs, &.{}, schedules[0]);
    try testing.expectEqual(row.space, countOf(reference, "m1.space"));
    try testing.expectEqual(row.width, countOf(reference, "m1.width"));
    try testing.expectEqual(row.width, countOf(reference, "m1.area"));
    try testing.expectEqual(row.enclosure, countOf(reference, "v1.m1.enclosure"));
    for (2..8) |r| for ([_]u32{ 0, 1, 17, 63 }) |shift| for ([_]u16{ 1, 4 }) |threads| {
        const s: Schedule = .{ .threads = threads, .plan = .{ .regions = @intCast(r), .split_rows = 0, .shift = shift } };
        testing.expectEqualStrings(reference, try jsonReport(a, tmp.dir, inputs, &.{}, s)) catch |err| {
            std.debug.print("{d} regions, shift {d}, {d} threads\n", .{ r, shift, threads });
            return err;
        };
    };
}

test "regions are whole clusters, each row in one region" {
    // Oracle: a certificate. On the planted row, every row of the rule's
    // layers is in exactly one region, each region ascends, and no two
    // rows within the halo of each other (brute force over every pair)
    // are in different regions.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const row = try plantedRow(a, 64);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "row.gds", .data = row.gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "row.deck", .data = planted_deck });
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.load(gpa, a, io, tmp.dir, .{ .layout = "row.gds", .deck = "row.deck" }, &.{}, &diag);
    const store = &loaded.store;
    const layers = [_]geom.LayerId{ @fromBackingInt(0), @fromBackingInt(1) };
    for ([_]geom.Dbu{ 0, 100 }) |halo| for (2..8) |r| {
        var split = try gpurify.regions.assign(gpa, store, &layers, halo, @intCast(r), 5);
        defer split.deinit(gpa);
        const region_of = try a.alloc(u16, store.polyCount());
        @memset(region_of, std.math.maxInt(u16));
        for (0..r) |k| {
            const rows = split.of(@intCast(k));
            for (rows, 0..) |id, i| {
                if (i > 0) try testing.expect(@backingInt(rows[i - 1]) < @backingInt(id));
                try testing.expectEqual(std.math.maxInt(u16), region_of[@backingInt(id)]);
                region_of[@backingInt(id)] = @intCast(k);
            }
        }
        for (region_of) |g| try testing.expect(g < r);
        for (0..store.polyCount()) |i| for (i + 1..store.polyCount()) |j| {
            const p = store.polyBbox(@fromBackingInt(@as(u32, @intCast(i))));
            const q = store.polyBbox(@fromBackingInt(@as(u32, @intCast(j))));
            const near = p.xlo - halo <= q.xhi and q.xlo - halo <= p.xhi and p.ylo - halo <= q.yhi and q.ylo - halo <= p.yhi;
            if (near) try testing.expectEqual(region_of[i], region_of[j]);
        };
    };
}
