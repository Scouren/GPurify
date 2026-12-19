//! LELE decomposition conflicts (`lele_conflict`, D43, DRC-100): each
//! component no two masks split, reported as an odd cycle edge by edge,
//! the widest edge carrying the fix. Held to a hand-worked triangle under
//! every mirror and a far translation, and to a brute-force 2^n
//! two-colouring of random layouts.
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

/// A [0, 20] x [0, 200], B [80, 100] x [0, 190], C [0, 100] x [260, 280]:
/// A to B 60, A to C 60, B to C 70, all under 80; D and E 50 apart, a
/// pair two masks split; F alone.
const wires = [_][4]i64{
    .{ 0, 0, 20, 200 }, // A
    .{ 80, 0, 100, 190 }, // B
    .{ 0, 260, 100, 280 }, // C
    .{ 400, 0, 420, 200 }, // D
    .{ 470, 0, 490, 200 }, // E
    .{ 800, 0, 820, 20 }, // F
};

const deck =
    \\grid 1nm
    \\layer m1 = gds(30, 0)
    \\rule lc lele_conflict(m1) >= 80nm
    \\
;

/// The reference's frame: wire corners lie in `0 ..= span`.
const span = 80;

// ---- private ----

/// Random wires in the frame, no two touching (so none merge), at most `n`.
fn randomWires(rng: *Rng, n: usize, out: *std.ArrayList([4]i64)) !void {
    out.clearRetainingCapacity();
    for (0..4 * n) |_| {
        if (out.items.len == n) break;
        const w = rng.range(2, 20);
        const h = rng.range(2, 20);
        const x = rng.range(0, span - w);
        const y = rng.range(0, span - h);
        const c: [4]i64 = .{ x, y, x + w, y + h };
        const clear = for (out.items) |o| {
            if (c[0] <= o[2] and o[0] <= c[2] and c[1] <= o[3] and o[1] <= c[3]) break false;
        } else true;
        if (clear) try out.append(gpa, c);
    }
}

/// The squared gap between two disjoint boxes, by the box formula.
fn gap2(p: [4]i64, q: [4]i64) i64 {
    const dx = @max(0, @max(p[0] - q[2], q[0] - p[2]));
    const dy = @max(0, @max(p[1] - q[3], q[1] - p[3]));
    return dx * dx + dy * dy;
}

fn rootOf(parent: []u32, x0: u32) u32 {
    var x = x0;
    // Bounded: each step moves to a strictly older root.
    while (parent[x] != x) x = parent[x];
    return x;
}

/// Whether some split of `members` over two masks keeps every joined pair
/// apart: all `2^members.len` tried.
fn twoColourable(members: []const u32, joined: []const [2]u32) bool {
    std.debug.assert(members.len <= 16);
    for (0..@as(u32, 1) << @intCast(members.len)) |bits| {
        const ok = for (joined) |e| {
            const ia = std.mem.indexOfScalar(u32, members, e[0]) orelse continue;
            const ib = std.mem.indexOfScalar(u32, members, e[1]) orelse continue;
            if ((bits >> @intCast(ia)) & 1 == (bits >> @intCast(ib)) & 1) break false;
        } else true;
        if (ok) return true;
    }
    return false;
}

// ---- tests ----

test "a triangle of wires is one odd cycle, edge by edge, under every mirror" {
    // Oracle: hand-worked. A, B and C are pairwise under 80 apart, so no
    // two masks split them: three findings, 60 at A-B's gap (50, 95), 60
    // at A-C's (10, 230) and 70 at B-C's (90, 225). D-E splits; F is
    // alone.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l = try common.layoutOf("m1", &wires);
    defer l.deinit();
    try common.checkAxes("triangle", deck, &l, try common.byRule(a, &.{"lc"}, &.{
        .{ "lc", Finding.length(60).atPoint(50, 95) },
        .{ "lc", Finding.length(60).atPoint(10, 230) },
        .{ "lc", Finding.length(70).atPoint(90, 225) },
    }));
}

test "the widest edge of the cycle carries the fix that brings it to the same-mask space" {
    // Oracle: hand-worked. B-C, 70 apart, is the widest edge: widened by
    // 10 it reaches 80 and the cycle breaks; the other two carry none.
    var l = try common.layoutOf("m1", &wires);
    defer l.deinit();
    var r = try common.run(deck, &l);
    defer r.deinit();
    const row = r.row("lc");
    try testing.expect(row.outcome == .ran);
    try testing.expectEqual(@as(u64, 6), row.examined);
    try testing.expectEqual(@as(usize, 3), row.findings.len);
    var fixes: u32 = 0;
    for (row.findings) |f| if (f.fix) |fix| {
        fixes += 1;
        try testing.expectEqual(@as(i128, 70), f.measured.raw);
        try testing.expectEqual(@as(i128, 10), fix.raw);
    };
    try testing.expectEqual(@as(u32, 1), fixes);
}

test "an empty layer is skipped" {
    // Oracle: the kind's contract: no shapes, nothing examined.
    var l: Layout = .{};
    defer l.deinit();
    try l.rect("other", 0, 0, 1, 1);
    var r = try common.run("grid 1nm\nlayer m1 = gds(30, 0)\nlayer other = gds(31, 0)\nrule lc lele_conflict(m1) >= 80nm\n", &l);
    defer r.deinit();
    try testing.expect(r.row("lc").outcome == .skipped);
}

test "one fix per component no two-colouring splits, on random wires" {
    // Oracle: a brute-force reference: the conflict graph by the box gap
    // formula, components by union-find, all 2^n splits of each tried
    // (n <= 12). The kind must carry exactly one fix per component the
    // reference cannot split, and every finding must measure a gap under
    // the limit between two wires of such a component.
    var rng = Rng.init(0x2043);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var boxes: std.ArrayList([4]i64) = .empty;
    defer boxes.deinit(gpa);
    var joined: std.ArrayList([2]u32) = .empty;
    defer joined.deinit(gpa);
    var members: std.ArrayList(u32) = .empty;
    defer members.deinit(gpa);
    var conflicted: u32 = 0;
    for (0..100) |case| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        try randomWires(&rng, @intCast(rng.range(3, 13)), &boxes);
        const limit = rng.range(5, 40);
        const n: u32 = @intCast(boxes.items.len);
        joined.clearRetainingCapacity();
        var parent: [16]u32 = undefined;
        for (parent[0..n], 0..) |*p, i| p.* = @intCast(i);
        for (0..n) |i| for (i + 1..n) |j| {
            if (gap2(boxes.items[i], boxes.items[j]) >= limit * limit) continue;
            try joined.append(gpa, .{ @intCast(i), @intCast(j) });
            const ri = rootOf(&parent, @intCast(i));
            const rj = rootOf(&parent, @intCast(j));
            parent[@max(ri, rj)] = @min(ri, rj);
        };
        var bad: [16]bool = @splat(false);
        var want_fixes: u32 = 0;
        for (0..n) |root| if (rootOf(&parent, @intCast(root)) == root) {
            members.clearRetainingCapacity();
            for (0..n) |x| if (rootOf(&parent, @intCast(x)) == root) try members.append(gpa, @intCast(x));
            bad[root] = !twoColourable(members.items, joined.items);
            want_fixes += @intFromBool(bad[root]);
        };
        // Every gap a finding may measure: those within a bad component.
        var gaps: std.ArrayList(i64) = .empty;
        for (joined.items) |e| if (bad[rootOf(&parent, e[0])]) try gaps.append(a, common.floorSqrt(gap2(boxes.items[e[0]], boxes.items[e[1]])));
        var l = try common.layoutOf("m1", boxes.items);
        defer l.deinit();
        const text = try std.fmt.allocPrint(a, "grid 1nm\nlayer m1 = gds(30, 0)\nrule lc lele_conflict(m1) >= {d}nm\n", .{limit});
        var r = try common.run(text, &l);
        defer r.deinit();
        const row = r.row("lc");
        try testing.expect(row.outcome == .ran);
        var fixes: u32 = 0;
        for (row.findings) |f| {
            fixes += @intFromBool(f.fix != null);
            try testing.expect(f.measured.raw < limit);
            try testing.expect(std.mem.indexOfScalar(i64, gaps.items, @intCast(f.measured.raw)) != null);
        }
        testing.expectEqual(want_fixes, fixes) catch |e| {
            std.debug.print("case {d}: limit {d}, wires {any}\n", .{ case, limit, boxes.items });
            return e;
        };
        conflicted += want_fixes;
    }
    try testing.expect(conflicted > 20);
}
