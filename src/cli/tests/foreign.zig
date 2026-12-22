//! `gpurify deck --from svrf` (report F10) through the command line: the
//! translation and its include read from disk, each statement left out
//! named on stderr, exit 1 with stdout empty unless `--partial`, and the
//! translated deck run by `drc` on a layout whose violations are known.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const gds = @import("testgen").gds;
const main = @import("../../main.zig");
const runIn = main.runIn;

/// An SVRF deck in the FreePDK45 Calibre deck's forms, its rule checks in
/// an included file; DENSITY is a statement the front end refuses.
const top_svrf =
    \\PRECISION 1000
    \\LAYER m1 1
    \\INCLUDE "rules.svrf"
    \\DRC RESULTS DATABASE "x.db"
    \\
;
const rules_svrf =
    \\M1.W {
    \\@Min width of m1 = 0.04
    \\INTERNAL m1 < 0.04
    \\}
    \\M1.S {
    \\EXTERNAL m1 < 0.1
    \\}
    \\M1.D {
    \\DENSITY m1 < 0.5
    \\}
    \\
;

// ---- private ----

/// The line of a `drc` text report that states rule `id`'s result.
fn ruleLine(report: []const u8, id: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trimStart(u8, line, " ");
        if (std.mem.startsWith(u8, t, id) and t.len > id.len and t[id.len] == ':') return t;
    }
    return null;
}

test "deck --from svrf writes the translation, names what it leaves out, and drc runs it" {
    // Oracle: spec example and hand-derived geometry. The expected deck is
    // written by hand from docs/src/reference/deck/svrf.md (one row per
    // statement); the layout's 20 nm wide m1 bar is under the 40 nm
    // minimum width once, and the 80 nm gap between the bar and the box is
    // under the 100 nm minimum space once.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.svrf", .data = top_svrf });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "rules.svrf", .data = rules_svrf });
    const notes =
        \\top.svrf:4: N3851: DRC RESULTS DATABASE
        \\rules.svrf:9: E3803: DENSITY
        \\
    ;
    const strict = try runIn(arena, tmp.dir, &.{ "deck", "top.svrf", "--from", "svrf" });
    try testing.expectEqual(1, strict[0]);
    try testing.expectEqualStrings("", strict[1]);
    try testing.expectEqualStrings(notes ++ "error: deck top.svrf: 1 statements not fully translated; --partial writes the rest\n", strict[2]);
    const partial = try runIn(arena, tmp.dir, &.{ "deck", "top.svrf", "--from", "svrf", "--partial" });
    try testing.expectEqual(0, partial[0]);
    try testing.expectEqualStrings(notes, partial[2]);
    // `--from=svrf` and `--precision=1000` are the same options.
    const joined = try runIn(arena, tmp.dir, &.{ "deck", "top.svrf", "--from=svrf", "--precision=1000", "--partial" });
    try testing.expectEqualStrings(partial[1], joined[1]);
    try testing.expectEqualStrings(
        \\grid 0.001um
        \\layer m1 = gds(1, 0)
        \\# Min width of m1 = 0.04
        \\rule M1.W width(m1) >= 0.04um
        \\rule M1.S space(m1) >= 0.1um
        \\rule M1.S.notch notch(m1) >= 0.1um
        \\
    , partial[1]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.deck", .data = partial[1] });
    const cells = [_]gds.Structure{.{ .name = "TOP", .rects = &.{ .{ 1, 0, .{ 0, 0, 20, 100 } }, .{ 1, 0, .{ 100, 0, 200, 100 } } } }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "t.gds", .data = bytes.items });
    const drc = try runIn(arena, tmp.dir, &.{ "drc", "t.gds", "--deck", "t.deck" });
    try testing.expectEqual(1, drc[0]);
    try testing.expect(std.mem.endsWith(u8, ruleLine(drc[1], "M1.W").?, "found 1 violations"));
    try testing.expect(std.mem.endsWith(u8, ruleLine(drc[1], "M1.S").?, "found 1 violations"));
    try testing.expect(std.mem.endsWith(u8, ruleLine(drc[1], "M1.S.notch").?, "found 0 violations"));
}

test "deck leaves out what a missing include may set, and says so when told to assume it sets nothing" {
    // Oracle: spec example, written by hand from
    // docs/src/reference/deck/svrf.md (Text not read): rules.svrf does not
    // exist, so its `VARIABLE W` could be another number.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.svrf", .data = "PRECISION 1000\nLAYER M1 1\nVARIABLE W 0.1\nINCLUDE rules.svrf\na { INTERNAL M1 < W }\n" });
    const strict = try runIn(arena, tmp.dir, &.{ "deck", "top.svrf", "--from", "svrf", "--partial" });
    try testing.expectEqualStrings("grid 0.001um\n", strict[1]);
    try testing.expectEqualStrings(
        \\top.svrf:2: E3807: LAYER m1: `include rules.svrf at top.svrf:4`, not read, may set what it reads
        \\top.svrf:4: E3808: include rules.svrf
        \\top.svrf:5: E3807: rule check a: `include rules.svrf at top.svrf:4`, not read, may set what it reads
        \\
    , strict[2]);
    const assumed = try runIn(arena, tmp.dir, &.{ "deck", "top.svrf", "--from", "svrf", "--assume-unread-unrelated", "--partial" });
    try testing.expectEqualStrings(
        \\# Assumed (--assume-unread-unrelated): this text, not read, sets nothing the deck reads:
        \\#   include rules.svrf at top.svrf:4
        \\grid 0.001um
        \\layer m1 = gds(1, 0)
        \\rule a width(m1) >= 0.1um
        \\
    , assumed[1]);
    try testing.expectEqualStrings(
        \\top.svrf:4: E3808: include rules.svrf
        \\top.svrf:4: N3857: include rules.svrf: not read, assumed to set nothing the rest of the deck reads
        \\
    , assumed[2]);
}

test "a translated Magic overhang finds the short side of a gate, and only it" {
    // Oracle: hand-derived geometry. Magic composes diffusion under poly
    // into the one type nmos, so its types never overlap. Gate one leaves
    // 100 nm of diffusion on its left, under the 250 nm overhang, and
    // 300 nm on its right; gate two leaves 100 nm of poly below it, under
    // the 150 nm overhang, and 200 nm above; gate three ends flush with the
    // diffusion, nothing on its right, which Magic 8.3 marks under both
    // rules (`drc listall why` on this gate). Each rule fires twice.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "g.tech", .data =
        \\tech
        \\ gate
        \\end
        \\planes
        \\ active
        \\end
        \\types
        \\ active ndiff
        \\ active poly
        \\ active nmos
        \\end
        \\cifinput
        \\style s
        \\ scalefactor 5
        \\ layer ndiff DIFF
        \\ and-not POLY
        \\ layer poly POLY
        \\ and-not DIFF
        \\ layer nmos DIFF
        \\ and POLY
        \\ calma DIFF 1 0
        \\ calma POLY 2 0
        \\end
        \\drc
        \\ overhang ndiff nmos 5 "Diffusion overhang of gate < %d (poly.7)"
        \\ overhang poly nmos 3 "Poly overhang of gate < %d (poly.8)"
        \\end
        \\
    });
    const deck = try runIn(arena, tmp.dir, &.{ "deck", "g.tech", "--from", "magic", "--partial" });
    try testing.expectEqual(0, deck[0]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "g.deck", .data = deck[1] });
    const cells = [_]gds.Structure{.{ .name = "TOP", .rects = &.{
        .{ 1, 0, .{ 0, 0, 600, 400 } },     .{ 2, 0, .{ 100, -200, 300, 600 } },
        .{ 1, 0, .{ 2000, 0, 3000, 400 } }, .{ 2, 0, .{ 2400, -100, 2600, 600 } },
        .{ 1, 0, .{ 4000, 0, 4500, 400 } }, .{ 2, 0, .{ 4300, -200, 4500, 600 } },
    } }};
    var bytes: std.ArrayList(u8) = .empty;
    try gds.writeLibrary(arena, &cells, &bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "g.gds", .data = bytes.items });
    const drc = try runIn(arena, tmp.dir, &.{ "drc", "g.gds", "--deck", "g.deck" });
    try testing.expectEqual(1, drc[0]);
    try testing.expect(std.mem.endsWith(u8, ruleLine(drc[1], "poly.7").?, "found 2 violations"));
    try testing.expect(std.mem.endsWith(u8, ruleLine(drc[1], "poly.8").?, "found 2 violations"));
}

test "deck refuses --precision and --partial without --from, and --from with --format" {
    // Oracle: spec example (docs/src/reference/cli.md, `deck`): the
    // translation options go with --from alone, and --from writes no JSON;
    // `--rd` goes with a KLayout or Magic reader, and a KLayout global
    // wants `name=value` where a Magic `#ifdef` name may stand alone.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "top.svrf", .data = top_svrf });
    for ([_][]const []const u8{
        &.{ "deck", "top.svrf", "--partial" },
        &.{ "deck", "top.svrf", "--precision", "1000" },
        &.{ "deck", "top.svrf", "--assume-unread-unrelated" },
        &.{ "deck", "top.svrf", "--from", "magic", "--assume-unread-unrelated" },
        &.{ "deck", "top.svrf", "--from", "svrf", "--format", "json" },
        &.{ "deck", "top.svrf", "--from", "calibre" },
        &.{ "deck", "top.svrf", "--from", "svrf", "--precision", "0" },
        &.{ "deck", "top.svrf", "--rd", "a=1" },
        &.{ "deck", "top.svrf", "--from", "svrf", "--rd", "a=1" },
        &.{ "deck", "top.svrf", "--from", "klayout-drc", "--rd", "a" },
        &.{ "deck", "top.svrf", "--from", "magic", "--rd", "=1" },
    }) |argv| {
        const got = try runIn(arena, tmp.dir, argv);
        try testing.expectEqual(1, got[0]);
        try testing.expectEqualStrings("", got[1]);
        try testing.expect(std.mem.startsWith(u8, got[2], "error: "));
    }
}
