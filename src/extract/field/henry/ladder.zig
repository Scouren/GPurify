//! A port's R(f) and L(f) as a ladder a SPICE netlist carries. In: the
//! table, R and L at each listed frequency. Out: `Ladder`, a series `R₀`
//! and `L₀` and one section per listed frequency, a resistor `Rₖ` in
//! parallel with an inductor `Lₖ = Rₖ/ωₖ` cornering at that frequency, with
//! the fit's relative error in R and in L at every listed frequency; or a
//! refusal naming the frequency where the fit misses `fit_bound`.
//!
//! The ladder is the skin-effect circuit of Kim and Neikirk (1996): each
//! section adds inductance below its corner and resistance above it, so
//! R rises and L falls with frequency, as the current leaves a conductor's
//! middle. With the corners fixed the impedance is linear in the element
//! values, which are fitted by non-negative least squares (Lawson and
//! Hanson 1974, ch. 23) on the relative errors in R and L: every element is
//! zero or positive, so the ladder is passive at every frequency, listed
//! or not.
//!
//! Contents:
//! - `pub const fit_bound: f64`
//! - `pub const Ladder = struct`, `Ladder.empty`, `deinit`, `impedance(l: *const Ladder, frequency_hz: f64) [2]f64`
//! - `pub const Error = error{ NotFittable, MissesBound } || Allocator.Error`
//! - `pub fn fitInto(gpa: Allocator, frequencies_hz: []const f64, r_ohm: []const f64, l_henry: []const f64, out: *Ladder, worst: *usize) Error!void`
//! - `pub fn writeSpice(w: *std.Io.Writer, name: []const u8, ladder: *const Ladder) std.Io.Writer.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// The largest relative error in R or in L at any listed frequency a
/// ladder may carry: 1 %, the spread between FastHenry's two finest
/// filament counts on the wires the comparison holds.
pub const fit_bound: f64 = 0.01;

/// `R₀ + jωL₀ + Σₖ (Rₖ ∥ jωLₖ)`, elements in Ω and H, one section per listed
/// frequency (a zero-valued section is absent from the circuit), and the
/// fit's relative errors per listed frequency.
pub const Ladder = struct {
    r0_ohm: f64 = 0,
    l0_henry: f64 = 0,
    section_r_ohm: std.ArrayList(f64) = .empty,
    section_l_henry: std.ArrayList(f64) = .empty,
    /// `|R_fit − R|/R` at each listed frequency.
    error_r: std.ArrayList(f64) = .empty,
    /// `|L_fit − L|/L` at each listed frequency.
    error_l: std.ArrayList(f64) = .empty,

    pub const empty: Ladder = .{};

    pub fn deinit(l: *Ladder, gpa: Allocator) void {
        l.section_r_ohm.deinit(gpa);
        l.section_l_henry.deinit(gpa);
        l.error_r.deinit(gpa);
        l.error_l.deinit(gpa);
    }

    /// `.{ R, L }` of the ladder at `frequency_hz`: `Re Z` and `Im Z / ω`.
    /// Asserts the frequency is positive.
    pub fn impedance(l: *const Ladder, frequency_hz: f64) [2]f64 {
        assert(frequency_hz > 0.0);
        assert(l.section_r_ohm.items.len == l.section_l_henry.items.len);
        const w = 2.0 * std.math.pi * frequency_hz;
        var r = l.r0_ohm;
        var ind = l.l0_henry;
        for (l.section_r_ohm.items, l.section_l_henry.items) |rk, lk| {
            if (rk == 0.0) continue;
            // Rk ∥ jωLk = Rk jωτ/(1 + jωτ), τ = Lk/Rk.
            const wt = w * lk / rk;
            const den = 1.0 + wt * wt;
            r += rk * wt * wt / den;
            ind += lk / den;
        }
        return .{ r, ind };
    }
};

/// Why no ladder is written. `NotFittable`: R or L is not positive at a
/// listed frequency, which no passive ladder of this form reaches.
/// `MissesBound`: the best fit errs by more than `fit_bound` at a listed
/// frequency. Either names the frequency's index in `worst`.
pub const Error = error{ NotFittable, MissesBound } || Allocator.Error;

/// Fits the ladder to R and L at `frequencies_hz` (ascending, distinct)
/// into `out` (its lists cleared), one section cornering at each listed
/// frequency. On `MissesBound` `out` holds the rejected fit and its errors.
/// Asserts the three slices have one entry per frequency, at least one.
/// O(n³) in the n listed frequencies.
pub fn fitInto(gpa: Allocator, frequencies_hz: []const f64, r_ohm: []const f64, l_henry: []const f64, out: *Ladder, worst: *usize) Error!void {
    const n = frequencies_hz.len;
    assert(n >= 1);
    assert(r_ohm.len == n and l_henry.len == n);
    for (frequencies_hz[0 .. n - 1], frequencies_hz[1..]) |f0, f1| assert(f0 < f1);
    for (r_ohm, l_henry, 0..) |r, l, i| {
        if (!(r > 0.0) or !(l > 0.0)) {
            worst.* = i;
            return error.NotFittable;
        }
    }
    // Unknowns R₀, L₀, then each section's Rₖ; rows: the relative error in
    // R, then in L, at each frequency.
    const cols = n + 2;
    const rows = 2 * n;
    const a = try gpa.alloc(f64, rows * cols);
    defer gpa.free(a);
    const b = try gpa.alloc(f64, rows);
    defer gpa.free(b);
    const x = try gpa.alloc(f64, cols);
    defer gpa.free(x);
    @memset(a, 0.0);
    for (frequencies_hz, r_ohm, l_henry, 0..) |f, r, l, i| {
        const w = 2.0 * std.math.pi * f;
        const ra = a[(2 * i) * cols ..][0..cols];
        const la = a[(2 * i + 1) * cols ..][0..cols];
        ra[0] = 1.0 / r;
        la[1] = 1.0 / l;
        for (frequencies_hz, 0..) |corner, k| {
            const tau = 1.0 / (2.0 * std.math.pi * corner);
            const wt = w * tau;
            ra[2 + k] = wt * wt / (1.0 + wt * wt) / r;
            la[2 + k] = tau / (1.0 + wt * wt) / l;
        }
        b[2 * i] = 1.0;
        b[2 * i + 1] = 1.0;
    }
    try nnls(gpa, a, b, rows, cols, x);

    out.section_r_ohm.clearRetainingCapacity();
    out.section_l_henry.clearRetainingCapacity();
    out.error_r.clearRetainingCapacity();
    out.error_l.clearRetainingCapacity();
    out.r0_ohm = x[0];
    out.l0_henry = x[1];
    for (frequencies_hz, x[2..]) |corner, rk| {
        try out.section_r_ohm.append(gpa, rk);
        try out.section_l_henry.append(gpa, rk / (2.0 * std.math.pi * corner));
    }
    var worst_error: f64 = -1.0;
    for (frequencies_hz, r_ohm, l_henry, 0..) |f, r, l, i| {
        const fit = out.impedance(f);
        const er = @abs(fit[0] - r) / r;
        const el = @abs(fit[1] - l) / l;
        try out.error_r.append(gpa, er);
        try out.error_l.append(gpa, el);
        if (@max(er, el) > worst_error) {
            worst_error = @max(er, el);
            worst.* = i;
        }
    }
    assert(out.error_r.items.len == n);
    if (!(worst_error <= fit_bound)) return error.MissesBound;
}

/// The ladder as a SPICE subcircuit `name` between pins `a` and `b`: `R0`
/// and `L0` in series, then each section of positive `Rₖ` as `Rk` and `Lk`
/// in parallel between consecutive inner nodes; an element of value zero
/// is left out.
pub fn writeSpice(w: *std.Io.Writer, name: []const u8, ladder: *const Ladder) std.Io.Writer.Error!void {
    assert(ladder.r0_ohm >= 0.0 and ladder.l0_henry >= 0.0);
    assert(ladder.section_r_ohm.items.len == ladder.section_l_henry.items.len);
    try w.print(".subckt {s} a b\n", .{name});
    var at: u32 = 0;
    const Node = struct {
        fn write(out: *std.Io.Writer, node: u32) std.Io.Writer.Error!void {
            if (node == 0) try out.writeAll("a") else try out.print("n{d}", .{node});
        }
    };
    var elements: u32 = 0;
    if (ladder.r0_ohm > 0.0) {
        try w.writeAll("R0 ");
        try Node.write(w, at);
        try w.print(" n{d} {e}\n", .{ at + 1, ladder.r0_ohm });
        at += 1;
        elements += 1;
    }
    if (ladder.l0_henry > 0.0) {
        try w.writeAll("L0 ");
        try Node.write(w, at);
        try w.print(" n{d} {e}\n", .{ at + 1, ladder.l0_henry });
        at += 1;
        elements += 1;
    }
    for (ladder.section_r_ohm.items, ladder.section_l_henry.items, 1..) |rk, lk, k| {
        if (!(rk > 0.0)) continue;
        try w.print("R{d} ", .{k});
        try Node.write(w, at);
        try w.print(" n{d} {e}\nL{d} ", .{ at + 1, rk, k });
        try Node.write(w, at);
        try w.print(" n{d} {e}\n", .{ at + 1, lk });
        at += 1;
        elements += 1;
    }
    // The last inner node is pin b; a ladder of no elements is a short.
    if (at == 0) try w.writeAll("V0 a b 0\n") else try w.print("V0 n{d} b 0\n", .{at});
    assert(elements == at);
    try w.writeAll(".ends\n");
}

// ---- private ----

/// `x ≥ 0` minimising `‖A x − b‖` (`A` row-major `rows × cols`), by Lawson
/// and Hanson's active set: move the column with the largest positive
/// gradient into the passive set, solve the passive columns' least squares,
/// and step back to the boundary while any passive value is not positive.
fn nnls(gpa: Allocator, a: []const f64, b: []const f64, rows: usize, cols: usize, x: []f64) Allocator.Error!void {
    assert(a.len == rows * cols);
    assert(b.len == rows and x.len == cols);
    // Columns scaled to unit length, so mixed units weigh alike.
    const scale = try gpa.alloc(f64, cols);
    defer gpa.free(scale);
    for (scale, 0..) |*s, j| {
        var sum: f64 = 0.0;
        for (0..rows) |i| sum += a[i * cols + j] * a[i * cols + j];
        s.* = if (sum > 0.0) 1.0 / @sqrt(sum) else 0.0;
    }
    const passive = try gpa.alloc(bool, cols);
    defer gpa.free(passive);
    @memset(passive, false);
    const z = try gpa.alloc(f64, cols);
    defer gpa.free(z);
    const grad = try gpa.alloc(f64, cols);
    defer gpa.free(grad);
    const normal = try gpa.alloc(f64, cols * (cols + 1));
    defer gpa.free(normal);
    @memset(x, 0.0);
    const tolerance = 1e-12;
    // Each outer pass adds a column and the inner passes each drop one, so
    // 3 cols outer passes bound Lawson and Hanson's finite termination.
    for (0..3 * cols) |_| {
        gradientInto(a, b, rows, cols, scale, x, grad);
        var best: ?usize = null;
        for (grad, passive, 0..) |g, p, j| {
            if (p or !(g > tolerance) or scale[j] == 0.0) continue;
            if (best == null or g > grad[best.?]) best = j;
        }
        const add = best orelse break;
        passive[add] = true;
        for (0..cols) |_| {
            solvePassive(a, b, rows, cols, scale, passive, normal, z);
            var alpha: f64 = 1.0;
            for (z, x, passive) |zj, xj, p| {
                if (p and zj <= 0.0) alpha = @min(alpha, xj / (xj - zj));
            }
            if (alpha >= 1.0) {
                @memcpy(x, z);
                break;
            }
            for (x, z, passive) |*xj, zj, *p| {
                if (!p.*) continue;
                xj.* += alpha * (zj - xj.*);
                if (xj.* <= tolerance) {
                    xj.* = 0.0;
                    p.* = false;
                }
            }
        }
    }
    for (x, scale) |*xj, s| {
        xj.* *= s;
        assert(xj.* >= 0.0);
    }
}

/// `Sᵀ Aᵀ (b − A S x)` for the scaled columns `S`.
fn gradientInto(a: []const f64, b: []const f64, rows: usize, cols: usize, scale: []const f64, x: []const f64, grad: []f64) void {
    assert(grad.len == cols and x.len == cols);
    @memset(grad, 0.0);
    for (0..rows) |i| {
        var residual = b[i];
        for (0..cols) |j| residual -= a[i * cols + j] * scale[j] * x[j];
        for (grad, 0..) |*g, j| g.* += a[i * cols + j] * scale[j] * residual;
    }
}

/// The unconstrained least squares over the passive columns into `z` (zero
/// elsewhere), by the normal equations and Gaussian elimination with
/// partial pivoting; `normal` is `cols × (cols + 1)` scratch.
fn solvePassive(a: []const f64, b: []const f64, rows: usize, cols: usize, scale: []const f64, passive: []const bool, normal: []f64, z: []f64) void {
    assert(normal.len == cols * (cols + 1));
    assert(z.len == cols);
    const m = cols + 1;
    @memset(normal, 0.0);
    for (0..cols) |p| {
        if (!passive[p]) {
            normal[p * m + p] = 1.0;
            continue;
        }
        for (0..cols) |q| {
            if (!passive[q]) continue;
            var sum: f64 = 0.0;
            for (0..rows) |i| sum += a[i * cols + p] * scale[p] * a[i * cols + q] * scale[q];
            normal[p * m + q] = sum;
        }
        var rhs: f64 = 0.0;
        for (0..rows) |i| rhs += a[i * cols + p] * scale[p] * b[i];
        normal[p * m + cols] = rhs;
    }
    for (0..cols) |k| {
        var pivot = k;
        for (k + 1..cols) |i| {
            if (@abs(normal[i * m + k]) > @abs(normal[pivot * m + k])) pivot = i;
        }
        if (pivot != k) for (0..m) |j| std.mem.swap(f64, &normal[k * m + j], &normal[pivot * m + j]);
        const d = normal[k * m + k];
        if (d == 0.0) continue;
        for (k + 1..cols) |i| {
            const factor = normal[i * m + k] / d;
            for (k..m) |j| normal[i * m + j] -= factor * normal[k * m + j];
        }
    }
    var k = cols;
    while (k > 0) {
        k -= 1;
        var sum = normal[k * m + cols];
        for (k + 1..cols) |j| sum -= normal[k * m + j] * z[j];
        const d = normal[k * m + k];
        z[k] = if (d == 0.0 or !passive[k]) 0.0 else sum / d;
    }
}

// ---- tests ----

test "a ladder's own impedance fits back to it" {
    // Oracle: round trip: a ladder of chosen elements (R0 1 ohm, L0 50 pH,
    // a 0.5 ohm and a 0.2 ohm section cornering at 1 and 10 GHz) evaluated
    // by hand's formula at those two corners and 0.1 GHz; fitting the
    // table back reads every listed R and L to 1e-6, inside the bound.
    const gpa = std.testing.allocator;
    var truth: Ladder = .empty;
    defer truth.deinit(gpa);
    truth.r0_ohm = 1.0;
    truth.l0_henry = 50e-12;
    const freqs = [_]f64{ 1e8, 1e9, 1e10 };
    try truth.section_r_ohm.appendSlice(gpa, &.{ 0.0, 0.5, 0.2 });
    try truth.section_l_henry.appendSlice(gpa, &.{ 0.0, 0.5 / (2 * std.math.pi * 1e9), 0.2 / (2 * std.math.pi * 1e10) });
    var r: [3]f64 = undefined;
    var l: [3]f64 = undefined;
    for (freqs, &r, &l) |f, *ri, *li| {
        // Hand formula: Rk w^2 tau^2/(1 + w^2 tau^2) and Rk tau/(1 + w^2 tau^2).
        const w = 2 * std.math.pi * f;
        const t1 = 1.0 / (2 * std.math.pi * 1e9);
        const t2 = 1.0 / (2 * std.math.pi * 1e10);
        ri.* = 1.0 + 0.5 * (w * t1) * (w * t1) / (1 + (w * t1) * (w * t1)) + 0.2 * (w * t2) * (w * t2) / (1 + (w * t2) * (w * t2));
        li.* = 50e-12 + 0.5 * t1 / (1 + (w * t1) * (w * t1)) + 0.2 * t2 / (1 + (w * t2) * (w * t2));
    }
    var fit: Ladder = .empty;
    defer fit.deinit(gpa);
    var worst: usize = 0;
    try fitInto(gpa, &freqs, &r, &l, &fit, &worst);
    for (fit.error_r.items, fit.error_l.items) |er, el| {
        try std.testing.expect(er < 1e-6);
        try std.testing.expect(el < 1e-6);
    }
    for (fit.section_r_ohm.items) |rk| try std.testing.expect(rk >= 0.0);
}

test "a table no passive ladder reaches is refused at its frequency" {
    // Oracle: law: every element of the ladder is non-negative, so its R
    // never falls with frequency; a table whose R halves from 1 to 10 GHz
    // cannot be met, and a negative L is refused outright, each naming the
    // frequency.
    const gpa = std.testing.allocator;
    var fit: Ladder = .empty;
    defer fit.deinit(gpa);
    var worst: usize = 9;
    try std.testing.expectError(error.MissesBound, fitInto(gpa, &.{ 1e9, 1e10 }, &.{ 2.0, 1.0 }, &.{ 1e-11, 1e-11 }, &fit, &worst));
    try std.testing.expect(worst <= 1);
    try std.testing.expectError(error.NotFittable, fitInto(gpa, &.{ 1e9, 1e10 }, &.{ 1.0, 1.0 }, &.{ 1e-11, -1e-12 }, &fit, &worst));
    try std.testing.expectEqual(1, worst);
}

test "the spice text chains the sections between the pins" {
    // Oracle: spec example (SPICE element cards): R0 and L0 in series from
    // a, one section as a resistor and an inductor on the same two nodes,
    // then a zero-volt source to b; a zero section is left out.
    const gpa = std.testing.allocator;
    var l: Ladder = .empty;
    defer l.deinit(gpa);
    l.r0_ohm = 1.0;
    l.l0_henry = 2e-12;
    try l.section_r_ohm.appendSlice(gpa, &.{ 0.0, 0.5 });
    try l.section_l_henry.appendSlice(gpa, &.{ 0.0, 1e-11 });
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try writeSpice(&text.writer, "w", &l);
    try std.testing.expectEqualStrings(".subckt w a b\nR0 a n1 1e0\nL0 n1 n2 2e-12\nR2 n2 n3 5e-1\nL2 n2 n3 1e-11\nV0 n3 b 0\n.ends\n", text.written());
}
