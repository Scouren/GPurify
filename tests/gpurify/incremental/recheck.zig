//! The region cache (src/gpurify/incremental/cache.zig) against the full
//! run. The oracle throughout is a run with no state of the same edited
//! file (no cache at all): after every seeded round of edits, a run from
//! the previous run's state, read back from its bytes, must give its
//! report byte for byte, every finding's marker included. On every shipped
//! deck over a seeded layout of all its drawn layers, on the ASAP7 cells
//! under the shipped ASAP7 deck, on every corpus layout under the fixture
//! deck, and on a deck with stages, waivers, custom, measure and net
//! rules. Each comparison must have reused regions and kept findings from
//! them, or equal reports prove nothing; and with every reach forced to 0
//! the same comparison must fail.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const incremental = gpurify.incremental;
const testgen = @import("testgen");
const fixtures = @import("../fixtures.zig");
const harness = @import("harness.zig");
const Layout = harness.Layout;
const gpa = testing.allocator;
const io = testing.io;
const params_deck = @embedFile("../../fixtures/params.deck");

/// Small regions, so a layout of a few hundred shapes has many and an
/// edit leaves most of them whole.
const small: incremental.Options = .{ .region_rows = 2 };

/// What a series of comparisons reused, so a test can tell it tested.
const Reuse = struct { kept: u64 = 0, found_kept: u64 = 0, ran: u64 = 0, compared: u32 = 0 };

// ---- private ----

/// `layout` written as `edited.gds` in `dir`, run in full and from `state`
/// (null: the first run, from no state): the reports must be equal.
/// Returns the incremental run's state, adding what it reused to `reuse`.
fn compare(a: Allocator, dir: std.Io.Dir, layout: *const Layout, deck: []const u8, decks: []const gpurify.NamedDeck, state: ?[]const u8, how: harness.How, reuse: *Reuse) ![]const u8 {
    try dir.writeFile(io, .{ .sub_path = "edited.gds", .data = try layout.gds(a) });
    const inputs: gpurify.Inputs = .{ .layout = "edited.gds", .deck = deck };
    var full_how = how;
    full_how.session = false;
    const full = try harness.runOnce(a, dir, inputs, decks, full_how);
    var inc_how = how;
    inc_how.session = true;
    inc_how.previous = state;
    const got = try harness.runOnce(a, dir, inputs, decks, inc_how);
    testing.expectEqualStrings(full.report, got.report) catch |err| {
        std.debug.print("deck {s}, after {d} comparisons\n", .{ deck, reuse.compared });
        return err;
    };
    for (got.trace) |t| {
        reuse.kept += t.kept;
        reuse.found_kept += t.found_kept;
        reuse.ran += t.ran;
    }
    reuse.compared += 1;
    return got.state;
}

/// `rounds` rounds of seeded edits on `layout`, each compared (`compare`).
fn editRounds(a: Allocator, dir: std.Io.Dir, layout: *Layout, deck: []const u8, decks: []const gpurify.NamedDeck, seed: u64, rounds: u32, how: harness.How, reuse: *Reuse) !void {
    var rng: testgen.Rng = .init(seed);
    var state = try compare(a, dir, layout, deck, decks, null, how, reuse);
    for (0..rounds) |_| {
        try layout.edit(a, &rng);
        state = try compare(a, dir, layout, deck, decks, state, how, reuse);
    }
}

/// The fixture deck in two stages, with two waivers, a net-selected
/// spacing, two measure rules and a custom rule (`buildStaged`).
fn stagedText(a: Allocator) ![]const u8 {
    const first = std.mem.indexOf(u8, params_deck, "\nrule ").? + 1;
    const second = std.mem.indexOf(u8, params_deck, "\nrule angle ").? + 1;
    const early = "rule m.area measure(figures(met1), require: area >= 40000nm2)\nrule m.space measure(pairs(met1; within: 100nm), require: space >= 100nm)\nrule met1.dn space(met1; nets: different) >= 300nm\n";
    const waivers = "waive met1.min_spacing nwell\nwaive met1.min_width nwell\n";
    return std.mem.concat(a, u8, &.{ params_deck[0..first], "stage s1\n", early, params_deck[first..second], "stage s2\n", params_deck[second..], waivers });
}

/// The staged deck, plus a custom rule over met1 flagging every shape
/// narrower than 150 nm (its own reading, so it finds something).
fn buildStaged(g: Allocator, arena: Allocator, grid: geom.Grid, strings: *geom.StrTable, diag: *check.deck.compile.Diag) check.deck.compile.Error!check.deck.CompiledDeck {
    const text = stagedText(arena) catch return error.OutOfMemory;
    const base = try check.deck.compile.compile(g, arena, text, grid, strings, diag);
    var b = try check.deck.DeckBuilder.fromDeck(arena, &base, strings);
    try b.custom("c.narrow", &.{"met1"}, .@"error", flagsNarrow);
    return b.finish(g, diag);
}

fn flagsNarrow(ctx: *const check.deck.custom.CustomCtx, out: *check.deck.custom.Findings) Allocator.Error!void {
    const rows = ctx.shapes(ctx.input(0));
    for (rows.start..rows.end) |r| {
        const b = ctx.store.polyBbox(@fromBackingInt(@as(u32, @intCast(r))));
        if (@min(b.xhi - b.xlo, b.yhi - b.ylo) < 150) try out.flag(ctx, @fromBackingInt(@as(u32, @intCast(r))), .length(@min(b.xhi - b.xlo, b.yhi - b.ylo)));
    }
}

// ---- tests ----

test "every shipped deck: each recheck reports the full run's bytes" {
    // Oracle: the full run of the same edited file (module doc), on a
    // seeded layout over every drawn layer of each shipped deck (sky130,
    // gf180mcu, ihp_sg13g2, asap7), three rounds of edits each, findings
    // with and without markers.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (gpurify.pdks.all, 0..) |deck, k| {
        var reuse: Reuse = .{};
        var layout = try Layout.fromRandom(a, deck.text, 7 * k + 1, 4, 12_000);
        try editRounds(a, tmp.dir, &layout, deck.name, &gpurify.pdks.decks, k + 100, 3, .{ .options = small, .markers = k % 2 == 0 }, &reuse);
        testing.expect(reuse.kept > 0 and reuse.found_kept > 0 and reuse.ran > 0) catch |err| {
            std.debug.print("{s}: {any}\n", .{ deck.name, reuse });
            return err;
        };
    }
}

test "a net rule on a layer computed from many drawn layers rechecks to the full run's bytes" {
    // Oracle: the full run of the same edited file (module doc). A net rule's
    // recheck reads the drawn layers its shapes take their nets from: 9 is past
    // the 7 a rule names itself, 16 past what a region takes, so that rule runs whole.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_]u8{ 9, 16 }) |drawn| {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, "grid 1nm\n");
        for (0..drawn) |i| try text.print(a, "layer m{d} = gds({d}, 0)\n", .{ i, i + 1 });
        try text.appendSlice(a, "layer all = m0");
        for (1..drawn) |i| try text.print(a, " or m{d}", .{i});
        try text.appendSlice(a, "\nlayer one = m0 not (all not m0)\nconnect conductors [m0]\nconnect touch_within_layer\nrule n space(one; nets: different) >= 900nm\n");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "many.deck", .data = text.items });
        var reuse: Reuse = .{};
        var layout = try Layout.fromRandom(a, text.items, drawn, 8, 12_000);
        try editRounds(a, tmp.dir, &layout, "many.deck", &gpurify.pdks.decks, drawn, 3, .{ .options = small, .markers = false }, &reuse);
        try testing.expect(reuse.compared > 0);
        try testing.expectEqual(drawn == 9, reuse.ran > 0); // by region, and whole
    }
}

test "the asap7 cells: each recheck reports the full run's bytes" {
    // Oracle: the full run of the same edited file, on each of the nine
    // ASAP7 cells under the shipped ASAP7 deck, two rounds of edits each.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var cells = try root.openDir(io, "tests/fixtures/asap7", .{ .iterate = true });
    defer cells.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var it = cells.iterate();
    var seen: u32 = 0;
    var reuse: Reuse = .{};
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".gds")) continue;
        var layout = try loadLayout(a, cells, entry.name, "asap7", &gpurify.pdks.decks);
        try editRounds(a, tmp.dir, &layout, "asap7", &gpurify.pdks.decks, seen + 1, 2, .{ .options = small }, &reuse);
        seen += 1;
    }
    try testing.expectEqual(9, seen);
    try testing.expect(reuse.kept > 0 and reuse.found_kept > 0);
}

test "every corpus layout: a recheck reports the full run's bytes" {
    // Oracle: the full run of the same edited file, on all 167 corpus
    // layouts under the fixture deck, one round of edits each.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cases = try fixtures.cases(a, root, "expectations.json");
    try testing.expectEqual(167, cases.len);
    var reuse: Reuse = .{};
    for (cases, 0..) |case, k| {
        const path = try std.fmt.allocPrint(a, "tests/fixtures/{s}/{s}.gds", .{ case.domain, case.id });
        var layout = try loadLayout(a, root, path, "tests/fixtures/params.deck", &.{});
        try editRounds(a, tmp.dir, &layout, "params.deck", &.{}, k, 1, .{ .options = small }, &reuse);
    }
    try testing.expect(reuse.kept > 100 and reuse.found_kept > 0);
}

test "a staged deck with waivers, custom, measure and net rules: each recheck reports the full run's bytes" {
    // Oracle: the full run of the same edited file, DRC and ERC, under the
    // fixture deck in two stages with waivers on nwell, a net-selected
    // spacing (`nets: different`, run whole), two measure rules and a
    // custom rule (run whole), on seeded layouts over its drawn layers.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const decks = [_]gpurify.NamedDeck{.{ .name = "staged", .build = buildStaged }};
    const text = try stagedText(a);
    var reuse: Reuse = .{};
    var waived = false;
    for (0..6) |seed| {
        var layout = try Layout.fromRandom(a, text, seed + 31, 3, 8_000);
        // An nwell over the left half, and on it two met1 squares 90 nm
        // apart and an 80 nm met1 strip, so the waivers have findings to take.
        for ([_][4]i32{ .{ 0, 0, 4000, 8000 }, .{ 500, 500, 1500, 1500 }, .{ 1590, 500, 2590, 1500 }, .{ 500, 3000, 580, 4000 } }, 0..) |r, k| {
            const layer: u16 = if (k == 0) 1 else 7;
            try layout.polys.append(a, .{ .layer = layer, .datatype = 0, .pts = try a.dupe([2]i32, &.{ .{ r[0], r[1] }, .{ r[2], r[1] }, .{ r[2], r[3] }, .{ r[0], r[3] } }) });
        }
        try editRounds(a, tmp.dir, &layout, "staged", &decks, seed, 2, .{ .checks = .{ .drc = true, .erc = true }, .options = small }, &reuse);
        const full = try harness.runOnce(a, tmp.dir, .{ .layout = "edited.gds", .deck = "staged" }, &decks, .{ .checks = .{ .drc = true, .erc = true } });
        waived = waived or std.mem.indexOf(u8, full.report, "\"waived\":[{") != null;
    }
    try testing.expect(reuse.kept > 0 and reuse.found_kept > 0);
    try testing.expect(waived);
}

test "with every reach forced to 0 a recheck misses a spacing finding" {
    // Oracle: hand-worked. Two met1 squares 5 um apart, then the second
    // moved to 90 nm from the first: the fixture deck's 100 nm met1
    // spacing finds the pair. With the true reach the recheck finds it;
    // with the reach forced to 0 the first square's region is kept (no
    // shape touches it) and the moved square checked alone, so the
    // finding is missed and the reports differ: the comparison catches a
    // wrong reach.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const square = struct {
        fn at(al: Allocator, x: i32) !harness.Poly {
            return .{ .layer = 7, .datatype = 0, .pts = try al.dupe([2]i32, &.{ .{ x, 0 }, .{ x + 1000, 0 }, .{ x + 1000, 1000 }, .{ x, 1000 } }) };
        }
    };
    var layout: Layout = .{ .pairs = &.{.{ 7, 0 }}, .field = 10_000 };
    try layout.polys.appendSlice(a, &.{ try square.at(a, 0), try square.at(a, 6000) });
    for ([_]?geom.Dbu{ null, 0 }) |forced| {
        const how: harness.How = .{ .options = .{ .region_rows = 1, .force_halo = forced } };
        var reuse: Reuse = .{};
        var moved = layout;
        moved.polys = try layout.polys.clone(a);
        const state = try compare(a, tmp.dir, &moved, "params.deck", &.{}, null, how, &reuse);
        moved.polys.items[1] = try square.at(a, 1090);
        const got = compare(a, tmp.dir, &moved, "params.deck", &.{}, state, how, &reuse);
        if (forced == null) _ = try got else try testing.expectError(error.TestExpectedEqual, got);
    }
}

test "a state written under another reach reuses no region of that rule" {
    // Oracle: the full run of the same file. A state written with every
    // reach forced to 0 holds one region per square; read by a run under
    // the true reaches over the same two met1 squares 90 nm apart, a
    // spacing rule's regions are cut at another reach and must all run
    // again (reused, they would miss the pair's finding), while the
    // figure rules, whose reach is 0 both times, keep theirs.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var layout: Layout = .{ .pairs = &.{.{ 7, 0 }}, .field = 10_000 };
    for ([_]i32{ 0, 1090 }) |x| try layout.polys.append(a, .{ .layer = 7, .datatype = 0, .pts = try a.dupe([2]i32, &.{ .{ x, 0 }, .{ x + 1000, 0 }, .{ x + 1000, 1000 }, .{ x, 1000 } }) });
    // The forced run itself misses the pair: only its state is read.
    try tmp.dir.writeFile(io, .{ .sub_path = "edited.gds", .data = try layout.gds(a) });
    const forced = try harness.runOnce(a, tmp.dir, .{ .layout = "edited.gds", .deck = "params.deck" }, &.{}, .{ .session = true, .options = .{ .region_rows = 1, .force_halo = 0 } });
    const state = forced.state;
    var second: Reuse = .{};
    _ = try compare(a, tmp.dir, &layout, "params.deck", &.{}, state, .{ .options = .{ .region_rows = 1 } }, &second);
    // The figure rules kept their regions: the comparison reused something.
    try testing.expect(second.kept > 0 and second.ran > 0);
}

test "a net rule re-checks only the regions whose nets an edit changed" {
    // Oracle: the full run of the same file, and hand-worked: met1 squares
    // A and B 200 nm apart on two nets break `nets: different` at 300 nm
    // (one finding); five more squares 6 um apart are regions of their
    // own. Joining A and B by two vias and a met2 bar, no met1 row moved,
    // puts them on one net: the full run drops the finding, and so must
    // the recheck, which runs A and B's region again and keeps the five.
    // With the net classes ignored (`ignore_nets`) the region is reused
    // stale and the comparison goes red.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const text = params_deck ++ "rule met1.dn space(met1; nets: different) >= 300nm\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = text });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var layout: Layout = .{ .pairs = &.{.{ 7, 0 }}, .field = 50_000 };
    for ([_]i32{ 0, 1200, 10_000, 16_000, 22_000, 28_000, 34_000 }) |x| try layout.polys.append(a, try squareOn(a, 7, x, 0, 1000));
    for ([_]bool{ false, true }) |ignore| {
        const how: harness.How = .{ .options = .{ .region_rows = 1, .ignore_nets = ignore } };
        var edited = layout;
        edited.polys = try layout.polys.clone(a);
        var first: Reuse = .{};
        const state = try compare(a, tmp.dir, &edited, "params.deck", &.{}, null, how, &first);
        const before = try harness.runOnce(a, tmp.dir, .{ .layout = "edited.gds", .deck = "params.deck" }, &.{}, .{});
        try testing.expect(std.mem.indexOf(u8, before.report, "\"rule\":\"met1.dn\",\"layer\"") != null);
        // Two vias, one in each square, under one met2 bar.
        try edited.polys.appendSlice(a, &.{ try squareOn(a, 8, 400, 400, 200), try squareOn(a, 8, 1600, 400, 200), .{ .layer = 9, .datatype = 0, .pts = try a.dupe([2]i32, &.{ .{ 300, 300 }, .{ 1900, 300 }, .{ 1900, 700 }, .{ 300, 700 } }) } });
        var second: Reuse = .{};
        const got = compare(a, tmp.dir, &edited, "params.deck", &.{}, state, how, &second);
        if (ignore) {
            try testing.expectError(error.TestExpectedEqual, got);
            continue;
        }
        _ = try got;
        const after = try harness.runOnce(a, tmp.dir, .{ .layout = "edited.gds", .deck = "params.deck" }, &.{}, .{ .session = true, .previous = state, .options = how.options });
        try testing.expect(std.mem.indexOf(u8, after.report, "\"rule\":\"met1.dn\",\"layer\"") == null);
        // The net rule went by region: five regions kept, A and B's run again.
        const at = for (after.names, 0..) |n, k| (if (std.mem.eql(u8, n, "met1.dn")) break k) else return error.TestUnexpectedResult;
        try testing.expectEqual(null, after.trace[at].whole);
        try testing.expectEqual(5, after.trace[at].kept);
        try testing.expectEqual(1, after.trace[at].ran);
    }
}

test "with every reach forced to 0 the seeded comparison fails" {
    // Oracle: the mutation the module doc names: the shipped sky130 deck's
    // seeded comparison, every reach forced to 0, must find a difference
    // within its rounds, or the comparison could not see a wrong reach.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var reuse: Reuse = .{};
    var layout = try Layout.fromRandom(a, gpurify.pdks.sky130, 4, 4, 12_000);
    const got = editRounds(a, tmp.dir, &layout, "sky130", &gpurify.pdks.decks, 104, 6, .{ .options = .{ .region_rows = 2, .force_halo = 0 } }, &reuse);
    try testing.expectError(error.TestExpectedEqual, got);
}

test "one thread and four leave the same state bytes" {
    // Oracle: determinism (AGENTS.md): the state of a run, and of a
    // recheck from it, is the same bytes on one worker and on four.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var layout = try Layout.fromRandom(a, gpurify.pdks.gf180mcu, 9, 4, 12_000);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try layout.gds(a) });
    const inputs: gpurify.Inputs = .{ .layout = "t.gds", .deck = "gf180mcu" };
    const one = try harness.runOnce(a, tmp.dir, inputs, &gpurify.pdks.decks, .{ .session = true, .options = small });
    const four = try harness.runOnce(a, tmp.dir, inputs, &gpurify.pdks.decks, .{ .session = true, .options = small, .threads = 4 });
    try testing.expectEqualSlices(u8, one.state, four.state);
    var rng: testgen.Rng = .init(5);
    try layout.edit(a, &rng);
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = try layout.gds(a) });
    const again_one = try harness.runOnce(a, tmp.dir, inputs, &gpurify.pdks.decks, .{ .session = true, .previous = one.state, .options = small });
    const again_four = try harness.runOnce(a, tmp.dir, inputs, &gpurify.pdks.decks, .{ .session = true, .previous = one.state, .options = small, .threads = 4 });
    try testing.expectEqualSlices(u8, again_one.state, again_four.state);
    try testing.expect(one.state.len > 100);
}

test "an edit re-checks only the regions it touches" {
    // Oracle: hand-derived. Twenty met1 squares 5 um apart, each its own
    // region (one row a region); narrowing the fifth to 80 nm re-runs
    // `met1.min_width` on that one region and keeps the other nineteen,
    // whose findings are none; the recheck finds the new width finding.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "params.deck", .data = params_deck });
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var layout: Layout = .{ .pairs = &.{.{ 7, 0 }}, .field = 100_000 };
    for (0..20) |k| {
        const x: i32 = @intCast(k * 6000);
        try layout.polys.append(a, .{ .layer = 7, .datatype = 0, .pts = try a.dupe([2]i32, &.{ .{ x, 0 }, .{ x + 1000, 0 }, .{ x + 1000, 1000 }, .{ x, 1000 } }) });
    }
    const how: harness.How = .{ .options = .{ .region_rows = 1 } };
    var reuse: Reuse = .{};
    const state = try compare(a, tmp.dir, &layout, "params.deck", &.{}, null, how, &reuse);
    layout.polys.items[4].pts = try a.dupe([2]i32, &.{ .{ 24_000, 0 }, .{ 24_080, 0 }, .{ 24_080, 1000 }, .{ 24_000, 1000 } });
    try tmp.dir.writeFile(io, .{ .sub_path = "edited.gds", .data = try layout.gds(a) });
    const got = try harness.runOnce(a, tmp.dir, .{ .layout = "edited.gds", .deck = "params.deck" }, &.{}, .{ .session = true, .previous = state, .options = how.options });
    var by_region = false;
    for (got.trace) |t| {
        if (t.whole != null) continue;
        // Every rule by region kept 19 squares' regions and ran one.
        try testing.expectEqual(19, t.kept);
        try testing.expectEqual(1, t.ran);
        by_region = true;
    }
    try testing.expect(by_region);
    try testing.expect(std.mem.indexOf(u8, got.report, "\"rule\":\"met1.min_width\",\"layer\":7") != null);
}

test "the route table is printed in the docs" {
    // Oracle: the docs page's table against the table the code holds,
    // line for line.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var table: std.Io.Writer.Allocating = .init(a);
    try incremental.cache.writeTable(&table.writer);
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    const page = try root.readFileAlloc(io, "docs/src/reference/drc/incremental.md", a, .unlimited);
    var lines = std.mem.splitScalar(u8, table.written(), '\n');
    var rows: u32 = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var cols = std.mem.splitScalar(u8, line, ' ');
        const row = try std.fmt.allocPrint(a, "| `{s}` | {s} |", .{ cols.next().?, cols.next().? });
        rows += 1;
        if (std.mem.indexOf(u8, page, row) == null) {
            std.debug.print("missing from the docs: {s}\n", .{row});
            return error.TestExpectedEqual;
        }
    }
    try testing.expectEqual(rows, std.mem.count(u8, page, "\n| `"));
}

/// A square of side `side` on GDS layer `layer`, its low corner at
/// (`x`, `y`).
fn squareOn(a: Allocator, layer: u16, x: i32, y: i32, side: i32) !harness.Poly {
    return .{ .layer = layer, .datatype = 0, .pts = try a.dupe([2]i32, &.{ .{ x, y }, .{ x + side, y }, .{ x + side, y + side }, .{ x, y + side } }) };
}

/// The drawn polygons of `path` in `dir`, loaded under `deck`.
fn loadLayout(a: Allocator, dir: std.Io.Dir, path: []const u8, deck: []const u8, decks: []const gpurify.NamedDeck) !Layout {
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.load(gpa, a, io, dir, .{ .layout = path, .deck = deck }, decks, &diag);
    return Layout.fromStore(a, &loaded);
}
