//! Pad opening shapes (D33): a bump or pillar opening must be a circle or
//! an octagon (IHP SG13G2 Padb.f, Padc.f). In: one layer, merged (touching
//! shapes are one figure). Out: each figure of no allowed class, its area
//! against 0 at its first vertex. The classes are IHP's own KLayout deck's
//! (ihp-sg13g2.drc `get_circle`, `get_octagon`), the only public statement
//! of them. New: no Rust original.
//!
//! Contents:
//! - `pub const Class = enum(u2) { other, circle, octagon }`
//! - `pub fn classOf(xs: []const Dbu, ys: []const Dbu, holes: bool) Class`
//! - `pub fn padShape(c: *const Ctx, r: PadShape) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../report.zig");
const Verdict = report.Verdict;
const rows = @import("rows.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// The shape class of one merged figure.
pub const Class = enum(u2) {
    /// Neither below.
    other,
    /// Square box, no hole, at least 16 vertices, and box area over figure
    /// area from 1.270 to 1.276 (a disc's is 4/pi, 1.2732).
    circle,
    /// Square box, no hole, 8 vertices: 2 horizontal edges, 2 vertical and
    /// 4 at 44.5 to 45.5 degrees.
    octagon,
};

/// tan(44.5 degrees) and tan(45.5 degrees), the diagonal's slope bounds.
const slope_lo: f64 = 0.9826947;
const slope_hi: f64 = 1.0176074;

/// The class of the figure whose outer ring is `xs`, `ys` (no closing
/// vertex, no collinear vertex: a merged figure's), `holes` when it has
/// any. Asserts a ring.
pub fn classOf(xs: []const Dbu, ys: []const Dbu, holes: bool) Class {
    assert(xs.len == ys.len);
    assert(xs.len >= 3);
    if (holes) return .other;
    const lo_x = std.mem.min(Dbu, xs);
    const lo_y = std.mem.min(Dbu, ys);
    const w = std.mem.max(Dbu, xs) - lo_x;
    const h = std.mem.max(Dbu, ys) - lo_y;
    if (w != h) return .other;
    if (xs.len == 8) return if (octagonal(xs, ys)) .octagon else .other;
    if (xs.len < 16) return .other;
    // box / area in [1.270, 1.276], area = twice / 2, compared exactly.
    const twice: DbuArea = @intCast(@abs(geom.ops.area2(xs, ys)));
    const box2: DbuArea = 2000 * @as(DbuArea, w) * @as(DbuArea, h);
    return if (1270 * twice <= box2 and box2 <= 1276 * twice) .circle else .other;
}

/// Flags each merged figure of `r.layer` whose class the row does not
/// allow. Asserts the row allows one class (compile refuses none).
/// `examined` counts figures.
pub fn padShape(c: *const Ctx, r: rows.PadShape) Error!Verdict {
    assert(r.circle or r.octagon);
    const drawn = try c.s.p.validated.getAny(c.gpa, c.store, r.layer) orelse return report.refused;
    var merged: ValidatedLayer = .empty;
    defer merged.deinit(c.gpa);
    try geom.derive.mergeInto(c.gpa, drawn, &merged);
    assert(merged.len() <= drawn.len());
    for (0..merged.len()) |idx| {
        const poly = merged.get(@intCast(idx));
        const outer = poly.outer();
        const allowed = switch (classOf(outer.xs, outer.ys, poly.ringCount() > 1)) {
            .circle => r.circle,
            .octagon => r.octagon,
            .other => false,
        };
        if (allowed) continue;
        var twice: DbuArea = 0;
        for (0..poly.ringCount()) |k| {
            const ring = poly.ring(@intCast(k));
            twice += geom.ops.area2(ring.xs, ring.ys);
        }
        try c.finding(r.layer, .{ .x = outer.xs[0], .y = outer.ys[0] }, .area(@divTrunc(twice, 2)), .area(0), report.no_shape);
    }
    return scratch.ran(merged.len());
}

// ---- private ----

/// Whether the 8-vertex ring has 2 horizontal, 2 vertical and 4 diagonal
/// edges. A diagonal's |dy|/|dx| is compared in f64, where both are exact
/// below 2^53.
fn octagonal(xs: []const Dbu, ys: []const Dbu) bool {
    assert(xs.len == 8);
    assert(ys.len == 8);
    var counts: [3]u8 = @splat(0);
    for (0..8) |i| {
        const j = (i + 1) % 8;
        const dx: f64 = @floatFromInt(@abs(xs[j] - xs[i]));
        const dy: f64 = @floatFromInt(@abs(ys[j] - ys[i]));
        if (dy == 0) {
            counts[0] += 1;
        } else if (dx == 0) {
            counts[1] += 1;
        } else if (dy >= slope_lo * dx and dy <= slope_hi * dx) {
            counts[2] += 1;
        }
    }
    return counts[0] == 2 and counts[1] == 2 and counts[2] == 4;
}

// ---- tests ----

test "a regular octagon and a 128-gon disc are classed; a square, a 32-gon and a holed octagon are not" {
    // Oracle: hand-worked rings. The octagon cuts 30 off each corner of a
    // 100 box (2 + 2 axis edges, 4 at 45 degrees); the 32-gon is a disc of
    // radius 1e6 rounded, box 4e12 over area 32/2 * r^2 * sin(2pi/32) =
    // 3.1214e12, ratio 1.2815, outside the band, so it is `other`, and a
    // 128-gon (ratio 1.2738) is a circle.
    const oct_x = [_]Dbu{ 30, 70, 100, 100, 70, 30, 0, 0 };
    const oct_y = [_]Dbu{ 0, 0, 30, 70, 100, 100, 70, 30 };
    try std.testing.expectEqual(Class.octagon, classOf(&oct_x, &oct_y, false));
    try std.testing.expectEqual(Class.other, classOf(&oct_x, &oct_y, true));
    try std.testing.expectEqual(Class.other, classOf(&.{ 0, 100, 100, 0 }, &.{ 0, 0, 100, 100 }, false));
    var xs: [128]Dbu = undefined;
    var ys: [128]Dbu = undefined;
    for ([_]usize{ 32, 128 }, [_]Class{ .other, .circle }) |n, want| {
        for (0..n) |k| {
            const t = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
            xs[k] = @intFromFloat(@round(1e6 * @cos(t)));
            ys[k] = @intFromFloat(@round(1e6 * @sin(t)));
        }
        try std.testing.expectEqual(want, classOf(xs[0..n], ys[0..n], false));
    }
}
