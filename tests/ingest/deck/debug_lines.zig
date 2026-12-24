//! The deck lines of the resistance debug (reports E40, E41, E42):
//! `report path <rule id> [heatmap <len>]` and the keyed `waive` lines
//! read, printed and read back, each misuse refused by name; and the
//! shipped decks' grid and ESD presets. New in the Zig port.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const deck = ingest.deck;
const fx = @import("fixture.zig");
const ok = fx.ok;
const oneError = fx.oneError;
const malformed = fx.malformed;
const gpa = testing.allocator;
const paths = @import("paths");
const geom = @import("geom");

const p2p_rule = "rule r1 p2p_resistance(; max: 1ohm)\nrule r2 p2p_resistance(; max: 2ohm)\n";

// ---- private ----

/// Each recipe of shipped deck `name`, by name, with its rule ids.
fn presets(a: std.mem.Allocator, name: []const u8, strings: *geom.StrTable) !deck.recipe.Recipes {
    const path = try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, name });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .unlimited);
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    const d = try deck.lower(a, gpa, &src, strings, &diag);
    return d.recipes;
}

/// Two name lists, compared in order.
fn expectNames(want: []const []const u8, got: []const []const u8) !void {
    const same = want.len == got.len and for (want, got) |w, g| {
        if (!std.mem.eql(u8, w, g)) break false;
    } else true;
    if (same) return;
    std.debug.print("want {any}\n got {any}\n", .{ want, got });
    return error.TestExpectedEqual;
}

test "report path reads its rule and pitch, prints, and reads back the same" {
    // Oracle: construct-from-answer and round trip. 2 µm at the 5 nm grid
    // is 2000 nm; a line without `heatmap` has pitch 0; the printed deck
    // parses to the same lines (deck/print's law for every statement).
    var o = try ok(p2p_rule ++ "report path r1 heatmap 2um\nreport path r2\n");
    defer o.deinit();
    const lines = o.d().reports.path.items;
    try testing.expectEqual(@as(usize, 2), lines.len);
    try testing.expectEqualStrings("r1", lines[0].rule);
    try testing.expectEqual(@as(i64, 2000), lines[0].pitch);
    try testing.expectEqualStrings("r2", lines[1].rule);
    try testing.expectEqual(@as(i64, 0), lines[1].pitch);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = fx.head ++ p2p_rule ++ "report path r1 heatmap 2um\nreport path r2\n";
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "report path r1 heatmap 2000nm\nreport path r2\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(src.reports.path.items.len, again.reports.path.items.len);
    for (src.reports.path.items, again.reports.path.items) |x, y| {
        try testing.expectEqualStrings(x.rule, y.rule);
        try testing.expectEqual(x.pitch, y.pitch);
    }
}

test "report path refuses each misuse by name" {
    // Oracle: definition (fail closed): a rule the deck lacks, a rule
    // stated twice, an unknown key and a pitch that is not positive are
    // each refused, the message naming what is wrong.
    const bad = [_][2][]const u8{
        .{ p2p_rule ++ "report path r1\nreport path r1\n", "report path r1 is already stated" },
        .{ p2p_rule ++ "report path r1 grid 1um\n", "unknown report path key `grid`" },
        .{ p2p_rule ++ "report path r1 heatmap 0um\n", "heatmap pitch must be positive" },
        .{ p2p_rule ++ "report paths r1\n", "unknown report `paths`" },
    };
    for (bad) |b| try oneError(b[0], b[1]);
    try malformed(p2p_rule ++ "report path r9\n", "report path r9: no rule of the deck has that id");
}

test "keyed waive lines read their key, print, and read back the same" {
    // Oracle: construct-from-answer and round trip: each key lands as
    // written (a path's points at the 1 nm deck grid), the layer form is
    // untouched beside them, and the printed deck parses to the same lines.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lines = "waive r1 met1\nwaive r1 net \"VDD*\"\nwaive r2 device \"X1.M?\"\nwaive r2 path (1um, 2um) (3um, 4um)\n";
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ p2p_rule ++ lines, try .init(1000), &diag);
    try testing.expectEqual(@as(usize, 1), src.waivers.items.len);
    const keyed = src.keyed_waivers.items;
    try testing.expectEqual(@as(usize, 3), keyed.len);
    try testing.expectEqualStrings("VDD*", keyed[0].key.net);
    try testing.expectEqualStrings("X1.M?", keyed[1].key.device);
    try testing.expectEqual([2][2]i64{ .{ 1000, 2000 }, .{ 3000, 4000 } }, keyed[2].key.path);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "waive r1 net \"VDD*\"\nwaive r2 device \"X1.M?\"\nwaive r2 path (1000nm, 2000nm) (3000nm, 4000nm)\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(keyed.len, again.keyed_waivers.items.len);
    for (keyed, again.keyed_waivers.items) |x, y| try testing.expect(std.meta.eql(std.meta.activeTag(x.key), std.meta.activeTag(y.key)));
    var o = try ok(p2p_rule ++ lines);
    defer o.deinit();
    try testing.expectEqual(@as(usize, 3), o.d().keyed_waivers.len);
}

test "keyed waive lines refuse each misuse by name" {
    // Oracle: definition (fail closed): an unknown key, a key stated twice
    // for one rule, a path point that is not (x, y), and a rule the deck
    // lacks are each refused, the message naming what is wrong.
    const bad = [_][2][]const u8{
        .{ p2p_rule ++ "waive r1 cell \"A\"\n", "unknown waiver key `cell`" },
        .{ p2p_rule ++ "waive r1 net \"A\"\nwaive r1 net \"A\"\n", "`r1` is already waived by this net" },
        .{ p2p_rule ++ "waive r1 path (1um) (2um, 3um)\n", "expected a point (x, y)" },
    };
    for (bad) |b| try oneError(b[0], b[1]);
    try malformed(p2p_rule ++ "waive r9 net \"A\"\n", "waive r9: no rule of the deck has that id");
}

test "the shipped decks' presets hold exactly their sourced grid and ESD rules" {
    // Oracle: the decks' own text, read by hand (report E42): each preset
    // lists the rows its comment cites, in deck order; asap7, whose
    // manual states no current density or ESD limit, ships IR drop alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const Want = struct { deck: []const u8, recipes: []const []const u8, grid: []const []const u8, esd: []const []const u8 };
    // gf180mcu's ESD MOSFET tables: a row for each kind of transistor, then
    // the rows on its pick-up ring.
    const esd_tables = [_][]const u8{
        "LVESD.3a",      "LVESD.3b",   "LVESD.1",    "LVESD.4b",   "LVESD.4c",     "LVESD.7",   "LVESD.7a",  "LVESD.8b",   "LVESD.8c",     "LVESD.11",   "LVESD.12",    "LVESD.13a",   "LVESD.13b",   "COLVESD.7", "COLVESD.7a",
        "HVNESD.1",      "HVNESD.4b",  "HVNESD.4c",  "HVNESD.7",   "HVNESD.7a",    "HVNESD.8b", "HVNESD.8c", "HVNESD.11",  "HVNESD.12",    "HVNESD.13a", "HVNESD.13b",  "COHVNESD.7",  "COHVNESD.7a", "HVPESD.1",  "HVPESD.4b",
        "HVPESD.4c",     "HVPESD.7",   "HVPESD.7a",  "HVPESD.8b",  "HVPESD.8c",    "HVPESD.11", "HVPESD.12", "HVPESD.13a", "HVPESD.13b",   "COHVPESD.7", "COHVPESD.7a", "LVESD.1.tap", "LVESD.5b",    "LVESD.6b",  "LVESD.6c",
        "LVESD.1.tap.p", "LVESD.5b.p", "LVESD.6b.p", "LVESD.6c.p", "HVNESD.1.tap", "HVNESD.5b", "HVNESD.6b", "HVNESD.6c",  "HVPESD.1.tap", "HVPESD.5b",  "HVPESD.6b",   "HVPESD.6c",
    };
    const wants = [_]Want{
        .{ .deck = "sky130", .recipes = &.{ "grid", "esd" }, .grid = &.{ "ir_drop", "EM.met1_mcon", "EM.met2_via1", "EM.met3_via2", "EM.met4_via3", "EM.met5_via4" }, .esd = &.{ "esd.pad", "vgs.esd_nfet" } },
        .{ .deck = "gf180mcu", .recipes = &.{ "grid", "esd" }, .grid = &.{ "EM.14.3_Mn", "EM.14.3_MT", "EM.14.4_Vn", "EM.14.4_CO", "ir_drop" }, .esd = &([_][]const u8{ "ESD.1", "ESD.2", "ESD.2.notch", "ESD.3a", "ESD.4b", "ESD.5a", "ESD.5b", "ESD.8", "ESD.clamp_path", "ESD.3b", "ESD.7", "ESD.9", "ESD.4a", "ESD.6", "ESD.pl", "ESD.10", "ESD.2.corner" } ++ esd_tables) },
        .{ .deck = "ihp_sg13g2", .recipes = &.{ "grid", "esd" }, .grid = &.{ "EM.Metal1", "EM.Metal2", "EM.Metal3", "EM.Metal4", "EM.Metal5", "EM.TopMetal1", "EM.TopMetal2", "ir_drop" }, .esd = &.{"ESD.pad"} },
        .{ .deck = "asap7", .recipes = &.{"grid"}, .grid = &.{"ir_drop"}, .esd = &.{} },
    };
    for (wants) |want| {
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const r = try presets(a, want.deck, &strings);
        var names: std.ArrayList([]const u8) = .empty;
        for (r.name) |n| try names.append(a, strings.resolve(n));
        try expectNames(want.recipes, names.items);
        for ([_][]const u8{ "grid", "esd" }, [_][]const []const u8{ want.grid, want.esd }) |preset, rules| {
            const found = r.find(&strings, preset) orelse {
                try testing.expectEqual(@as(usize, 0), rules.len);
                continue;
            };
            var ids: std.ArrayList([]const u8) = .empty;
            for (found) |id| try ids.append(a, strings.resolve(id));
            try expectNames(rules, ids.items);
        }
    }
}
