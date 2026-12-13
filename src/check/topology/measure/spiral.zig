//! A planar spiral inductor's geometry from its drawn polygon (`measure
//! spiral`, catalog LVS-065), and its inductance by the two closed forms of
//! Mohan, del Mar Hershenson, Boyd and Lee, "Simple accurate expressions
//! for planar spiral inductances", IEEE JSSC 34(10), 1999. In: the
//! spiral's outer ring (the marker, one polygon without holes, its leads
//! on other layers). Out: its sides, turns, outer and inner diameter,
//! trace width and spacing; henries.
//!
//! The ring's edge directions name the shape: only horizontal and vertical
//! edges a square; with 45-degree edges an octagon; with edges at 30
//! degrees to vertical flats, or 60 degrees to horizontal flats, a hexagon
//! (within `hex_slope_tolerance`, as the grid rounds them). Any other edge
//! refuses the spiral. A line through the centre of the ring's box, half a
//! unit off the grid, runs along each half-axis that meets a flat side
//! square on: the four half-axes of a square or an octagon, the two that
//! meet a hexagon's flats. Each crosses the trace once a turn, so
//! intervals over half-axes counts the turns to a quarter (a half for a
//! hexagon); `w` is the mean interval, `s` the mean gap between neighbours
//! on one half-axis, `d_in` the hole across the centre and `d_out` the
//! outermost trace edges across it, each the mean over the axes used. A
//! half-axis crossing a slanted edge, the trace on the centre, or an odd
//! crossing count (the centre not in the hole) refuses the spiral.
//!
//! Contents:
//! - `pub const Sides = enum(u8) { square = 4, hexagonal = 6, octagonal = 8 }`
//! - `pub const Coil = struct`, `pub const Ratio = struct { num: Dbu, den: u32 }`
//! - `pub const hex_slope_tolerance: f64`
//! - `pub fn coil(gpa: Allocator, scratch: *std.ArrayList(Dbu), ring: Ring) Allocator.Error!?Coil`
//! - `pub fn wheeler(sides: Sides, turns: f64, outer_m: f64, inner_m: f64) f64`: modified Wheeler, H
//! - `pub fn currentSheet(sides: Sides, turns: f64, outer_m: f64, inner_m: f64) f64`: current sheet, H

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Ring = geom.ops.Ring;

/// A spiral's shape, valued by its sides.
pub const Sides = enum(u8) { square = 4, hexagonal = 6, octagonal = 8 };

/// A length of `num / den` units, `den > 0`.
pub const Ratio = struct { num: Dbu, den: u32 };

/// A spiral's geometry in database units.
pub const Coil = struct {
    sides: Sides,
    /// Turns times four: a crossing on each of four half-axes is a turn.
    quarter_turns: u32,
    outer: Ratio,
    inner: Ratio,
    width: Ratio,
    /// Null for a spiral of one crossing a half-axis, which has no gap.
    spacing: ?Ratio,
};

/// How far an edge's slope may be from tan 60 or tan 30, relative, and
/// still be a hexagon's side: 2 %, the rounding of a side 50 units long.
pub const hex_slope_tolerance: f64 = 0.02;

/// The vacuum permeability, H/m, as the paper takes it: 4π × 1e-7.
const mu0: f64 = 4e-7 * std.math.pi;

/// Sums over the half-axes walked, database units.
const Tally = struct {
    intervals: u32 = 0,
    width: Dbu = 0,
    gaps: u32 = 0,
    gap: Dbu = 0,
    inner: Dbu = 0,
    outer: Dbu = 0,
};

/// The geometry of the spiral whose counter-clockwise outer ring is `ring`
/// (module doc); null when refused. `scratch` holds the crossings.
pub fn coil(gpa: Allocator, scratch: *std.ArrayList(Dbu), ring: Ring) Allocator.Error!?Coil {
    const n = ring.xs.len;
    assert(n >= 3 and ring.ys.len == n);
    const sides, const axes = shapeOf(ring) orelse return null;
    assert(axes[0] or axes[1]);
    var lo: [2]Dbu = .{ std.math.maxInt(Dbu), std.math.maxInt(Dbu) };
    var hi: [2]Dbu = .{ std.math.minInt(Dbu), std.math.minInt(Dbu) };
    for (ring.xs, ring.ys) |x, y| {
        lo = .{ @min(lo[0], x), @min(lo[1], y) };
        hi = .{ @max(hi[0], x), @max(hi[1], y) };
    }
    var t: Tally = .{};
    var rays: u32 = 0;
    for (0..2) |axis| if (axes[axis]) {
        if (!try tallyAxis(gpa, scratch, ring, @intCast(axis), lo, hi, &t)) return null;
        rays += 2;
    };
    assert(rays == 2 or rays == 4);
    assert(t.intervals >= rays);
    const used: u32 = rays / 2;
    return .{
        .sides = sides,
        .quarter_turns = t.intervals * 4 / rays,
        .outer = .{ .num = t.outer, .den = used },
        .inner = .{ .num = t.inner, .den = used },
        .width = .{ .num = t.width, .den = t.intervals },
        .spacing = if (t.gaps == 0) null else .{ .num = t.gap, .den = t.gaps },
    };
}

/// Mohan et al. 1999 eq. (1) with Table I: `K1 µ0 n² d_avg / (1 + K2 ρ)`,
/// `d_avg` the mean of the diameters and `ρ` their difference over their
/// sum. Metres in, henries out. Asserts `0 < inner_m < outer_m`.
pub fn wheeler(sides: Sides, turns: f64, outer_m: f64, inner_m: f64) f64 {
    assert(inner_m > 0 and inner_m < outer_m and turns > 0);
    const k: [2]f64 = switch (sides) {
        .square => .{ 2.34, 2.75 },
        .hexagonal => .{ 2.33, 3.82 },
        .octagonal => .{ 2.25, 3.55 },
    };
    const avg = (outer_m + inner_m) / 2;
    const rho = (outer_m - inner_m) / (outer_m + inner_m);
    const henries = k[0] * mu0 * turns * turns * avg / (1 + k[1] * rho);
    assert(henries > 0);
    return henries;
}

/// Mohan et al. 1999 eq. (2) with Table II: `µ0 n² d_avg c1 / 2 (ln(c2 /
/// ρ) + c3 ρ + c4 ρ²)`. Metres in, henries out. Asserts `0 < inner_m <
/// outer_m`.
pub fn currentSheet(sides: Sides, turns: f64, outer_m: f64, inner_m: f64) f64 {
    assert(inner_m > 0 and inner_m < outer_m and turns > 0);
    const c: [4]f64 = switch (sides) {
        .square => .{ 1.27, 2.07, 0.18, 0.13 },
        .hexagonal => .{ 1.09, 2.23, 0.00, 0.17 },
        .octagonal => .{ 1.07, 2.29, 0.00, 0.19 },
    };
    const avg = (outer_m + inner_m) / 2;
    const rho = (outer_m - inner_m) / (outer_m + inner_m);
    const henries = mu0 * turns * turns * avg * c[0] / 2 * (@log(c[1] / rho) + c[2] * rho + c[3] * rho * rho);
    assert(henries > 0);
    return henries;
}

// ---- private ----

/// The shape `ring`'s edges name and the axes (x, y) whose half-axes meet
/// a flat side square on; null for an edge no supported shape has.
fn shapeOf(ring: Ring) ?struct { Sides, [2]bool } {
    const n = ring.xs.len;
    // Horizontal, vertical, diagonal, steep (tan 60), shallow (tan 30).
    var seen: [5]bool = @splat(false);
    for (0..n) |i| {
        const j = (i + 1) % n;
        const dx: f64 = @floatFromInt(@abs(ring.xs[j] - ring.xs[i]));
        const dy: f64 = @floatFromInt(@abs(ring.ys[j] - ring.ys[i]));
        const class: usize = if (dy == 0) 0 else if (dx == 0) 1 else if (dx == dy) 2 else if (near(dy / dx, std.math.sqrt(3.0))) 3 else if (near(dy / dx, 1.0 / std.math.sqrt(3.0))) 4 else return null;
        seen[class] = true;
    }
    const flats = seen[0] and seen[1];
    if (flats and !seen[3] and !seen[4]) return .{ if (seen[2]) .octagonal else .square, .{ true, true } };
    if (seen[2] or (seen[3] and seen[4])) return null;
    // Vertical flats meet the x half-axes, horizontal ones the y.
    if (seen[4] and seen[1] and !seen[0]) return .{ .hexagonal, .{ true, false } };
    if (seen[3] and seen[0] and !seen[1]) return .{ .hexagonal, .{ false, true } };
    return null;
}

fn near(slope: f64, want: f64) bool {
    return @abs(slope - want) <= hex_slope_tolerance * want;
}

/// Walks both half-axes along `axis` (0 the x axis, 1 the y) through the
/// box's centre into `t`; false when they refuse the spiral (module doc).
fn tallyAxis(gpa: Allocator, scratch: *std.ArrayList(Dbu), ring: Ring, axis: u1, lo: [2]Dbu, hi: [2]Dbu, t: *Tally) Allocator.Error!bool {
    const along = if (axis == 0) ring.xs else ring.ys;
    const across = if (axis == 0) ring.ys else ring.xs;
    const other: u1 = 1 - axis;
    // Doubled coordinates: the line sits on an odd value, off every vertex.
    const line = lo[other] + hi[other] + @intFromBool(@rem(lo[other] + hi[other], 2) == 0);
    const centre = lo[axis] + hi[axis];
    scratch.clearRetainingCapacity();
    const n = along.len;
    for (0..n) |i| {
        const j = (i + 1) % n;
        if ((2 * across[i] < line) == (2 * across[j] < line)) continue;
        // The half-axis must meet this edge square on.
        if (along[i] != along[j]) return false;
        if (2 * along[i] == centre) return false;
        try scratch.append(gpa, 2 * along[i] - centre);
    }
    std.mem.sort(Dbu, scratch.items, {}, std.sort.asc(Dbu));
    const all = scratch.items;
    const split = for (all, 0..) |c, k| {
        if (c > 0) break k;
    } else all.len;
    const minus = all[0..split];
    const plus = all[split..];
    if (minus.len == 0 or plus.len == 0 or minus.len % 2 != 0 or plus.len % 2 != 0) return false;
    // Inner faces first on both sides; the halves are doubled distances.
    t.inner += @divExact(plus[0] - minus[minus.len - 1], 2);
    t.outer += @divExact(plus[plus.len - 1] - minus[0], 2);
    for ([2][]const Dbu{ plus, minus }) |side| {
        var k: usize = 0;
        while (k < side.len) : (k += 2) {
            t.width += @divExact(side[k + 1] - side[k], 2);
            t.intervals += 1;
            if (k == 0) continue;
            t.gap += @divExact(side[k] - side[k - 1], 2);
            t.gaps += 1;
        }
    }
    assert(t.width > 0 and t.inner > 0);
    return true;
}

// ---- tests ----

test "spiral coil: square, octagonal and hexagonal spirals state the turns, diameters, width and spacing they were drawn with" {
    // Oracle: the generator's own parameters (`drawn`): T turns of width
    // w and gap s inside flats d apart, so d_out = d and, on each axis,
    // the innermost turn's inner faces d - 2 w - 2 (T - 1)(w + s) apart.
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var scratch: std.ArrayList(Dbu) = .empty;
    defer scratch.deinit(gpa);
    const cases = [_]struct { Sides, f64, u32, Dbu, Dbu, Dbu }{
        .{ .square, -90, 2, 100, 10, 5 },
        .{ .square, -90, 5, 2000, 60, 40 },
        .{ .octagonal, -90, 3, 1000, 40, 20 },
        .{ .hexagonal, 0, 2, 100_000, 4000, 2000 },
        .{ .hexagonal, -90, 3, 100_000, 4000, 2000 },
    };
    for (cases) |c| {
        const ring = try drawn(arena.allocator(), c[0], c[1], c[2], c[3], c[4], c[5]);
        const got = (try coil(gpa, &scratch, ring)) orelse return error.TestRefused;
        try std.testing.expectEqual(c[0], got.sides);
        try std.testing.expectEqual(4 * c[2], got.quarter_turns);
        try expectRatio(c[4], got.width);
        try expectRatio(c[5], got.spacing.?);
        try expectRatio(c[3], got.outer);
        try expectRatio(c[3] - 2 * c[4] - 2 * @as(Dbu, c[2] - 1) * (c[4] + c[5]), got.inner);
    }
}

test "spiral coil: the eight grid symmetries leave a square and an octagonal spiral's geometry unchanged" {
    // Oracle: metamorphic; a mirror or quarter turn of the drawing is the
    // same coil.
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var scratch: std.ArrayList(Dbu) = .empty;
    defer scratch.deinit(gpa);
    for ([_]Sides{ .square, .octagonal }) |sides| {
        const ring = try drawn(a, sides, -90, 3, 1000, 40, 20);
        const want = (try coil(gpa, &scratch, ring)).?;
        for (0..8) |sym| {
            const xs = try a.alloc(Dbu, ring.xs.len);
            const ys = try a.alloc(Dbu, ring.xs.len);
            for (ring.xs, ring.ys, xs, ys) |x, y, *u, *v| {
                const swap = sym & 4 != 0;
                u.* = @as(Dbu, if (sym & 1 != 0) -1 else 1) * (if (swap) y else x);
                v.* = @as(Dbu, if (sym & 2 != 0) -1 else 1) * (if (swap) x else y);
            }
            try std.testing.expectEqualDeep(want, (try coil(gpa, &scratch, .{ .xs = xs, .ys = ys })).?);
        }
    }
}

test "spiral coil: a pentagon, a solid square and a slanted square are refused" {
    // Oracle: the module doc's refusals, each drawn to break one: edges at
    // 72 degrees, the centre inside the trace, a half-axis on a slant.
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var scratch: std.ArrayList(Dbu) = .empty;
    defer scratch.deinit(gpa);
    const pentagon = try drawnN(arena.allocator(), 5, -90, 2, 100_000, 4000, 2000);
    const solid: Ring = .{ .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 100, 100 } };
    const diamond: Ring = .{ .xs = &.{ 50, 100, 50, 0 }, .ys = &.{ 0, 50, 100, 50 } };
    for ([_]Ring{ pentagon, solid, diamond }) |r| try std.testing.expectEqual(@as(?Coil, null), try coil(gpa, &scratch, r));
}

test "spiral inductance: Mohan's two forms on a square, hexagonal and octagonal coil" {
    // Oracle: the paper's expressions evaluated by hand from its Tables I
    // and II (n = 3, d_out = 200 um, d_in = 100 um, so d_avg = 150 um and
    // rho = 1/3), evaluated once in Python and kept to five digits; and
    // the paper's own claim that the two forms agree to a few percent.
    const want = [_]struct { Sides, f64, f64 }{
        .{ .square, 2.0712e-9, 2.0474e-9 },
        .{ .hexagonal, 1.7387e-9, 1.7747e-9 },
        .{ .octagonal, 1.7483e-9, 1.7683e-9 },
    };
    for (want) |w| {
        const mw = wheeler(w[0], 3, 200e-6, 100e-6);
        const cs = currentSheet(w[0], 3, 200e-6, 100e-6);
        try std.testing.expectApproxEqRel(w[1], mw, 1e-3);
        try std.testing.expectApproxEqRel(w[2], cs, 1e-3);
        try std.testing.expectApproxEqRel(mw, cs, 0.05);
    }
}

fn expectRatio(want: Dbu, got: Ratio) !void {
    try std.testing.expectEqual(want * got.den, got.num);
}

/// A spiral of `sides` as a test draws it (`drawnN`).
fn drawn(a: Allocator, sides: Sides, first_deg: f64, turns: u32, d: Dbu, w: Dbu, s: Dbu) Allocator.Error!Ring {
    return drawnN(a, @intFromEnum(sides), first_deg, turns, d, w, s);
}

/// A regular `n`-sided spiral of `turns` turns, inward counter-clockwise,
/// its first side's outward normal at `first_deg`: side j of turn k on the
/// line at distance R_k = d/2 - w/2 - k (w + s) from the centre (d/2,
/// d/2), so its flats on turn 0 are d apart; the trace's two edges are
/// those lines moved w/2 out and in, each vertex where consecutive edges
/// meet, rounded to the grid; the trace starts on the centre line of the
/// last side of turn 0 and ends on that of the first side of turn T.
fn drawnN(a: Allocator, n: u32, first_deg: f64, turns: u32, d: Dbu, w: Dbu, s: Dbu) Allocator.Error!Ring {
    const lines = n * turns + 2;
    const half: f64 = @floatFromInt(@divExact(d, 2));
    const xs = try a.alloc(Dbu, 2 * (lines - 1));
    const ys = try a.alloc(Dbu, 2 * (lines - 1));
    for (0..2) |side| {
        const off: f64 = @as(f64, if (side == 0) 0.5 else -0.5) * @as(f64, @floatFromInt(w));
        for (0..lines - 1) |i| {
            const p = meet(lineOf(n, first_deg, i, lines, half, w, s, off), lineOf(n, first_deg, i + 1, lines, half, w, s, off));
            // The outer edge forward, then the inner edge back.
            const at = if (side == 0) i else 2 * (lines - 1) - 1 - i;
            xs[at] = @intFromFloat(@round(p[0]));
            ys[at] = @intFromFloat(@round(p[1]));
        }
    }
    return .{ .xs = xs, .ys = ys };
}

/// Line `i` of `drawnN`'s sequence (the start cap, the sides, the end
/// cap) as `normal · p = c`, the sides moved `off` outward.
fn lineOf(n: u32, first_deg: f64, i: usize, lines: u32, half: f64, w: Dbu, s: Dbu, off: f64) [3]f64 {
    // The caps are centre lines: side n-1 of turn 0, side 0 of turn T.
    const k: f64, const j: usize, const shift: f64 = if (i == 0) .{ 0, n - 1, 0 } else if (i == lines - 1) .{ @floatFromInt((lines - 2) / n), 0, 0 } else .{ @floatFromInt((i - 1) / n), (i - 1) % n, off };
    const theta = std.math.degreesToRadians(first_deg + 360 * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(n)));
    const r = half - @as(f64, @floatFromInt(w)) / 2 - k * @as(f64, @floatFromInt(w + s));
    const nx = @cos(theta);
    const ny = @sin(theta);
    return .{ nx, ny, nx * half + ny * half + r + shift };
}

fn meet(l: [3]f64, m: [3]f64) [2]f64 {
    const det = l[0] * m[1] - m[0] * l[1];
    assert(@abs(det) > 1e-9);
    return .{ (l[2] * m[1] - m[2] * l[1]) / det, (l[0] * m[2] - m[0] * l[2]) / det };
}
