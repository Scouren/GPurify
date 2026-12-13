//! Partial-inductance integrals for straight rectangular current filaments.
//! In: two filaments (centre line, cross-section and its frame). Out: their
//! mutual partial inductance, or one's self inductance, in henries. Ported
//! from crates/extract/src/field/filament.rs.
//!
//! `M = (µ₀/4π)(û₁·û₂) ∬ ds dt / |r₁(s) − r₂(t)|`: exact Hoer–Love brick for
//! close parallel pairs, centreline closed form for far parallel pairs,
//! Gauss–Legendre cubature otherwise; a brick corner far along the axis
//! is the series in `ρ/u` with the two cross-sections' mean log distance
//! and moments, where the brick's terms of size `l⁵` would cancel. A self
//! term is exact for uniform current: the Hoer–Love brick formula for a
//! bar against itself, the series in its cross-section's mean distances for a long one (Grover
//! 1946, ch. 3; Gray's and Ghosh's rectangle means), as FastHenry's one
//! filament is; Grover and Rosa's closed form stays as the textbook check.
//!
//! Contents:
//! - `pub const Vec3 = @Vector(3, f64)`, `pub fn dot(a: Vec3, b: Vec3) f64`, `pub fn cross(a: Vec3, b: Vec3) Vec3`,
//!   `pub fn norm(a: Vec3) f64`, `pub fn normalized(a: Vec3) Vec3`
//! - `pub const Filament = struct { a: Vec3, b: Vec3, w: f64, t: f64, wdir: Vec3 }`, `Filament.init(a, b, w, t) Filament`,
//!   `length(f) f64`, `dir(f) Vec3`
//! - `pub fn defaultWdir(axis: Vec3) Vec3`
//! - `pub fn mutual(f1: Filament, f2: Filament) f64`
//! - `pub fn mutualParallel(f1: Filament, f2: Filament) f64`
//! - `pub fn mutualQuadrature(f1: Filament, f2: Filament) f64`
//! - `pub fn mutualBrick(fj: Filament, fm: Filament) ?f64`
//! - `pub fn selfInductanceBar(l: f64, w: f64, t: f64) f64`
//! - `pub fn selfInductanceExact(l: f64, w: f64, t: f64) f64`
//! - `pub fn selfInductance(f: Filament) f64`

const std = @import("std");
const assert = std.debug.assert;

/// A 3-D point or vector, metres: `x` and `y` the layout plane, `z` height.
pub const Vec3 = @Vector(3, f64);

/// A straight current filament of finite rectangular cross-section; current
/// flows from `a` to `b`, uniform over the cross-section, which is what
/// partial inductance assumes. `wdir` must be a unit vector perpendicular to
/// `b − a`; it is not checked, and a skewed frame makes the exact brick
/// formula fall back to the centre-line one.
pub const Filament = struct {
    a: Vec3,
    b: Vec3,
    /// Cross-section width along `wdir`, metres.
    w: f64,
    /// Cross-section thickness, perpendicular to both the axis and `wdir`.
    t: f64,
    wdir: Vec3,

    /// The filament from `a` to `b` with the canonical width direction:
    /// horizontal for any axis not near vertical, so `t` is the vertical size
    /// of a wire in the layout plane.
    pub fn init(a: Vec3, b: Vec3, w: f64, t: f64) Filament {
        return .{ .a = a, .b = b, .w = w, .t = t, .wdir = defaultWdir(normalized(b - a)) };
    }

    pub fn length(f: Filament) f64 {
        return norm(f.b - f.a);
    }

    /// The unit axis from `a` to `b`, or zero for a zero-length filament.
    pub fn dir(f: Filament) Vec3 {
        return normalized(f.b - f.a);
    }
};

/// A brick pair's corner offsets in j's frame: `q` across the width, `r`
/// across the thickness, `s` along the axis, each four taken with signs
/// `+ − + −`; the pair's sides and centre offsets; and the axial offset
/// past which a corner is a series term.
const Corners = struct {
    q: [4]f64,
    r: [4]f64,
    s: [4]f64,
    /// j's width, then m's side along it; j's thickness, then m's.
    sides: [4]f64,
    /// m's centre less j's, across the width and the thickness.
    centres: [2]f64,
    /// `brick_series_reach` times the largest transverse distance.
    reach: f64,

    fn init(e: f64, a: f64, d: f64, p: f64, b: f64, c: f64, l3: f64, l1: f64, l2: f64) Corners {
        assert(a > 0.0 and b > 0.0 and c > 0.0 and d > 0.0);
        const q = [4]f64{ e - a, e + d - a, e + d, e };
        const r = [4]f64{ p - b, p + c - b, p + c, p };
        const qmax = @max(@abs(q[0]), @abs(q[2]));
        const rmax = @max(@abs(r[0]), @abs(r[2]));
        const reach = brick_series_reach * @sqrt(qmax * qmax + rmax * rmax);
        assert(reach > 0.0);
        return .{
            .q = q,
            .r = r,
            .s = .{ l3 - l1, l3 + l2 - l1, l3 + l2, l3 },
            .sides = .{ a, d, b, c },
            .centres = .{ e + 0.5 * (d - a), p + 0.5 * (c - b) },
            .reach = reach,
        };
    }
};

/// µ₀/4π with the classical µ₀ = 4π×10⁻⁷, as the Grover/Rosa formulas assume.
const mu0_over_4pi: f64 = 1e-7;

/// Gauss–Legendre nodes and weights on [-1, 1], n = 8.
const gl8_x = [8]f64{ -0.960_289_856_497_536_2, -0.796_666_477_413_626_7, -0.525_532_409_916_329, -0.183_434_642_495_649_8, 0.183_434_642_495_649_8, 0.525_532_409_916_329, 0.796_666_477_413_626_7, 0.960_289_856_497_536_2 };

const gl8_w = [8]f64{ 0.101_228_536_290_376_3, 0.222_381_034_453_374_5, 0.313_706_645_877_887_3, 0.362_683_783_378_362, 0.362_683_783_378_362, 0.313_706_645_877_887_3, 0.222_381_034_453_374_5, 0.101_228_536_290_376_3 };

/// joelself.c EPS: relative magnitude below which a coordinate is treated as
/// zero inside `evalEq` (guards the log/atan singular terms).
const brick_eps: f64 = 1e-13;

/// joelself.c `DEG_TOL`: cross-section dimension / length ratio below which
/// the filament is degenerate and the brick formula is skipped.
const deg_tol: f64 = 1.1e-4;

/// Bar lengths, in units of `w + t`, past which the self term is the series
/// rather than the brick formula: at 10 the two agree to 1e-9 over cross
/// sections from 1 : 1 to 100 : 1, the series' truncation `O((ρ/l)⁶)` and
/// the brick's cancellation both under it.
const series_lengths: f64 = 10.0;

/// Transverse reaches past which a corner of the mutual brick sum is the
/// series in `ρ/u` (`axialSeries`): there its truncation, `7⟨ρ¹⁰⟩/(2560
/// u⁹)`, is under 5e-11 of the term, and the brick primitive's own
/// cancellation at the reach under 1e-11 for cross-sections to 10 : 1
/// (measured against a 40-digit evaluation).
const brick_series_reach: f64 = 6.0;

/// Binomial coefficients `C(n, k)`, `n ≤ 8`, for the moments of `ρ`.
const binomial: [9][9]f64 = blk: {
    var table: [9][9]f64 = @splat(@splat(0.0));
    for (0..9) |n| {
        table[n][0] = 1.0;
        for (1..n + 1) |k| table[n][k] = table[n - 1][k - 1] + (if (k < n) table[n - 1][k] else 0.0);
    }
    break :blk table;
};

/// x, y, z summed in that order.
pub fn dot(a: Vec3, b: Vec3) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

/// The right-handed cross product `a × b`.
pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

pub fn norm(a: Vec3) f64 {
    return @sqrt(dot(a, a));
}

/// Unit vector; zero for a zero-length input.
pub fn normalized(a: Vec3) Vec3 {
    const n = norm(a);
    if (n == 0.0) return @splat(0.0);
    return a / @as(Vec3, @splat(n));
}

/// Canonical width direction ⊥ `axis`.
pub fn defaultWdir(axis: Vec3) Vec3 {
    const helper: Vec3 = if (@abs(axis[2]) < 0.99) .{ 0, 0, 1 } else .{ 1, 0, 0 };
    return normalized(cross(helper, axis));
}

/// Exact brick–brick (Hoer–Love) for close parallel filaments where the
/// finite cross-section matters, centreline closed form for parallel
/// filaments that are far (or degenerate), quadrature otherwise.
pub fn mutual(f1: Filament, f2: Filament) f64 {
    const c = @abs(dot(f1.dir(), f2.dir()));
    if (!(c > 1.0 - 1e-9)) return mutualQuadrature(f1, f2);
    // The centreline formula errs by O((w/ρ)²), so switch to the exact brick
    // formula when close.
    const axis = f1.dir();
    const dv = f2.a - f1.a;
    const rho = norm(dv - axis * @as(Vec3, @splat(dot(dv, axis))));
    const scale = @max(@max(f1.w, f1.t), @max(f2.w, f2.t));
    if (rho < 10.0 * scale) {
        if (mutualBrick(f1, f2)) |m| return m;
    }
    return mutualParallel(f1, f2);
}

/// Mutual partial inductance between two parallel filaments, from the
/// Neumann double integral in closed form along their common axis.
pub fn mutualParallel(f1: Filament, f2: Filament) f64 {
    const dir1 = f1.dir();
    const sign = std.math.sign(dot(dir1, f2.dir()));
    const x2 = dot(f1.b - f1.a, dir1);
    const y1 = dot(f2.a - f1.a, dir1);
    const y2 = dot(f2.b - f1.a, dir1);
    // Perpendicular separation: distance between the two infinite lines.
    const d = f2.a - f1.a;
    const perp = d - dir1 * @as(Vec3, @splat(dot(d, dir1)));
    return mutualParallelReduced(norm(perp), 0.0, x2, @min(y1, y2), @max(y1, y2), sign);
}

/// Gauss–Legendre cubature of the Neumann double integral, any orientation:
/// accurate for non-touching pairs.
pub fn mutualQuadrature(f1: Filament, f2: Filament) f64 {
    const dir1 = f1.dir();
    const dir2 = f2.dir();
    const half1 = f1.length() * 0.5;
    const half2 = f2.length() * 0.5;
    var acc: f64 = 0.0;
    for (gl8_x, gl8_w) |xi, wi| {
        const p1 = f1.a + dir1 * @as(Vec3, @splat((xi + 1.0) * half1));
        for (gl8_x, gl8_w) |xj, wj| {
            const p2 = f2.a + dir2 * @as(Vec3, @splat((xj + 1.0) * half2));
            const r = norm(p1 - p2);
            if (r > 0.0) acc += wi * wj / r;
        }
    }
    // Jacobians half1, half2 from the [-1,1] -> [0,l] maps.
    return mu0_over_4pi * dot(dir1, dir2) * acc * half1 * half2;
}

/// Exact mutual partial inductance between two parallel rectangular bricks
/// with aligned (or 90°-rotated) cross-section frames (Hoer & Love 1965,
/// FastHenry joelself.c). Null outside the formula's domain: non-parallel
/// axes, skewed cross-sections, degenerate tape or line cross-sections,
/// where the centreline formulas are the correct limits. A corner of the
/// sum whose axial offset is past `brick_series_reach` transverse reaches
/// is the series in `ρ/u` instead (`brickSum`), so long close pairs keep
/// their digits where the brick primitive's terms of size `l⁵` cancel.
pub fn mutualBrick(fj: Filament, fm: Filament) ?f64 {
    const zj = fj.dir();
    if (@abs(dot(zj, fm.dir())) < 1.0 - 1e-9) return null;
    const xj = fj.wdir;
    const yj = normalized(cross(zj, xj));
    // m's cross-section relative to j's frame: aligned or perpendicular only.
    const wm_along_x = @abs(dot(fm.wdir, xj));
    const whperp = if (wm_along_x > 1.0 - 1e-6) false else if (wm_along_x < 1e-6) true else return null;
    const a = fj.w;
    const b = fj.t;
    const c = if (whperp) fm.w else fm.t;
    const d = if (whperp) fm.t else fm.w;
    const l1 = fj.length();
    const l2 = fm.length();
    // Corner-origin offsets (joelself.c's numerically fixed form: subtract
    // the big endpoints first, then add the small corner vector).
    const vo = xj * @as(Vec3, @splat(a * 0.5)) + yj * @as(Vec3, @splat(b * 0.5));
    const end = (fm.a - fj.a) + vo;
    const e = dot(xj, end) - d * 0.5;
    const p = dot(yj, end) - c * 0.5;
    var l3 = dot(zj, end);
    const l3_1 = dot(zj, (fm.b - fj.a) + vo);
    var sign: f64 = 1.0;
    if (l3 > l3_1) {
        sign = -1.0; // m runs antiparallel to j
        l3 = l3_1;
    }
    const corners = Corners.init(e, a, d, p, b, c, l3, l1, l2);
    // joelself.c's degeneracy test, with a length past the series reach
    // counted as that reach: the series, not the brick, carries it there.
    const m1 = @min(l1, corners.reach);
    const m2 = @min(l2, corners.reach);
    if (a / @max(m1, b) < deg_tol or b / @max(m1, a) < deg_tol or c / @max(m2, d) < deg_tol or d / @max(m2, c) < deg_tol) return null;
    const total = brickSum(corners, a * b * c * d);
    assert(std.math.isFinite(total));
    return sign * mu0_over_4pi * total;
}

/// Self partial inductance, in henries, of a straight rectangular bar of
/// length `l`, width `w`, thickness `t`, metres — the Grover/Rosa closed form
/// `L = (µ₀/2π) l [ln(2l/(w+t)) + 1/2 + 0.2235 (w+t)/l]`. Valid for
/// `l ≳ w + t`, to a fraction of a percent at wire-like aspect ratios (0.2 %
/// under the exact value for a 10 × 1 × 0.1 bar). A zero `l` or `w + t`
/// gives a non-finite result.
pub fn selfInductanceBar(l: f64, w: f64, t: f64) f64 {
    const wt = w + t;
    return 2.0 * mu0_over_4pi * l * (@log(2.0 * l / wt) + 0.5 + 0.223_5 * wt / l);
}

/// The exact self partial inductance, in henries, of a straight bar `l`
/// long with a `w × t` cross-section carrying uniform current, metres:
/// `(µ₀/4π)` times the mean over pairs of cross-section points `ρ` apart of
/// the Neumann integral of two coincident filaments, `2[l asinh(l/ρ) −
/// √(l² + ρ²) + ρ]`, which is what FastHenry computes for one filament.
/// Up to `l = series_lengths · (w + t)` it is the Hoer–Love brick formula
/// applied to the bar and itself; beyond, where that formula's 64 terms of
/// size `l⁵` cancel to a result of size `l w² t²`, it is the series in
/// `ρ/l` through `ρ⁴/l³` with the rectangle's exact geometric and
/// arithmetic mean distances, whose truncation is below 1e-9 there. A
/// degenerate cross-section (`deg_tol`) falls back to Grover and Rosa.
/// Asserts that `l`, `w` and `t` are positive.
pub fn selfInductanceExact(l: f64, w: f64, t: f64) f64 {
    assert(l > 0.0);
    assert(w > 0.0);
    assert(t > 0.0);
    if (l > series_lengths * (w + t)) return selfInductanceSeries(l, w, t);
    if (w / @max(l, t) < deg_tol or t / @max(l, w) < deg_tol) return selfInductanceBar(l, w, t);
    const exact = mu0_over_4pi * brickToBrick(0.0, w, w, 0.0, t, t, 0.0, l, l) / ((w * t) * (w * t));
    assert(exact > 0.0);
    return exact;
}

/// The filament's exact self partial inductance (`selfInductanceExact`).
pub fn selfInductance(f: Filament) f64 {
    return selfInductanceExact(f.length(), f.w, f.t);
}

// ---- private ----

/// `selfInductanceExact` for a long bar: `(µ₀/4π) 2[l ln(2l) − l ln g − l +
/// A − ⟨ρ²⟩/(4l) + ⟨ρ⁴⟩/(32 l³)]`, the coincident-filament integral expanded
/// in `ρ/l` and averaged over the cross-section: `g` its geometric mean
/// distance, `A` its arithmetic one, `⟨ρ²⟩ = (w² + t²)/6` and
/// `⟨ρ⁴⟩ = (w⁴ + t⁴)/15 + w²t²/18` (two uniform points per side).
fn selfInductanceSeries(l: f64, w: f64, t: f64) f64 {
    assert(l > w + t);
    const r2 = (w * w + t * t) / 6.0;
    const r4 = (w * w * w * w + t * t * t * t) / 15.0 + (w * w) * (t * t) / 18.0;
    const sum = l * @log(2.0 * l) - l * rectLnGmd(w, t) - l + rectAmd(w, t) - r2 / (4.0 * l) + r4 / (32.0 * l * l * l);
    const out = 2.0 * mu0_over_4pi * sum;
    assert(out > 0.0);
    return out;
}

/// `ln g`, the log of a `a × b` rectangle's geometric mean distance from
/// itself (Gray 1893; Grover 1946, table 1): `½ ln(a² + b²) −
/// (a²/12b²) ln(1 + b²/a²) − (b²/12a²) ln(1 + a²/b²) + (2a/3b) atan(b/a) +
/// (2b/3a) atan(a/b) − 25/12`; a square's `g` is `0.44705 a`.
fn rectLnGmd(a: f64, b: f64) f64 {
    const ab = a / b;
    const ba = b / a;
    return 0.5 * @log(a * a + b * b) - (ab * ab / 12.0) * std.math.log1p(ba * ba) - (ba * ba / 12.0) * std.math.log1p(ab * ab) +
        (2.0 * ab / 3.0) * std.math.atan(ba) + (2.0 * ba / 3.0) * std.math.atan(ab) - 25.0 / 12.0;
}

/// The mean distance between two uniform points of a `a × b` rectangle
/// (Ghosh 1951): `(1/15)[a³/b² + b³/a² + d(3 − a²/b² − b²/a²)] +
/// (1/6)[(b²/a) ln((a + d)/b) + (a²/b) ln((b + d)/a)]`, `d` the diagonal; a
/// unit square's is 0.521405.
fn rectAmd(a: f64, b: f64) f64 {
    const d = @sqrt(a * a + b * b);
    return (a * a * a / (b * b) + b * b * b / (a * a) + d * (3.0 - a * a / (b * b) - b * b / (a * a))) / 15.0 +
        ((b * b / a) * @log((a + d) / b) + (a * a / b) * @log((b + d) / a)) / 6.0;
}

/// `P(u) = u·asinh(u/ρ) − √(u²+ρ²)`, the parallel closed form's antiderivative.
fn parallelPrimitive(u: f64, rho: f64) f64 {
    return u * std.math.asinh(u / rho) - @sqrt(u * u + rho * rho);
}

/// The parallel closed form on the reduced geometry: separation `rho`, axial
/// ends `x1..x2` and `y1..y2`, `sign` û₁·û₂.
fn mutualParallelReduced(rho_in: f64, x1: f64, x2: f64, y1: f64, y2: f64, sign: f64) f64 {
    // Floor rho against the log singularity of exactly collinear filaments.
    const rho = @max(rho_in, 1e-30);
    const integral = parallelPrimitive(y2 - x1, rho) - parallelPrimitive(y2 - x2, rho) - parallelPrimitive(y1 - x1, rho) + parallelPrimitive(y1 - x2, rho);
    return sign * mu0_over_4pi * integral;
}

fn logTerm(x: f64, ysq: f64, zsq: f64, len: f64) f64 {
    return ((6.0 * zsq - ysq) * ysq - zsq * zsq) * x * @log((x + len) / @sqrt(ysq + zsq));
}

fn tanTerm(x: f64, y: f64, z: f64, zsq: f64, len: f64) f64 {
    return x * y * z * zsq * std.math.atan(x * y / (z * len));
}

/// joelself.c `eval_eq`: the Hoer–Love primitive at one corner combination.
fn evalEq(x: f64, y: f64, z: f64, ref_len: f64) f64 {
    const one_over_ref = 1.0 / @max(ref_len, @abs(x) + @abs(y) + @abs(z));
    const one_over_ref_sq = one_over_ref * one_over_ref;
    const xsq = x * x;
    const ysq = y * y;
    const zsq = z * z;
    const len = @sqrt(xsq + ysq + zsq);
    var ret = (1.0 / 60.0) * len * (xsq * (xsq - 3.0 * ysq) + ysq * (ysq - 3.0 * zsq) + zsq * (zsq - 3.0 * xsq));
    const near_zero = @as(u32, @intFromBool(@abs(x * one_over_ref) < brick_eps)) + @intFromBool(@abs(y * one_over_ref) < brick_eps) + @intFromBool(@abs(z * one_over_ref) < brick_eps);
    const near_zero_sq = @as(u32, @intFromBool(@abs(xsq * one_over_ref_sq) < brick_eps)) + @intFromBool(@abs(ysq * one_over_ref_sq) < brick_eps) + @intFromBool(@abs(zsq * one_over_ref_sq) < brick_eps);
    if (near_zero_sq < 2) ret += (1.0 / 24.0) * (logTerm(x, ysq, zsq, len) + logTerm(y, xsq, zsq, len) + logTerm(z, xsq, ysq, len));
    if (near_zero < 1) ret -= (1.0 / 6.0) * (tanTerm(x, y, z, zsq, len) + tanTerm(x, z, y, ysq, len) + tanTerm(z, y, x, xsq, len));
    return ret;
}

/// joelself.c `brick_to_brick`: the 4×4×4 corner-combination sum.
fn brickToBrick(e: f64, a: f64, d: f64, p: f64, b: f64, c: f64, l3: f64, l1: f64, l2: f64) f64 {
    const k = Corners.init(e, a, d, p, b, c, l3, l1, l2);
    var total: f64 = 0.0;
    for (k.s, 0..) |sk, i| total += if (i % 2 == 0) brickAxial(k, sk) else -brickAxial(k, sk);
    assert(std.math.isFinite(total));
    return total;
}

/// `Σᵢⱼ ±evalEq(qᵢ, rⱼ, z)`: `abcd ⟨P(|z|, ρ)⟩` over the two cross-sections,
/// `P(u, ρ) = u asinh(u/ρ) − √(u² + ρ²)`, plus a constant the axial signs
/// cancel (both sides are even in `z` with equal second derivatives).
fn brickAxial(k: Corners, z: f64) f64 {
    assert(std.math.isFinite(z));
    var total: f64 = 0.0;
    for (k.q, 0..) |qi, i| {
        for (k.r, 0..) |rj, j| {
            const term = evalEq(qi, rj, z, k.sides[0]);
            total += if ((i + j) % 2 == 0) term else -term;
        }
    }
    assert(std.math.isFinite(total));
    return total;
}

/// The brick sum over `abcd`, `Σₖ ±⟨P(|sₖ|, ρ)⟩`: the brick primitive when
/// every corner is within `reach`; otherwise a far corner is
/// `axialSeries`, a near one `brickAxial` less the constant it carries,
/// read at `reach` where both forms hold.
fn brickSum(k: Corners, abcd: f64) f64 {
    assert(abcd > 0.0);
    var far = false;
    for (k.s) |sk| far = far or @abs(sk) > k.reach;
    var total: f64 = 0.0;
    if (!far) {
        for (k.s, 0..) |sk, i| total += if (i % 2 == 0) brickAxial(k, sk) else -brickAxial(k, sk);
        return total / abcd;
    }
    const ln_gmd = lnGmdSum(k) / abcd;
    const moments = rhoMoments(k);
    const carried = brickAxial(k, k.reach) / abcd - axialSeries(k.reach, ln_gmd, moments);
    for (k.s, 0..) |sk, i| {
        const term = if (@abs(sk) > k.reach) axialSeries(@abs(sk), ln_gmd, moments) else brickAxial(k, sk) / abcd - carried;
        total += if (i % 2 == 0) term else -term;
    }
    assert(std.math.isFinite(total));
    return total;
}

/// `⟨P(u, ρ)⟩` for `u` past every `ρ`: `u(ln 2u − ⟨ln ρ⟩ − 1) − ⟨ρ²⟩/(4u) +
/// ⟨ρ⁴⟩/(32u³) − ⟨ρ⁶⟩/(96u⁵) + 5⟨ρ⁸⟩/(1024u⁷)`, `P`'s expansion in `ρ/u`
/// averaged over the cross-sections.
fn axialSeries(u: f64, ln_gmd: f64, m: [5]f64) f64 {
    assert(u > 0.0);
    const uu = u * u;
    const out = u * (@log(2.0 * u) - ln_gmd - 1.0) - m[1] / (4.0 * u) +
        (m[2] / (32.0 * u) - m[3] / (96.0 * u * uu) + 5.0 * m[4] / (1024.0 * uu * uu * u)) / uu;
    assert(std.math.isFinite(out));
    return out;
}

/// `abcd ⟨ln ρ⟩` over the two cross-sections: `gmdPrimitive` at the
/// corners with signs `+ − + −` each way (Gray's rectangle GMD, two
/// rectangles).
fn lnGmdSum(k: Corners) f64 {
    var total: f64 = 0.0;
    for (k.q, 0..) |qi, i| {
        for (k.r, 0..) |rj, j| {
            const term = gmdPrimitive(qi, rj);
            total += if ((i + j) % 2 == 0) term else -term;
        }
    }
    assert(std.math.isFinite(total));
    assert(k.reach > 0.0);
    return total;
}

/// `F` with `∂⁴F/∂x²∂y² = ln √(x² + y²)`, up to terms its differences
/// cancel: `(x³y atan(y/x) + xy³ atan(x/y))/6 − 25x²y²/48 + (6x²y² − x⁴ −
/// y⁴) ln(x² + y²)/48`.
fn gmdPrimitive(x: f64, y: f64) f64 {
    const xx = x * x;
    const yy = y * y;
    var out = -25.0 * xx * yy / 48.0;
    if (x != 0.0 and y != 0.0) out += (xx * x * y * std.math.atan(y / x) + x * yy * y * std.math.atan(x / y)) / 6.0;
    if (xx + yy > 0.0) out += (6.0 * xx * yy - xx * xx - yy * yy) * @log(xx + yy) / 48.0;
    assert(std.math.isFinite(out));
    assert(out == out);
    return out;
}

/// `⟨ρ²ⁿ⟩`, `n = 0..4`, `ρ² = X² + Y²` with `X` and `Y` independent.
fn rhoMoments(k: Corners) [5]f64 {
    const x = differenceMoments(k.centres[0], k.sides[0], k.sides[1]);
    const y = differenceMoments(k.centres[1], k.sides[2], k.sides[3]);
    var out: [5]f64 = undefined;
    for (0..5) |n| {
        var acc: f64 = 0.0;
        for (0..n + 1) |i| acc += binomial[n][i] * x[i] * y[n - i];
        out[n] = acc;
    }
    assert(out[0] == 1.0);
    assert(out[4] >= 0.0);
    return out;
}

/// `⟨X²ⁿ⟩`, `n = 0..4`, of `X = centre + V₂ − V₁`, `V₁` and `V₂` uniform
/// and centred on sides `s1` and `s2`: binomial sums of positive terms.
fn differenceMoments(centre: f64, s1: f64, s2: f64) [5]f64 {
    assert(s1 > 0.0 and s2 > 0.0);
    var v1: [5]f64 = undefined;
    var v2: [5]f64 = undefined;
    var c2n: [5]f64 = undefined;
    var h1: f64 = 1.0;
    var h2: f64 = 1.0;
    var cp: f64 = 1.0;
    for (0..5) |n| {
        const odd: f64 = @floatFromInt(2 * n + 1);
        v1[n] = h1 / odd;
        v2[n] = h2 / odd;
        c2n[n] = cp;
        h1 *= 0.25 * s1 * s1;
        h2 *= 0.25 * s2 * s2;
        cp *= centre * centre;
    }
    var w: [5]f64 = undefined;
    var out: [5]f64 = undefined;
    for (0..5) |n| {
        var acc_w: f64 = 0.0;
        for (0..n + 1) |i| acc_w += binomial[2 * n][2 * i] * v2[i] * v1[n - i];
        w[n] = acc_w;
        var acc_x: f64 = 0.0;
        for (0..n + 1) |i| acc_x += binomial[2 * n][2 * i] * c2n[n - i] * w[i];
        out[n] = acc_x;
    }
    assert(out[0] == 1.0);
    return out;
}

// ---- tests ----

/// A thin filament: a 1e-12 cross-section is a line to 3e-10 at these
/// millimetre lengths (the brick sum differs from the line closed form by
/// the section's mean distance over the length); the brick tests use fat
/// sections.
fn fil(a: Vec3, b: Vec3) Filament {
    return .init(a, b, 1e-12, 1e-12);
}

fn offset(wd: Vec3, hd: Vec3, i: usize, j: usize, nsub: f64, w: f64, t: f64) Vec3 {
    const fi: f64 = @floatFromInt(i);
    const fj: f64 = @floatFromInt(j);
    return wd * @as(Vec3, @splat(((fi + 0.5) / nsub - 0.5) * w)) + hd * @as(Vec3, @splat(((fj + 0.5) / nsub - 0.5) * t));
}

test "collinear touching matches closed form" {
    // Oracle: closed form, the mutual inductance of two touching collinear
    // filaments, M = (µ₀/4π)[(l+m)ln(l+m) − l·ln l − m·ln m], to 1e-9.
    const l = 1e-3;
    const m = 2e-3;
    const got = mutual(fil(.{ 0, 0, 0 }, .{ l, 0, 0 }), fil(.{ l, 0, 0 }, .{ l + m, 0, 0 }));
    const exact = mu0_over_4pi * ((l + m) * @log(l + m) - l * @log(l) - m * @log(m));
    try std.testing.expect(@abs((got - exact) / exact) < 1e-9);
}

test "perpendicular mutual is zero" {
    // Oracle: closed form. The Neumann integral carries the factor `dir1 . dir2`,
    // which is exactly 0 for perpendicular filaments.
    try std.testing.expectEqual(@as(f64, 0.0), mutual(fil(.{ 0, 0, 0 }, .{ 1e-3, 0, 0 }), fil(.{ 2e-3, 1e-4, 0 }, .{ 2e-3, 1.1e-3, 0 })));
}

test "touching elbow quadrature accuracy" {
    // Oracle: differential against a 16 x 16 subdivision of the pair, which
    // converges on the singular corner, to 2 %.
    const l = 1e-3;
    const c = std.math.sqrt1_2;
    const f1 = fil(.{ -l, 0, 0 }, .{ 0, 0, 0 });
    const f2 = fil(.{ 0, 0, 0 }, .{ l * c, l * c, 0 });
    const nsub = 16;
    var refv: f64 = 0.0;
    const d1 = f1.b - f1.a;
    const d2 = f2.b - f2.a;
    for (0..nsub) |i| {
        const fi: f64 = @floatFromInt(i);
        const a1 = f1.a + d1 * @as(Vec3, @splat(fi / nsub));
        const b1 = f1.a + d1 * @as(Vec3, @splat((fi + 1) / nsub));
        for (0..nsub) |j| {
            const fj: f64 = @floatFromInt(j);
            const a2 = f2.a + d2 * @as(Vec3, @splat(fj / nsub));
            const b2 = f2.a + d2 * @as(Vec3, @splat((fj + 1) / nsub));
            refv += mutualQuadrature(.init(a1, b1, f1.w, f1.t), .init(a2, b2, f2.w, f2.t));
        }
    }
    try std.testing.expect(@abs((mutual(f1, f2) - refv) / refv) < 0.02);
}

test "brick matches centerline when far" {
    // Oracle: law: at a separation 250 times the width the cross-section no
    // longer matters, so the brick formula equals the centreline formula to
    // 1e-5.
    const f1 = Filament.init(.{ 0, 0, 0 }, .{ 1e-3, 0, 0 }, 2e-5, 1e-5);
    const f2 = Filament.init(.{ 0, 5e-3, 0 }, .{ 1e-3, 5e-3, 0 }, 2e-5, 1e-5);
    const brick = mutualBrick(f1, f2).?;
    const line = mutualParallel(f1, f2);
    try std.testing.expect(@abs((brick - line) / line) < 1e-5);
}

test "brick matches cross section subdivision" {
    // Oracle: differential against the uniform-current definition of M: the
    // average of centreline mutuals over a 16 x 16 subdivision of each
    // cross-section, to 0.2 %; and the centreline formula alone is worse.
    const w = 2e-5;
    const t = 1e-5;
    const f1 = Filament.init(.{ 0, 0, 0 }, .{ 1e-3, 0, 0 }, w, t);
    const wd = f1.wdir;
    const hd = normalized(cross(f1.dir(), wd));
    // Side-by-side touching: centre-to-centre = w along the width direction.
    const shift = wd * @as(Vec3, @splat(w));
    const f2: Filament = .{ .a = f1.a + shift, .b = f1.b + shift, .w = w, .t = t, .wdir = wd };
    const nsub = 16;
    var refv: f64 = 0.0;
    for (0..nsub) |i1_| for (0..nsub) |j1_| {
        const o1 = offset(wd, hd, i1_, j1_, nsub, w, t);
        for (0..nsub) |i2_| for (0..nsub) |j2_| {
            const o2 = offset(wd, hd, i2_, j2_, nsub, w, t);
            refv += mutualParallel(.init(f1.a + o1, f1.b + o1, 1e-12, 1e-12), .init(f2.a + o2, f2.b + o2, 1e-12, 1e-12));
        };
    };
    refv /= nsub * nsub * nsub * nsub;
    const brick = mutualBrick(f1, f2).?;
    const line = mutualParallel(f1, f2);
    try std.testing.expect(@abs((brick - refv) / refv) < 2e-3);
    try std.testing.expect(@abs(brick - refv) < @abs(line - refv));
}

test "a 100 µm wire is about 0.11 nH" {
    // Oracle: the Rust doc example: a 100 µm wire, 1 µm wide and 0.5 µm
    // thick, reads 1.08e-10 H to 1e-12.
    try std.testing.expect(@abs(selfInductanceBar(100e-6, 1e-6, 0.5e-6) - 1.08e-10) < 0.01e-10);
}

test "a 10 x 1 x 0.1 um bar's exact self term is FastHenry's" {
    // Oracle: FastHenry 3.0.1, recorded: one 10 um segment, w=1 h=0.1,
    // sigma=100 S/um, `-s ludecomp -m direct` at 1 MHz with 1, 3 and 9
    // filaments a side, printed Im Z = 4.31247e-05 Ohm at all three, so
    // 6.86350 pH to its six digits; Grover and Rosa's closed form reads
    // 0.2 % under it.
    const want = 4.31247e-5 / (2.0 * std.math.pi * 1e6);
    const got = selfInductance(.init(.{ 0, 0, 0 }, .{ 10e-6, 0, 0 }, 1e-6, 0.1e-6));
    try std.testing.expect(@abs(got - want) / want < 1e-5);
    try std.testing.expect(@abs(selfInductanceBar(10e-6, 1e-6, 0.1e-6) - want) / want > 1e-3);
}

test "the brick and the series agree where the self term changes formula" {
    // Oracle: differential between two derivations of one integral: the
    // Hoer-Love brick sum (six-fold antiderivative) and the expansion in
    // rho/l with the rectangle's mean distances (no antiderivative), at the
    // switch length and a quarter either side, for cross-sections from
    // 1 : 1 to 100 : 1, to 1e-8.
    for ([_][2]f64{ .{ 1e-6, 1e-6 }, .{ 1e-6, 0.1e-6 }, .{ 0.14e-6, 0.36e-6 }, .{ 10e-6, 0.1e-6 } }) |s| {
        for ([_]f64{ 0.75, 1.0, 1.25 }) |k| {
            const l = k * series_lengths * (s[0] + s[1]);
            const brick = mu0_over_4pi * brickToBrick(0.0, s[0], s[0], 0.0, s[1], s[1], 0.0, l, l) / ((s[0] * s[1]) * (s[0] * s[1]));
            const series = selfInductanceSeries(l, s[0], s[1]);
            try std.testing.expect(@abs(series - brick) / brick < 1e-8);
        }
    }
}

test "a long bar's self term holds an independent integral's digits" {
    // Oracle: independent reference: the Neumann integral reduced to 2-D
    // over the cross-section difference, filament mutual in closed form,
    // Gauss-Legendre at 80, 160 and 320 points, converged to the nine
    // decimals shown (pH, w = 1 um, t = 0.1 um); to 1e-10, the reference's
    // rounding and the series' measured 4e-13 under it, the brick form's
    // measured loss (2e-9 at 40 um, 5e-8 at 100 um, 3e-4 at 1000 um) over it.
    const cases = [_][2]f64{ .{ 40, 38.344434167 }, .{ 100, 114.085782631 }, .{ 1000, 1600.766322458 }, .{ 10000, 20612.224138191 } };
    for (cases) |c| {
        const got = selfInductanceExact(c[0] * 1e-6, 1e-6, 0.1e-6) * 1e12;
        try std.testing.expect(@abs(got - c[1]) / c[1] < 1e-10);
    }
}

test "a long close pair's brick mutual holds an independent integral's digits" {
    // Oracle: independent reference: the Neumann integral reduced to 2-D
    // over the trapezoid densities of the two cross-sections' differences,
    // the line pair's mutual in closed form, tanh-sinh at 30 digits (it
    // meets a 40-digit brick sum to 2e-16), in pH; 1 um x 0.1 um bars side
    // by side 0, 0.1, 1 and 10 widths apart, a 0.25 um and a 0.5 um skin
    // piece touching, and a touching pair staggered half a length. To 5e-11,
    // five times the series form's measured 9e-12; 3e-8 ten widths apart,
    // where the near corners' brick terms cancel transversely (1.3e-8
    // measured; `mutual` takes the centreline form there). The brick form
    // alone lost 1e-7 at 100 um, 1e-3 at 1 mm and all digits at 10 mm.
    const lengths = [5]f64{ 1, 10, 100, 1000, 10000 };
    // m's near edge, j's width, m's width (um), m's axial start (lengths).
    const pairs = [6][4]f64{ .{ 1, 1, 1, 0 }, .{ 1.1, 1, 1, 0 }, .{ 2, 1, 1, 0 }, .{ 11, 1, 1, 0 }, .{ 0.25, 0.25, 0.5, 0 }, .{ 1, 1, 1, 0.5 } };
    const want = [6][5]f64{
        .{ 1.1075283869048755e-01, 4.4071159231101706e+00, 8.8378544564015101e+01, 1.3425062267936573e+03, 1.8028431011683620e+04 },
        .{ 9.8271927723442537e-02, 4.1836394115144362e+00, 8.5974482293150018e+01, 1.3182869931186367e+03, 1.7786059128459168e+04 },
        .{ 5.1059920441678189e-02, 3.0280210865558925e+00, 7.2936227623301392e+01, 1.1862991422046600e+03, 1.6464562886735956e+04 },
        .{ 9.0971122432114988e-03, 8.5892742343768524e-01, 4.0161623399700424e+01, 8.4293198047852661e+02, 1.3014749831624880e+04 },
        .{ 2.2409361960802551e-01, 6.2466686744536579e+00, 1.0784644192541084e+02, 1.5383019946549587e+03, 1.9987509939417454e+04 },
        .{ 9.8176521032497077e-02, 3.0649774095997682e+00, 5.3637554024243762e+01, 7.6663019454011021e+02, 9.9688866528456456e+03 },
    };
    const bounds = [6]f64{ 5e-11, 5e-11, 5e-11, 3e-8, 5e-11, 5e-11 };
    const u = 1e-6;
    for (pairs, want, bounds) |g, row, bound| {
        for (lengths, row) |l_um, pico| {
            const l = l_um * u;
            const yj = 0.5 * g[1] * u;
            const ym = (g[0] + 0.5 * g[2]) * u;
            const j = Filament.init(.{ 0, yj, 0.05 * u }, .{ l, yj, 0.05 * u }, g[1] * u, 0.1 * u);
            const m = Filament.init(.{ g[3] * l, ym, 0.05 * u }, .{ g[3] * l + l, ym, 0.05 * u }, g[2] * u, 0.1 * u);
            const got = (mutualBrick(j, m) orelse return error.TestUnexpectedResult) * 1e12;
            try std.testing.expect(@abs(got - pico) / pico < bound);
        }
    }
}

test "a square's mean distances are the published constants" {
    // Oracle: published values: a square's geometric mean distance from
    // itself is 0.44705 a (Grover 1946, table 1) and its mean distance
    // 0.521405 a (Ghosh 1951), to their printed digits.
    try std.testing.expect(@abs(@exp(rectLnGmd(2.0, 2.0)) - 2.0 * 0.44705) < 2e-5);
    try std.testing.expect(@abs(rectAmd(2.0, 2.0) - 2.0 * 0.521405) < 2e-6);
}

test "a bar's self term is two halves and their mutual, long or short" {
    // Oracle: law: uniform current is bilinear, so a bar of length 2l is
    // `2 L(l) + 2 M` with M the exact brick mutual of its two collinear
    // halves; at l = 6 (w + t) the halves are bricks and the whole a series
    // term, at l = 2 (w + t) all bricks; to 1e-9.
    const w = 1e-6;
    const t = 0.1e-6;
    for ([_]f64{ 2.0, 6.0 }) |k| {
        const l = k * (w + t);
        const half = Filament.init(.{ 0, 0, 0 }, .{ l, 0, 0 }, w, t);
        const next = Filament.init(.{ l, 0, 0 }, .{ 2 * l, 0, 0 }, w, t);
        const whole = selfInductanceExact(2 * l, w, t);
        const parts = 2.0 * selfInductance(half) + 2.0 * mutualBrick(half, next).?;
        try std.testing.expect(@abs(whole - parts) / whole < 1e-9);
    }
}
