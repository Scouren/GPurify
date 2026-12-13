//! A multi-port impedance sweep checked and turned into scattering
//! parameters. In: `Z(f)`, `ports × ports` per frequency. Out: whether it
//! is reciprocal (`Z = Zᵀ`) and passive (the Hermitian part of `Z`
//! positive semi-definite), with the worst frequency and value when not;
//! and `S = (Z − Z₀I)(Z + Z₀I)⁻¹` for a real reference impedance `Z₀`
//! (Kurokawa 1965, power waves with a real reference reduce to this).
//!
//! A reciprocal `Z` has `Re Z` as its Hermitian part, so passivity is the
//! smallest eigenvalue of the real symmetric `Re Z` (cyclic Jacobi,
//! Golub and Van Loan §8.5) being no less than `−tolerance` times its
//! largest magnitude: round-off on a passive solve sits there, a
//! non-passive model well below.
//!
//! Contents:
//! - `pub const tolerance: f64`
//! - `pub const Worst = struct { frequency: usize, value: f64 }`
//! - `pub const Error = error{ NotReciprocal, NotPassive, Singular } || Allocator.Error`
//! - `pub fn checkInto(gpa: Allocator, z: []const Complex, ports: usize, worst: *Worst) Error!void`
//! - `pub fn scatteringInto(gpa: Allocator, z: []const Complex, ports: usize, z0_ohm: f64, s: []Complex) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Complex = @import("solve.zig").Complex;

/// Relative round-off allowed in reciprocity and passivity: the dense
/// solves' residual on matrices of a few thousand filaments is far below.
pub const tolerance: f64 = 1e-9;

/// Where a check failed: the frequency's index and, for passivity, the
/// smallest eigenvalue of `Re Z` (Ω); for reciprocity the largest
/// `|Z_ij − Z_ji|` over the largest `|Z|`.
pub const Worst = struct { frequency: usize = 0, value: f64 = 0 };

/// `NotReciprocal`: some `|Z_ij − Z_ji|` exceeds `tolerance` of the largest
/// entry at a frequency. `NotPassive`: `Re Z` has an eigenvalue below
/// `−tolerance` of its largest magnitude at a frequency. `Singular`:
/// `Z + Z₀I` has no inverse at a frequency. `Worst` names the frequency.
pub const Error = error{ NotReciprocal, NotPassive, Singular } || Allocator.Error;

/// Checks every `ports × ports` block of `z` (row-major, one block per
/// frequency) for reciprocity, then passivity; on failure `worst` names the
/// worst frequency of the failing check and its value, else the smallest
/// eigenvalue anywhere. Asserts `z` holds whole blocks.
pub fn checkInto(gpa: Allocator, z: []const Complex, ports: usize, worst: *Worst) Error!void {
    assert(ports >= 1);
    assert(z.len % (ports * ports) == 0);
    const blocks = z.len / (ports * ports);
    var off_worst: Worst = .{ .value = -1.0 };
    for (0..blocks) |k| {
        const block = z[k * ports * ports ..][0 .. ports * ports];
        var largest: f64 = 0.0;
        for (block) |e| largest = @max(largest, e.norm());
        for (0..ports) |i| for (i + 1..ports) |j| {
            const off = block[i * ports + j].sub(block[j * ports + i]).norm() / largest;
            if (off > off_worst.value) off_worst = .{ .frequency = k, .value = off };
        };
    }
    if (off_worst.value > tolerance) {
        worst.* = off_worst;
        return error.NotReciprocal;
    }
    const sym = try gpa.alloc(f64, ports * ports);
    defer gpa.free(sym);
    var low_any: Worst = .{ .value = std.math.inf(f64) };
    var low_bad: ?Worst = null;
    for (0..blocks) |k| {
        const block = z[k * ports * ports ..][0 .. ports * ports];
        var largest: f64 = 0.0;
        for (0..ports) |i| for (0..ports) |j| {
            sym[i * ports + j] = (block[i * ports + j].re + block[j * ports + i].re) / 2.0;
            largest = @max(largest, @abs(sym[i * ports + j]));
        };
        const least = smallestEigenvalue(sym, ports);
        if (least < low_any.value) low_any = .{ .frequency = k, .value = least };
        if (least < -tolerance * largest and (low_bad == null or least < low_bad.?.value)) low_bad = .{ .frequency = k, .value = least };
    }
    worst.* = low_bad orelse low_any;
    if (low_bad != null) return error.NotPassive;
}

/// `S = I − 2Z₀(Z + Z₀I)⁻¹`, which is `(Z − Z₀I)(Z + Z₀I)⁻¹`, block by block
/// into `s` (same shape as `z`). Asserts `z0_ohm` is positive and the
/// shapes agree. O(ports³) per frequency.
pub fn scatteringInto(gpa: Allocator, z: []const Complex, ports: usize, z0_ohm: f64, s: []Complex) Error!void {
    assert(z0_ohm > 0.0);
    assert(s.len == z.len and z.len % (ports * ports) == 0);
    const m = 2 * ports;
    const aug = try gpa.alloc(Complex, ports * m);
    defer gpa.free(aug);
    for (0..z.len / (ports * ports)) |k| {
        const block = z[k * ports * ports ..][0 .. ports * ports];
        // [Z + Z₀I | I] reduced to [I | (Z + Z₀I)⁻¹], partial pivoting.
        for (0..ports) |i| for (0..ports) |j| {
            aug[i * m + j] = block[i * ports + j];
            if (i == j) aug[i * m + j].re += z0_ohm;
            aug[i * m + ports + j] = if (i == j) .{ .re = 1, .im = 0 } else Complex.zero;
        };
        for (0..ports) |c| {
            var pivot = c;
            for (c + 1..ports) |r| {
                if (aug[r * m + c].norm() > aug[pivot * m + c].norm()) pivot = r;
            }
            if (aug[pivot * m + c].norm() == 0.0) return error.Singular;
            if (pivot != c) for (0..m) |j| std.mem.swap(Complex, &aug[c * m + j], &aug[pivot * m + j]);
            const d = aug[c * m + c];
            for (0..m) |j| aug[c * m + j] = aug[c * m + j].div(d);
            for (0..ports) |r| {
                if (r == c) continue;
                const factor = aug[r * m + c];
                for (0..m) |j| aug[r * m + j] = aug[r * m + j].sub(factor.mul(aug[c * m + j]));
            }
        }
        const out = s[k * ports * ports ..][0 .. ports * ports];
        for (0..ports) |i| for (0..ports) |j| {
            const inv = aug[i * m + ports + j];
            out[i * ports + j] = .{ .re = -2.0 * z0_ohm * inv.re, .im = -2.0 * z0_ohm * inv.im };
            if (i == j) out[i * ports + j].re += 1.0;
        };
    }
}

// ---- private ----

/// The smallest eigenvalue of the real symmetric `n × n` matrix `a`
/// (destroyed), by cyclic Jacobi rotations until the off-diagonal mass is
/// round-off of the diagonal, at most 64 sweeps.
fn smallestEigenvalue(a: []f64, n: usize) f64 {
    assert(a.len == n * n);
    assert(n >= 1);
    for (0..64) |_| {
        var off: f64 = 0.0;
        var diag: f64 = 0.0;
        for (0..n) |i| for (0..n) |j| {
            if (i == j) diag += a[i * n + j] * a[i * n + j] else off += a[i * n + j] * a[i * n + j];
        };
        if (off <= 1e-30 * diag or off == 0.0) break;
        for (0..n) |p| for (p + 1..n) |q| {
            const apq = a[p * n + q];
            if (apq == 0.0) continue;
            const theta = (a[q * n + q] - a[p * n + p]) / (2.0 * apq);
            const t = std.math.sign(theta) / (@abs(theta) + @sqrt(theta * theta + 1.0));
            const t1 = if (theta == 0.0) 1.0 else t;
            const c = 1.0 / @sqrt(t1 * t1 + 1.0);
            const s = t1 * c;
            for (0..n) |k| {
                const akp = a[k * n + p];
                const akq = a[k * n + q];
                a[k * n + p] = c * akp - s * akq;
                a[k * n + q] = s * akp + c * akq;
            }
            for (0..n) |k| {
                const apk = a[p * n + k];
                const aqk = a[q * n + k];
                a[p * n + k] = c * apk - s * aqk;
                a[q * n + k] = s * apk + c * aqk;
            }
        };
    }
    var least = a[0];
    for (1..n) |i| least = @min(least, a[i * n + i]);
    return least;
}

// ---- tests ----

test "a resistor's scattering parameters are the textbook ones" {
    // Oracle: closed form: a one-port of Z = Z0 is matched, S11 = 0; Z = 0
    // is a short, S11 = -1; Z = 3 Z0 gives (3 - 1)/(3 + 1) = 0.5; and a
    // two-port of Z11 = Z22 = Z0, Z12 = Z21 = 0 is two matched loads.
    const gpa = std.testing.allocator;
    const z = [_]Complex{ .{ .re = 50, .im = 0 }, .{ .re = 0, .im = 0 }, .{ .re = 150, .im = 0 } };
    var s: [3]Complex = undefined;
    try scatteringInto(gpa, &z, 1, 50.0, &s);
    try std.testing.expect(s[0].norm() < 1e-15);
    try std.testing.expect(@abs(s[1].re + 1.0) < 1e-15);
    try std.testing.expect(@abs(s[2].re - 0.5) < 1e-15);
    const two = [_]Complex{ .{ .re = 50, .im = 0 }, Complex.zero, Complex.zero, .{ .re = 50, .im = 0 } };
    var s2: [4]Complex = undefined;
    try scatteringInto(gpa, &two, 2, 50.0, &s2);
    for (s2) |e| try std.testing.expect(e.norm() < 1e-15);
}

test "a coupled pair's eigenvalues decide its passivity" {
    // Oracle: closed form: Re Z = [[1, m], [m, 1]] has eigenvalues 1 - m and
    // 1 + m, so m = 0.5 is passive with least 0.5, and m = 1.5 is not, its
    // least -0.5 at the second frequency; an asymmetric Z12 is refused as
    // not reciprocal first.
    const gpa = std.testing.allocator;
    const z = [_]Complex{
        .{ .re = 1, .im = 1 }, .{ .re = 0.5, .im = 0 }, .{ .re = 0.5, .im = 0 }, .{ .re = 1, .im = 1 },
        .{ .re = 1, .im = 1 }, .{ .re = 1.5, .im = 0 }, .{ .re = 1.5, .im = 0 }, .{ .re = 1, .im = 1 },
    };
    var worst: Worst = .{};
    try checkInto(gpa, z[0..4], 2, &worst);
    try std.testing.expect(@abs(worst.value - 0.5) < 1e-12);
    try std.testing.expectError(error.NotPassive, checkInto(gpa, &z, 2, &worst));
    try std.testing.expectEqual(1, worst.frequency);
    try std.testing.expect(@abs(worst.value + 0.5) < 1e-12);
    var skew = z;
    skew[1].im = 0.25;
    try std.testing.expectError(error.NotReciprocal, checkInto(gpa, &skew, 2, &worst));
    try std.testing.expectEqual(0, worst.frequency);
}
