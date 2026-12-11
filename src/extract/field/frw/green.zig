//! The cube's surface Green's function and its gradient, as sampling tables.
//! In: the cell count per face edge. Out: `Tables`, two alias samplers over
//! face cells: where Brownian motion from a cube's centre first leaves it
//! (`potential`), and the derivative of that density as the centre moves
//! along +z (`gradient`, signed). A walk step draws its exit point from the
//! first; a walk's first hop off the Gaussian surface draws from the second
//! (Le Coz and Iverson, "A stochastic algorithm for high speed capacitance
//! extraction in integrated circuits", Solid-State Electronics 35(7), 1992;
//! the tables as RWCap tabulates them, Yu et al., IEEE TCAD 32(3), 2013).
//!
//! Both come from the separable series of Laplace's equation in the unit
//! cube `[0,1]³` (centre `c`): with `γ = π√(m² + n²)`, `s_m = sin(mπ/2)`,
//! `c_n = cos(nπ/2)`, on the face `z = 1` in face coordinates `(x, y)`
//!
//!     P(x, y)      = Σ_{m,n odd} 2 s_m s_n sin(mπx) sin(nπy) / cosh(γ/2)
//!     ∂_z P(x, y)  = Σ_{m,n odd} 2 s_m s_n γ sin(mπx) sin(nπy) / sinh(γ/2)
//!
//! and on a side face, `y` along the face and `z` the coordinate along the
//! derivative's axis, `∂_z P = Σ_{m odd, n even} 2 s_m c_n nπ sin(mπy)
//! sin(nπz) / cosh(γ/2)`; the bottom face's is minus the top's. Every term
//! decays as `exp(−γ/2)`, so 22 odd orders reach double precision.
//!
//! A cell's mass is the series integrated over it exactly (`∫ sin = Δcos/mπ`).
//! Within a cell the point is drawn from the density's first-order Taylor
//! form `1 + s·u + t·v` (u, v the cell-local offsets in [−½, ½], the slopes
//! from the series' gradient at the cell centre), sampled exactly by
//! inverting its CDF. The table is then exact in each cell's mass and first
//! moments, so its error against the true density integrates to O(h⁴) on a
//! smooth function, h the cell edge; a uniform point in each cell would leave
//! O(h²) per hop (`tables moments` measures both).
//!
//! Contents:
//! - `pub const default_cells: u32`
//! - `pub const Tables = struct`, `Tables.init(gpa: Allocator, cells: u32) Allocator.Error!Tables`, `deinit`
//! - `pub const Sampler = struct`
//! - `pub const Exit = struct { point: [3]f64, sign: f64 }`
//! - `pub fn exitPoint(t: *const Tables, words: [4]u32) [3]f64`: an exit point, cube coordinates in [−1, 1]³
//! - `pub fn gradientPoint(t: *const Tables, words: [4]u32) Exit`: a first-hop exit point for the +z derivative and its sign

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const philox = @import("philox.zig");

/// Cells per face edge in production: 64, so a cell is 1/64 of the edge.
pub const default_cells: u32 = 64;

/// Two alias samplers and the gradient's normalisation, for the unit cube.
pub const Tables = struct {
    /// Cells per face edge (even: the side faces' gradient changes sign
    /// on the mid-line, a cell edge).
    cells: u32,
    /// One face's cells; every face is the same by symmetry.
    potential: Sampler,
    /// Six faces' cells: `+z`, `−z`, then the sides `+x`, `−x`, `+y`, `−y`.
    gradient: Sampler,
    /// `Σ |∂_z P|` over all six faces of the unit cube (side 1): the
    /// derivative of the exit density along +z integrates to `K·sign`.
    /// A cube of side `L` has `K / L`.
    gradient_norm: f64,

    /// Builds both tables from the series. Asserts `cells` even and in
    /// [2, 1024].
    pub fn init(gpa: Allocator, cells: u32) Allocator.Error!Tables {
        assert(cells % 2 == 0);
        assert(cells >= 2 and cells <= 1024);
        const per_face = cells * cells;
        var basis = try Basis.init(gpa, cells);
        defer basis.deinit(gpa);

        var p = try FaceSeries.init(gpa, per_face);
        defer p.deinit(gpa);
        basis.evaluate(.potential, &p);
        var top = try FaceSeries.init(gpa, per_face);
        defer top.deinit(gpa);
        basis.evaluate(.gradient_top, &top);
        var side = try FaceSeries.init(gpa, per_face);
        defer side.deinit(gpa);
        basis.evaluate(.gradient_side, &side);

        var potential = try Sampler.init(gpa, per_face, false);
        errdefer potential.deinit(gpa);
        try potential.fill(gpa, &.{&p}, &.{1.0});
        var gradient = try Sampler.init(gpa, 6 * per_face, true);
        errdefer gradient.deinit(gpa);
        try gradient.fill(gpa, &.{ &top, &top, &side, &side, &side, &side }, &.{ 1.0, -1.0, 1.0, 1.0, 1.0, 1.0 });
        var norm: f64 = 0.0;
        for (top.mass) |m| norm += 2.0 * @abs(m);
        for (side.mass) |m| norm += 4.0 * @abs(m);
        assert(norm > 0.0);
        return .{ .cells = cells, .potential = potential, .gradient = gradient, .gradient_norm = norm };
    }

    pub fn deinit(t: *Tables, gpa: Allocator) void {
        t.potential.deinit(gpa);
        t.gradient.deinit(gpa);
    }
};

/// A Vose alias table over cells, with each cell's density slopes.
/// Invariant: every column has `len` entries; `threshold[e]` is the
/// probability of keeping `e` scaled to 2⁶⁴, else `alias[e]` is taken.
pub const Sampler = struct {
    threshold: []u64,
    alias: []u32,
    /// The density in the cell is `∝ 1 + tilt_u·u + tilt_v·v`, `|tilt_u| +
    /// |tilt_v| ≤ 2` so it is never negative.
    tilt_u: []f64,
    tilt_v: []f64,
    /// `+1` or `−1` per cell for a signed density; empty for a positive one.
    sign: []f64,

    fn init(gpa: Allocator, len: u32, signed: bool) Allocator.Error!Sampler {
        assert(len > 0);
        const s: Sampler = .{
            .threshold = try gpa.alloc(u64, len),
            .alias = try gpa.alloc(u32, len),
            .tilt_u = try gpa.alloc(f64, len),
            .tilt_v = try gpa.alloc(f64, len),
            .sign = try gpa.alloc(f64, if (signed) len else 0),
        };
        assert(s.alias.len == len);
        return s;
    }

    fn deinit(s: *Sampler, gpa: Allocator) void {
        gpa.free(s.threshold);
        gpa.free(s.alias);
        gpa.free(s.tilt_u);
        gpa.free(s.tilt_v);
        gpa.free(s.sign);
    }

    /// Fills the table from `faces[f]` scaled by `scale[f]`, face after face:
    /// the masses' magnitudes for the alias, their signs, the slopes.
    fn fill(s: *Sampler, gpa: Allocator, faces: []const *const FaceSeries, scale: []const f64) Allocator.Error!void {
        assert(faces.len == scale.len);
        const per_face = faces[0].mass.len;
        assert(faces.len * per_face == s.alias.len);
        const weight = try gpa.alloc(f64, s.alias.len);
        defer gpa.free(weight);
        for (faces, scale, 0..) |face, k, f| {
            for (0..per_face) |c| {
                const e = f * per_face + c;
                weight[e] = @abs(face.mass[c]);
                if (s.sign.len > 0) s.sign[e] = if (face.mass[c] * k < 0.0) -1.0 else 1.0;
                var tu = face.slope_u[c];
                var tv = face.slope_v[c];
                // A cell where the density falls to zero on its edge can ask
                // for a slope past 2; scaled back, it stays non-negative.
                const total = @abs(tu) + @abs(tv);
                if (total > 2.0) {
                    tu *= 2.0 / total;
                    tv *= 2.0 / total;
                }
                s.tilt_u[e] = tu;
                s.tilt_v[e] = tv;
            }
        }
        try vose(gpa, weight, s.threshold, s.alias);
    }

    /// One entry drawn with probability ∝ its weight, and the 64-bit
    /// fraction left over for nothing else (the alias coin consumed it).
    fn draw(s: *const Sampler, lo: u32, hi: u32) u32 {
        const x = (@as(u64, hi) << 32) | lo;
        const product = @as(u128, x) * s.alias.len;
        const column: u32 = @intCast(product >> 64);
        const coin: u64 = @truncate(product);
        assert(column < s.alias.len);
        return if (coin < s.threshold[column]) column else s.alias[column];
    }
};

/// A first-hop exit point and the sign of the gradient there.
pub const Exit = struct { point: [3]f64, sign: f64 };

/// Odd orders kept: `exp(−γ/2) < 1e-30` past them.
const orders: u32 = 45;

/// Which series a face holds.
const Series = enum { potential, gradient_top, gradient_side };

/// One face's series per cell: the exact cell mass and the density's
/// relative slopes at the cell centre, in units of the cell edge.
const FaceSeries = struct {
    mass: []f64,
    slope_u: []f64,
    slope_v: []f64,

    fn init(gpa: Allocator, len: u32) Allocator.Error!FaceSeries {
        const f: FaceSeries = .{ .mass = try gpa.alloc(f64, len), .slope_u = try gpa.alloc(f64, len), .slope_v = try gpa.alloc(f64, len) };
        assert(f.mass.len == len);
        return f;
    }

    fn deinit(f: *FaceSeries, gpa: Allocator) void {
        gpa.free(f.mass);
        gpa.free(f.slope_u);
        gpa.free(f.slope_v);
    }
};

/// `sin(mπx)` integrated over each cell and evaluated at each cell centre,
/// with its derivative, for orders 1..`orders`, row-major `[m][cell]`.
const Basis = struct {
    cells: u32,
    integral: []f64,
    centre: []f64,
    derivative: []f64,

    fn init(gpa: Allocator, cells: u32) Allocator.Error!Basis {
        const len = orders * cells;
        const b: Basis = .{ .cells = cells, .integral = try gpa.alloc(f64, len), .centre = try gpa.alloc(f64, len), .derivative = try gpa.alloc(f64, len) };
        const nf: f64 = @floatFromInt(cells);
        for (0..orders) |k| {
            const w = std.math.pi * @as(f64, @floatFromInt(k + 1));
            for (0..cells) |i| {
                const a = @as(f64, @floatFromInt(i)) / nf;
                const z = @as(f64, @floatFromInt(i + 1)) / nf;
                const mid = (a + z) / 2.0;
                b.integral[k * cells + i] = (@cos(w * a) - @cos(w * z)) / w;
                b.centre[k * cells + i] = @sin(w * mid);
                b.derivative[k * cells + i] = w * @cos(w * mid);
            }
        }
        assert(b.centre.len == len);
        return b;
    }

    fn deinit(b: *Basis, gpa: Allocator) void {
        gpa.free(b.integral);
        gpa.free(b.centre);
        gpa.free(b.derivative);
    }

    /// The series `kind` on one face: mass, value and gradient per cell,
    /// the slopes as `h · ∂F / F` at the cell centre.
    fn evaluate(b: *const Basis, kind: Series, out: *FaceSeries) void {
        const n = b.cells;
        assert(out.mass.len == n * n);
        const h = 1.0 / @as(f64, @floatFromInt(n));
        for (0..n) |i| {
            for (0..n) |j| {
                var mass: f64 = 0.0;
                var value: f64 = 0.0;
                var du: f64 = 0.0;
                var dv: f64 = 0.0;
                for (1..orders + 1) |m| {
                    for (1..orders + 1) |q| {
                        const a = coefficient(kind, m, q);
                        if (a == 0.0) continue;
                        const xm = (m - 1) * n + i;
                        const yq = (q - 1) * n + j;
                        mass += a * b.integral[xm] * b.integral[yq];
                        value += a * b.centre[xm] * b.centre[yq];
                        du += a * b.derivative[xm] * b.centre[yq];
                        dv += a * b.centre[xm] * b.derivative[yq];
                    }
                }
                const c = i * n + j;
                out.mass[c] = mass;
                out.slope_u[c] = if (value != 0.0) h * du / value else 0.0;
                out.slope_v[c] = if (value != 0.0) h * dv / value else 0.0;
            }
        }
    }
};

/// An exit point from the cube's centre, in cube coordinates `[−1, 1]³`
/// (scale by the half-side, add the centre). `words` are one Philox block.
pub fn exitPoint(t: *const Tables, words: [4]u32) [3]f64 {
    const per_face = t.cells * t.cells;
    // The alias column spans six faces' worth, so the face and the cell
    // come from one 64-bit draw: the face is the column's sixth.
    const x = (@as(u64, words[1]) << 32) | words[0];
    const product = @as(u128, x) * (6 * @as(u64, per_face));
    const index: u32 = @intCast(product >> 64);
    const coin: u64 = @truncate(product);
    const face = index / per_face;
    const column = index % per_face;
    const e = if (coin < t.potential.threshold[column]) column else t.potential.alias[column];
    const local = cellPoint(t.cells, e, t.potential.tilt_u[e], t.potential.tilt_v[e], words[2], words[3]);
    const p = facePoint(face, local);
    assert(@abs(p[0]) <= 1.0 and @abs(p[1]) <= 1.0);
    return p;
}

/// A first-hop exit point drawn ∝ `|∂_z P|`, and that derivative's sign
/// there; cube coordinates as `exitPoint`.
pub fn gradientPoint(t: *const Tables, words: [4]u32) Exit {
    const per_face = t.cells * t.cells;
    const e = t.gradient.draw(words[0], words[1]);
    const face = e / per_face;
    const local = cellPoint(t.cells, e % per_face, t.gradient.tilt_u[e], t.gradient.tilt_v[e], words[2], words[3]);
    const exit: Exit = .{ .point = facePoint(face, local), .sign = t.gradient.sign[e] };
    assert(@abs(exit.sign) == 1.0);
    return exit;
}

// ---- private ----

/// The series coefficient of `sin(mπx) sin(qπy)` (the header's three
/// series); zero for an order that does not appear.
fn coefficient(kind: Series, m: usize, q: usize) f64 {
    assert(m >= 1);
    assert(q >= 1);
    const mf: f64 = @floatFromInt(m);
    const qf: f64 = @floatFromInt(q);
    const gamma = std.math.pi * @sqrt(mf * mf + qf * qf);
    const sm = halfSine(m);
    return switch (kind) {
        .potential => if (m % 2 == 1 and q % 2 == 1) 2.0 * sm * halfSine(q) / std.math.cosh(gamma / 2.0) else 0.0,
        .gradient_top => if (m % 2 == 1 and q % 2 == 1) 2.0 * sm * halfSine(q) * gamma / std.math.sinh(gamma / 2.0) else 0.0,
        .gradient_side => if (m % 2 == 1 and q % 2 == 0) 2.0 * sm * halfCosine(q) * std.math.pi * qf / std.math.cosh(gamma / 2.0) else 0.0,
    };
}

/// `sin(mπ/2)` exactly: 0 for even `m`, ±1 for odd.
fn halfSine(m: usize) f64 {
    if (m % 2 == 0) return 0.0;
    return if ((m / 2) % 2 == 0) 1.0 else -1.0;
}

/// `cos(nπ/2)` exactly: 0 for odd `n`, ±1 for even.
fn halfCosine(n: usize) f64 {
    if (n % 2 == 1) return 0.0;
    return if ((n / 2) % 2 == 0) 1.0 else -1.0;
}

/// Vose's alias method (Vose, IEEE TSE 17(9), 1991) over `weight`, in a
/// fixed order so the table's bits are a function of the weights.
fn vose(gpa: Allocator, weight: []const f64, threshold: []u64, alias: []u32) Allocator.Error!void {
    const len = weight.len;
    assert(threshold.len == len);
    var total: f64 = 0.0;
    for (weight) |w| total += w;
    assert(total > 0.0);
    const scaled = try gpa.alloc(f64, len);
    defer gpa.free(scaled);
    const small = try gpa.alloc(u32, len);
    defer gpa.free(small);
    const large = try gpa.alloc(u32, len);
    defer gpa.free(large);
    var ns: usize = 0;
    var nl: usize = 0;
    for (weight, scaled, 0..) |w, *s, e| {
        s.* = w * @as(f64, @floatFromInt(len)) / total;
        if (s.* < 1.0) {
            small[ns] = @intCast(e);
            ns += 1;
        } else {
            large[nl] = @intCast(e);
            nl += 1;
        }
    }
    while (ns > 0 and nl > 0) {
        ns -= 1;
        const l = small[ns];
        const g = large[nl - 1];
        threshold[l] = probabilityBits(scaled[l]);
        alias[l] = g;
        scaled[g] = (scaled[g] + scaled[l]) - 1.0;
        if (scaled[g] < 1.0) {
            nl -= 1;
            small[ns] = g;
            ns += 1;
        }
    }
    // What is left holds probability one, up to rounding.
    for (large[0..nl]) |g| {
        threshold[g] = std.math.maxInt(u64);
        alias[g] = g;
    }
    for (small[0..ns]) |l| {
        threshold[l] = std.math.maxInt(u64);
        alias[l] = l;
    }
}

/// `p` in [0, 1] as a 64-bit threshold: a uniform 64-bit coin below it has
/// probability `p` to 2⁻⁶⁴.
fn probabilityBits(p: f64) u64 {
    if (!(p > 0.0)) return 0;
    if (p >= 1.0) return std.math.maxInt(u64);
    return @intFromFloat(p * 18446744073709551616.0);
}

/// A point in cell `c` of a face, drawn from `1 + s·u + t·v` by inverting
/// the marginal CDF of `u`, then the conditional of `v`; face coordinates in
/// [0, 1]².
fn cellPoint(cells: u32, c: u32, s: f64, t: f64, word_u: u32, word_v: u32) [2]f64 {
    const i = c / cells;
    const j = c % cells;
    const wu = linearInverse(s, philox.unit(word_u));
    // Given u, `v`'s density is `1 + t'·v` with `t' = t / (1 + s·u)`.
    const wv = linearInverse(t / (1.0 + s * (wu - 0.5)), philox.unit(word_v));
    const h = 1.0 / @as(f64, @floatFromInt(cells));
    return .{ (@as(f64, @floatFromInt(i)) + wu) * h, (@as(f64, @floatFromInt(j)) + wv) * h };
}

/// The inverse CDF of the density `1 + s·(w − ½)` on [0, 1] at `xi`:
/// the root of `(s/2)w² + (1 − s/2)w = xi` in the form that keeps its
/// precision as `s → 0`. Asserts `|s| ≤ 2` (the density non-negative).
fn linearInverse(s: f64, xi: f64) f64 {
    assert(@abs(s) <= 2.0 + 1e-12);
    const b = 1.0 - s / 2.0;
    const w = 2.0 * xi / (b + @sqrt(@max(b * b + 2.0 * s * xi, 0.0)));
    assert(w >= 0.0);
    return @min(w, 1.0);
}

/// Face-local `(x, y)` in [0, 1]² on face `face` as cube coordinates in
/// [−1, 1]³; faces in `Tables.gradient`'s order, `y` along z on a side face.
fn facePoint(face: u32, local: [2]f64) [3]f64 {
    const a = 2.0 * local[0] - 1.0;
    const b = 2.0 * local[1] - 1.0;
    return switch (face) {
        0 => .{ a, b, 1.0 },
        1 => .{ a, b, -1.0 },
        2 => .{ 1.0, a, b },
        3 => .{ -1.0, a, b },
        4 => .{ a, 1.0, b },
        5 => .{ a, -1.0, b },
        else => unreachable,
    };
}

// ---- tests ----

test "the exit density integrates to one sixth a face and the gradient to zero" {
    // Oracle: two laws of the harmonic measure. From the centre every face
    // is hit with probability 1/6 by symmetry, and moving the centre changes
    // no total probability, so the gradient's signed masses sum to zero.
    const gpa = std.testing.allocator;
    var basis = try Basis.init(gpa, 16);
    defer basis.deinit(gpa);
    var p = try FaceSeries.init(gpa, 256);
    defer p.deinit(gpa);
    basis.evaluate(.potential, &p);
    var top = try FaceSeries.init(gpa, 256);
    defer top.deinit(gpa);
    basis.evaluate(.gradient_top, &top);
    var side = try FaceSeries.init(gpa, 256);
    defer side.deinit(gpa);
    basis.evaluate(.gradient_side, &side);
    var face: f64 = 0.0;
    for (p.mass) |m| face += m;
    try std.testing.expectApproxEqAbs(1.0 / 6.0, face, 1e-14);
    var top_sum: f64 = 0.0;
    for (top.mass) |m| top_sum += m;
    var side_sum: f64 = 0.0;
    for (side.mass) |m| side_sum += m;
    // Top minus bottom cancel; each side face is odd about its mid-line.
    try std.testing.expectApproxEqAbs(0.0, side_sum, 1e-14);
    try std.testing.expect(top_sum > 0.0);
}

test "the tables integrate harmonic functions to their value and derivative at the centre" {
    // Oracle: the mean-value property. For a harmonic f, the exit density
    // integrates f to f(centre), and the gradient table integrates it to
    // ∂_z f(centre). Each cell is integrated exactly against its tilted
    // density (its mass and first and second moments), so what is left is
    // the table's own error: none for the exit density on these f (every
    // face is the same, so the symmetric parts cancel to round-off), and
    // O(h⁴) for the gradient of z: halving the cell must cut it by more
    // than 8 (a uniform point per cell would give 4), and at 32 cells a face
    // it is under 1e-5 of the derivative.
    const gpa = std.testing.allocator;
    const Harmonic = struct {
        fn f(k: usize, p: [3]f64) f64 {
            return switch (k) {
                0 => 1.0,
                1 => p[2],
                2 => p[0] * p[0] - p[2] * p[2],
                3 => p[0] * p[2],
                else => p[2] * p[2] - p[1] * p[1],
            };
        }
        const value = [_]f64{ 1.0, 0.0, 0.0, 0.0, 0.0 };
        // ∂_z at the centre of [−1,1]³, scaled to the unit cube's side:
        // the tables are for side 1, coordinates here for side 2.
        const dz = [_]f64{ 0.0, 2.0, 0.0, 0.0, 0.0 };
    };
    var err: [2]f64 = undefined;
    for ([_]u32{ 16, 32 }, 0..) |cells, r| {
        var t = try Tables.init(gpa, cells);
        defer t.deinit(gpa);
        for (0..5) |k| {
            try std.testing.expectApproxEqAbs(Harmonic.value[k], integrate(&t, &t.potential, 6, k, Harmonic.f), 1e-12);
            if (k != 1) try std.testing.expectApproxEqAbs(Harmonic.dz[k], integrate(&t, &t.gradient, 1, k, Harmonic.f) * t.gradient_norm, 1e-12);
        }
        err[r] = @abs(integrate(&t, &t.gradient, 1, 1, Harmonic.f) * t.gradient_norm - 2.0);
    }
    try std.testing.expect(err[1] < 1e-5 * 2.0);
    try std.testing.expect(err[0] / err[1] > 8.0);
}

test "the tilted cell density matches the series pointwise at random points, to O(h²)" {
    // Oracle: the series summed directly at a point (`pointSeries`, its own
    // loop over orders, not the tables' cell integrals). The table's
    // density at a point is its cell's mass times the tilt; its error is the
    // Taylor remainder, O(h²): halving the cell cuts the mean error over
    // 2000 random points by about four (3 to 6 accepted), and at 64 cells it
    // is under 1e-3 of the peak.
    const gpa = std.testing.allocator;
    var mean: [2]f64 = .{ 0.0, 0.0 };
    for ([_]u32{ 32, 64 }, 0..) |cells, r| {
        var t = try Tables.init(gpa, cells);
        defer t.deinit(gpa);
        var rng = std.Random.DefaultPrng.init(1234);
        for (0..2000) |_| {
            const x = rng.random().float(f64);
            const y = rng.random().float(f64);
            mean[r] += @abs(tableDensity(&t, x, y) - pointSeries(.potential, x, y)) / 2000.0;
        }
    }
    const peak = pointSeries(.potential, 0.5, 0.5);
    try std.testing.expect(mean[1] < 1e-3 * peak);
    try std.testing.expect(mean[0] / mean[1] > 3.0);
    try std.testing.expect(mean[0] / mean[1] < 6.0);
}

test "drawn exit points land on the cube's surface and every face equally often" {
    // Oracle: symmetry. Each face is hit with probability 1/6; over 60000
    // draws each face's count is within 6 standard deviations (sqrt(n p
    // (1 − p)) ≈ 91) of 10000, and every point lies on a face.
    const gpa = std.testing.allocator;
    var t = try Tables.init(gpa, 16);
    defer t.deinit(gpa);
    var count: [6]u32 = @splat(0);
    const key = philox.keyOf(9, 1);
    for (0..60000) |i| {
        const p = exitPoint(&t, philox.block(.{ @intCast(i), 0, 0, 0 }, key));
        var on: u32 = 0;
        for (0..3) |a| {
            if (p[a] == 1.0) count[2 * a] += 1;
            if (p[a] == -1.0) count[2 * a + 1] += 1;
            if (@abs(p[a]) == 1.0) on += 1;
        }
        try std.testing.expectEqual(1, on);
    }
    for (count) |c| try std.testing.expect(@abs(@as(f64, @floatFromInt(c)) - 10000.0) < 6.0 * 91.3);
}

/// `∫ f · density` over the table's cells, each cell integrated exactly
/// against its tilted density (quadratic `f`), the face count `faces`
/// repeating a one-face table by symmetry. Signed when the table is.
fn integrate(t: *const Tables, s: *const Sampler, faces: u32, k: usize, f: fn (usize, [3]f64) f64) f64 {
    const per_face = t.cells * t.cells;
    const len: u32 = @intCast(s.alias.len);
    // Recover each entry's probability from the alias table.
    var prob = std.testing.allocator.alloc(f64, len) catch unreachable;
    defer std.testing.allocator.free(prob);
    @memset(prob, 0.0);
    for (0..len) |e| {
        const keep = @as(f64, @floatFromInt(s.threshold[e])) / 18446744073709551616.0;
        prob[e] += keep / @as(f64, @floatFromInt(len));
        prob[s.alias[e]] += (1.0 - keep) / @as(f64, @floatFromInt(len));
    }
    const h = 1.0 / @as(f64, @floatFromInt(t.cells));
    var total: f64 = 0.0;
    for (0..faces) |rep| {
        for (0..len) |e| {
            const face: u32 = if (faces == 6) @intCast(rep) else @intCast(e / per_face);
            const c: u32 = @intCast(e % per_face);
            const ci: f64 = @floatFromInt(c / t.cells);
            const cj: f64 = @floatFromInt(c % t.cells);
            // E[u] = s/12, E[v] = t/12, E[u²] = E[v²] = 1/12, E[uv] = 0 for
            // the density 1 + s·u + t·v on [−½, ½]²; f is quadratic, so its
            // expectation is f at the mean plus half its curvature times the
            // variance, taken here by finite differences on the cell.
            const mu = (ci + 0.5 + s.tilt_u[e] / 12.0) * h;
            const mv = (cj + 0.5 + s.tilt_v[e] / 12.0) * h;
            const var_u = (1.0 / 12.0 - (s.tilt_u[e] / 12.0) * (s.tilt_u[e] / 12.0)) * h * h;
            const var_v = (1.0 / 12.0 - (s.tilt_v[e] / 12.0) * (s.tilt_v[e] / 12.0)) * h * h;
            const d: f64 = 1e-3;
            const f0 = f(k, facePoint(face, .{ mu, mv }));
            const fuu = (f(k, facePoint(face, .{ mu + d, mv })) - 2.0 * f0 + f(k, facePoint(face, .{ mu - d, mv }))) / (d * d);
            const fvv = (f(k, facePoint(face, .{ mu, mv + d })) - 2.0 * f0 + f(k, facePoint(face, .{ mu, mv - d }))) / (d * d);
            // The covariance of u and v under the tilt is −s·t/144, and f's
            // mixed term on a face is at most the product of two coordinates.
            const cov = -(s.tilt_u[e] * s.tilt_v[e] / 144.0) * h * h;
            const fuv = (f(k, facePoint(face, .{ mu + d, mv + d })) - f(k, facePoint(face, .{ mu + d, mv - d })) - f(k, facePoint(face, .{ mu - d, mv + d })) + f(k, facePoint(face, .{ mu - d, mv - d }))) / (4.0 * d * d);
            const expect_f = f0 + 0.5 * fuu * var_u + 0.5 * fvv * var_v + fuv * cov;
            const sign: f64 = if (s.sign.len > 0) s.sign[e] else 1.0;
            total += prob[e] * sign * expect_f / @as(f64, @floatFromInt(faces));
        }
    }
    return total;
}

/// The series `kind` summed at the face point `(x, y)` directly.
fn pointSeries(kind: Series, x: f64, y: f64) f64 {
    var sum: f64 = 0.0;
    for (1..orders + 1) |m| {
        for (1..orders + 1) |q| {
            const a = coefficient(kind, m, q);
            if (a == 0.0) continue;
            sum += a * @sin(std.math.pi * @as(f64, @floatFromInt(m)) * x) * @sin(std.math.pi * @as(f64, @floatFromInt(q)) * y);
        }
    }
    return sum;
}

/// The potential table's density at face point `(x, y)`: the cell's
/// probability (recovered from the alias table, times 1/6 for the face)
/// over its area, times its tilt.
fn tableDensity(t: *const Tables, x: f64, y: f64) f64 {
    const n = t.cells;
    const nf: f64 = @floatFromInt(n);
    const i: u32 = @min(@as(u32, @intFromFloat(x * nf)), n - 1);
    const j: u32 = @min(@as(u32, @intFromFloat(y * nf)), n - 1);
    const c = i * n + j;
    const s = &t.potential;
    const len = s.alias.len;
    var prob: f64 = 0.0;
    for (0..len) |e| {
        const keep = @as(f64, @floatFromInt(s.threshold[e])) / 18446744073709551616.0;
        if (e == c) prob += keep / @as(f64, @floatFromInt(len));
        if (s.alias[e] == c) prob += (1.0 - keep) / @as(f64, @floatFromInt(len));
    }
    const u = x * nf - @as(f64, @floatFromInt(i)) - 0.5;
    const v = y * nf - @as(f64, @floatFromInt(j)) - 0.5;
    return prob / 6.0 * nf * nf * (1.0 + s.tilt_u[c] * u + s.tilt_v[c] * v);
}
