//! The deck language's `layout` statements: how a run reads the layout
//! file, each control once (catalog LVS-008 for `duplicate_cells`, LVS-001
//! for the text policy).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const fx = @import("fixture.zig");
const ok = fx.ok;

test "layout duplicate_cells lowers to its policy, and refuse when unstated" {
    // Oracle: the language spec (docs/src/reference/deck/layout.md): each
    // policy word is the policy, and a deck that states none refuses, as
    // every run did before the statement.
    var none = try ok("");
    defer none.deinit();
    try testing.expectEqual(.refuse, none.d().layout.duplicate_cells);
    for ([_][]const u8{ "refuse", "first", "last", "merge" }) |word| {
        const body = try std.fmt.allocPrint(testing.allocator, "layout duplicate_cells {s}\n", .{word});
        defer testing.allocator.free(body);
        var o = try ok(body);
        defer o.deinit();
        try testing.expectEqualStrings(word, @tagName(o.d().layout.duplicate_cells));
    }
}

test "layout duplicate_cells is refused twice, with an unknown policy, and an unknown layout control" {
    // Oracle: the spec's refusals: one policy per deck, one of four words,
    // and duplicate_cells the only control.
    try fx.oneError("layout duplicate_cells first\nlayout duplicate_cells last\n", "duplicate_cells is already stated");
    try fx.oneError("layout duplicate_cells newest\n", "unknown duplicate_cells policy `newest`");
    try fx.oneError("layout cells first\n", "unknown layout control `cells`; expected duplicate_cells, text_depth, select_text_depth, text_cut, text_replace or text_numeric");
}

test "layout text_depth lowers to its depth, top when unstated, and is refused twice or unknown" {
    // Oracle: the language spec (docs/src/reference/deck/layout.md, Text
    // depth): `top` and `all` are the depths, a deck stating none reads the
    // top cell's text as every run did, and one depth per deck.
    var none = try ok("");
    defer none.deinit();
    try testing.expectEqual(.top, none.d().layout.text_depth);
    var all = try ok("layout text_depth all\n");
    defer all.deinit();
    try testing.expectEqual(.all, all.d().layout.text_depth);
    try fx.oneError("layout text_depth all\nlayout text_depth top\n", "text_depth is already stated");
    try fx.oneError("layout text_depth primary\n", "unknown text_depth `primary`");
}

test "layout select_text_depth lowers to its depth, all when unstated, apart from the labels' depth" {
    // Oracle: the language spec (docs/src/reference/deck/layout.md,
    // Selection text depth): `top` and `all`, every cell's texts when a
    // deck states none, one per deck, and neither depth moves the other.
    var none = try ok("");
    defer none.deinit();
    try testing.expectEqual(.all, none.d().layers.select_text_depth);
    var top = try ok("layout select_text_depth top\nlayout text_depth all\n");
    defer top.deinit();
    try testing.expectEqual(.top, top.d().layers.select_text_depth);
    try testing.expectEqual(.all, top.d().layout.text_depth);
    try fx.oneError("layout select_text_depth all\nlayout select_text_depth top\n", "select_text_depth is already stated");
    try fx.oneError("layout select_text_depth primary\n", "unknown select_text_depth `primary`");
}

test "layout text policy lowers as stated, plain when unstated, and refuses unsound characters" {
    // Oracle: the language spec (docs/src/reference/deck/layout.md, Text
    // policy): `text_cut` and `text_replace` keep their characters, each
    // printable, not blank and once; one replacing character, not among
    // those it replaces; `text_numeric ignore` drops all-digit texts; no
    // colon cut under `lvs virtual_connect colon`; each control once.
    var none = try ok("");
    defer none.deinit();
    try testing.expect(none.d().layout.text.isPlain());
    var o = try ok("layout text_cut \";:\"\nlayout text_replace \"<>\" \"_\"\nlayout text_numeric ignore\n");
    defer o.deinit();
    const t = o.d().layout.text;
    try testing.expectEqualStrings(";:", t.cut);
    try testing.expectEqualStrings("<>", t.replace);
    try testing.expectEqual('_', t.replace_with);
    try testing.expect(t.numeric_ignored);
    var keep = try ok("layout text_numeric keep\n");
    defer keep.deinit();
    try testing.expect(keep.d().layout.text.isPlain());
    try fx.oneError("layout text_cut \";\"\nlayout text_cut \":\"\n", "text_cut is already stated");
    try fx.oneError("layout text_replace \"<\" \"_\"\nlayout text_replace \">\" \"_\"\n", "text_replace is already stated");
    try fx.oneError("layout text_numeric keep\nlayout text_numeric ignore\n", "text_numeric is already stated");
    try fx.oneError("layout text_numeric drop\n", "unknown text_numeric `drop`");
    try fx.malformed("layout text_cut \"\"\n", "no character given");
    try fx.malformed("layout text_cut \"; \"\n", "blank or unprintable");
    try fx.malformed("layout text_cut \";;\"\n", "`;` is given twice");
    try fx.malformed("layout text_replace \"<>\" \"__\"\n", "is not one printable character");
    try fx.malformed("layout text_replace \"<>\" \">\"\n", "`>` replaces itself");
    try fx.malformed("layout text_cut \":\"\nlvs virtual_connect colon\n", "lvs virtual_connect colon reads the colon");
}
