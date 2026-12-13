//! The deck language's `layout` statements: how a run reads the layout
//! file, each control once (catalog LVS-008 for `duplicate_cells`).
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
    try fx.oneError("layout cells first\n", "unknown layout control `cells`");
}
