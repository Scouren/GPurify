//! The deck language's connectivity statements this package adds: a
//! `connect via` stack (catalog LVS-007), what it lowers to, and its
//! refusals.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const fx = @import("fixture.zig");
const ok = fx.ok;

test "a via stack lowers to one pair per lower layer, each through the cut outside the lowers before it" {
    // Oracle: the language spec (docs/src/reference/deck/connectivity.md,
    // Via stacks), worked by hand: `[met1, poly, li, diff]` on licon is
    // licon joining met1 to poly; `licon not poly` joining met1 to li; and
    // `(licon not poly) not li` joining met1 to diff. A plain via after it
    // is one row of its own, heading itself.
    var o = try ok(
        \\connect conductors [diff, poly, li, met1, met2]
        \\connect via licon [met1, poly, li, diff]
        \\connect via mcon [met1, met2]
        \\
    );
    defer o.deinit();
    const c = o.d().connectivity;
    const want = [_]struct { cut: []const u8, a: []const u8, b: []const u8, head: u32 }{
        .{ .cut = "licon", .a = "met1", .b = "poly", .head = 0 },
        .{ .cut = "licon#met1/li", .a = "met1", .b = "li", .head = 0 },
        .{ .cut = "licon#met1/diff", .a = "met1", .b = "diff", .head = 0 },
        .{ .cut = "mcon", .a = "met1", .b = "met2", .head = 3 },
    };
    try testing.expectEqual(want.len, c.via_cut.len);
    try testing.expectEqual(want.len, c.via_stack.len);
    for (want, c.via_cut, c.via_connects, c.via_stack) |w, cut, joins, head| {
        try testing.expectEqual(o.layer(w.cut), cut);
        try testing.expectEqual(o.layer(w.a), joins[0]);
        try testing.expectEqual(o.layer(w.b), joins[1]);
        try testing.expectEqual(w.head, head);
    }
    const layers = &o.d().layers;
    const hidden = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "licon#met1/li", "licon", "poly" },
        .{ "licon#met1/diff", "licon#met1/li", "li" },
    };
    for (hidden) |h| {
        const id = o.layer(h[0]);
        try testing.expect(layers.op(id).? == .not);
        try testing.expectEqualSlices(@TypeOf(id), &.{ o.layer(h[1]), o.layer(h[2]) }, layers.operands(id));
    }
}

test "a deck without a via stack lowers as before" {
    // Oracle: the spec's default: a two-layer via is one row, no stack
    // column and no hidden layer, so no deck that states no stack changes.
    var o = try ok("connect conductors [li, met1]\nconnect via mcon [li, met1]\n");
    defer o.deinit();
    try testing.expectEqual(1, o.d().connectivity.via_cut.len);
    try testing.expectEqual(0, o.d().connectivity.via_stack.len);
    try testing.expectEqual(0, o.d().layers.derivedCount());
}

test "a via stack is refused when a layer repeats, and a via of one layer" {
    // Oracle: the spec's refusals: in a stack each layer once, and a via
    // joins two layers or more.
    try fx.oneError("connect conductors [poly, li, met1]\nconnect via licon [met1, poly, met1]\n", "met1 is listed twice");
    try fx.oneError("connect conductors [poly, li, met1]\nconnect via licon [met1]\n", "a via joins 2 layers or more, got 1");
    try fx.malformed("connect conductors [poly, li, met1]\nconnect via licon [met1, poly, li]\nconnect via licon [met1, diff, li]\n", "stated twice");
}
