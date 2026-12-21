//! `--recipe` (D56) through the command line: a recipe is the selection
//! `--rule` names its rules with, `--rule` and `--skip-rule` narrow it,
//! and a `--rule` outside it or a recipe the deck does not state is
//! refused before any check runs; `gpurify deck` lists each recipe's rules
//! and refuses a pattern by name.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const gds = @import("testgen").gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

/// params.deck with two recipes: `met1.*`, and plain ids with globs over
/// DRC and ERC rules.
const recipes =
    \\recipe metal { met1.* }
    \\recipe mixed { off_grid angle esd_* *.min_enclosure floating_gate }
    \\
;

// ---- private ----

/// The rules of each recipe, by a predicate written by hand from its
/// patterns (not by the deck's glob matcher).
fn metal(id: []const u8) bool {
    return std.mem.startsWith(u8, id, "met1.");
}

fn mixed(id: []const u8) bool {
    const eql = std.mem.eql;
    return eql(u8, id, "off_grid") or eql(u8, id, "angle") or eql(u8, id, "floating_gate") or
        std.mem.startsWith(u8, id, "esd_") or std.mem.endsWith(u8, id, ".min_enclosure");
}

/// The rule ids of `domain` in plain.deck (no recipe: the JSON dump has no
/// place for one), from `gpurify deck`.
fn deckRules(arena: Allocator, dir: std.Io.Dir, domain: []const u8) ![]const []const u8 {
    const dump = try runIn(arena, dir, &.{ "deck", "plain.deck", "--format", "json" });
    try testing.expectEqual(0, dump[0]);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, dump[1], .{});
    var out: std.ArrayList([]const u8) = .empty;
    for (parsed.object.get("rules").?.array.items) |rule| {
        if (std.mem.eql(u8, rule.object.get("domain").?.string, domain)) try out.append(arena, rule.object.get("id").?.string);
    }
    return out.items;
}

/// `command layout.gds --deck recipes.deck` and `extra`, its exit code and
/// both streams.
fn ran(arena: Allocator, dir: std.Io.Dir, command: []const u8, extra: []const []const u8) !struct { u8, []const u8, []const u8 } {
    const argv = try std.mem.concat(arena, []const u8, &.{ &.{ command, "layout.gds", "--deck", "recipes.deck" }, extra });
    return runIn(arena, dir, argv);
}

/// `--rule R` for each of `rules`.
fn ruleFlags(arena: Allocator, rules: []const []const u8) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    for (rules) |r| try argv.appendSlice(arena, &.{ "--rule", r });
    return argv.items;
}

/// params.deck and DRC_ANG_FAIL.gds.
fn fixtures(arena: Allocator) !struct { []const u8, []const u8 } {
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const deck = try root.readFileAlloc(testing.io, "tests/fixtures/params.deck", arena, .unlimited);
    const layout = try root.readFileAlloc(testing.io, "tests/fixtures/drc/DRC_ANG_FAIL.gds", arena, .unlimited);
    return .{ deck, layout };
}

/// The ones of `rules` `picks` holds, but `but`.
fn picked(arena: Allocator, rules: []const []const u8, picks: *const fn ([]const u8) bool, but: ?[]const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (rules) |r| if (picks(r) and !(but != null and std.mem.eql(u8, r, but.?))) try out.append(arena, r);
    return out.items;
}

fn expectSameRun(got: anytype, want: anytype) !void {
    try testing.expectEqual(want[0], got[0]);
    try testing.expectEqualStrings(want[2], got[2]);
    try testing.expectEqualStrings(want[1], got[1]);
}

// ---- tests ----

test "--recipe is --rule of its rules, and --rule and --skip-rule narrow it" {
    // Oracle: equivalence with the `--rule` selection (metamorphic): for
    // each recipe and each command, `--recipe R` reports byte for byte
    // what `--rule` of each of R's rules does, R's rules picked by a
    // predicate written by hand from its patterns over the deck's own rule
    // list (`gpurify deck`); `--recipe R --skip-rule X` what `--rule` of
    // R's rules but X does; `--recipe R --rule X` what `--rule X` does.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck, const layout = try fixtures(arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plain.deck", .data = deck });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "recipes.deck", .data = try std.mem.concat(arena, u8, &.{ deck, recipes }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "layout.gds", .data = layout });
    var compared: u32 = 0;
    for ([_][]const u8{ "drc", "erc" }) |command| {
        const rules = try deckRules(arena, tmp.dir, command);
        for ([_][]const u8{ "metal", "mixed" }, [_]*const fn ([]const u8) bool{ &metal, &mixed }) |name, picks| {
            const held = try picked(arena, rules, picks, null);
            // `metal` holds no ERC rule: under `erc` it selects none.
            if (held.len == 0) {
                try testing.expectEqualStrings("erc", command);
                continue;
            }
            const whole = try ran(arena, tmp.dir, command, &.{ "--recipe", name });
            try expectSameRun(whole, try ran(arena, tmp.dir, command, try ruleFlags(arena, held)));
            const first = held[0];
            const narrowed = try ran(arena, tmp.dir, command, &.{ "--recipe", name, "--skip-rule", first });
            const rest = try picked(arena, rules, picks, first);
            if (rest.len > 0) try expectSameRun(narrowed, try ran(arena, tmp.dir, command, try ruleFlags(arena, rest)));
            const one = try ran(arena, tmp.dir, command, &.{ "--recipe", name, "--rule", first });
            try expectSameRun(one, try ran(arena, tmp.dir, command, &.{ "--rule", first }));
            try testing.expect(std.mem.indexOf(u8, whole[1], "rules not selected") != null);
            compared += 3;
        }
    }
    try testing.expect(compared >= 9);
}

test "--recipe refuses a --rule outside it, a recipe the deck lacks, and a command with no deck rules" {
    // Oracle: spec example (docs/src/reference/cli.md, Selecting rules):
    // each refused with its reason on standard error, exit 1, before any
    // check writes a report.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck, const layout = try fixtures(arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "recipes.deck", .data = try std.mem.concat(arena, u8, &.{ deck, recipes }) });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "layout.gds", .data = layout });
    const cases = [_]struct { []const u8, []const []const u8, []const u8 }{
        .{ "drc", &.{ "--recipe", "metal", "--rule", "angle" }, "--rule angle: the recipe `metal` does not hold it" },
        .{ "all", &.{ "--recipe", "mixed", "--rule", "angle", "--rule", "met1.min_width" }, "--rule met1.min_width: the recipe `mixed` does not hold it" },
        .{ "drc", &.{ "--recipe", "nightly" }, "E3404: the deck states no recipe `nightly`" },
        .{ "pex", &.{ "--recipe", "metal" }, "pex takes no --recipe" },
    };
    for (cases) |c| {
        const got = try ran(arena, tmp.dir, c[0], c[1]);
        try testing.expectEqual(1, got[0]);
        try testing.expectEqualStrings("", got[1]);
        if (std.mem.indexOf(u8, got[2], c[2]) == null) {
            std.debug.print("{s} {any}: wanted `{s}`, got: {s}\n", .{ c[0], c[1], c[2], got[2] });
            return error.TestUnexpectedResult;
        }
    }
    // A --skip-rule outside the recipe changes nothing.
    try expectSameRun(try ran(arena, tmp.dir, "drc", &.{ "--recipe", "metal", "--skip-rule", "angle" }), try ran(arena, tmp.dir, "drc", &.{ "--recipe", "metal" }));
}

test "the deck dump lists each recipe's rules, and refuses a pattern by name" {
    // Oracle: definition (docs/src/reference/deck/recipes.md: `met1.*`
    // holds every rule whose id starts `met1.`, in deck order), checked
    // against the dump's own `rules` ids by prefix, not by the recipe
    // expander; and `writeDeck`'s contract for a pattern (the dump has no
    // place for one): exit 1, nothing on standard output, the statement
    // named.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const deck, _ = try fixtures(arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = try std.mem.concat(arena, u8, &.{ deck, recipes }) });
    const dumped = try runIn(arena, tmp.dir, &.{ "deck", "d.deck", "--format", "json" });
    try testing.expectEqual(0, dumped[0]);
    const Dump = struct { rules: []const struct { id: []const u8 }, recipes: []const struct { name: []const u8, rules: []const []const u8 } };
    const doc = try std.json.parseFromSliceLeaky(Dump, arena, dumped[1], .{ .ignore_unknown_fields = true });
    var met1: std.ArrayList([]const u8) = .empty;
    for (doc.rules) |r| if (std.mem.startsWith(u8, r.id, "met1.")) try met1.append(arena, r.id);
    try testing.expect(met1.items.len > 0);
    try testing.expectEqual(2, doc.recipes.len);
    try testing.expectEqualStrings("metal", doc.recipes[0].name);
    try testing.expectEqualStrings("mixed", doc.recipes[1].name);
    try testing.expectEqualDeep(@as([]const []const u8, met1.items), doc.recipes[0].rules);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "d.deck", .data = try std.mem.concat(arena, u8, &.{ deck, "pattern ggnmos(pad, ground) [mos \"*\" (ground, ground, pad)]\n" }) });
    const got = try runIn(arena, tmp.dir, &.{ "deck", "d.deck", "--format", "json" });
    try testing.expectEqual(1, got[0]);
    try testing.expectEqualStrings("", got[1]);
    const want = "deck d.deck: the dump has no place for a `pattern` statement";
    if (std.mem.indexOf(u8, got[2], want) == null) {
        std.debug.print("wanted `{s}`, got: {s}\n", .{ want, got[2] });
        return error.TestUnexpectedResult;
    }
}

test "a recipe under --hierarchy hierarchical reports what the flat run does" {
    // Oracle: equivalence with the flat run (the hierarchy is a way to
    // run the deck, not a change to its report): for a recipe of the
    // local rule, of the density rule and of both, on a cell placed twice
    // (once turned), each with and without a --skip-rule, the
    // hierarchical run's exit code and stdout are the flat run's, byte for
    // byte. The flat layout is built for the whole deck, recipe or not
    // (hier_drc/need.zig reads every rule): its note may differ, so stderr
    // is compared after it.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &.{ .{ 1, 0, .{ 0, 0, 20, 100 } }, .{ 1, 0, .{ 100, 0, 200, 100 } } } },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 1000, 0 }, .quarter_turns = 1 } } },
    };
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data =
        \\grid 1nm
        \\layer a = gds(1, 0)
        \\rule a.width width(a) >= 40nm
        \\rule a.space space(a) >= 100nm
        \\rule a.den density(a; window: 1000nm, step: 1000nm) >= 0.5
        \\recipe local { a.width a.space }
        \\recipe den { a.den }
        \\recipe all { a.* }
        \\
    });
    var found: u32 = 0;
    for ([_][]const u8{ "local", "den", "all" }) |recipe| {
        for ([_][]const []const u8{ &.{}, &.{ "--skip-rule", "a.space" } }) |extra| {
            var got: [2]struct { u8, []const u8, []const u8 } = undefined;
            for ([_][]const u8{ "flat", "hierarchical" }, &got) |mode, *g| {
                const argv = try std.mem.concat(arena, []const u8, &.{ &.{ "drc", "t.gds", "--deck", "t.deck", "--recipe", recipe, "--hierarchy", mode }, extra });
                g.* = try runIn(arena, tmp.dir, argv);
            }
            try testing.expectEqual(got[0][0], got[1][0]);
            try testing.expectEqualStrings(got[0][1], got[1][1]);
            try testing.expect(std.mem.endsWith(u8, got[1][2], got[0][2]));
            // `all` with no --skip-rule leaves no rule out.
            const narrowed = !std.mem.eql(u8, recipe, "all") or extra.len > 0;
            try testing.expectEqual(narrowed, std.mem.indexOf(u8, got[0][1], "rules not selected") != null);
            found += @intFromBool(got[0][0] != 0);
        }
    }
    // Not vacuous: some recipe found something.
    try testing.expect(found > 0);
}
