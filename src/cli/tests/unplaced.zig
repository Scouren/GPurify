//! A text on a label layer that lies on no shape (catalog LVS-001), end to
//! end through the command line: every command runs on, the label is a
//! warning row by name, layer, place and cell, the comparison says which
//! name went with it, and a check that needs the name refuses by naming the
//! label. The modes that read a layout another way print the same rows.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const gds = testgen.gds;
const main = @import("../../main.zig");
const runIn = main.runIn;
const serve = @import("../serve/session.zig");
const version = @import("build_info").version;
const Text = @typeInfo(@FieldType(gds.Structure, "texts")).pointer.child;
const Rect = @typeInfo(@FieldType(gds.Structure, "rects")).pointer.child;

/// One transistor's layers: met1 pads over contacts, named by a text on
/// met1 (10, 5).
const deck =
    \\grid 1nm
    \\layer diff = gds(1, 0)
    \\layer poly = gds(2, 0)
    \\layer nsdm = gds(3, 0)
    \\layer cont = gds(8, 0)
    \\layer met1 = gds(10, 0)
    \\layer met1_label = gds(10, 5)
    \\layer sd = diff not poly
    \\layer gate = poly and diff and nsdm
    \\connect conductors [sd, poly, met1]
    \\connect touch_within_layer
    \\connect via cont [sd, met1]
    \\connect via cont [poly, met1]
    \\connect label met1_label names met1
    \\device mos gate model "nmos" terminals [poly, sd, sd]
    \\lvs tolerance default relative 2%
    \\rule m1.w width(met1) >= 100nm
    \\
;

/// An nmos of w = 500, l = 150: source pad, drain pad, gate pad.
const fet = [_]Rect{
    .{ 1, 0, .{ 0, 0, 1000, 500 } },      .{ 3, 0, .{ -100, -100, 1100, 600 } },
    .{ 2, 0, .{ 425, -200, 575, 1100 } }, .{ 2, 0, .{ 400, 900, 600, 1100 } },
    .{ 8, 0, .{ 100, 150, 300, 350 } },   .{ 10, 0, .{ 50, 100, 350, 400 } },
    .{ 8, 0, .{ 700, 150, 900, 350 } },   .{ 10, 0, .{ 650, 100, 950, 400 } },
    .{ 8, 0, .{ 450, 950, 550, 1050 } },  .{ 10, 0, .{ 350, 850, 650, 1150 } },
};
const on_source: Text = .{ 10, 5, 200, 250, "S" };
const on_drain: Text = .{ 10, 5, 800, 250, "D" };
const on_gate: Text = .{ 10, 5, 500, 1000, "G" };
const spice = ".subckt TOP D G S\nM0 D G S S nmos w=500n l=150n\n.ends\n";

/// A drain supply and a source ground, and a rule that reads them beside
/// one that does not.
const intent =
    \\{ "domains": { "core": { "voltage_mv": 1800 } },
    \\  "supplies": [ { "net": "D", "domain": "core", "role": "power" }, { "net": "S", "domain": "core", "role": "ground" } ] }
;
const intent_rules = "rule fg floating_gate(; labels_are_ports: true)\nrule fs floating_supply()\n";

// ---- private ----

fn write(arena: Allocator, dir: std.Io.Dir, name: []const u8, cells: []const gds.Structure) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, cells, &bytes);
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = bytes.items });
}

fn writeFet(arena: Allocator, dir: std.Io.Dir, extra: []const u8, texts: []const Text) !void {
    try write(arena, dir, "t.gds", &.{.{ .name = "TOP", .rects = &fet, .texts = texts }});
    try dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = try std.mem.concat(arena, u8, &.{ deck, extra }) });
    try dir.writeFile(testing.io, .{ .sub_path = "t.spice", .data = spice });
}

fn expectHas(text: []const u8, part: []const u8) !void {
    testing.expect(std.mem.indexOf(u8, text, part) != null) catch |e| {
        std.debug.print("no \"{s}\" in:\n{s}\n", .{ part, text });
        return e;
    };
}

fn expectLacks(text: []const u8, part: []const u8) !void {
    testing.expect(std.mem.indexOf(u8, text, part) == null) catch |e| {
        std.debug.print("\"{s}\" in:\n{s}\n", .{ part, text });
        return e;
    };
}

// ---- tests ----

test "drc runs past a label on no shape, and names it with its layer, place and cell" {
    // Oracle: by hand: the text STRAY at (5, 5) um of cell TOP is over
    // nothing. The run passes (exit 0) with one warning row that says so,
    // and the layout without that text has no such row or rule.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFet(arena, tmp.dir, "", &.{ on_source, .{ 10, 5, 5000, 5000, "STRAY" } });
    const text = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(0, text[0]);
    try expectHas(text[1], "label STRAY in cell TOP");
    try expectHas(text[1], "lvs.unplaced_label");
    try testing.expectEqualStrings("", text[2]);
    const json = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--format", "json" });
    try testing.expectEqual(0, json[0]);
    const report = try std.json.parseFromSliceLeaky(std.json.Value, arena, json[1], .{});
    var found: u32 = 0;
    for (report.object.get("violations").?.array.items) |v| {
        const row = v.object;
        if (!std.mem.eql(u8, row.get("rule").?.string, "lvs.unplaced_label")) continue;
        found += 1;
        try testing.expectEqualStrings("met1_label", row.get("layer_name").?.string);
        try testing.expectEqualStrings("warning", row.get("severity").?.string);
        try testing.expectEqualStrings("STRAY", row.get("label").?.string);
        try testing.expectEqualStrings("TOP", row.get("cell").?.string);
    }
    try testing.expectEqual(1, found);

    try writeFet(arena, tmp.dir, "", &.{on_source});
    const clean = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(0, clean[0]);
    try expectLacks(clean[1], "unplaced_label");
}

test "lvs names the label a lost port or net was to have, and only warns of one named elsewhere" {
    // Oracle: by hand, and the verdict of the same layout without the
    // stray text: S's only text lies off its pad, so the reference's port S
    // has no name in the layout; a second text S over nothing loses no name.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const stray: Text = .{ 10, 5, 5000, 5000, "S" };
    const said = "  S, a port of the reference: its label at (5, 5) um on met1_label in cell TOP lies on no shape\n";
    const Case = struct { deck: []const u8, texts: []const Text, without: []const Text, lost: bool };
    const cases = [_]Case{
        .{ .deck = "lvs ports_by_name\n", .texts = &.{ on_drain, on_gate, stray }, .without = &.{ on_drain, on_gate }, .lost = true },
        .{ .deck = "", .texts = &.{ on_drain, on_gate, stray }, .without = &.{ on_drain, on_gate }, .lost = true },
        .{ .deck = "lvs ports_by_name\n", .texts = &.{ on_drain, on_gate, on_source, stray }, .without = &.{ on_drain, on_gate, on_source }, .lost = false },
    };
    for (cases, 0..) |case, k| {
        var exit: [2]u8 = undefined;
        for ([_][]const Text{ case.without, case.texts }, &exit) |texts, *code| {
            try writeFet(arena, tmp.dir, case.deck, texts);
            const got = try runIn(arena, tmp.dir, &.{ "lvs", "t.gds", "--deck", "t.deck", "--reference", "t.spice" });
            code.* = got[0];
            const with = texts.len == case.texts.len;
            if (with) try expectHas(got[1], "label S in cell TOP") else try expectLacks(got[1], "unplaced_label");
            if (with and case.lost) try expectHas(got[1], "lvs names no net carries:\n" ++ said) else try expectLacks(got[1], "names no net carries");
        }
        try testing.expectEqual(exit[0], exit[1]);
        // A port the comparison pairs by name is missing: no match.
        if (k == 0) try testing.expectEqual(1, exit[1]);
        if (k == 2) try testing.expectEqual(0, exit[1]);
    }
}

test "erc refuses the rules that need a supply whose label lies on no shape, and runs the rest" {
    // Oracle: by hand: the intent's supply S has its only text over
    // nothing, so `floating_supply` cannot be asked and says which label;
    // `floating_gate` reads no name and runs. With S placed both run.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "i.json", .data = intent });
    for ([_]bool{ false, true }) |placed| {
        const source: Text = if (placed) on_source else .{ 10, 5, 5000, 5000, "S" };
        try writeFet(arena, tmp.dir, intent_rules, &.{ on_drain, on_gate, source });
        const got = try runIn(arena, tmp.dir, &.{ "erc", "t.gds", "--deck", "t.deck", "--intent", "i.json", "--format", "json" });
        const report = try std.json.parseFromSliceLeaky(std.json.Value, arena, got[1], .{});
        for (report.object.get("runs").?.array.items) |v| {
            const rule = v.object.get("rule").?.string;
            const want = if (std.mem.eql(u8, rule, "fs") and !placed) "refused" else "ran";
            const outcome = v.object.get("outcome").?;
            if (std.mem.eql(u8, rule, "fg") or std.mem.eql(u8, rule, "fs")) testing.expectEqualStrings(want, outcome.string) catch |e| {
                std.debug.print("{s}, placed {}: {s}\n", .{ rule, placed, got[1] });
                return e;
            };
        }
        const why = "its label at (5, 5) um on met1_label in cell TOP lies on no shape";
        if (placed) try expectLacks(got[1], why) else try expectHas(got[1], why);
        try testing.expect((got[0] == 0) == placed);
    }
}

test "pex says which label is missing when a net it is asked for has none, and notes it beside a file" {
    // Oracle: by hand: VDD's only text lies off the wire of A, so the
    // solve of VDD is refused by that label's place; a SPEF, which lists
    // no findings, is written with the note on stderr.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(arena, tmp.dir, "t.gds", &.{.{ .name = "TOP", .rects = &.{.{ 68, 20, .{ 0, 0, 2000, 200 } }}, .texts = &.{ .{ 68, 5, 100, 100, "A" }, .{ 68, 5, 5000, 5000, "VDD" } } }});
    const where = "at (5, 5) um on met1_label in cell TOP lies on no shape";
    const asked = try runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "sky130", "--quasistatic", "VDD" });
    try testing.expect(asked[0] != 0);
    try expectHas(try std.mem.concat(arena, u8, &.{ asked[1], asked[2] }), "its label " ++ where);
    const spef = try runIn(arena, tmp.dir, &.{ "pex", "t.gds", "--deck", "sky130", "--format", "spef" });
    try testing.expectEqual(0, spef[0]);
    try expectHas(spef[2], "note: layout: the label VDD " ++ where ++ ", so it names no net\n");
}

test "a label on no shape gives the same report flat, hierarchical, tiled, incremental, resumed and served" {
    // Oracle: the flat run's stdout, byte for byte. A child's text over
    // nothing, drawn twice (once turned), and one of the root; with `layout
    // text_depth all` both count, without it the root's alone. Of the
    // three decks the last has no device, so that nothing but the root's
    // text keeps the hierarchical run from leaving the flat layout out.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const cells = [_]gds.Structure{
        .{ .name = "C", .rects = &fet, .texts = &.{ .{ 10, 5, 5000, 5000, "LOST" }, on_source } },
        .{ .name = "TOP", .refs = &.{ .{ .cell = "C", .at = .{ 0, 0 } }, .{ .cell = "C", .at = .{ 20000, 0 }, .quarter_turns = 1 } }, .texts = &.{.{ 10, 5, 9000, 9000, "ROOT" }} },
    };
    try write(arena, tmp.dir, "t.gds", &cells);
    const metal = "grid 1nm\nlayer met1 = gds(10, 0)\nlayer met1_label = gds(10, 5)\nignore gds(1, 0)\nignore gds(2, 0)\nignore gds(3, 0)\nignore gds(8, 0)\n" ++
        "connect conductors [met1]\nconnect touch_within_layer\nconnect label met1_label names met1\nrule m1.w width(met1) >= 100nm\n";
    for ([_]struct { []const u8, []const u8, usize }{ .{ "one", deck, 1 }, .{ "three", deck ++ "layout text_depth all\n", 3 }, .{ "metal", metal, 1 } }) |case| {
        const state, const text, const rows = case;
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = text });
        const base = [_][]const u8{ "drc", "t.gds", "--deck", "t.deck", "--format", "json" };
        const flat = try runIn(arena, tmp.dir, &base);
        try testing.expectEqual(0, flat[0]);
        try testing.expectEqual(rows, std.mem.count(u8, flat[1], "\"rule\":\"lvs.unplaced_label\",\"layer\""));
        const ck = try std.mem.concat(arena, u8, &.{ "ck_", state });
        for ([_][]const []const u8{
            &.{ "--hierarchy", "hierarchical" },
            &.{ "--hierarchy", "tiled", "--tile", "10" },
            &.{ "--incremental", state },
            &.{ "--incremental", state },
            &.{ "--checkpoint", ck },
            &.{ "--resume", ck },
        }) |mode| {
            const got = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ &base, mode }));
            testing.expectEqualStrings(flat[1], got[1]) catch |e| {
                std.debug.print("{s} {s}: {s}\n", .{ mode[0], mode[1], got[2] });
                return e;
            };
            try testing.expectEqual(0, got[0]);
        }
        var in: std.Io.Reader = .fixed("{\"op\":\"load\",\"layout\":\"t.gds\"}\n{\"op\":\"check\"}\n");
        var out: std.Io.Writer.Allocating = .init(arena);
        var err: std.Io.Writer.Allocating = .init(arena);
        try testing.expectEqual(0, try serve.run(testing.allocator, testing.io, tmp.dir, &.{ "--deck", "t.deck" }, &in, &out.writer, &err.writer, version));
        try expectHas(out.written(), "\"rule\":\"lvs.unplaced_label\",\"layer\"");
        const at = std.mem.indexOf(u8, out.written(), ",\"report\":").? + ",\"report\":".len;
        try testing.expectEqualStrings(flat[1], out.written()[at .. out.written().len - 2]);
    }
}

test "lvs, erc and all over a lost label print the same resumed, incremental and hierarchical" {
    // Oracle: the plain run's stdout and exit code, byte for byte: the
    // lost name and the refusals it makes are found again, never stored.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "i.json", .data = intent });
    try writeFet(arena, tmp.dir, "lvs ports_by_name\n" ++ intent_rules, &.{ on_drain, on_gate, .{ 10, 5, 5000, 5000, "S" } });
    const base = [_][]const u8{ "t.gds", "--deck", "t.deck" };
    for ([_][]const []const u8{ &.{ "lvs", "--reference", "t.spice" }, &.{ "erc", "--intent", "i.json" }, &.{ "all", "--reference", "t.spice", "--intent", "i.json" } }) |command| {
        const argv = try std.mem.concat(arena, []const u8, &.{ command[0..1], &base, command[1..] });
        const plain = try runIn(arena, tmp.dir, argv);
        try testing.expectEqual(1, plain[0]);
        const ck = try std.mem.concat(arena, u8, &.{ "ck_", command[0] });
        const state = try std.mem.concat(arena, u8, &.{ "in_", command[0] });
        for ([_][2][]const u8{ .{ "--checkpoint", ck }, .{ "--resume", ck }, .{ "--incremental", state }, .{ "--incremental", state }, .{ "--hierarchy", "hierarchical" } }) |mode| {
            if (std.mem.eql(u8, command[0], "lvs") and std.mem.eql(u8, mode[0], "--hierarchy")) continue;
            const got = try runIn(arena, tmp.dir, try std.mem.concat(arena, []const u8, &.{ argv, &mode }));
            try testing.expectEqualStrings(plain[1], got[1]);
            try testing.expectEqual(plain[0], got[0]);
        }
    }
}

test "a temporary label on no shape is refused by its line, not dropped" {
    // Oracle: docs/src/reference/cli.md, Short isolation: the user typed
    // that point, so the run stops and says which line.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFet(arena, tmp.dir, "", &.{on_source});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "s.txt", .data = "# two\nD met1 0.8 0.25\nG met1 5 5\n" });
    const got = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck", "--short-labels", "s.txt" });
    try testing.expectEqual(1, got[0]);
    try testing.expectEqualStrings("", got[1]);
    try testing.expectEqualStrings("error: labels s.txt: Unplaced\n  line 3: the label lies on no shape of its layer\n", got[2]);
}
