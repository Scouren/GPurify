//! The verdict depends on the circuits, not on how they are written: the two
//! sides exchanged, or the devices and nets of either in another order, get
//! the same one. Rings of inverters are the hard case: every inverter looks
//! like every other, and only the ring as a whole says which it is in
//! (refine/parts.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpa = testing.allocator;
const LvsControls = @import("ingest").deck.LvsControls;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const blocks = @import("blocks.zig");
const Block = blocks.Block;
const definition = @import("definition.zig");

// ---- private ----

fn unnamed(a: Allocator, b: Block) !Block {
    var out = b;
    out.name = .empty;
    try out.name.appendNTimes(a, null, b.nets);
    return out;
}

/// Six comparisons, each side in an order of its own, every other one with
/// the sides exchanged: a match each time when `same`, whose pairs are
/// checked by definition, else a mismatch each time. Every third time the
/// one written first has a net with nothing on it, which is no difference.
fn expectSettled(a: Allocator, rng: *Rng, one: *const Block, other: *const Block, same: bool, controls: *const LvsControls) !void {
    for (0..6) |turn| {
        errdefer std.debug.print("turn {d}\n", .{turn});
        var pair = [2]Block{ one.*, other.* };
        if (turn % 2 == 1) std.mem.swap(Block, &pair[0], &pair[1]);
        if (turn % 3 == 0) {
            pair[0].name = try pair[0].name.clone(a);
            try pair[0].name.append(a, null);
            pair[0].nets += 1;
        }
        var c = try definition.compared(a, rng, &pair[0], &pair[1], controls);
        defer c.deinit();
        if (same) {
            try common.expectMatch(&c.r);
            try definition.expectOne(&c, controls);
        } else try testing.expect(c.r.verdict == .mismatch and c.r.found.items.len > 0);
    }
}

/// Rings `rings` twice, each time on a supply of its own that nothing but
/// its rings hangs on.
fn twoOf(a: Allocator, rings: []const u32) !Block {
    const both = try std.mem.concat(a, u32, &.{ rings, rings });
    var b = try unnamed(a, try blocks.ringsOf(a, both));
    var half: usize = 0;
    for (rings) |n| half += 2 * n;
    for (b.devices.items, 0..) |*d, i| if (d.p) {
        d.ends[0] = b.nets + @as(u32, @intFromBool(i >= half));
    };
    b.nets += 2;
    try b.name.appendNTimes(a, null, 2);
    return b;
}

// ---- tests ----

test "rings of inverters with no names get one verdict in every order, and other rings another" {
    // Oracle: metamorphic, exchange and shuffle; and by hand: rings are the
    // same circuit exactly when their lengths are, in any order.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const lengths = [_][]const u32{ &.{ 3, 12 }, &.{ 12, 3 }, &.{ 5, 10 }, &.{ 7, 8 }, &.{15}, &.{ 3, 3, 9 }, &.{ 3, 3, 3, 3, 3 }, &.{ 5, 5, 5 }, &.{ 9, 12, 21, 40 }, &.{ 40, 9, 21, 12 }, &.{ 10, 11, 21, 40 } };
    for (0..4) |seed| for (lengths, 0..) |x, i| for (lengths[i..], i..) |y, j| {
        var rng: Rng = .init(seed);
        errdefer std.debug.print("seed {d}, rings {any} and {any}\n", .{ seed, x, y });
        const same = i == j or (i == 0 and j == 1) or (i == 8 and j == 9);
        const one = try unnamed(a, try blocks.ringsOf(a, x));
        const other = try unnamed(a, try blocks.ringsOf(a, y));
        try expectSettled(a, &rng, &one, &other, same, &.{});
        _ = arena.reset(.retain_capacity);
    };
}

test "a part that a pair cuts loose is told from the others then" {
    // Oracle: as above. Two halves with rings of 12, 3, 9, 15 and 21 hang on
    // a supply each. The halves are alike, so parts say nothing until a pair
    // has told whose supply is whose, and every ring is a part of its own.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..24) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const one = try twoOf(a, &.{ 12, 3, 9, 15, 21 });
        const other = try twoOf(a, &.{ 21, 9, 15, 12, 3 });
        try expectSettled(a, &rng, &one, &other, true, &.{});
        const wrong = try twoOf(a, &.{ 12, 3, 9, 16, 20 });
        try expectSettled(a, &rng, &one, &wrong, false, &.{});
        _ = arena.reset(.retain_capacity);
    }
}

test "a random block and an edit of it get one verdict in every order, named or not" {
    // Oracle: metamorphic, as above, and construct-from-answer: a block is
    // itself, and an edit makes it another circuit.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const edits = [_]blocks.Edit{ .swap_outputs, .drop_device, .short_nets, .open_net, .wrong_size, .wrong_model };
    for (0..6) |seed| for ([_]bool{ true, false }) |named| {
        errdefer std.debug.print("seed {d}, named {}\n", .{ seed, named });
        var rng: Rng = .init(seed);
        var plain = try blocks.blockOf(a, &rng);
        if (named) blocks.label(&plain);
        try expectSettled(a, &rng, &plain, &plain, true, &.{});
        const edit = edits[seed];
        const k = blocks.read(&plain, 100, 0);
        const other = for (2..9) |n| {
            const o = blocks.read(&plain, 100, @intCast(n));
            if (!blocks.entwined(&plain, k, o)) break o;
        } else unreachable;
        var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
        var touched: blocks.Touched = .{};
        try blocks.make(a, &edited, edit, k, other, &touched);
        try expectSettled(a, &rng, &plain, &edited, false, &.{});
        _ = arena.reset(.retain_capacity);
    };
}
