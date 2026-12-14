//! A run under a deck recipe (D56): the report holds exactly the full
//! run's rows for the recipe's rules, every other deck rule recorded
//! `skipped: not_selected`, which neither passes nor fails the run; a
//! recipe the deck does not state refuses the selected checks (E3404).

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gpurify = @import("gpurify");
const check = @import("check");
const gpa = testing.allocator;
const io = testing.io;

const params_deck = @embedFile("../fixtures/params.deck");

/// Two recipes over params.deck: one glob, and plain ids mixed with globs
/// spanning DRC and ERC rules.
const recipes =
    \\recipe metal { met1.* }
    \\recipe mixed { off_grid angle esd_* *.min_enclosure floating_gate }
    \\
;

/// Each recipe's rules, by a predicate written by hand from the patterns
/// (not by the deck's glob matcher).
const Picks = struct {
    name: []const u8,
    picks: *const fn ([]const u8) bool,
};

const picks = [_]Picks{
    .{ .name = "metal", .picks = &metal },
    .{ .name = "mixed", .picks = &mixed },
};

// ---- private ----

fn metal(id: []const u8) bool {
    return std.mem.startsWith(u8, id, "met1.");
}

fn mixed(id: []const u8) bool {
    const eql = std.mem.eql;
    return eql(u8, id, "off_grid") or eql(u8, id, "angle") or eql(u8, id, "floating_gate") or
        std.mem.startsWith(u8, id, "esd_") or std.mem.endsWith(u8, id, ".min_enclosure");
}

/// A DRC and ERC run of `layout` (under tests/fixtures) under params.deck
/// with the recipes appended, selecting `recipe`.
fn runOn(a: Allocator, layout: []const u8, recipe: ?[]const u8) !gpurify.Run {
    return runDeck(a, layout, params_deck ++ recipes, recipe);
}

/// `runOn` under the deck text `deck`.
fn runDeck(a: Allocator, layout: []const u8, deck: []const u8, recipe: ?[]const u8) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(a, "{s}/tests/fixtures/{s}", .{ paths.root, layout });
    const gds = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    try tmp.dir.writeFile(io, .{ .sub_path = "top.gds", .data = gds });
    try tmp.dir.writeFile(io, .{ .sub_path = "top.deck", .data = deck });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, a, io, tmp.dir, .{ .layout = "top.gds", .deck = "top.deck" }, .{ .checks = .{ .drc = true, .erc = true }, .recipe = recipe }, &.{}, &diag);
}

fn json(a: Allocator, r: *const gpurify.Run, violations: *const check.report.Violations, runs: []const check.report.RuleRun, summary: gpurify.Summary) ![]const u8 {
    const header: gpurify.@"export".Header = .{ .tool_version = "test", .deck_path = "deck", .layout_path = "" };
    var out: std.Io.Writer.Allocating = .init(a);
    try gpurify.@"export".json.writeReport(&out.writer, &header, &r.loaded.strings, &r.loaded.deck.deck.layers, r.loaded.grid, violations, &r.outputs.waived, runs, r.outputs.run_domain.items, r.outputs.refusals.items, summary);
    return out.written();
}

/// Whether `rule` is one of the deck's own rules (not an integration or
/// LVS row).
fn deckRule(r: *const gpurify.Run, rule: anytype) bool {
    for (r.loaded.deck.deck.rules.spec) |spec| if (spec.id == rule) return true;
    return false;
}

/// The `.gds` fixtures under tests/fixtures/`dir`, sorted.
fn layouts(a: Allocator, dir: []const u8) ![]const []const u8 {
    const path = try std.fmt.allocPrint(a, "{s}/tests/fixtures/{s}", .{ paths.root, dir });
    var d = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer d.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = d.iterate();
    while (try it.next(io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".gds")) continue;
        try names.append(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, e.name }));
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return names.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn notSelected(o: check.report.Outcome) bool {
    return o == .skipped and o.skipped == .not_selected;
}

test "a recipe's report is the full report's rows for its rules" {
    // Oracle: metamorphic relation over every DRC and ERC fixture: the
    // report under a recipe equals, byte for byte, the full run's report
    // with the rows of rules outside the recipe dropped and their runs
    // `skipped: not_selected` (examined 0, violations 0); the recipe's rules are
    // picked by a predicate written by hand from its patterns. Summary
    // counts are checked against the kept rows.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(a, try layouts(a, "drc"));
    try all.appendSlice(a, try layouts(a, "erc"));
    var dropped_rows: usize = 0;
    var kept_rows: usize = 0;
    for (all.items) |layout| {
        const full = try runOn(a, layout, null);
        for (picks) |p| {
            const under = try runOn(a, layout, p.name);
            const s = &full.loaded.strings;
            var kept: check.report.Violations = .{};
            for (full.outputs.violations.rule.items, 0..) |rule, row| {
                if (deckRule(&full, rule) and !p.picks(s.resolve(rule))) {
                    dropped_rows += 1;
                    continue;
                }
                try kept.pushRow(a, &full.outputs.violations, @intCast(row));
            }
            kept_rows += kept.len();
            const runs = try a.dupe(check.report.RuleRun, full.outputs.runs.items);
            var clean: u32 = 0;
            var skipped: u32 = 0;
            var unselected: u32 = 0;
            for (runs) |*run| {
                if (deckRule(&full, run.rule) and !p.picks(s.resolve(run.rule))) {
                    run.* = .{ .rule = run.rule, .outcome = .{ .skipped = .not_selected }, .examined = 0, .violations = 0 };
                    unselected += 1;
                    continue;
                }
                clean += @intFromBool(run.outcome == .ran and run.violations == 0);
                skipped += @intFromBool(run.outcome != .ran);
            }
            const want = try json(a, &full, &kept, runs, under.summary);
            const got = try json(a, &under, &under.outputs.violations, under.outputs.runs.items, under.summary);
            if (!std.mem.eql(u8, want, got)) {
                std.debug.print("{s} under `{s}`:\nwant {s}\n got {s}\n", .{ layout, p.name, want, got });
                return error.TestUnexpectedResult;
            }
            try testing.expectEqual(kept.len(), under.summary.violations);
            try testing.expectEqual(clean, under.summary.rules_clean);
            try testing.expectEqual(skipped, under.summary.rules_skipped);
            try testing.expectEqual(unselected, under.summary.rules_not_selected);
            try testing.expect(under.summary.drc == .ran and under.summary.erc == .ran);
        }
    }
    // The relation is not vacuous: rows were both kept and dropped.
    try testing.expect(dropped_rows > 0 and kept_rows > 0);
}

test "not selected neither fails nor passes a run" {
    // Oracle: hand-worked from params.deck on DRC_ANG_FAIL: the full run
    // fails on its `angle` finding; under `metal` that rule is
    // `skipped: not_selected`, so the run's verdict is met1's rules' alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try runOn(a, "drc/DRC_ANG_FAIL.gds", null);
    const under = try runOn(a, "drc/DRC_ANG_FAIL.gds", "metal");
    const angle = full.loaded.strings.get("angle").?;
    var found = false;
    for (full.outputs.runs.items) |r| if (r.rule == angle) {
        try testing.expect(r.outcome == .ran and r.violations > 0);
        found = true;
    };
    try testing.expect(found);
    try testing.expect(!full.summary.passed());
    // The met1 rules the full run did not run, counted from its records.
    var met1_skipped: u32 = 0;
    for (full.outputs.runs.items) |r| {
        if (metal(full.loaded.strings.resolve(r.rule))) met1_skipped += @intFromBool(r.outcome != .ran);
    }
    var not_selected: u32 = 0;
    for (under.outputs.runs.items) |r| {
        const id = under.loaded.strings.resolve(r.rule);
        if (std.mem.eql(u8, id, "angle")) try testing.expect(notSelected(r.outcome));
        if (metal(id)) try testing.expect(!notSelected(r.outcome));
        not_selected += @intFromBool(notSelected(r.outcome));
    }
    // params.deck states 45 rules, 22 of them `met1.*`.
    try testing.expectEqual(45 - 22, not_selected);
    try testing.expectEqual(45 - 22, under.summary.rules_not_selected);
    try testing.expectEqual(met1_skipped, under.summary.rules_skipped);
    var met1_errors: u32 = 0;
    for (under.outputs.violations.severity.items) |sev| met1_errors += @intFromBool(sev == .@"error");
    try testing.expectEqual(met1_errors == 0 and met1_skipped == 0, under.summary.passed());
}

test "a recipe the deck does not state refuses the selected checks" {
    // Oracle: the fail-closed rule (docs/src/reference/deck/recipes.md):
    // DRC and ERC refused with E3404 naming the recipe, no rule run, the
    // run failed; LVS and PEX, not selected, stay not selected.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runOn(a, "drc/DRC_ANG_FAIL.gds", "nightly");
    for ([_]gpurify.StageStatus{ r.summary.drc, r.summary.erc }) |st| {
        const why = switch (st) {
            .refused => |why| why,
            else => return error.TestUnexpectedResult,
        };
        try testing.expectEqualStrings("E3404: the deck states no recipe `nightly`", why);
    }
    try testing.expect(r.summary.lvs == .not_selected and r.summary.pex == .not_selected);
    try testing.expectEqual(0, r.outputs.runs.items.len);
    try testing.expect(!r.summary.passed());
}

test "a staged deck under a recipe holds back what the whole deck's run holds back" {
    // Oracle: hand-worked: params.deck split into two stages, `angle`
    // opening the second. On DRC_ANG_FAIL the full run's first stage
    // finds an error, so `angle` is held back. A recipe is the selection
    // `--rule` makes (docs/src/reference/deck/recipes.md): every stage
    // runs, so under a recipe of `angle` alone `angle` is held back as in
    // the full run, and every other rule is not selected.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const first = std.mem.indexOf(u8, params_deck, "\nrule ").? + 1;
    const second = std.mem.indexOf(u8, params_deck, "\nrule angle ").? + 1;
    const deck = try std.mem.concat(a, u8, &.{ params_deck[0..first], "stage s1\n", params_deck[first..second], "stage s2\n", params_deck[second..], "recipe late { angle }\n" });
    const full = try runDeck(a, "drc/DRC_ANG_FAIL.gds", deck, null);
    const under = try runDeck(a, "drc/DRC_ANG_FAIL.gds", deck, "late");
    for ([_]*const gpurify.Run{ &full, &under }) |r| {
        var held: u32 = 0;
        for (r.outputs.runs.items) |run| if (std.mem.eql(u8, r.loaded.strings.resolve(run.rule), "angle")) {
            try testing.expect(run.outcome == .skipped and run.outcome.skipped == .earlier_stage);
            try testing.expectEqual(0, run.violations);
            held += 1;
        };
        try testing.expectEqual(1, held);
    }
    for (under.outputs.runs.items) |r| {
        if (!std.mem.eql(u8, under.loaded.strings.resolve(r.rule), "angle")) try testing.expect(notSelected(r.outcome));
    }
    try testing.expectEqual(45, under.outputs.runs.items.len);
    try testing.expectEqual(44, under.summary.rules_not_selected);
    try testing.expectEqual(0, under.outputs.violations.len());
    try testing.expect(!under.summary.passed());
}
