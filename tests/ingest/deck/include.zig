//! `include "file.deck"` (D57): a deck split over files reads as the one
//! file it was cut from, and every `include` refusal carries its code at
//! the span it names, in the file that holds it.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const paths = @import("paths");
const deck = ingest.deck;
const DeckFile = deck.DeckFile;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// What a parse over files gave: the deck or the diagnostics.
const Read = struct { deck: ?deck.Deck, diag: deck.Diag };

// ---- private ----

/// The files `root` reads through `include`, gathered with the request
/// loop a caller runs (`Files`), each looked up in `disk`; a name not
/// there cannot be read.
fn gather(a: std.mem.Allocator, disk: []const DeckFile) ![]const DeckFile {
    var files = try deck.Files.init(a, disk[0].name, disk[0].text.?);
    var steps: usize = 0;
    while (try files.next(a)) |path| : (steps += 1) {
        try testing.expect(steps < deck.include.max_files);
        const text = for (disk) |f| {
            if (std.mem.eql(u8, f.name, path)) break f.text;
        } else null;
        try files.provide(a, path, text);
    }
    return files.list.items;
}

fn readFiles(a: std.mem.Allocator, strings: *geom.StrTable, disk: []const DeckFile) !Read {
    var diag: deck.Diag = .{};
    const d = deck.parseDeckFiles(a, gpa, try gather(a, disk), try .init(1000), strings, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{ .deck = null, .diag = diag };
    };
    return .{ .deck = d, .diag = diag };
}

/// `disk` is refused with `code` at `needle` (its `nth` occurrence, from 0)
/// in the file `in`, and the message holds `says`.
fn coded(disk: []const DeckFile, code: Code, in: []const u8, needle: []const u8, nth: usize, says: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const r = try readFiles(arena.allocator(), &strings, disk);
    const text = for (disk) |f| {
        if (std.mem.eql(u8, f.name, in)) break f.text.?;
    } else unreachable;
    var from: usize = 0;
    var at: usize = 0;
    for (0..nth + 1) |_| {
        at = std.mem.indexOfPos(u8, text, from, needle).?;
        from = at + 1;
    }
    const want_file = if (std.mem.eql(u8, in, disk[0].name)) "" else in;
    for (r.diag.diagnostics) |d| if (d.code == code) {
        if (d.start == at and d.end == at + needle.len and std.mem.eql(u8, d.file, want_file) and std.mem.indexOf(u8, d.message, says) != null) return;
        std.debug.print("{t} at {d}..{d} in `{s}`: {s}; wanted `{s}` at {d} in `{s}`, saying {s}\n", .{ code, d.start, d.end, d.file, d.message, needle, at, want_file, says });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t}, got:\n", .{code});
    for (r.diag.diagnostics) |d| std.debug.print("  {t} {s}: {s}\n", .{ d.code, d.file, d.message });
    return error.TestUnexpectedResult;
}

/// Offset of the start of the line starting with `rule ` at column 0 at or
/// after `from`: a top-level statement boundary (block bodies are indented).
fn ruleLineAfter(text: []const u8, from: usize) usize {
    var at = std.mem.indexOfPos(u8, text, from, "\nrule ").? + 1;
    while (at < text.len and text[at - 1] != '\n') at += 1;
    return at;
}

test "a shipped deck split over nested includes reads as the one file" {
    // Oracle: metamorphic relation. Cutting a deck at top-level statement
    // boundaries and joining the pieces back with `include` lines (one in
    // the middle of a file, one nested in a subdirectory and named
    // relative to it) changes no meaning: the one-file parse is the
    // reference, compared table by table, and the printed decks are equal.
    const names = [_][]const u8{ "sky130", "gf180mcu", "ihp_sg13g2", "asap7" };
    for (names) |name| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, name });
        const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .unlimited);
        const c1 = ruleLineAfter(text, text.len / 4);
        const c2 = ruleLineAfter(text, text.len / 2);
        const c3 = ruleLineAfter(text, 3 * text.len / 4);
        const disk = [_]DeckFile{
            .{ .name = "top.deck", .text = try std.mem.concat(a, u8, &.{ text[0..c1], "include \"parts/b.deck\"\n", text[c3..] }) },
            .{ .name = "parts/b.deck", .text = try std.mem.concat(a, u8, &.{ text[c1..c2], "include \"c.deck\"\n" }) },
            .{ .name = "parts/c.deck", .text = text[c2..c3] },
        };
        var s1: geom.StrTable = .empty;
        defer s1.deinit(gpa);
        var s2: geom.StrTable = .empty;
        defer s2.deinit(gpa);
        var diag: deck.Diag = .{};
        const one = try deck.parseDeck(a, gpa, text, try .init(1000), &s1, &diag);
        const r = try readFiles(a, &s2, &disk);
        if (r.deck == null) for (r.diag.diagnostics) |d| std.debug.print("{s}: {s}:{d}:{d}: {s}\n", .{ name, d.file, d.line, d.col, d.message });
        var split = r.deck orelse return error.TestUnexpectedResult;
        try fx.expectStrings(&.{ "parts/b.deck", "parts/c.deck" }, split.includes);
        try testing.expectEqual(0, one.includes.len);
        split.includes = &.{};
        try testing.expect(same(one, split));
        try testing.expectEqualStrings(s1.bytes.items, s2.bytes.items);
        try testing.expectEqualSlices(u32, s1.ends.items, s2.ends.items);
        // The source of the split deck prints as the flat deck.
        const src_one = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
        const src_split = try deck.parseSourceFiles(a, gpa, try gather(a, &disk), try .init(1000), &diag);
        var why: []const u8 = "";
        try testing.expectEqualStrings(try deck.print(a, &src_one, try .init(1000), &why), try deck.print(a, &src_split, try .init(1000), &why));
    }
}

test "a name declared in an included file is in scope after its include line" {
    // Oracle: spec example (docs/src/reference/deck/include.md): the
    // included text stands where its `include` line does, so a use after
    // the line resolves and a use before it is a forward use, reported on
    // the declaring file's own line.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const layers: DeckFile = .{ .name = "layers.deck", .text = "# drawn layers\nlayer met1 = gds(68, 20)\n" };
    const after = try readFiles(arena.allocator(), &strings, &.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude \"layers.deck\"\nrule m1.w width(met1) >= 140nm\n" }, layers });
    try testing.expect(after.deck != null);
    try testing.expectEqual(1, after.deck.?.rules.spec.len);
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\nrule m1.w width(met1) >= 140nm\ninclude \"layers.deck\"\n" }, layers }, .none, "top.deck", "met1", 0, "used before its declaration on line 2 of layers.deck");
}

test "each include diagnostic carries its code at its span, in its file" {
    // Oracle: the code catalogue (diagnostic.zig `Code`) and the spans
    // docs/src/reference/deck/include.md names: the quoted file name, or
    // the whole malformed line; the file is the one holding the line.
    const ok: DeckFile = .{ .name = "ok.deck", .text = "layer met1 = gds(68, 20)\n" };
    try coded(&.{.{ .name = "top.deck", .text = "grid 5nm\ninclude \"gone.deck\"\n" }}, .E3201, "top.deck", "\"gone.deck\"", 0, "cannot read gone.deck");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude \"ok.deck\"\n" }, .{ .name = "ok.deck", .text = "include \"../gone.deck\"\n" } }, .E3201, "ok.deck", "\"../gone.deck\"", 0, "cannot read ../gone.deck");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude \"a.deck\"\n" }, .{ .name = "a.deck", .text = "layer met1 = gds(68, 20)\ninclude \"top.deck\"\n" } }, .E3202, "a.deck", "\"top.deck\"", 0, "include cycle: top.deck -> a.deck -> top.deck");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude \"top.deck\"\n" }, ok }, .E3202, "top.deck", "\"top.deck\"", 0, "include cycle: top.deck -> top.deck");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude \"ok.deck\" \"ok.deck\"\n" }, ok }, .E3204, "top.deck", "include \"ok.deck\" \"ok.deck\"", 0, "one file name in quotes");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude ok.deck\n" }, ok }, .E3204, "top.deck", "include ok.deck", 0, "one file name in quotes");
    try coded(&.{ .{ .name = "top.deck", .text = "grid 5nm\ninclude\n" }, ok }, .E3204, "top.deck", "include", 0, "one file name in quotes");
    // A one-text parse reads no other file.
    var o = try fx.runText("grid 5nm\ninclude \"ok.deck\"\n");
    defer o.deinit();
    const d = (try fx.errors(&o))[0];
    try testing.expectEqual(Code.E3201, d.code);
    try testing.expectEqual(@as(u32, 17), d.start);
    try testing.expectEqual(@as(u32, 26), d.end);
}

test "an include chain deeper than the bound is refused at the line past it" {
    // Oracle: the stated bound (`include.max_depth`, 16): a chain of 16
    // includes below the deck file reads; the 17th is E3203 in the file
    // that names it, counted by hand from the chain built here.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const depth = deck.include.max_depth;
    var disk: [depth + 2]DeckFile = undefined;
    disk[0] = .{ .name = "d0.deck", .text = "grid 5nm\ninclude \"d1.deck\"\n" };
    for (1..depth + 2) |i| disk[i] = .{ .name = try std.fmt.allocPrint(a, "d{d}.deck", .{i}), .text = try std.fmt.allocPrint(a, "layer l{d} = gds({d}, 0)\ninclude \"d{d}.deck\"\n", .{ i, i, i + 1 }) };
    // d17 names d18, which is never read: the chain stops at d16's line.
    try coded(&disk, .E3203, "d16.deck", "\"d17.deck\"", 0, "past 16 files deep");
    // One shorter reads: d16 ends the chain.
    disk[depth].text = try std.fmt.allocPrint(a, "layer l{d} = gds({d}, 0)\n", .{ depth, depth });
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const r = try readFiles(a, &strings, disk[0 .. depth + 1]);
    try testing.expect(r.deck != null);
    try testing.expectEqual(depth, r.deck.?.includes.len);
}

test "an error inside an included file is located in that file" {
    // Oracle: hand-worked offsets: the unknown layer and the stray
    // character sit at known places in the included file's own text.
    const inc = "layer met1 = gds(68, 20)\nrule r1 width(nolayer) >= 140nm\n";
    const top: DeckFile = .{ .name = "top.deck", .text = "grid 5nm\ninclude \"sub/inc.deck\"\nrule r2 width(met1) >= 140nm\n" };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    const r = try readFiles(arena.allocator(), &strings, &.{ top, .{ .name = "sub/inc.deck", .text = inc } });
    try testing.expect(r.deck == null);
    const d = r.diag.diagnostics[0];
    try testing.expectEqualStrings("sub/inc.deck", d.file);
    try testing.expectEqual(@as(u32, 2), d.line);
    try testing.expectEqual(std.mem.indexOf(u8, inc, "nolayer").?, d.start);
    try coded(&.{ top, .{ .name = "sub/inc.deck", .text = "layer met1 = gds(68, 20) !\n" } }, .none, "sub/inc.deck", "!", 0, "unexpected character");
}
