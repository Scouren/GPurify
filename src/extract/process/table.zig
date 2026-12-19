//! The process tables' lookup: a value over one axis (`Table1`) or over
//! width and spacing (`Table2`), linear between grid points, held at the
//! table's edge beyond it, with a flag saying so. In: a table and a point.
//! Out: the value and whether it was clamped. No citation: piecewise-linear
//! interpolation; a grid point reads its value exactly.
//!
//! Contents:
//! - `pub const Table1 = struct { xs, ys }`, `pub const Table2 = struct { widths, spacings, values }`
//! - `pub const Read = struct { value: f64, clamped: bool }`
//! - `pub fn at1(t: Table1, x: f64) Read`, `pub fn at2(t: Table2, width: f64, spacing: f64) Read`
//! - `pub fn valid1(t: Table1) bool`, `pub fn valid2(t: Table2) bool`

const std = @import("std");
const assert = std.debug.assert;

/// `ys[i]` at `xs[i]`; `xs` strictly ascending, as many as `ys`.
pub const Table1 = struct { xs: []const f64, ys: []const f64 };

/// `values[i · spacings.len + j]` at `(widths[i], spacings[j])`: row-major
/// by width. Both grids strictly ascending.
pub const Table2 = struct { widths: []const f64, spacings: []const f64, values: []const f64 };

/// A table's value at a point, and whether the point lay outside the grid
/// and was held at its edge.
pub const Read = struct { value: f64, clamped: bool };

/// Where a point falls on a grid: segment `i` from `xs[i]`, `t` of the
/// way to `xs[i + 1]` (0 on a grid point or outside, where no `i + 1` is
/// read).
const Place = struct { i: usize, t: f64, clamped: bool };

/// `t` at `x`.
pub fn at1(t: Table1, x: f64) Read {
    assert(valid1(t) and !std.math.isNan(x));
    const p = locate(t.xs, x);
    return .{ .value = lerp(t.ys[p.i], if (p.t == 0.0) 0.0 else t.ys[p.i + 1], p.t), .clamped = p.clamped };
}

/// `t` at `(width, spacing)`: linear along spacing in the two bracketing
/// width rows, then along width.
pub fn at2(t: Table2, width: f64, spacing: f64) Read {
    assert(valid2(t) and !std.math.isNan(width) and !std.math.isNan(spacing));
    const w = locate(t.widths, width);
    const s = locate(t.spacings, spacing);
    const n = t.spacings.len;
    const row = struct {
        fn at(values: []const f64, i: usize, cols: usize, sp: Place) f64 {
            const r = values[i * cols ..][0..cols];
            return lerp(r[sp.i], if (sp.t == 0.0) 0.0 else r[sp.i + 1], sp.t);
        }
    }.at;
    const low = row(t.values, w.i, n, s);
    const value = if (w.t == 0.0) low else lerp(low, row(t.values, w.i + 1, n, s), w.t);
    return .{ .value = value, .clamped = w.clamped or s.clamped };
}

/// Whether `t` is a table `at1` reads: a non-empty, strictly ascending,
/// finite grid with one finite value per point.
pub fn valid1(t: Table1) bool {
    return t.xs.len > 0 and t.xs.len == t.ys.len and ascending(t.xs) and allFinite(t.ys);
}

/// Whether `t` is a table `at2` reads.
pub fn valid2(t: Table2) bool {
    return t.widths.len > 0 and t.spacings.len > 0 and t.values.len == t.widths.len * t.spacings.len and
        ascending(t.widths) and ascending(t.spacings) and allFinite(t.values);
}

// ---- private ----

fn locate(xs: []const f64, x: f64) Place {
    if (x <= xs[0]) return .{ .i = 0, .t = 0.0, .clamped = x < xs[0] };
    const last = xs.len - 1;
    if (x >= xs[last]) return .{ .i = last, .t = 0.0, .clamped = x > xs[last] };
    // The last grid point at or below `x`: `xs[0] < x < xs[last]`.
    var i: usize = 0;
    while (xs[i + 1] <= x) i += 1;
    assert(i < last);
    return .{ .i = i, .t = (x - xs[i]) / (xs[i + 1] - xs[i]), .clamped = false };
}

/// `a` at `t == 0` exactly; else `a + t (b − a)`.
fn lerp(a: f64, b: f64, t: f64) f64 {
    return if (t == 0.0) a else a + t * (b - a);
}

fn ascending(xs: []const f64) bool {
    for (xs) |x| if (!std.math.isFinite(x)) return false;
    for (xs[0 .. xs.len - 1], xs[1..]) |a, b| if (!(b > a)) return false;
    return true;
}

fn allFinite(xs: []const f64) bool {
    for (xs) |x| if (!std.math.isFinite(x)) return false;
    return true;
}

// ---- tests ----

test "a table reads its grid points exactly and holds its edges" {
    // Oracle: spec example: a grid point is its value bit for bit; past
    // the grid the edge value with `clamped` set; between, the hand-worked
    // line (0.1 → 1, 0.3 → 3: 0.2 reads 2).
    const t: Table1 = .{ .xs = &.{ 0.1, 0.3, 1.0 }, .ys = &.{ 1.0, 3.0, 0.7 } };
    for (t.xs, t.ys) |x, y| try std.testing.expectEqual(Read{ .value = y, .clamped = false }, at1(t, x));
    try std.testing.expectEqual(Read{ .value = 1.0, .clamped = true }, at1(t, 0.0));
    try std.testing.expectEqual(Read{ .value = 0.7, .clamped = true }, at1(t, 5.0));
    try std.testing.expectApproxEqRel(2.0, at1(t, 0.2).value, 1e-15);
}

test "a 2-D table is bilinear: exact at grid points, the plane between" {
    // Oracle: a law. Values sampled from the plane v = 2w + 3s are read
    // back as that plane anywhere inside (bilinear reproduces a plane),
    // at the grid points exactly, and held at the edges outside.
    const widths = [_]f64{ 0.1, 0.2, 0.5 };
    const spacings = [_]f64{ 0.1, 0.4 };
    var values: [6]f64 = undefined;
    for (widths, 0..) |w, i| for (spacings, 0..) |s, j| {
        values[i * 2 + j] = 2 * w + 3 * s;
    };
    const t: Table2 = .{ .widths = &widths, .spacings = &spacings, .values = &values };
    try std.testing.expect(valid2(t));
    for (widths, 0..) |w, i| for (spacings, 0..) |s, j| {
        try std.testing.expectEqual(values[i * 2 + j], at2(t, w, s).value);
    };
    try std.testing.expectApproxEqRel(2 * 0.33 + 3 * 0.25, at2(t, 0.33, 0.25).value, 1e-14);
    const out = at2(t, 9.0, 0.25);
    try std.testing.expect(out.clamped);
    try std.testing.expectApproxEqRel(2 * 0.5 + 3 * 0.25, out.value, 1e-14);
    try std.testing.expect(!valid2(.{ .widths = &.{ 0.2, 0.1 }, .spacings = &spacings, .values = values[0..4] }));
}
