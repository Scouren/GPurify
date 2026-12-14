//! `defect_area` (report D47): the critical area for shorts between nets
//! and for opens, at one defect size and averaged over `1/x³`, against a
//! seeded Monte Carlo that throws square defects and asks a predicate of
//! its own; and the rule run over a store, as an area and as a
//! probability of failure. New in GPurify: no Rust original.
//!
//! Contents:
//! - tests: shorts and opens at fixed sizes, the mean over `1/x³`, the rule's limits

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const Bbox = geom.Bbox;
const Rng = testgen.Rng;
const defect = check.drc.area.defect;
const Figures = defect.Figures;

/// Four rectangles on three nets, no two touching, at gaps that are not
/// a closed form's: a bar and a post on net 1, a bar on net 2, a stub on
/// net 3.
const short_rects = [4]Bbox{ bx(0, 0, 700, 100), bx(950, 0, 1050, 500), bx(200, 260, 900, 340), bx(300, -300, 400, -120) };
const short_nets = [4]u32{ 1, 1, 2, 3 };

/// Three straight wires, two across and one up, of different widths.
const open_rects = [3]Bbox{ bx(0, 0, 1000, 100), bx(0, 250, 600, 330), bx(800, 200, 860, 900) };
const open_nets = [3]u32{ 0, 1, 2 };

/// A thrown estimate and its standard error.
const Estimate = struct { area: f64, se: f64 };

// ---- private ----

/// Defects thrown in fixed order from `seed`: sides from `K/x³` on `[x0,
/// xM]` (one side when equal), centres uniform over the rectangles' box
/// grown by `xM / 2`; the area of that box times the failing fraction.
fn thrown(seed: u64, x0: i64, xm: i64, rects: []const Bbox, nets: []const u32, fails: *const fn (f64, f64, f64, []const Bbox, []const u32) bool) Estimate {
    const n = 400_000;
    var box = rects[0];
    for (rects[1..]) |r| box = box.merge(r);
    const h_max: f64 = @as(f64, @floatFromInt(xm)) / 2;
    const lo = [2]f64{ @as(f64, @floatFromInt(box.xlo)) - h_max, @as(f64, @floatFromInt(box.ylo)) - h_max };
    const span = [2]f64{ @as(f64, @floatFromInt(box.xhi - box.xlo)) + 2 * h_max, @as(f64, @floatFromInt(box.yhi - box.ylo)) + 2 * h_max };
    const a0 = 1 / std.math.pow(f64, @floatFromInt(x0), 2);
    const am = 1 / std.math.pow(f64, @floatFromInt(xm), 2);
    var rng = Rng.init(seed);
    var hits: u64 = 0;
    for (0..n) |_| {
        const u = rng.unit();
        const side = if (x0 == xm) @as(f64, @floatFromInt(x0)) else 1 / @sqrt(a0 - u * (a0 - am));
        const cx = lo[0] + rng.unit() * span[0];
        const cy = lo[1] + rng.unit() * span[1];
        hits += @intFromBool(fails(cx, cy, side / 2, rects, nets));
    }
    const p = @as(f64, @floatFromInt(hits)) / n;
    const whole = span[0] * span[1];
    return .{ .area = whole * p, .se = whole * @sqrt(p * (1 - p) / n) };
}

fn overlaps(cx: f64, cy: f64, h: f64, r: Bbox) bool {
    return cx - h < @as(f64, @floatFromInt(r.xhi)) and cx + h > @as(f64, @floatFromInt(r.xlo)) and
        cy - h < @as(f64, @floatFromInt(r.yhi)) and cy + h > @as(f64, @floatFromInt(r.ylo));
}

/// The square overlaps rectangles of two different nets.
fn shorts(cx: f64, cy: f64, h: f64, rects: []const Bbox, nets: []const u32) bool {
    var first: ?u32 = null;
    for (rects, nets) |r, net| {
        if (!overlaps(cx, cy, h, r)) continue;
        if (first) |f| {
            if (f != net) return true;
        } else first = net;
    }
    return false;
}

/// The square cuts a straight wire: spans its width and leaves some of
/// it at both ends.
fn opens(cx: f64, cy: f64, h: f64, rects: []const Bbox, nets: []const u32) bool {
    _ = nets;
    for (rects) |r| {
        const xlo: f64 = @floatFromInt(r.xlo);
        const ylo: f64 = @floatFromInt(r.ylo);
        const xhi: f64 = @floatFromInt(r.xhi);
        const yhi: f64 = @floatFromInt(r.yhi);
        const across = xhi - xlo >= yhi - ylo;
        const cut = if (across)
            cy - h <= ylo and cy + h >= yhi and cx - h > xlo and cx + h < xhi
        else
            cx - h <= xlo and cx + h >= xhi and cy - h > ylo and cy + h < yhi;
        if (cut) return true;
    }
    return false;
}

fn bx(xlo: i64, ylo: i64, xhi: i64, yhi: i64) Bbox {
    return .{ .xlo = xlo, .ylo = ylo, .xhi = xhi, .yhi = yhi };
}

// ---- tests ----

test "shorts at a fixed size agree with thrown defects" {
    // Oracle: Monte Carlo, seeded and in fixed order. Defect centres
    // thrown uniformly over the rectangles' box grown by the half-side;
    // a defect shorts when its square overlaps, with positive area,
    // rectangles of two different nets (its own test, rectangle by
    // rectangle). The engine's exact area lies within four standard errors
    // of the estimate.
    const starts = [5]u32{ 0, 1, 2, 3, 4 };
    const figs: Figures = .{ .rects = &short_rects, .start = &starts, .net = &short_nets };
    for ([_]i64{ 150, 300, 500 }) |x| {
        const exact = try defect.areaAt(gpa, figs, .shorts, .all, x);
        const est = thrown(0x5407, x, x, &short_rects, &short_nets, &shorts);
        try testing.expect(@abs(exact - est.area) <= 4 * est.se);
        try testing.expect(exact > 0);
    }
}

test "opens at a fixed size agree with thrown defects" {
    // Oracle: Monte Carlo, as above; a defect opens a straight wire when
    // its square spans the wire's width and leaves wire on both sides
    // along its length (its own test, wire by wire).
    const starts = [4]u32{ 0, 1, 2, 3 };
    const figs: Figures = .{ .rects = &open_rects, .start = &starts, .net = &open_nets };
    for ([_]i64{ 90, 150, 400 }) |x| {
        const exact = try defect.areaAt(gpa, figs, .opens, .all, x);
        const est = thrown(0x0BE5, x, x, &open_rects, &open_nets, &opens);
        try testing.expect(@abs(exact - est.area) <= 4 * est.se);
        try testing.expect(exact > 0);
    }
}

test "the mean over 1/x³ agrees with defects thrown at sizes drawn from it" {
    // Oracle: Monte Carlo over size and place together: each defect's side
    // drawn from `K/x³` on `[x0, xM]` by the inverse of its distribution
    // function, its centre over the box grown by `xM / 2`; the mean
    // critical area is the box's area times the fraction that fail.
    const short_starts = [5]u32{ 0, 1, 2, 3, 4 };
    const sf: Figures = .{ .rects = &short_rects, .start = &short_starts, .net = &short_nets };
    const open_starts = [4]u32{ 0, 1, 2, 3 };
    const of: Figures = .{ .rects = &open_rects, .start = &open_starts, .net = &open_nets };
    const sizes = [2]i64{ 80, 700 };
    const ms = thrown(0x3E5, sizes[0], sizes[1], &short_rects, &short_nets, &shorts);
    try testing.expect(@abs(try defect.meanArea(gpa, sf, .shorts, .all, sizes) - ms.area) <= 4 * ms.se);
    const mo = thrown(0x3E6, sizes[0], sizes[1], &open_rects, &open_nets, &opens);
    try testing.expect(@abs(try defect.meanArea(gpa, of, .opens, .all, sizes) - mo.area) <= 4 * mo.se);
}

test "the rule reports a wire's mean open area and its probability of failure" {
    // Oracle: closed form. One wire 1000 x 100 over sizes [100, 400]: its
    // mean open area is K (-ln x - (L + w)/x + L w/(2x²)) from 100 to 400,
    // K = 2/(100⁻² - 400⁻²), 46 425.72...; the rule reports the floor,
    // 46 425, above a limit of 46 425 and not above 46 426, at the wire's
    // centre. With 10⁶ square units per defect the probability of failure
    // is 1 - exp(-Ā/10⁶), above a limit of 0.01.
    const k: f64 = 2.0 / (1.0 / (100.0 * 100.0) - 1.0 / (400.0 * 400.0));
    const prim = struct {
        fn at(x: f64) f64 {
            return -@log(x) - 1100 / x + 100_000 / (2 * x * x);
        }
    };
    const mean = k * (prim.at(400) - prim.at(100));
    var lb = testgen.shapes.LayoutBuilder.init(1);
    _ = try lb.rect(gpa, 0, 0, 0, 1000, 100);
    var built = try common.finish(&lb);
    defer built.deinit();
    var sink: common.Sink = .{};
    defer sink.deinit();
    const base: check.drc.rows.DefectArea = .{ .layer = common.a, .fault = .opens, .per = .design, .measure = .area, .size_min = 100, .size_max = 400, .per_defect = 1_000_000, .limit_area = 46_425, .limit_failure = 0.01 };
    try common.runRules(&sink, &built.store, &common.single(.{ .defect_area = base }));
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    try testing.expectEqual(@as(i128, @intFromFloat(@floor(mean))), sink.out.get(0).measured.exact());
    try testing.expectEqual([2]i64{ 500, 50 }, [2]i64{ sink.out.get(0).at.x, sink.out.get(0).at.y });
    var under = base;
    under.limit_area = 46_426;
    try common.runRules(&sink, &built.store, &common.single(.{ .defect_area = under }));
    try testing.expectEqual(@as(u32, 0), sink.out.len());
    var failure = base;
    failure.measure = .failure;
    try common.runRules(&sink, &built.store, &common.single(.{ .defect_area = failure }));
    try testing.expectEqual(@as(u32, 1), sink.out.len());
    try testing.expectApproxEqRel(1 - @exp(-mean / 1e6), sink.out.get(0).measured.float(), 1e-9);
}
