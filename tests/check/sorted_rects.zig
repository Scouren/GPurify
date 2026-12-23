//! `rects.SortedRects` over layouts of many sizes and shapes: the hits of a
//! query and their order, on both sides of the count its two trees part at,
//! and the boxes a query tests as the layout grows.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Bbox = geom.Bbox;
const check = @import("check");
const SortedRects = check.rects.SortedRects;
const held = check.box_tree.held;
const gpa = testing.allocator;

/// What a layout is made of. `rails` and `columns` are as long as the layout
/// is wide and tall, one every 40 units among small shapes; `octaves` has every size
/// between; `grid` puts each shape on one of few `x`.
const Kind = enum { small, rails, columns, octaves, grid };

/// A sorted layout and its rectangles as given.
const Layout = struct {
    rects: []Bbox,
    sorted: SortedRects = .{},

    fn init(a: std.mem.Allocator, random: std.Random, kind: Kind, count: usize, size: [2]i64) !Layout {
        const l: Layout = .{ .rects = try a.alloc(Bbox, count) };
        for (l.rects, 0..) |*r, i| r.* = shape(random, if (i < @divTrunc(size[@intFromBool(kind == .rails)], 40)) kind else switch (kind) {
            .rails, .columns => .small,
            .small, .octaves, .grid => kind,
        }, size);
        var out = l;
        const labels = try a.alloc(u32, count);
        for (labels, 0..) |*label, i| label.* = @intCast(i);
        try out.sorted.build(a, out.rects, labels);
        return out;
    }
};

// ---- private ----

fn shape(random: std.Random, kind: Kind, size: [2]i64) Bbox {
    var x = random.intRangeLessThan(i64, 0, size[0]);
    var y = random.intRangeLessThan(i64, 0, size[1]);
    var w = random.intRangeAtMost(i64, 1, 12);
    var h = random.intRangeAtMost(i64, 1, 12);
    switch (kind) {
        .small => {},
        .rails => {
            x = 0;
            w = size[0];
        },
        .columns => {
            y = 0;
            h = size[1];
        },
        .octaves => {
            w = random.intRangeAtMost(i64, 1, @as(i64, 1) << random.intRangeAtMost(u6, 0, 7));
            h = random.intRangeAtMost(i64, 1, @as(i64, 1) << random.intRangeAtMost(u6, 0, 7));
        },
        .grid => x -= @mod(x, 97),
    }
    return .{ .xlo = x, .ylo = y, .xhi = x + w, .yhi = y + h };
}

/// The scan of every rectangle, in `xlo` then input order.
fn scanInto(a: std.mem.Allocator, rects: []const Bbox, q: Bbox, out: *std.ArrayList(SortedRects.Hit)) !void {
    out.clearRetainingCapacity();
    const rows = try a.alloc(u32, rects.len);
    defer a.free(rows);
    for (rows, 0..) |*r, i| r.* = @intCast(i);
    std.mem.sort(u32, rows, rects, struct {
        fn less(r: []const Bbox, i: u32, j: u32) bool {
            return r[i].xlo < r[j].xlo;
        }
    }.less);
    for (rows) |i| {
        const c = rects[i].intersection(q) orelse continue;
        if (c.xlo < c.xhi and c.ylo < c.yhi) try out.append(a, .{ .clip = c, .label = i });
    }
}

/// Boxes tested and hits a query, over `count` queries 14 units a side in a
/// layout `size` with a shape per 100 square units.
fn cost(random: std.Random, kind: Kind, size: [2]i64, count: usize) !struct { tested: f64, hits: f64 } {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const l = try Layout.init(arena.allocator(), random, kind, @intCast(@divTrunc(size[0] * size[1], 100)), size);
    var tested: u64 = 0;
    var hits: u64 = 0;
    for (0..count) |_| {
        const x = random.intRangeLessThan(i64, 0, size[0]);
        const y = random.intRangeLessThan(i64, 0, size[1]);
        var found = l.sorted.overlapping(.{ .xlo = x, .ylo = y, .xhi = x + 14, .yhi = y + 14 });
        while (found.next()) |_| hits += 1;
        tested += found.found.tested();
    }
    const n: f64 = @floatFromInt(count);
    return .{ .tested = @as(f64, @floatFromInt(tested)) / n, .hits = @as(f64, @floatFromInt(hits)) / n };
}

test "a query's hits and their order are the full scan's, on either side of the count held" {
    // Oracle: brute force over every rectangle. Flat, square and tall
    // layouts of each kind, and queries from a point's size to the layout's,
    // widened until some hit just as many as a query by place holds and some
    // one more. Counted, so the two cases are known to have come up.
    var exactly: usize = 0;
    var one_more: usize = 0;
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    for ([_][2]i64{ .{ 600, 600 }, .{ 9000, 40 }, .{ 40, 9000 } }) |size| for (std.enums.values(Kind)) |kind| {
        for ([_]usize{ 0, 1, 63, 64, 65, 500, 3000 }) |count| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const l = try Layout.init(a, random, kind, count, size);
            var want: std.ArrayList(SortedRects.Hit) = .empty;
            for (0..12) |_| {
                var q = shape(random, .small, size);
                for (0..40) |_| {
                    try scanInto(a, l.rects, q, &want);
                    exactly += @intFromBool(want.items.len == held);
                    one_more += @intFromBool(want.items.len == held + 1);
                    var got = l.sorted.overlapping(q);
                    for (want.items) |w| try testing.expectEqual(w, got.next().?);
                    try testing.expectEqual(null, got.next());
                    try testing.expectEqual(null, got.next());
                    if (want.items.len > 2 * held) break;
                    q.xlo -= random.intRangeAtMost(i64, 0, 9);
                    q.yhi += random.intRangeAtMost(i64, 0, 9);
                    q.xhi += random.intRangeAtMost(i64, 0, 9);
                }
            }
        }
    };
    try testing.expect(exactly >= 50 and one_more >= 50);
}

test "a query tests no more boxes for a taller, wider or larger layout" {
    // Oracle: a count, not a clock, against a law: a short query's hits do
    // not depend on how far the layout reaches, so neither may its cost, but
    // for the depth of a tree, a few boxes per doubling. Layouts of one
    // density, four times and sixteen times as large, by height alone, by
    // width alone and by both. A scan of the query's column costs four and
    // sixteen times as much when the height grows so.
    var prng: std.Random.DefaultPrng = .init(5);
    const random = prng.random();
    for (std.enums.values(Kind)) |kind| for ([_][2]i64{ .{ 1, 4 }, .{ 4, 1 }, .{ 2, 2 } }) |grow| {
        errdefer std.debug.print("{t} grown {any}\n", .{ kind, grow });
        const small = try cost(random, kind, .{ 1000, 1000 }, 300);
        const large = try cost(random, kind, .{ 1000 * grow[0], 1000 * grow[1] }, 300);
        const larger = try cost(random, kind, .{ 1000 * grow[0] * grow[0], 1000 * grow[1] * grow[1] }, 300);
        for ([_]f64{ large.tested, larger.tested }) |tested| try testing.expect(tested <= 1.5 * small.tested + 40);
    };
}
