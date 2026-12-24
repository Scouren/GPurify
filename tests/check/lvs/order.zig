//! The verdict depends on the circuits, not on how they are written: the two
//! sides exchanged, or the devices and nets of either in another order, get
//! the same one. Rings of inverters are the hard case: every inverter looks
//! like every other, and only the ring as a whole says which it is in
//! (refine/parts.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpa = testing.allocator;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const LvsControls = @import("ingest").deck.LvsControls;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const blocks = @import("blocks.zig");
const Block = blocks.Block;
const definition = @import("definition.zig");

/// `tried`: a mismatch that rests on a pair that was only tried.
const Want = enum { match, mismatch, tried };

/// The two ways to join six nets by nine transistors, three on each net.
const k33 = [9][2]u32{ .{ 0, 3 }, .{ 0, 4 }, .{ 0, 5 }, .{ 1, 3 }, .{ 1, 4 }, .{ 1, 5 }, .{ 2, 3 }, .{ 2, 4 }, .{ 2, 5 } };
const prism = [9][2]u32{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 0 }, .{ 3, 4 }, .{ 4, 5 }, .{ 5, 3 }, .{ 0, 3 }, .{ 1, 4 }, .{ 2, 5 } };

// ---- private ----

fn unnamed(a: Allocator, b: Block) !Block {
    var out = b;
    out.name = .empty;
    try out.name.appendNTimes(a, null, b.nets);
    return out;
}

/// Six comparisons, each side in an order of its own, every other one with
/// the sides exchanged: `want` each time, a match's pairs checked by
/// definition. Every third time the one written first has a net with nothing
/// on it, which is no difference.
fn expectSettled(a: Allocator, rng: *Rng, one: *const Block, other: *const Block, want: Want, controls: *const LvsControls) !void {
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
        if (want == .match) {
            try common.expectMatch(&c.r);
            try definition.expectOne(&c, controls);
        } else try testing.expect(c.r.verdict == .mismatch and c.r.found.items.len > 0 and c.r.unproven == (want == .tried));
    }
}

/// In a tangle of four nets each net drives all but itself and one other:
/// how far following the ones left out goes from net 0, two steps or four.
fn leftOutCycle(b: *const Block) u32 {
    var at: u32 = 0;
    for (1..5) |steps| {
        const next = for (0..4) |out| {
            const driven = for (b.devices.items) |d| {
                if (d.gate == 2 + at and d.ends[1] == 2 + out) break true;
            } else false;
            if (!driven and out != at) break @as(u32, @intCast(out));
        } else unreachable;
        at = next;
        if (at == 0) return @intCast(steps);
    }
    unreachable;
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

/// Rings that share no net, one of each length of `rings`: a transistor's
/// gate is on one net of its ring and its ends are on the next two. In
/// `rng`'s order.
fn loopsOf(a: Allocator, rng: *Rng, rings: []const u32) !Graph {
    var nets: u32 = 0;
    for (rings) |n| nets += n;
    const net = try a.alloc(u32, nets);
    for (net, 0..) |*n, i| n.* = @intCast(i);
    rng.shuffle(u32, net);
    var g = common.GraphBuilder.init(nets);
    defer g.deinit();
    var first: u32 = 0;
    for (rings) |n| {
        for (0..n) |i| _ = try g.device(.mos, common.nch, &.{ .{ .gate, net[first + i] }, .{ .source, net[first + (i + 1) % n] }, .{ .drain, net[first + (i + 2) % n] } });
        first += n;
    }
    return g.finish();
}

/// `pairs` times one piece of each kind, all gates on one net: no transistor
/// and no net looks different from any other, and every piece holds as many.
/// The two pieces of a pair have their rows in turn, `first`'s before the
/// other's. After them `rest`, on nets of its own.
fn piecesOf(pairs: u32, first: enum { k33, prism }, rest: *const Block) !Graph {
    const pieces = 1 + 12 * pairs;
    var g = common.GraphBuilder.init(pieces + rest.nets);
    defer g.deinit();
    for (0..pairs) |k| for (0..9) |i| {
        const at: u32 = 1 + 12 * @as(u32, @intCast(k));
        const rows = [2][2]u32{ .{ at + k33[i][0], at + k33[i][1] }, .{ at + 6 + prism[i][0], at + 6 + prism[i][1] } };
        for (if (first == .k33) [2]usize{ 0, 1 } else [2]usize{ 1, 0 }) |r| {
            _ = try g.device(.mos, common.nch, &.{ .{ .gate, 0 }, .{ .source, rows[r][0] }, .{ .drain, rows[r][1] } });
        }
    };
    for (rest.devices.items) |d| {
        _ = try g.device(.mos, if (d.p) common.pch else common.nch, &.{ .{ .gate, pieces + d.gate }, .{ .source, pieces + d.ends[0] }, .{ .drain, pieces + d.ends[1] } });
    }
    return g.finish();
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
        try expectSettled(a, &rng, &one, &other, if (same) .match else .mismatch, &.{});
        _ = arena.reset(.retain_capacity);
    };
}

test "a part that a pair cuts loose is told from the others then" {
    // Oracle: as above. Two halves with rings of 12, 3, 9, 15 and 21 hang on
    // a supply each. The halves are alike, so parts say nothing until a pair
    // has told whose supply is whose, and every ring is a part of its own.
    // Rings of 16 and 20 in place of 15 and 21 are as many inverters, so
    // they differ only after such a pair, which might have been the fault.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..24) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const one = try twoOf(a, &.{ 12, 3, 9, 15, 21 });
        const other = try twoOf(a, &.{ 21, 9, 15, 12, 3 });
        try expectSettled(a, &rng, &one, &other, .match, &.{});
        const wrong = try twoOf(a, &.{ 12, 3, 9, 16, 20 });
        try expectSettled(a, &rng, &one, &wrong, .tried, &.{});
        _ = arena.reset(.retain_capacity);
    }
}

test "however many pieces look alike, parts are looked at a bounded number of times" {
    // Oracle: by hand. 100 pieces of one kind and 100 of another, with the
    // reference's first of each pair the wrong one to try: 100 stalls whose
    // first partner does not fit, and parts that never tell the kinds apart.
    // Each look costs a pass over both circuits, so there are `max_looks` at
    // most. After them two halves of rings as above, where only a look says
    // which ring is which: it is taken before any stall is given up. The
    // circuits are the same, so refinement ends with every class even. The
    // same partition refined again does the same: a run's count is its own.
    const refine = lvs.refine;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const halves = try twoOf(arena.allocator(), &.{ 12, 3, 9, 15, 21 });
    const others = try twoOf(arena.allocator(), &.{ 21, 9, 15, 12, 3 });
    var one = try piecesOf(100, .k33, &halves);
    defer one.deinit(gpa);
    var other = try piecesOf(100, .prism, &others);
    defer other.deinit(gpa);
    var p: refine.Partition = .{};
    defer p.deinit(gpa);
    var first: u32 = undefined;
    for (0..2) |run| {
        try testing.expect(try refine.refineInto(gpa, &one, &other, 1000, 0.01, .{}, &.{}, &.{}, false, &p));
        try testing.expect(p.looks > refine.trial.free_looks and p.looks <= refine.trial.max_looks);
        if (run == 0) first = p.looks else try testing.expectEqual(first, p.looks);
        for (p.size.items, p.layout_size.items) |all, layout| try testing.expectEqual(all, 2 * layout);
        try testing.expect(p.guessed and !p.hopeless);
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
        try expectSettled(a, &rng, &plain, &plain, .match, &.{});
        const edit = edits[seed];
        const k = blocks.read(&plain, 100, 0);
        const other = for (2..9) |n| {
            const o = blocks.read(&plain, 100, @intCast(n));
            if (!blocks.entwined(&plain, k, o)) break o;
        } else unreachable;
        var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
        var touched: blocks.Touched = .{};
        try blocks.make(a, &edited, edit, k, other, &touched);
        try expectSettled(a, &rng, &plain, &edited, .mismatch, &.{});
        _ = arena.reset(.retain_capacity);
    };
}

test "a difference seen before any pair was tried is proven, look-alikes or not" {
    // Oracle: by hand. Two rings of 5 look alike to the end, so a pair has
    // to be tried in each case, and none of the differences rests on it: one
    // transistor among them of a width no other has; the width of the only
    // transistor in no ring; a name on a net with nothing on it.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var one = try unnamed(a, try blocks.ringsOf(a, &.{ 5, 5 }));
    const lone: u32 = @intCast(one.devices.items.len);
    try one.devices.append(a, .{ .p = false, .gate = one.nets, .ends = .{ blocks.vss, one.nets + 1 }, .w = 1e-6, .was = lone });
    try one.name.appendNTimes(a, null, 2);
    one.nets += 2;
    for (0..3) |i| for (0..8) |seed| {
        errdefer std.debug.print("difference {d}, seed {d}\n", .{ i, seed });
        var rng: Rng = .init(seed);
        var other = one;
        other.devices = try one.devices.clone(a);
        other.name = try one.name.clone(a);
        switch (i) {
            0 => other.devices.items[4].w *= 2,
            1 => other.devices.items[lone].w *= 2,
            else => {
                other.nets += 1;
                try other.name.append(a, 7);
            },
        }
        try expectSettled(a, &rng, &one, &other, .mismatch, &.{});
    };
}

test "circuits in pieces that share nothing are told apart by their pieces, and that is proven" {
    // Oracle: by hand: the pieces are rings, the same exactly when their
    // lengths are. Those of 5 look alike to the end and would be paired by
    // trial, which the other lengths do not wait for.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const all = [_][]const u32{ &.{ 5, 5, 6, 8 }, &.{ 8, 5, 6, 5 }, &.{ 5, 7, 5, 7 } };
    for (0..8) |seed| for (all) |x| for (all) |y| {
        errdefer std.debug.print("seed {d}, {any} and {any}\n", .{ seed, x, y });
        var rng: Rng = .init(seed);
        var layout = try loopsOf(a, &rng, x);
        defer layout.deinit(gpa);
        var reference = try loopsOf(a, &rng, y);
        defer reference.deinit(gpa);
        var r = try common.compareWith(&layout, &reference, common.decisive(), &.{});
        defer r.deinit(gpa);
        const same = (x[1] == 7) == (y[1] == 7);
        try testing.expectEqual(same, r.verdict == .match);
        try testing.expect(!r.unproven);
    };
}

test "a mismatch among look-alikes says it is not proven when they were not tried in every way" {
    // Oracle: construct-from-answer and the statement of the note. A tangle
    // is the same circuit as itself in any order, and too many of its
    // transistors look alike to try them all: a match, or a mismatch that
    // says so. Small tangles are tried in every way, so another tangle is a
    // proven mismatch: on four nets all but one net drives each, and those
    // left out form one cycle or two.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var unproven: u32 = 0;
    for (0..40) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const b = try unnamed(a, try blocks.tangleOf(a, &rng, 20));
        var c = try definition.compared(a, &rng, &b, &b, &.{});
        defer c.deinit();
        if (c.r.verdict == .match) try definition.expectOne(&c, &.{}) else unproven += 1;
        try testing.expectEqual(c.r.verdict == .mismatch, c.r.unproven);
        _ = arena.reset(.retain_capacity);
    }
    try testing.expect(unproven > 0 and unproven < 40);
    var same: u32 = 0;
    for (0..40) |seed| {
        errdefer std.debug.print("small, seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        const one = try unnamed(a, try blocks.tangleOf(a, &rng, 4));
        const other = try unnamed(a, try blocks.tangleOf(a, &rng, 4));
        const is_same = leftOutCycle(&one) == leftOutCycle(&other);
        same += @intFromBool(is_same);
        var c = try definition.compared(a, &rng, &one, &other, &.{});
        defer c.deinit();
        try testing.expectEqual(is_same, c.r.verdict == .match);
        try testing.expect(!c.r.unproven);
        _ = arena.reset(.retain_capacity);
    }
    try testing.expect(same > 0 and same < 40);
}
