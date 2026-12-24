//! The early-stage rule subset (src/gpurify/early/root.zig, catalog
//! FLOW-013) against the full run. The oracle throughout is the full run
//! of the same deck on the same layout: an early report must hold, for
//! every rule it ran, that rule's record and findings byte for byte, and
//! list every other rule of the deck by name as not run. The class of a
//! rule is held apart, by classes.zig.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const gpurify = @import("gpurify");
const common = @import("common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Three local rules, three that are not: a net spacing, a window density
/// and a count. Work by hand on `hand_layout` (1 plus the rows on the
/// layers read): m1.w 4, m1.s 4, v1.en 6.
const hand_deck =
    \\grid 1nm
    \\layer m1 = gds(1, 0)
    \\layer v1 = gds(2, 0)
    \\layer m2 = gds(3, 0)
    \\connect conductors [m1, m2]
    \\connect via v1 [m2, m1]
    \\rule m1.w width(m1) >= 100nm
    \\rule m1.s space(m1) >= 100nm
    \\rule v1.en enclosure(v1, m1) >= 20nm
    \\rule m1.ns space(m1; nets: different) >= 300nm
    \\rule m1.den density(m1; window: 4um, step: 2um) >= 20%
    \\rule m1.cnt count(m1) <= 100
    \\
;

/// Three m1 rectangles, the second 90 nm wide and 50 nm from the first;
/// two vias, the second 10 nm inside its m1.
const hand_layout = [_]common.Rect{
    .{ 1, 0, .{ 0, 0, 1000, 1000 } },
    .{ 1, 0, .{ 1050, 0, 2050, 90 } },
    .{ 1, 0, .{ 3000, 0, 4000, 1000 } },
    .{ 2, 0, .{ 100, 100, 300, 300 } },
    .{ 2, 0, .{ 3010, 100, 3210, 300 } },
};

// ---- private ----

/// Fails unless `early` holds, for every rule it ran, `full`'s record and
/// findings of that rule byte for byte, and lists every rule of `full` once,
/// ran or not. Returns the names it ran and did not, for the caller's own
/// checks.
fn expectFiltered(a: Allocator, full: *const gpurify.Run, early: *const gpurify.Run) !struct { ran: []const []const u8, unrun: []const []const u8 } {
    const ran = try common.names(a, early, true);
    const unrun = try common.names(a, early, false);
    try testing.expectEqual(0, (try common.names(a, full, false)).len);
    const all = try std.mem.concat(a, []const u8, &.{ ran, unrun });
    std.mem.sort([]const u8, all, {}, lessName);
    const want = try common.names(a, full, true);
    try testing.expectEqual(want.len, all.len);
    for (want, all) |w, g| try testing.expectEqualStrings(w, g);
    for (ran) |name| {
        const in_full = try common.ruleBytes(a, full, full.loaded.strings.get(name).?);
        const in_early = try common.ruleBytes(a, early, early.loaded.strings.get(name).?);
        testing.expectEqualStrings(in_full, in_early) catch |err| {
            std.debug.print("rule {s}\n", .{name});
            return err;
        };
    }
    return .{ .ran = ran, .unrun = unrun };
}

/// The JSON report of a run, as the CLI writes it.
fn jsonOf(a: Allocator, r: *const gpurify.Run) ![]const u8 {
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = "layout" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, &r.outputs.violations, &r.outputs.waived, r.outputs.runs.items, r.outputs.run_domain.items, r.outputs.refusals.items, r.summary);
    return out.written();
}

/// The text report's rule records and summary.
fn textOf(a: Allocator, r: *const gpurify.Run) ![]const u8 {
    const text = gpurify.@"export".text;
    var out: std.Io.Writer.Allocating = .init(a);
    try text.writeRuns(&out.writer, &r.loaded.strings, r.outputs.runs.items, r.outputs.refusals.items, r.outputs.spared.items);
    try text.writeSummary(&out.writer, r.summary);
    return out.written();
}

/// `names` as one string, comma-separated, for a readable comparison.
fn joined(a: Allocator, names: []const []const u8) ![]const u8 {
    return std.mem.join(a, ",", names);
}

/// The hand layout and `deck` written into `dir` as `hand.gds` and `hand.deck`.
fn writeHand(a: Allocator, dir: std.Io.Dir, deck: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = "hand.gds", .data = try common.gdsOf(a, &hand_layout) });
    try dir.writeFile(io, .{ .sub_path = "hand.deck", .data = deck });
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

// ---- tests ----

test "each skip reason says whether the run was asked for the rule, by name" {
    // Oracle: docs/src/reference/report.md and outcomes.md, read by hand:
    // a rule left out by --rule, --skip-rule, a recipe, --early-rules or
    // --early-budget was never asked for; every other skip fails the run.
    // The list names every reason, so a new one fails here until it is
    // given its answer.
    var a_state: std.heap.ArenaAllocator = .init(gpa);
    defer a_state.deinit();
    const a = a_state.allocator();
    var got: std.ArrayList(u8) = .empty;
    for (std.enums.values(@import("check").report.SkipReason)) |why|
        try got.print(a, "{t}={}\n", .{ why, gpurify.asked(.{ .skipped = why }) });
    try testing.expectEqualStrings(
        \\no_design_intent=true
        \\not_in_deck=true
        \\empty_layer=true
        \\earlier_stage=true
        \\not_selected=false
        \\not_early=false
        \\over_budget=false
        \\needs_layout=true
        \\
    , got.items);
    try testing.expect(gpurify.asked(.ran) and gpurify.asked(.refused));
}

test "an early report is the full report filtered to the rules it ran, on every shipped deck's layouts" {
    // Oracle: the full run (module doc), on the nine ASAP7 cells under the
    // shipped ASAP7 deck and on two seeded random layouts over every drawn
    // layer of each shipped deck; each early run must run some rule, and
    // the decks must leave some out (sky130's DRC rules are all local), or
    // the equality proves nothing.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var cells = try root.openDir(io, "tests/fixtures/asap7", .{ .iterate = true });
    defer cells.close(io);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var it = cells.iterate();
    var seen: u32 = 0;
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".gds")) continue;
        const full = try common.runDrc(a, cells, entry.name, "asap7", .{});
        const early = try common.runDrc(a, cells, entry.name, "asap7", .{ .early = .{} });
        const got = try expectFiltered(a, &full, &early);
        try testing.expect(got.ran.len > 0 and got.unrun.len > 0);
        seen += 1;
    }
    try testing.expectEqual(9, seen);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var any_unrun = false;
    for (gpurify.pdks.all, 0..) |deck, k| for ([_]u64{ 1, 2 }) |seed| {
        try tmp.dir.writeFile(io, .{ .sub_path = "random.gds", .data = try common.gdsOf(a, try common.randomRects(a, deck.name, 16 * k + seed, 6, 0)) });
        const full = try common.runDrc(a, tmp.dir, "random.gds", deck.name, .{});
        const early = try common.runDrc(a, tmp.dir, "random.gds", deck.name, .{ .early = .{} });
        const got = try expectFiltered(a, &full, &early);
        try testing.expect(got.ran.len > 0);
        any_unrun = any_unrun or got.unrun.len > 0;
    };
    try testing.expect(any_unrun);
}

test "the rules an early run leaves out are the deck's rule names minus the ones it ran" {
    // Oracle: the hand deck's classes by hand: width, space and enclosure
    // read their shapes alone; net spacing reads the nets, window density
    // and count the whole layout. Names compared, never counts; the not-run
    // rules print `not selected (early)` and the run passes.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir, hand_deck);
    const full = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    const early = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    const got = try expectFiltered(a, &full, &early);
    try testing.expectEqualStrings("m1.s,m1.w,v1.en", try joined(a, got.ran));
    try testing.expectEqualStrings("m1.cnt,m1.den,m1.ns", try joined(a, got.unrun));
    const text = try textOf(a, &early);
    for (got.unrun) |name| try testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(a, "  {s}: not selected (early), examined 0 shapes, found 0 violations\n", .{name})) != null);
    try testing.expect(std.mem.indexOf(u8, text, "  3 rules not selected\n") != null);
    // The hand layout's three planted findings, all of local rules.
    try testing.expectEqual(3, early.outputs.violations.len());
    try testing.expect(!early.summary.passed());
    try testing.expectEqual(0, early.summary.rules_skipped);
}

test "a budget takes the local rules cheapest first, deck order among equals, and stops at the first that does not fit" {
    // Oracle: the work by hand (hand_deck's doc: m1.w 4, m1.s 4, v1.en 6).
    // 0 runs none; 7 takes m1.w and stops at m1.s; 8 and 13 take m1.w and
    // m1.s and stop at v1.en (6 > 0, 6 > 5); 14 takes all three, and so
    // gives the bytes of no budget at all, as does the largest budget.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir, hand_deck);
    const cases = [_]struct { u64, []const u8, []const u8 }{
        .{ 0, "", "m1.s,m1.w,v1.en" },
        .{ 7, "m1.w", "m1.s,v1.en" },
        .{ 8, "m1.s,m1.w", "v1.en" },
        .{ 13, "m1.s,m1.w", "v1.en" },
        .{ 14, "m1.s,m1.w,v1.en", "" },
    };
    const none = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    for (cases) |c| {
        const r = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{ .budget = c[0] } });
        try testing.expectEqualStrings(c[1], try joined(a, try common.names(a, &r, true)));
        var unreached: std.ArrayList([]const u8) = .empty;
        for (r.outputs.runs.items) |run| if (run.outcome == .skipped and run.outcome.skipped == .over_budget) try unreached.append(a, r.loaded.strings.resolve(run.rule));
        std.mem.sort([]const u8, unreached.items, {}, lessName);
        try testing.expectEqualStrings(c[2], try joined(a, unreached.items));
        if (c[0] == 14) try testing.expectEqualStrings(try jsonOf(a, &none), try jsonOf(a, &r));
    }
    const most = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{ .budget = std.math.maxInt(u64) } });
    try testing.expectEqualStrings(try jsonOf(a, &none), try jsonOf(a, &most));
    // A budget of 0 runs nothing, says so per rule, and passes.
    const zero = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{ .budget = 0 } });
    const text = try textOf(a, &zero);
    for ([_][]const u8{ "m1.s", "m1.w", "v1.en" }) |name| try testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(a, "  {s}: not reached (budget), examined 0 shapes, found 0 violations\n", .{name})) != null);
    try testing.expect(std.mem.indexOf(u8, text, ": ran,") == null);
    try testing.expect(zero.summary.passed());
    try testing.expect(std.mem.indexOf(u8, try jsonOf(a, &zero), "\"outcome\":\"not_reached:budget\"") != null);
}

test "a budgeted early run gives the same bytes on 1 job and on N, in any order" {
    // Oracle: the one-job run, against 2 and 4 workers and a seeded random
    // order, on a seeded random layout of each shipped deck, the budget
    // half the local rules' work so some run and some do not.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for (gpurify.pdks.all, 0..) |deck, k| {
        try tmp.dir.writeFile(io, .{ .sub_path = "random.gds", .data = try common.gdsOf(a, try common.randomRects(a, deck.name, 100 + k, 6, 0)) });
        const probe = try common.runDrc(a, tmp.dir, "random.gds", deck.name, .{ .early = .{} });
        var work: u64 = 0;
        for (probe.outputs.runs.items) |run| if (gpurify.asked(run.outcome)) {
            work += gpurify.early.workOf(&probe.loaded, run.rule);
        };
        const budget: gpurify.early.Options = .{ .budget = work / 2 };
        const one = try common.runDrc(a, tmp.dir, "random.gds", deck.name, .{ .early = budget, .device = .{ .backend = .cpu, .min_work = .never, .threads = 1 } });
        const want = try jsonOf(a, &one);
        try testing.expect(std.mem.indexOf(u8, want, "\"outcome\":\"not_reached:budget\"") != null);
        try testing.expect(std.mem.indexOf(u8, want, "\"outcome\":\"ran\"") != null);
        for ([_]struct { u16, gpurify.schedule.Plan }{ .{ 2, .{} }, .{ 4, .{} }, .{ 4, .{ .order = .{ .shuffled = 0x5eed } } } }) |s| {
            const many = try common.runDrc(a, tmp.dir, "random.gds", deck.name, .{ .early = budget, .device = .{ .backend = .cpu, .min_work = .never, .threads = s[0] }, .schedule = s[1] });
            try testing.expectEqualStrings(want, try jsonOf(a, &many));
        }
    }
}

test "a local kind reading a layer derived from the nets or the whole layout is left out, through any chain" {
    // Oracle: the classes of the derived operations by hand: `nets`,
    // `nets_touching` and `supply_nets` read the nets; `extent()` and a
    // mask split (`lele`) read the whole layout; `sized`, `gaps` and `not` read
    // their operands within their own lengths, so a layer built on one of
    // the former keeps its class. A width rule is local on a drawn layer
    // and on a layer sized from it or of its gaps, and on no other. Names compared.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir,
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\connect conductors [m1, m2]
        \\connect via v1 [m2, m1]
        \\layer fat = m1.sized(10nm)
        \\layer onnet = m1.nets("*")
        \\layer onnet_fat = onnet.sized(10nm)
        \\layer touching = m1.nets_touching(v1)
        \\lvs supply "VDD"
        \\layer supply = m1.supply_nets()
        \\layer box = extent()
        \\layer inner = box.sized(-10nm)
        \\layer gap = inner not m1
        \\layer mask = m1.lele(mask: 1, space: 80nm)
        \\layer mask_fat = mask.sized(10nm)
        \\layer near = m1.gaps(< 50nm)
        \\layer onnet_near = onnet.gaps(< 50nm)
        \\rule w.drawn width(m1) >= 100nm
        \\rule w.fat width(fat) >= 100nm
        \\rule w.onnet width(onnet) >= 100nm
        \\rule w.onnet_fat width(onnet_fat) >= 100nm
        \\rule w.touching width(touching) >= 100nm
        \\rule w.supply width(supply) >= 100nm
        \\rule w.box width(box) >= 100nm
        \\rule w.gap width(gap) >= 100nm
        \\rule w.mask width(mask) >= 100nm
        \\rule w.mask_fat width(mask_fat) >= 100nm
        \\rule w.near width(near) >= 100nm
        \\rule w.onnet_near width(onnet_near) >= 100nm
        \\
    );
    const full = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    const early = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    const got = try expectFiltered(a, &full, &early);
    try testing.expectEqualStrings("w.drawn,w.fat,w.near", try joined(a, got.ran));
    try testing.expectEqualStrings("w.box,w.gap,w.mask,w.mask_fat,w.onnet,w.onnet_fat,w.onnet_near,w.supply,w.touching", try joined(a, got.unrun));
}

test "a class recipe states a rule's class, and a rule in two refuses the run" {
    // Oracle: docs/src/reference/run-features.md (FLOW-013): `class_global`
    // holds a width rule out of the early run, `class_local` brings a
    // window density in, and a rule two class recipes hold refuses every
    // selected check with E3405, naming it, rather than run or drop it.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir, hand_deck ++ "recipe class_global { m1.w }\nrecipe class_local { m1.den }\n");
    const full = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    const early = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    const got = try expectFiltered(a, &full, &early);
    try testing.expectEqualStrings("m1.den,m1.s,v1.en", try joined(a, got.ran));
    try testing.expectEqualStrings("m1.cnt,m1.ns,m1.w", try joined(a, got.unrun));
    try writeHand(a, tmp.dir, hand_deck ++ "recipe class_global { m1.w }\nrecipe class_local { m1.* }\n");
    const both = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    try testing.expectEqualStrings("E3405: the rule `m1.w` is in two class recipes, `class_local` and `class_global`", both.summary.drc.refused);
    try testing.expectEqual(0, both.outputs.runs.items.len);
    // Without --early-rules the class recipes are recipes like any other.
    const plain = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    try testing.expectEqual(.ran, std.meta.activeTag(plain.summary.drc));
}

test "an early run of a staged deck holds back what the full run holds back" {
    // Oracle: the full run of the staged deck: its first stage finds the
    // width error, so the second stage's area rule is skipped in both, and
    // the early run reports it as the full run does; the stage's density
    // rule is left out as not early.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir,
        \\grid 1nm
        \\layer m1 = gds(1, 0)
        \\layer v1 = gds(2, 0)
        \\layer m2 = gds(3, 0)
        \\stage gross
        \\rule m1.w width(m1) >= 100nm
        \\rule m1.den density(m1; window: 4um, step: 2um) >= 20%
        \\stage signoff
        \\rule m1.a area(m1) >= 2um2
        \\
    );
    const full = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    const early = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    const got = try expectFiltered(a, &full, &early);
    try testing.expectEqualStrings("m1.a,m1.w", try joined(a, got.ran));
    try testing.expectEqualStrings("m1.den", try joined(a, got.unrun));
    try testing.expect(std.mem.indexOf(u8, try textOf(a, &early), "  m1.a: skipped, an earlier stage of the deck found errors; fix those first") != null);
}

test {
    _ = @import("classes.zig");
}

test "an early run keeps a rule's tolerance: a finding within it is dropped as in the full run" {
    // Oracle: by hand. The second m1 rectangle is 90 nm wide: `m1.w` flags
    // it, and `m1.wt`, the same rule with a 10 nm tolerance, does not
    // (|90 - 100| <= 10). The early run gives the full run's bytes for both.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try writeHand(a, tmp.dir, hand_deck ++ "rule m1.wt tolerance 10nm width(m1) >= 100nm\n");
    const full = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{});
    const early = try common.runDrc(a, tmp.dir, "hand.gds", "hand.deck", .{ .early = .{} });
    const got = try expectFiltered(a, &full, &early);
    try testing.expectEqualStrings("m1.s,m1.w,m1.wt,v1.en", try joined(a, got.ran));
    var rows: [2]u32 = @splat(0);
    for (early.outputs.violations.rule.items) |id| {
        const name = early.loaded.strings.resolve(id);
        if (std.mem.eql(u8, name, "m1.w")) rows[0] += 1;
        if (std.mem.eql(u8, name, "m1.wt")) rows[1] += 1;
    }
    try testing.expectEqual([2]u32{ 1, 0 }, rows);
}
