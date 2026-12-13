//! `enclosure(inner, outer; any: [a x b, ...])` (DRC-043, D24): LEF's
//! several `ENCLOSURE overhang1 overhang2` rows of one wire band, of which
//! a via "only needs to meet one". A row `a x b` holds when the cut's
//! margins on one pair of opposite sides reach `a` and on the other pair
//! `b`, either way round. Held to LEF/DEF 5.8 Example 1-4's two
//! minimum-width rows, and to a bitmap reference: a host drawn as cells of
//! a 20 nm grid around a rectangular cut, each side's margin counted cell
//! by cell outward until a cell of the cut's span leaves the host, each
//! row tried both ways round. It shares no code with the kernel, which
//! reads the host polygon's edges.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Finding = common.Finding;
const Rng = testgen.Rng;

const head = "grid 1nm\nlayer v = gds(1, 0)\nlayer m = gds(2, 0)\n";
/// LEF/DEF 5.8 Example 1-4's minimum-width rows, `ENCLOSURE 0.0 0.05` and
/// `ENCLOSURE 0.01 0.04`, below the `WIDTH 0.3` row.
const example =
    \\rule a enclosure(v, m; any: [0nm x 50nm, 10nm x 40nm], below: 300nm)
    \\
;

/// The bitmap's cell side and its side in cells.
const cell = 20;
const side = 8;

/// Cells of a `side` by `side` bitmap, row-major, `true` drawn.
const Bitmap = [side * side]bool;

/// A finding: the margin judged and the overhang it needed.
const Found = struct { measured: i64, limit: i64 };

// ---- private ----

/// A 100 nm cut on a 200 nm wire whose end is `x` left of it and whose
/// bottom edge is `y` below it (`y` at most 50, so the top margin is the
/// larger); the wire runs 2 µm to the right.
fn onWire(x: i64, y: i64) !common.Layout {
    var l: common.Layout = .{};
    errdefer l.deinit();
    try l.rect("v", 0, 0, 100, 100);
    try l.rect("m", -x, -y, 2000, 200 - y);
    return l;
}

fn checkAll(name: []const u8, layout: *const common.Layout, findings: []const Finding) !void {
    try common.checkEverywhere(name, head ++ example, layout, &.{.{ .id = "a", .findings = findings }});
}

fn at(b: *const Bitmap, x: i64, y: i64) bool {
    if (x < 0 or y < 0 or x >= side or y >= side) return false;
    return b[@intCast(y * side + x)];
}

/// Draws cells until no two drawn cells touch only at a corner (a merge
/// reads the shared point either way): each such window gets its first
/// empty cell drawn. A window on the border has a cell outside, never
/// drawn, so each one found lies inside.
fn fillCorners(b: *Bitmap) void {
    var filled: u32 = 0;
    scan: while (filled <= side * side) : (filled += 1) {
        for (1..side) |yu| for (1..side) |xu| {
            const x: i64 = @intCast(xu);
            const y: i64 = @intCast(yu);
            const p = at(b, x - 1, y - 1);
            const q = at(b, x, y - 1);
            const r = at(b, x - 1, y);
            const s = at(b, x, y);
            if ((p and s and !q and !r) or (q and r and !p and !s)) {
                const fill: i64 = if (!p) (y - 1) * side + x - 1 else (y - 1) * side + x;
                b[@intCast(fill)] = true;
                continue :scan;
            }
        };
        return;
    }
    unreachable; // each pass draws a cell, and there are side * side
}

/// Cells outward from the cut's side, in direction `(dx, dy)`, before a
/// cell of the cut's span is not drawn; `span` the cut's cells `[x0, y0,
/// x1, y1)`.
fn margin(b: *const Bitmap, span: [4]i64, dx: i64, dy: i64) i64 {
    var d: i64 = 0;
    while (d < side) : (d += 1) {
        const all = if (dx != 0) blk: {
            const x = if (dx < 0) span[0] - 1 - d else span[2] + d;
            var y = span[1];
            while (y < span[3]) : (y += 1) if (!at(b, x, y)) break :blk false;
            break :blk true;
        } else blk: {
            const y = if (dy < 0) span[1] - 1 - d else span[3] + d;
            var x = span[0];
            while (x < span[2]) : (x += 1) if (!at(b, x, y)) break :blk false;
            break :blk true;
        };
        if (!all) return d;
    }
    return d;
}

/// The reference verdict on margins `x` (left and right, the lesser) and
/// `y` (bottom and top): null when a row holds either way round, else the
/// row needing the least more overhang (the first on a tie) and its unmet
/// side: the lesser margin against the row's lesser overhang when that is
/// short, else the greater margin against its greater overhang.
fn judge(rows: []const [2]i64, x: i64, y: i64) ?Found {
    var best: ?struct { need: i64, f: Found } = null;
    for (rows) |row| {
        const a = @min(row[0], row[1]);
        const b = @max(row[0], row[1]);
        if ((x >= a and y >= b) or (x >= b and y >= a)) return null;
        const lo = @min(x, y);
        const hi = @max(x, y);
        const need = @max(a - lo, b - hi);
        const f: Found = if (lo < a) .{ .measured = lo, .limit = a } else .{ .measured = hi, .limit = b };
        if (best == null or need < best.?.need) best = .{ .need = need, .f = f };
    }
    return best.?.f;
}

// ---- tests ----

test "LEF Example 1-4: a via meets one of the two minimum-width rows" {
    // Oracle: LEF/DEF 5.8 Example 1-4, `ENCLOSURE 0.0 0.05` and `ENCLOSURE
    // 0.01 0.04` on wires narrower than 0.3: "the via only needs to meet
    // one of the rules". Margins by construction: 0 and 50, and 10 and 40,
    // either way round, pass; 5 and 45 meets neither (each row 5 short; the
    // first reports its 45 against 50); 0 and 45 is 5 short of the first
    // and 10 of the second, so 45 against 50; 9 and 45 is 5 short of the
    // first and 1 of the second, so 9 against 10.
    for ([_]struct { i64, i64, ?[2]i64 }{
        .{ 0, 50, null },       .{ 10, 40, null },       .{ 40, 10, null },
        .{ 50, 0, null },       .{ 5, 45, .{ 45, 50 } }, .{ 0, 45, .{ 45, 50 } },
        .{ 9, 45, .{ 9, 10 } },
    }) |case| {
        var l = try onWire(case[0], case[1]);
        defer l.deinit();
        const name = try std.fmt.allocPrint(gpa, "x{d}/y{d}", .{ case[0], case[1] });
        defer gpa.free(name);
        if (case[2]) |want| {
            try checkAll(name, &l, &.{Finding.length(want[0]).limitOf(.length(want[1]))});
        } else try checkAll(name, &l, &.{});
    }
}

test "the rows hold only the band's wires, and an unhosted cut reads 0" {
    // Oracle: LEF's band (Example 1-4's minimum-width rows are below 0.3):
    // a cut 0 from the end of a 300 nm wire is the WIDTH row's, not these;
    // an unhosted cut has 0 on every side, 10 short of the second row and
    // 50 of the first, so it reads 0 against 10.
    var wide: common.Layout = .{};
    defer wide.deinit();
    try wide.rect("v", 0, 0, 100, 100);
    try wide.rect("m", 0, -100, 2000, 200);
    try checkAll("wide", &wide, &.{});
    var alone: common.Layout = .{};
    defer alone.deinit();
    try alone.rect("v", 0, 0, 100, 100);
    try alone.rect("m", 500, 500, 900, 900);
    try checkAll("unhosted", &alone, &.{Finding.length(0).limitOf(.length(10))});
}

test "random hosts: the rule's verdict is the bitmap reference's" {
    // Oracle: bitmap reference (header), one cut a layout, its finding's
    // margin and overhang compared, and the rows drawn at random.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var rng: Rng = .init(0xd043_a2e1);
    var failed: u32 = 0;
    var passed: u32 = 0;
    for (0..300) |trial| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var bits: Bitmap = undefined;
        for (&bits) |*b| b.* = rng.below(4) != 0;
        // The cut: 1 or 2 cells a side, somewhere in the middle, drawn
        // (one in eight not, though filling corners may draw some of it).
        const w: i64 = @intCast(1 + rng.below(2));
        const h: i64 = @intCast(1 + rng.below(2));
        const x0: i64 = @intCast(2 + rng.below(3));
        const y0: i64 = @intCast(2 + rng.below(3));
        const unhosted = rng.below(8) == 0;
        var y = y0;
        while (y < y0 + h) : (y += 1) {
            var x = x0;
            while (x < x0 + w) : (x += 1) bits[@intCast(y * side + x)] = !unhosted;
        }
        fillCorners(&bits);
        var rows: [3][2]i64 = undefined;
        const n = 1 + rng.below(3);
        for (rows[0..n]) |*r| r.* = .{ @as(i64, @intCast(rng.below(6))) * 10, @as(i64, @intCast(1 + rng.below(8))) * 10 };
        var hosted = true;
        y = y0;
        while (y < y0 + h) : (y += 1) {
            var x = x0;
            while (x < x0 + w) : (x += 1) hosted = hosted and at(&bits, x, y);
        }
        const span = [4]i64{ x0, y0, x0 + w, y0 + h };
        const mx = if (hosted) cell * @min(margin(&bits, span, -1, 0), margin(&bits, span, 1, 0)) else 0;
        const my = if (hosted) cell * @min(margin(&bits, span, 0, -1), margin(&bits, span, 0, 1)) else 0;
        const want = judge(rows[0..n], mx, my);
        var layout: common.Layout = .{};
        defer layout.deinit();
        for (bits, 0..) |b, k| if (b) {
            const cx: i64 = @intCast(k % side);
            const cy: i64 = @intCast(k / side);
            try layout.rect("m", cx * cell, cy * cell, (cx + 1) * cell, (cy + 1) * cell);
        };
        try layout.rect("v", x0 * cell, y0 * cell, (x0 + w) * cell, (y0 + h) * cell);
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "{s}rule a enclosure(v, m; any: [", .{head});
        for (rows[0..n], 0..) |r, k| try text.print(a, "{s}{d}nm x {d}nm", .{ if (k > 0) ", " else "", r[0], r[1] });
        try text.appendSlice(a, "])\n");
        var r = try common.run(text.items, &layout);
        defer r.deinit();
        const row = r.row("a");
        try testing.expectEqual(.ran, row.outcome);
        const got: ?Found = if (row.findings.len == 0) null else .{ .measured = @intCast(row.findings[0].measured.exact()), .limit = @intCast(row.findings[0].limit.exact()) };
        testing.expectEqual(want, got) catch |err| {
            std.debug.print("trial {d}: {s}margins {d} {d}\n", .{ trial, text.items, mx, my });
            return err;
        };
        try testing.expect(row.findings.len <= 1);
        if (want == null) passed += 1 else failed += 1;
    }
    // Both verdicts are common, not luck.
    try testing.expect(passed > 60 and failed > 60);
}
