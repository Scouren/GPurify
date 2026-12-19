//! Cut-mask rules of self-aligned patterning (`cut_mask`, D42, DRC-128):
//! `cut_width`, `cut_length` (minimum and maximum), `cut_tip`, `cut_side`
//! and `cut_corner`, on cuts that end lines running one way. Held to a
//! hand-worked layout (every value below worked on paper), to its mirror
//! images and a far translation, to the same layout transposed under the
//! `vertical` rows, and to a brute-force pair reference: every integer
//! point of both cuts' outlines against every other, the nearest pairs
//! classed by whether more than one of them shares an x or a y. It shares
//! no code with the kernel, which compares box spans.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Finding = common.Finding;
const Layout = common.Layout;
const Rng = testgen.Rng;

/// The hand-worked cuts `[xlo, ylo, xhi, yhi]`, cutting horizontal lines:
/// a 20 x 100 cut, one 30 above it overlapping it 15 along the lines, one
/// 30 beside it, and a 30 x 50 cut up and right.
const cuts = [_][4]i64{
    .{ 0, 0, 20, 100 }, // a
    .{ 5, 130, 25, 200 }, // b: a to b end to end, 130 - 100 = 30
    .{ 50, 10, 70, 90 }, // c: a to c side by side, 50 - 20 = 30
    .{ 100, 250, 130, 300 }, // d
};

/// Each rule over the hand-worked cuts and what it must report, the line
/// direction left as `{s}`.
const rules =
    \\rule w cut_width(cut, {0s}) >= 25nm
    \\rule l cut_length(cut, {0s}) >= 60nm
    \\rule lm cut_length(cut, {0s}) <= 90nm
    \\rule t cut_tip(cut, {0s}) >= 31nm
    \\rule s cut_side(cut, {0s}) >= 31nm
    \\rule c cut_corner(cut, {0s}) >= 91nm
    \\
;

/// The reference's frame: cut corners lie in `0 ..= span`.
const span = 64;

/// One pair finding as both sides state it: the gap and its doubled
/// midpoint.
const Found = struct { measured: i64, x2: i64, y2: i64 };

/// The relations a pair can be in.
const Relation = enum { tip, side, corner };

// ---- private ----

fn deckOf(arena: std.mem.Allocator, direction: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "grid 1nm\nlayer cut = gds(10, 0)\n" ++ rules, .{direction});
}

/// The claims of the hand-worked layout, horizontal lines, in its frame,
/// each point doubled (a floored midpoint is pinned only when whole); `t`
/// swaps x and y (the transposed layout under `vertical`).
fn claims(arena: std.mem.Allocator, t: bool) ![]const common.Claim {
    const ids = [_][]const u8{ "w", "l", "lm", "t", "s", "c" };
    const at = struct {
        fn f(m: Finding, x2: i64, y2: i64, swap: bool) Finding {
            return if (swap) m.atHalf(y2, x2) else m.atHalf(x2, y2);
        }
    }.f;
    return common.byRule(arena, &ids, &.{
        // Widths along the lines: a, b and c are 20; d is 30.
        .{ "w", at(.length(20), 20, 100, t) },
        .{ "w", at(.length(20), 30, 330, t) },
        .{ "w", at(.length(20), 120, 100, t) },
        // Lengths across: 100, 70, 80, 50; d under 60, a over 90.
        .{ "l", at(.length(50), 230, 550, t) },
        .{ "lm", at(.length(100), 20, 100, t) },
        // a to b end to end: 30 across, at the middle of the overlap
        // [5, 20] and of the gap [100, 130].
        .{ "t", at(.length(30), 25, 230, t) },
        // a to c side by side: 30 along, overlap across [10, 90].
        .{ "s", at(.length(30), 70, 100, t) },
        // b to c: gaps 25 and 40, √2225 = 47.2; b to d: 75 and 50,
        // √8125 = 90.1. a to d and c to d are farther than 91.
        .{ "c", at(.length(47), 75, 220, t) },
        .{ "c", at(.length(90), 125, 450, t) },
    });
}

/// The cuts as a layout, transposed when `t`.
fn layoutOf(boxes: []const [4]i64, t: bool) !Layout {
    var l: Layout = .{};
    errdefer l.deinit();
    for (boxes) |b| {
        if (t) try l.rect("cut", b[1], b[0], b[3], b[2]) else try l.rect("cut", b[0], b[1], b[2], b[3]);
    }
    return l;
}

/// The outline's integer points of `b`.
fn outline(b: [4]i64, out: *std.ArrayList([2]i64)) !void {
    out.clearRetainingCapacity();
    var x = b[0];
    while (x <= b[2]) : (x += 1) {
        try out.append(gpa, .{ x, b[1] });
        try out.append(gpa, .{ x, b[3] });
    }
    var y = b[1] + 1;
    while (y < b[3]) : (y += 1) {
        try out.append(gpa, .{ b[0], y });
        try out.append(gpa, .{ b[2], y });
    }
}

/// The pair's relation for lines along x and its finding when closer
/// than `limit`, by brute force: the nearest outline points, an aligned
/// x shared by more than one nearest pair meaning the spans along x
/// overlap (end to end), a shared y likewise across (side by side), else
/// corner to corner; the midpoint is the middle of the box the nearest
/// pairs span.
fn bruteForce(a: [4]i64, b: [4]i64, want: Relation, limit: i64, pa: *std.ArrayList([2]i64), pb: *std.ArrayList([2]i64)) !?Found {
    try outline(a, pa);
    try outline(b, pb);
    var best: i64 = std.math.maxInt(i64);
    for (pa.items) |p| for (pb.items) |q| {
        const dx = p[0] - q[0];
        const dy = p[1] - q[1];
        best = @min(best, dx * dx + dy * dy);
    };
    var same_x: u32 = 0;
    var same_y: u32 = 0;
    var lo: [2]i64 = .{ std.math.maxInt(i64), std.math.maxInt(i64) };
    var hi: [2]i64 = .{ std.math.minInt(i64), std.math.minInt(i64) };
    for (pa.items) |p| for (pb.items) |q| {
        const dx = p[0] - q[0];
        const dy = p[1] - q[1];
        if (dx * dx + dy * dy != best) continue;
        same_x += @intFromBool(dx == 0);
        same_y += @intFromBool(dy == 0);
        for (0..2) |k| {
            lo[k] = @min(lo[k], @min(p[k], q[k]));
            hi[k] = @max(hi[k], @max(p[k], q[k]));
        }
    };
    const relation: Relation = if (same_x > 1) .tip else if (same_y > 1) .side else .corner;
    if (relation != want or best >= limit * limit) return null;
    return .{ .measured = common.floorSqrt(best), .x2 = 2 * @divFloor(lo[0] + hi[0], 2), .y2 = 2 * @divFloor(lo[1] + hi[1], 2) };
}

/// Random cuts in the frame, no two touching or overlapping (so none
/// merge), at most `n`.
fn randomCuts(rng: *Rng, n: usize, out: *std.ArrayList([4]i64)) !void {
    out.clearRetainingCapacity();
    for (0..4 * n) |_| {
        if (out.items.len == n) break;
        const w = rng.range(2, 12);
        const h = rng.range(2, 12);
        const x = rng.range(0, span - w);
        const y = rng.range(0, span - h);
        const c: [4]i64 = .{ x, y, x + w, y + h };
        const clear = for (out.items) |o| {
            if (c[0] <= o[2] and o[0] <= c[2] and c[1] <= o[3] and o[1] <= c[3]) break false;
        } else true;
        if (clear) try out.append(gpa, c);
    }
}

fn lessFound(_: void, p: Found, q: Found) bool {
    if (p.measured != q.measured) return p.measured < q.measured;
    if (p.x2 != q.x2) return p.x2 < q.x2;
    return p.y2 < q.y2;
}

// ---- tests ----

test "the hand-worked cuts fail each kind where worked on paper, under every mirror" {
    // Oracle: hand-worked values (the comments on `claims`), repeated
    // under the four symmetries that keep the lines horizontal and at a
    // far translation.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l = try layoutOf(&cuts, false);
    defer l.deinit();
    try common.checkAxes("cuts", try deckOf(a, "horizontal"), &l, try claims(a, false));
}

test "the transposed cuts under the vertical rows fail the same, transposed" {
    // Oracle: law. Swapping x and y and the lines' direction together
    // changes nothing a cut-mask rule measures, so each finding comes back
    // with its point transposed.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l = try layoutOf(&cuts, true);
    defer l.deinit();
    try common.checkCase("transposed", try deckOf(a, "vertical"), &l, try claims(a, true));
}

test "abutting cut pieces merge into one cut before they are measured" {
    // Oracle: hand-worked. Two 10 x 50 halves side by side are one 20 x 50
    // cut: width 20, not two widths of 10, and no side gap between them.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l = try common.layoutOf("cut", &.{ .{ 0, 0, 10, 50 }, .{ 10, 0, 20, 50 } });
    defer l.deinit();
    try common.checkCase("abut", try deckOf(a, "horizontal"), &l, try common.byRule(a, &.{ "w", "l", "s" }, &.{
        .{ "w", Finding.length(20).atPoint(10, 25) },
        .{ "l", Finding.length(50).atPoint(10, 25) },
    }));
}

test "a cut that is not a rectangle is refused, an empty cut layer skipped" {
    // Oracle: the kind's contract (fail closed). An L-shaped cut has no one
    // width and length, so no measure of it is reported clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: Layout = .{};
    defer l.deinit();
    try l.polygon("cut", &.{ .{ 0, 0 }, .{ 40, 0 }, .{ 40, 10 }, .{ 10, 10 }, .{ 10, 40 }, .{ 0, 40 } });
    var r = try common.run(try deckOf(a, "horizontal"), &l);
    defer r.deinit();
    for ([_][]const u8{ "w", "l", "lm", "t", "s", "c" }) |id| {
        try testing.expect(r.row(id).outcome == .refused);
        try testing.expectEqual(@as(u64, 1), r.row(id).examined);
    }
    var empty: Layout = .{};
    defer empty.deinit();
    try empty.rect("other", 0, 0, 1, 1);
    const text = try std.fmt.allocPrint(a, "grid 1nm\nlayer cut = gds(10, 0)\nlayer other = gds(11, 0)\n" ++ rules, .{"horizontal"});
    var e = try common.run(text, &empty);
    defer e.deinit();
    try testing.expect(e.row("t").outcome == .skipped);
}

test "tip, side and corner agree with a brute-force pair reference on random cuts" {
    // Oracle: a brute-force reference (`bruteForce`): every outline point
    // of one cut against every outline point of the other, the relation
    // read off how many nearest pairs share an x or a y, the gap and its
    // midpoint off the nearest pairs themselves. 120 seeded layouts of up
    // to 9 cuts, each relation, a limit from 1 to 40, the lines
    // horizontal; the kernel's findings must equal the reference's,
    // measured value and point.
    var rng = Rng.init(0x2042);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var pa: std.ArrayList([2]i64) = .empty;
    defer pa.deinit(gpa);
    var pb: std.ArrayList([2]i64) = .empty;
    defer pb.deinit(gpa);
    var want: std.ArrayList(Found) = .empty;
    defer want.deinit(gpa);
    var got: std.ArrayList(Found) = .empty;
    defer got.deinit(gpa);
    var found_any: u32 = 0;
    for (0..120) |case| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        try randomCuts(&rng, 2 + rng.below(8), &boxes);
        const relation: Relation = @fromBackingInt(@intCast(case % 3));
        const limit = rng.range(1, 40);
        want.clearRetainingCapacity();
        for (boxes.items, 0..) |p, i| for (boxes.items[i + 1 ..]) |q| {
            if (try bruteForce(p, q, relation, limit, &pa, &pb)) |f| try want.append(gpa, f);
        };
        var l = try layoutOf(boxes.items, false);
        defer l.deinit();
        const text = try std.fmt.allocPrint(a, "grid 1nm\nlayer cut = gds(10, 0)\nrule r cut_{t}(cut, horizontal) >= {d}nm\n", .{ relation, limit });
        var r = try common.run(text, &l);
        defer r.deinit();
        const row = r.row("r");
        try testing.expect(row.outcome == .ran);
        try testing.expectEqual(@as(u64, boxes.items.len), row.examined);
        got.clearRetainingCapacity();
        for (row.findings) |f| try got.append(gpa, .{ .measured = @intCast(f.measured.raw), .x2 = 2 * f.at[0], .y2 = 2 * f.at[1] });
        std.mem.sortUnstable(Found, want.items, {}, lessFound);
        std.mem.sortUnstable(Found, got.items, {}, lessFound);
        testing.expectEqualSlices(Found, want.items, got.items) catch |e| {
            std.debug.print("case {d}: {t} < {d}, cuts {any}\n", .{ case, relation, limit, boxes.items });
            return e;
        };
        found_any += @intCast(want.items.len);
    }
    // The sweep found something to compare.
    try testing.expect(found_any > 50);
}
