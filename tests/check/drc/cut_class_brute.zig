//! The cut-class table's new cells (DRC-063), `orthogonal_space` and the
//! keep-out zone's `EXTENSION` form (DRC-126) against brute-force
//! references: random small cut layouts and random tables, written as deck
//! text, run through the deck compiler, and compared finding by finding
//! (measured and limit) with each definition applied literally to every
//! pair (or pair and third cut, or cut and zone) from the rectangles'
//! coordinates. The references share no code with the kernels, which
//! prune pairs through a spatial index and read the table through
//! `CutClassTable`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const common = @import("common.zig");
const Layout = common.Layout;
const gpa = common.gpa;
const Rng = testgen.Rng;

/// The classes: a 100 nm square (0) and a 100 x 200 slot (1); a 120 nm
/// square is in no class.
const sizes = [3][2]i64{ .{ 100, 100 }, .{ 100, 200 }, .{ 120, 120 } };

/// A finding as both sides report it.
const Found = struct { measured: i64, limit: i64 };

const Box = [4]i64;

/// A table's cells: first and second values, measures (0 edge, 1 centre,
/// 2 centre and edge) by class pair, exact spaces (0 for none).
const Table = struct { first: [4][4]i64, second: [4][4]i64, measure: [2][2]u8, exact: [2]i64 };

// ---- private ----

fn lessFound(_: void, a: Found, b: Found) bool {
    return a.measured < b.measured or (a.measured == b.measured and a.limit < b.limit);
}

/// The class of `b` (either way round), or null.
fn classOf(b: Box) ?usize {
    const w = b[2] - b[0];
    const h = b[3] - b[1];
    for (sizes[0..2], 0..) |s, k| if (@min(w, h) == s[0] and @max(w, h) == s[1]) return k;
    return null;
}

/// Random cuts on a 10 nm grid, no two on one layer touching.
fn cutsInto(rng: *Rng, out: *std.ArrayList(Box), n: usize, span: u64) !void {
    var tries: u32 = 0;
    while (out.items.len < n and tries < 1000) : (tries += 1) {
        const s = sizes[rng.below(3)];
        const turn = rng.below(2) == 0;
        const w = if (turn) s[1] else s[0];
        const h = if (turn) s[0] else s[1];
        const x: i64 = @intCast(rng.below(span) * 10);
        const y: i64 = @intCast(rng.below(span) * 10);
        const b: Box = .{ x, y, x + w, y + h };
        const clear = for (out.items) |o| {
            if (b[0] <= o[2] and o[0] <= b[2] and b[1] <= o[3] and o[1] <= b[3]) break false;
        } else true;
        if (clear) try out.append(gpa, b);
    }
}

/// Squared edge-to-edge distance.
fn edge2(a: Box, b: Box) i64 {
    const dx = @max(0, @max(a[0], b[0]) - @min(a[2], b[2]));
    const dy = @max(0, @max(a[1], b[1]) - @min(a[3], b[3]));
    return dx * dx + dy * dy;
}

/// Squared centre distance, times four.
fn centre2x4(a: Box, b: Box) i64 {
    const dx = (a[0] + a[2]) - (b[0] + b[2]);
    const dy = (a[1] + a[3]) - (b[1] + b[3]);
    return dx * dx + dy * dy;
}

/// The LEF text's facing rule: across a gap along x a cut shows its
/// vertical edges, its SIDE when it is taller than wide; along y its
/// horizontal edges, its SIDE when wider than tall; a pair apart both ways
/// takes the larger reading, a pair touching or overlapping its largest
/// cell. Index 2 * class + (1 for SIDE).
fn cell(m: [4][4]i64, ca: usize, cb: usize, a: Box, b: Box) i64 {
    const gap_x = @max(a[0], b[0]) - @min(a[2], b[2]) > 0;
    const gap_y = @max(a[1], b[1]) - @min(a[3], b[3]) > 0;
    const tall_a: usize = @intFromBool(a[3] - a[1] > a[2] - a[0]);
    const tall_b: usize = @intFromBool(b[3] - b[1] > b[2] - b[0]);
    const wide_a: usize = @intFromBool(a[2] - a[0] > a[3] - a[1]);
    const wide_b: usize = @intFromBool(b[2] - b[0] > b[3] - b[1]);
    var best: i64 = 0;
    if (gap_x) best = @max(best, m[2 * ca + tall_a][2 * cb + tall_b]);
    if (gap_y) best = @max(best, m[2 * ca + wide_a][2 * cb + wide_b]);
    if (!gap_x and !gap_y) for (0..2) |i| for (0..2) |j| {
        best = @max(best, m[2 * ca + i][2 * cb + j]);
    };
    return best;
}

/// The reference: every pair `(a in as, b in bs)` (`i < j` on one layer).
fn reference(t: Table, prl: i64, axis: u8, as: []const Box, bs: []const Box, one_layer: bool, no_stack: bool, out: *std.ArrayList(Found)) !void {
    for (as, 0..) |a, i| for (bs, 0..) |b, j| {
        if (one_layer and j <= i) continue;
        const ca = classOf(a) orelse continue;
        const cb = classOf(b) orelse continue;
        const covers = (a[0] <= b[0] and a[1] <= b[1] and b[2] <= a[2] and b[3] <= a[3]) or (b[0] <= a[0] and b[1] <= a[1] and a[2] <= b[2] and a[3] <= b[3]);
        if (!one_layer and !no_stack and covers) continue;
        const run = @max(@min(a[2], b[2]) - @max(a[0], b[0]), @min(a[3], b[3]) - @max(a[1], b[1]));
        const past = run > prl;
        var need = cell(if (past) t.second else t.first, ca, cb, a, b);
        const row = a[1] == b[1] and a[3] == b[3];
        const column = a[0] == b[0] and a[2] == b[2];
        const lined = switch (axis) {
            0 => row or column,
            1 => row,
            else => column,
        };
        if (ca == cb and t.exact[ca] != 0 and lined) need = t.exact[ca];
        const centres = switch (t.measure[ca][cb]) {
            0 => false,
            1 => true,
            else => past,
        };
        if (centres) {
            const c4 = centre2x4(a, b);
            if (c4 < 4 * need * need) try out.append(gpa, .{ .measured = @divFloor(@as(i64, @intCast(std.math.sqrt(@as(u64, @intCast(c4))))), 2), .limit = need });
        } else {
            const e = edge2(a, b);
            if (e < need * need) try out.append(gpa, .{ .measured = common.floorSqrt(e), .limit = need });
        }
    };
}

/// A 4 x 4 matrix as deck rows, `nm`.
fn rowsText(a: Allocator, m: [4][4]i64) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    try s.append(a, '[');
    for (m, 0..) |r, i| try s.print(a, "{s}[{d}nm, {d}nm, {d}nm, {d}nm]", .{ if (i == 0) "" else ", ", r[0], r[1], r[2], r[3] });
    try s.append(a, ']');
    return s.items;
}

/// A random table: symmetric on one layer.
fn randomTable(rng: *Rng, symmetric: bool, exact: bool) Table {
    var t: Table = .{ .first = undefined, .second = undefined, .measure = undefined, .exact = .{ 0, 0 } };
    for (0..4) |i| for (0..4) |j| {
        if (symmetric and j < i) {
            t.first[i][j] = t.first[j][i];
            t.second[i][j] = t.second[j][i];
        } else {
            t.first[i][j] = @intCast(40 + 10 * rng.below(16));
            t.second[i][j] = @intCast(40 + 10 * rng.below(16));
        }
    };
    for (0..2) |i| for (0..2) |j| {
        t.measure[i][j] = if (symmetric and j < i) t.measure[j][i] else @intCast(rng.below(3));
    };
    if (exact) for (&t.exact) |*e| {
        e.* = if (rng.below(2) == 0) 0 else @intCast(40 + 10 * rng.below(12));
    };
    return t;
}

/// The deck row stating `t`.
fn deckOf(a: Allocator, t: Table, prl: i64, axis: u8, layers: []const u8, no_stack: bool) ![]const u8 {
    var c2c: std.ArrayList(u8) = .empty;
    var c2e: std.ArrayList(u8) = .empty;
    for (0..2) |i| for (0..2) |j| {
        const list = switch (t.measure[i][j]) {
            0 => continue,
            1 => &c2c,
            else => &c2e,
        };
        try list.print(a, "{s}{d}, {d}", .{ if (list.items.len == 0) "" else ", ", i, j });
    };
    var s: std.ArrayList(u8) = .empty;
    try s.print(a, "rule t cut_class_space({s}; short: [100nm, 100nm], long: [100nm, 200nm], space: {s}, prl_space: {s}, prl: {d}nm", .{ layers, try rowsText(a, t.first), try rowsText(a, t.second), prl });
    if (c2c.items.len > 0) try s.print(a, ", center_to_center: [{s}]", .{c2c.items});
    if (c2e.items.len > 0) try s.print(a, ", center_and_edge: [{s}]", .{c2e.items});
    if (t.exact[0] != 0 or t.exact[1] != 0) {
        try s.appendSlice(a, ", exact_aligned: [");
        for (t.exact, 0..) |e, k| if (e == 0) try s.print(a, "{s}none", .{if (k == 0) "" else ", "}) else try s.print(a, "{s}{d}nm", .{ if (k == 0) "" else ", ", e });
        try s.append(a, ']');
        if (axis != 0) try s.print(a, ", exact_axis: {s}", .{if (axis == 1) "horizontal" else "vertical"});
    }
    if (no_stack) try s.appendSlice(a, ", no_stack: true");
    try s.appendSlice(a, ")\n");
    return s.items;
}

/// Runs row `t` of `text` over `layout`; its findings, sorted.
fn kernel(text: []const u8, layout: *const Layout, out: *std.ArrayList(Found)) !void {
    var r = try common.run(text, layout);
    defer r.deinit();
    const row = r.row("t");
    if (row.outcome != .ran) return error.TestUnexpectedResult;
    for (row.findings) |f| try out.append(gpa, .{ .measured = @intCast(f.measured.exact()), .limit = @intCast(f.limit.exact()) });
}

/// Both lists sorted, then equal; `seed` and `text` print on a mismatch.
fn same(seed: usize, text: []const u8, want: *std.ArrayList(Found), got: *std.ArrayList(Found)) !void {
    std.mem.sortUnstable(Found, want.items, {}, lessFound);
    std.mem.sortUnstable(Found, got.items, {}, lessFound);
    const equal = want.items.len == got.items.len and for (want.items, got.items) |w, g| {
        if (w.measured != g.measured or w.limit != g.limit) break false;
    } else true;
    if (equal) return;
    std.debug.print("case {d}:\n{s}\nreference {any}\nkernel {any}\n", .{ seed, text, want.items, got.items });
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "cut-class cells match a brute-force reference on one layer" {
    // Oracle: LEF 5.8 LEF58_SPACINGTABLE CUTCLASS (PRL second values,
    // CENTERTOCENTER, CENTERANDEDGE, EXACTALIGNEDSPACING) applied to every
    // pair of cuts from their coordinates (`reference`).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(0xd063_c311);
    for (0..60) |seed| {
        var cuts: std.ArrayList(Box) = .empty;
        defer cuts.deinit(gpa);
        try cutsInto(&rng, &cuts, 3 + rng.below(6), 50);
        const t = randomTable(&rng, true, true);
        const prl: i64 = @intCast(10 * rng.below(9));
        const axis: u8 = @intCast(rng.below(3));
        const text = try std.mem.concat(a, u8, &.{ "grid 1nm\nlayer v1 = gds(2, 0)\n", try deckOf(a, t, prl, axis, "v1", false) });
        var layout: Layout = .{};
        defer layout.deinit();
        try layout.rects("v1", cuts.items);
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        try reference(t, prl, axis, cuts.items, cuts.items, true, false, &want);
        try kernel(text, &layout, &got);
        try same(seed, text, &want, &got);
    }
}

test "LAYER cut-class tables match a brute-force reference" {
    // Oracle: LEF 5.8 LAYER secondLayerName [NOSTACK]: every pair of a
    // cut on the first layer and one on the second, rows the first's
    // classes, a covering (stacked) pair skipped unless NOSTACK
    // (`reference`).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(0xd063_1a7e);
    for (0..40) |seed| {
        var upper: std.ArrayList(Box) = .empty;
        defer upper.deinit(gpa);
        var lower: std.ArrayList(Box) = .empty;
        defer lower.deinit(gpa);
        try cutsInto(&rng, &upper, 2 + rng.below(4), 40);
        // Some lower cuts exactly under upper ones: stacked pairs.
        for (upper.items) |u| if (rng.below(3) == 0) try lower.append(gpa, u);
        try cutsInto(&rng, &lower, lower.items.len + 1 + rng.below(4), 40);
        const t = randomTable(&rng, false, false);
        const no_stack = rng.below(2) == 0;
        const prl: i64 = @intCast(10 * rng.below(9));
        const text = try std.mem.concat(a, u8, &.{ "grid 1nm\nlayer v1 = gds(2, 0)\nlayer v2 = gds(4, 0)\n", try deckOf(a, t, prl, 0, "v2, v1", no_stack) });
        var layout: Layout = .{};
        defer layout.deinit();
        try layout.rects("v2", upper.items);
        try layout.rects("v1", lower.items);
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        try reference(t, prl, 0, upper.items, lower.items, false, no_stack, &want);
        try kernel(text, &layout, &got);
        try same(seed, text, &want, &got);
    }
}

test "orthogonal spacing matches a brute-force reference" {
    // Oracle: LEF 5.8 SPACINGTABLE ORTHOGONAL as the kind reads it: every
    // pair apart along one axis by a gap under a row's WITHIN and sharing a
    // run spans a region; every third cut whose projection along meets the
    // region's (closed intervals) and whose gap across is under the largest
    // such row's SPACING is a finding, by triple loop.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(0xd063_0447);
    for (0..60) |seed| {
        var cuts: std.ArrayList(Box) = .empty;
        defer cuts.deinit(gpa);
        try cutsInto(&rng, &cuts, 3 + rng.below(6), 40);
        const two = rng.below(2) == 0;
        const within = [2]i64{ @intCast(100 + 10 * rng.below(10)), @intCast(40 + 10 * rng.below(6)) };
        const space = [2]i64{ @intCast(50 + 10 * rng.below(8)), @intCast(130 + 10 * rng.below(5)) };
        const text = if (two)
            try std.fmt.allocPrint(a, "grid 1nm\nlayer v1 = gds(2, 0)\nrule t orthogonal_space(v1; within: [{d}nm, {d}nm], space: [{d}nm, {d}nm])\n", .{ within[0], within[1], space[0], space[1] })
        else
            try std.fmt.allocPrint(a, "grid 1nm\nlayer v1 = gds(2, 0)\nrule t orthogonal_space(v1; within: [{d}nm], space: [{d}nm])\n", .{ within[0], space[0] });
        var layout: Layout = .{};
        defer layout.deinit();
        try layout.rects("v1", cuts.items);
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        const c = cuts.items;
        for (c, 0..) |p, i| for (c[i + 1 ..]) |q| {
            const ov = [2]i64{ @min(p[2], q[2]) - @max(p[0], q[0]), @min(p[3], q[3]) - @max(p[1], q[1]) };
            // `ax` the axis they are apart along.
            const ax: usize = if (ov[0] < 0 and ov[1] > 0) 0 else if (ov[1] < 0 and ov[0] > 0) 1 else continue;
            const g = -ov[ax];
            var need: i64 = 0;
            for (0..if (two) 2 else 1) |k| if (g < within[k]) {
                need = @max(need, space[k]);
            };
            if (need == 0) continue;
            const lo = [2]i64{ @max(p[0], q[0]), @max(p[1], q[1]) };
            const hi = [2]i64{ @min(p[2], q[2]), @min(p[3], q[3]) };
            // Region: along `ax` from hi to lo (the gap), across lo to hi.
            const across = 1 - ax;
            for (c) |r| {
                if (std.meta.eql(r, p) or std.meta.eql(r, q)) continue;
                if (r[ax + 2] < hi[ax] or r[ax] > lo[ax]) continue;
                const d = @max(0, @max(r[across] - hi[across], lo[across] - r[across + 2]));
                if (d < need) try want.append(gpa, .{ .measured = d, .limit = need });
            }
        };
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        try kernel(text, &layout, &got);
        try same(seed, text, &want, &got);
    }
}

test "the EXTENSION keep-out zone matches a brute-force reference" {
    // Oracle: LEF58_KEEPOUTZONE CUTCLASS c [TO c2] EXTENSION side forward:
    // round each cut of class c one zone, lengthened by forward along its
    // long side and widened by side across; every other cut (of c2 when
    // given) overlapping it with a positive area is a finding of that
    // area, by double loop.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(0xd126_e47e);
    for (0..60) |seed| {
        var cuts: std.ArrayList(Box) = .empty;
        defer cuts.deinit(gpa);
        try cutsInto(&rng, &cuts, 3 + rng.below(6), 40);
        const side: i64 = @intCast(10 * rng.below(12));
        const fwd: i64 = @intCast(10 * rng.below(12));
        const to_square = rng.below(2) == 0;
        const text = try std.fmt.allocPrint(a, "grid 1nm\nlayer v1 = gds(2, 0)\nrule t keep_out_zone(v1; class: 100nm x 200nm, to: {s}, side: {d}nm, forward: {d}nm)\n", .{ if (to_square) "100nm x 100nm" else "none", side, fwd });
        var layout: Layout = .{};
        defer layout.deinit();
        try layout.rects("v1", cuts.items);
        var want: std.ArrayList(Found) = .empty;
        defer want.deinit(gpa);
        for (cuts.items, 0..) |p, i| {
            if (classOf(p) != 1) continue;
            const wide = p[2] - p[0] > p[3] - p[1];
            const gx = if (wide) fwd else side;
            const gy = if (wide) side else fwd;
            const z = [4]i64{ p[0] - gx, p[1] - gy, p[2] + gx, p[3] + gy };
            for (cuts.items, 0..) |q, j| {
                if (j == i) continue;
                if (to_square and classOf(q) != 0) continue;
                const w = @min(z[2], q[2]) - @max(z[0], q[0]);
                const h = @min(z[3], q[3]) - @max(z[1], q[1]);
                if (w > 0 and h > 0) try want.append(gpa, .{ .measured = w * h, .limit = 0 });
            }
        }
        var got: std.ArrayList(Found) = .empty;
        defer got.deinit(gpa);
        try kernel(text, &layout, &got);
        try same(seed, text, &want, &got);
    }
}
