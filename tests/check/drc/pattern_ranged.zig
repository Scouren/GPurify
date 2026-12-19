//! `pattern_match` with ranged rectangles and several layers (report
//! D49): a placed pattern found once in each orientation, with that
//! orientation reported; a ranged edge matching across its range and not
//! one unit past it; the match count kept when the layout and the pattern
//! turn together. New in GPurify: the Rust original matches one layer
//! exactly.
//!
//! Contents:
//! - tests: eight orientations, ranged edge, metamorphic symmetry

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Bbox = geom.Bbox;
const StrId = geom.StrId;
const Pattern = check.drc.pattern.Pattern;
const LayoutBuilder = testgen.shapes.LayoutBuilder;

/// The property name the rules under test report the orientation as.
const orientation_name: StrId = @fromBackingInt(7);

/// A two-layer pattern with no symmetry in a 600 x 400 window: on layer 0
/// an L of a 300 x 100 bar and a 100 x 150 arm, on layer 1 a 100 x 100
/// square beside the arm; every edge exact.
const two_layer = struct {
    const inner = [3]Bbox{ bx(100, 100, 400, 200), bx(100, 200, 200, 350), bx(300, 250, 400, 350) };
    const on = [3]u8{ 0, 0, 1 };
    const p: Pattern = .{ .window = .{ 600, 400 }, .inner = &inner, .outer = &inner, .on = &on, .ignore = &.{}, .layers = 2 };
};

/// One finding: its marker, the orientation it carries, its measured area.
const Match = struct { at: [2]i64, orientation: u32, area: i128 };

// ---- private ----

fn bx(xlo: i64, ylo: i64, xhi: i64, yhi: i64) Bbox {
    return .{ .xlo = xlo, .ylo = ylo, .xhi = xhi, .yhi = yhi };
}

/// The test's own table of the eight orientations, as matrices.
fn image(o: u3, p: [2]i64) [2]i64 {
    const x = p[0];
    const y = p[1];
    return switch (o) {
        0 => .{ x, y },
        1 => .{ -y, x },
        2 => .{ -x, -y },
        3 => .{ y, -x },
        4 => .{ -x, y },
        5 => .{ -y, -x },
        6 => .{ x, -y },
        7 => .{ y, x },
    };
}

fn placedBox(o: u3, b: Bbox, shift: [2]i64) Bbox {
    const p = image(o, .{ b.xlo, b.ylo });
    const q = image(o, .{ b.xhi, b.yhi });
    return bx(@min(p[0], q[0]) + shift[0], @min(p[1], q[1]) + shift[1], @max(p[0], q[0]) + shift[0], @max(p[1], q[1]) + shift[1]);
}

fn place(lb: *LayoutBuilder, p: Pattern, o: u3, shift: [2]i64) !void {
    for (p.inner, p.on) |b, l| {
        const q = placedBox(o, b, shift);
        _ = try lb.rect(gpa, l, q.xlo, q.ylo, q.xhi, q.yhi);
    }
}

/// The metamorphic layout under orientation `s`: copies at three spots,
/// a near miss, and a clutter bar.
fn layoutWithCopies(lb: *LayoutBuilder, s: u3) !void {
    const copies = [3]struct { u3, [2]i64 }{ .{ 0, .{ 0, 0 } }, .{ 3, .{ 5_000, 0 } }, .{ 6, .{ 0, 5_000 } } };
    for (copies) |cp| {
        for (two_layer.inner, two_layer.on) |b, l| {
            const q = placedBox(s, placedBox(cp[0], b, cp[1]), .{ 0, 0 });
            _ = try lb.rect(gpa, l, q.xlo, q.ylo, q.xhi, q.yhi);
        }
    }
    const miss = [3]Bbox{ bx(100, 100, 400, 200), bx(100, 200, 200, 350), bx(300, 250, 400, 349) };
    for (miss, two_layer.on) |b, l| {
        const q = placedBox(s, placedBox(0, b, .{ 9_000, 9_000 }), .{ 0, 0 });
        _ = try lb.rect(gpa, l, q.xlo, q.ylo, q.xhi, q.yhi);
    }
    const clutter = placedBox(s, bx(-4_000, -4_000, -1_000, -3_900), .{ 0, 0 });
    _ = try lb.rect(gpa, 0, clutter.xlo, clutter.ylo, clutter.xhi, clutter.yhi);
}

/// Runs `p` on layers 0 (and 1 when it has two) over `store`; its
/// findings into `out`, their count returned.
fn matchesOf(store: *const geom.GeometryStore, p: Pattern, out: []Match) !usize {
    var rs: check.drc.RuleSet = .{};
    defer rs.deinit(gpa);
    try rs.pattern_window.append(gpa, p.window);
    _ = try rs.pattern_shapes.push(gpa, p.inner);
    _ = try rs.pattern_outer.push(gpa, p.outer);
    _ = try rs.pattern_on.push(gpa, p.on);
    const index = try rs.pattern_ignore.push(gpa, p.ignore);
    const others: [3]?geom.LayerId = if (p.layers == 2) .{ common.b, null, null } else @splat(null);
    try rs.push(gpa, common.rule_id, .{ .pattern_match = .{ .layer = common.a, .others = others, .pattern = index, .orientation = orientation_name } }, .@"error");
    var sink: common.Sink = .{};
    defer sink.deinit();
    try check.drc.run(gpa, .cpu, null, &rs, store, null, &sink.out, &sink.runs);
    try testing.expect(sink.runs.items[0].outcome == .ran);
    const n: usize = sink.out.len();
    if (n > out.len) return error.TooManyMatches;
    for (out[0..n], 0..) |*m, k| {
        const v = sink.out.get(@intCast(k));
        m.* = .{ .at = .{ v.at.x, v.at.y }, .orientation = std.math.maxInt(u32), .area = v.measured.exact() };
    }
    try testing.expectEqual(n, sink.out.prop_row.items.len);
    for (sink.out.prop_row.items, sink.out.props.items) |row, prop| {
        try testing.expectEqual(orientation_name, prop.name);
        out[row].orientation = @intCast(prop.value.exact());
    }
    return n;
}

// ---- tests ----

test "a two-layer pattern placed in each orientation is found once there, naming it" {
    // Oracle: construct-from-answer. The test places the pattern's boxes
    // under its own table of the eight orientations (`image`, the
    // numbering the module documents: identity, quarter turns
    // counter-clockwise, then the y-axis mirror followed by them) at a far
    // offset; the one finding sits at the centre of the placed window and
    // carries that orientation. The pattern has no symmetry, so no other
    // orientation matches there.
    for (0..8) |o| {
        var lb = LayoutBuilder.init(2);
        const shift = [2]i64{ 50_000, -70_000 };
        try place(&lb, two_layer.p, @intCast(o), shift);
        var built = try common.finish(&lb);
        defer built.deinit();
        var found: [4]Match = undefined;
        const n = try matchesOf(&built.store, two_layer.p, &found);
        try testing.expectEqual(@as(usize, 1), n);
        const w = placedBox(@intCast(o), bx(0, 0, 600, 400), shift);
        try testing.expectEqual([2]i64{ @divExact(w.xlo + w.xhi, 2), @divExact(w.ylo + w.yhi, 2) }, found[0].at);
        try testing.expectEqual(@as(u32, @intCast(o)), found[0].orientation);
    }
}

test "a ranged edge matches across its range and not one unit past either end" {
    // Oracle: hand-worked. A bar whose right edge may sit anywhere from 300
    // to 400 (inner [100, 300] x [100, 300], outer to x = 400) and an exact
    // 50 x 50 square at x = 450 that breaks every symmetry: a drawn bar
    // ending at 300, 350 or 400 matches once at the window centre (300,
    // 200), measuring the inner area 200 * 200 + 50 * 50; ending at 299 it
    // leaves the inner box uncovered, at 401 it leaves the outer one.
    const inner = [2]Bbox{ bx(100, 100, 300, 300), bx(450, 100, 500, 150) };
    const outer = [2]Bbox{ bx(100, 100, 400, 300), bx(450, 100, 500, 150) };
    const p: Pattern = .{ .window = .{ 600, 400 }, .inner = &inner, .outer = &outer, .on = &.{ 0, 0 }, .ignore = &.{}, .layers = 1 };
    for ([_]i64{ 299, 300, 350, 400, 401 }) |right| {
        var lb = LayoutBuilder.init(2);
        _ = try lb.rect(gpa, 0, 100, 100, right, 300);
        _ = try lb.rect(gpa, 0, 450, 100, 500, 150);
        var built = try common.finish(&lb);
        defer built.deinit();
        var found: [4]Match = undefined;
        const n = try matchesOf(&built.store, p, &found);
        const want: usize = if (right >= 300 and right <= 400) 1 else 0;
        try testing.expectEqual(want, n);
        if (n == 1) {
            try testing.expectEqual([2]i64{ 300, 200 }, found[0].at);
            try testing.expectEqual(@as(i128, 200 * 200 + 50 * 50), found[0].area);
            try testing.expectEqual(@as(u32, 0), found[0].orientation);
        }
    }
}

test "turning the layout and the pattern together keeps the match count" {
    // Oracle: metamorphic. Three copies of the two-layer pattern in
    // orientations 0, 3 and 6, a near miss (its layer-1 square one unit
    // short) and clutter far away: three matches. Under each of the eight
    // symmetries applied to the layout and to the pattern (moved back into
    // its window), the count stays three.
    var base = LayoutBuilder.init(2);
    try layoutWithCopies(&base, 0);
    var built = try common.finish(&base);
    defer built.deinit();
    var found: [8]Match = undefined;
    try testing.expectEqual(@as(usize, 3), try matchesOf(&built.store, two_layer.p, &found));
    for (1..8) |s| {
        var lb = LayoutBuilder.init(2);
        try layoutWithCopies(&lb, @intCast(s));
        var turned = try common.finish(&lb);
        defer turned.deinit();
        var inner: [3]Bbox = undefined;
        const w = placedBox(@intCast(s), bx(0, 0, 600, 400), .{ 0, 0 });
        for (&inner, two_layer.inner) |*q, b| q.* = placedBox(@intCast(s), b, .{ -w.xlo, -w.ylo });
        var p = two_layer.p;
        p.window = .{ w.xhi - w.xlo, w.yhi - w.ylo };
        p.inner = &inner;
        p.outer = &inner;
        try testing.expectEqual(@as(usize, 3), try matchesOf(&turned.store, p, &found));
    }
}
