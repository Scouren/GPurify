//! The foundry-ledger harness (report F28): each shipped foundry deck in
//! `pdks/` held, rule by rule, to the foundry's own KLayout deck through
//! its ledger `tests/xcheck/<deck>.tsv`. Ported from tests/foundry/main.rs.
//!
//! Ledger statuses (ledger.zig's `Status`, defined again in each ledger's
//! header): `agrees`, both sides have the rule and give every compared
//! structure its verdict; `differs`, both have it and some structure shows
//! the difference `tests/xcheck/<deck>.differences.tsv` records;
//! `ours_missing`, the foundry deck reports the check and GPurify's deck
//! has no rule for it; `theirs_missing`, GPurify's deck has the rule and the
//! foundry deck reports no category for it, and what it does on the
//! library cells is `tests/xcheck/<deck>.theirs_missing.tsv`;
//! `not_comparable`, both have it and the harness does not compare it (the
//! note says why). Every comparison skipped because GPurify refused is a
//! line of `tests/xcheck/<deck>.refused.tsv`.
//!
//! The default suite holds each ledger to its deck and its header (no
//! KLayout, no checkout). `-Dcomparison-tests=true` adds decks.zig: KLayout
//! running the foundry decks and GPurify on the foundry's structures and
//! cells (compare.zig). ASAP7 has its own ledger and differential,
//! tests/gpurify/asap7/klayout.zig.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const ledger = @import("ledger.zig");
const klayout = @import("klayout.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The decks whose ledgers this harness reads.
const decks = [_][]const u8{ "gf180mcu", "ihp_sg13g2", "sky130" };

test {
    if (paths.comparison_tests) _ = @import("decks.zig");
}

test "foundry ledger: every deck rule has exactly one row and the header defines every status" {
    // Oracle: the ledgers' own contract (header and row rules), checked
    // against the decks as the deck parser reads them, so a deck change that
    // skips its ledger fails here rather than only under -Dcomparison-tests.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    for (decks) |deck| {
        const deck_text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/pdks/{s}.deck", .{ paths.root, deck }), a, .unlimited);
        const path = try std.fmt.allocPrint(a, "tests/xcheck/{s}.tsv", .{deck});
        const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, path }), a, .unlimited);
        const rows = try ledger.read(a, path, text, &problems);
        try testing.expect(rows.len != 0);
        try ledger.gapsInto(a, deck_text, &rows, &problems);
        try ledger.statusesDefinedInto(a, path, text, &problems);
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "foundry ledger: a ledger row whose sides contradict its status is a named problem" {
    // Oracle: hand-written rows against the status definitions (ledger.zig
    // `Status`): ours_missing has no rule of ours, theirs_missing no
    // foundry check, every other status both.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: ledger.Problems = .empty;
    const text = "# header\n" ++
        "ours\tfoundry\tcheck\tstatus\tnote\n" ++
        "a.1\ta.1\tA1\tagrees\tn\n" ++
        "-\tb.1\tB1\tours_missing\tn\n" ++
        "c.1\t-\t-\ttheirs_missing\tn\n" ++
        "-\td.1\tD1\tagrees\tn\n" ++
        "e.1\te.1\t-\tours_missing\tn\n" ++
        "f.1\tf.1\tF1\tsideways\tn\n" ++
        "g.1\tg.1\tG1\n";
    const rows = try ledger.read(a, "t.tsv", text, &problems);
    try testing.expectEqual(3, rows.len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{
        "t.tsv:6: agrees with ours `-` and check `D1`",
        "t.tsv:7: ours_missing with ours `e.1` and check `-`",
        "t.tsv:8: status sideways",
        "t.tsv:9: 3 columns, not 5",
    }), problems.items);
}

test "foundry ledger: a compound IHP rule text names each rule" {
    // Oracle: the texts as IHP's unit cells draw them on 63/0 (activ.gds
    // `Act.a/b`, gatpoly.gds `Gat.a/a1`, cont.gds `Cnt.g/1/2`, nwell.gds
    // `NW.f1.digibnd`, forbidden.gds `BasPoly`) and the rule ids IHP's deck
    // reports for them.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "Act.a/b", &.{ "Act.a", "Act.b" } },
        .{ "Gat.a/a1", &.{ "Gat.a", "Gat.a1" } },
        .{ "Cnt.g/1/2", &.{ "Cnt.g", "Cnt.g1", "Cnt.g2" } },
        .{ "NW.f1.digibnd", &.{"NW.f1.digibnd"} },
        .{ "BasPoly", &.{"BasPoly"} },
    };
    for (cases) |c| try testing.expectEqualDeep(c[1], try klayout.labels(a, c[0]));
}
