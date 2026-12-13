//! The field solve's own error estimate, from the change between nested
//! refinement levels. In: the Maxwell matrices of successive levels (each
//! panel of one split in four by the next, `MeshOptions.level`). Out: the
//! change between two levels and the estimated distance of the finest from
//! the limit, both relative to the diagonals as `CapMatrix.asymmetry` is.
//!
//! The estimate is the geometric tail: errors that fall by a ratio `ρ` per
//! level leave the finest level `Δ·ρ/(1 − ρ)` from the limit, `Δ` its change
//! from the level before. `ρ` is the larger of the ratio the last two changes
//! show and `assumed_ratio`, the order-one rate of the edge singularity on a
//! uniform mesh (the measured rate on the graded meshes is 0.1 to 0.3, on
//! uniform ones 0.45: docs/src/reference/pex/accuracy.md), so a mesh that
//! converges faster than assumed is not credited for it. A ratio of one or
//! more (no convergence yet) estimates infinity.
//!
//! The interface window's truncation (profile.zig) is estimated apart: the
//! polarisation left beyond a window reaches the conductors with the
//! window's inverse square, so doubling the window removes three quarters
//! of that error and the change it makes is three quarters of the narrower
//! window's (`windowTail`).
//!
//! Contents:
//! - `pub const assumed_ratio: f64`
//! - `pub fn change(coarse: []const f64, fine: []const f64, n: usize) f64`
//! - `pub fn tail(last: f64, before: ?f64) f64`
//! - `pub fn windowTail(widened: f64) f64`

const std = @import("std");
const assert = std.debug.assert;

/// The convergence ratio per level assumed when the measured one is smaller
/// or unknown: an error proportional to the panel edge.
pub const assumed_ratio: f64 = 0.5;

/// Largest `|fine[i][j] − coarse[i][j]| / √(fine[i][i]·fine[j][j])` over the
/// `n × n` row-major matrices; NaN if either holds a non-finite entry, so a
/// poisoned level never meets a target.
pub fn change(coarse: []const f64, fine: []const f64, n: usize) f64 {
    assert(coarse.len == n * n and fine.len == n * n);
    var worst: f64 = 0.0;
    // `@max` drops NaN, so poison is carried apart (`x * 0` is NaN only for
    // non-finite `x`), as `CapMatrix.asymmetry` does.
    var poison: f64 = 0.0;
    for (0..n) |i| {
        for (0..n) |j| {
            const scale = @sqrt(@abs(fine[i * n + i] * fine[j * n + j]));
            const gap = @abs(fine[i * n + j] - coarse[i * n + j]) / scale;
            if (gap > worst) worst = gap;
            poison += fine[i * n + j] * 0.0 + coarse[i * n + j] * 0.0;
        }
    }
    assert(!(worst < 0.0));
    return worst + poison;
}

/// The finest level's estimated distance from the limit: `last` is its
/// change from the level before, `before` that level's own change (null at
/// the second level, where only `assumed_ratio` is known).
pub fn tail(last: f64, before: ?f64) f64 {
    assert(!(last < 0.0));
    const measured = if (before) |b| last / b else 0.0;
    const ratio = @max(assumed_ratio, measured);
    if (!(ratio < 1.0)) return std.math.inf(f64);
    const estimate = last * ratio / (1.0 - ratio);
    assert(!(estimate < last * assumed_ratio));
    return estimate;
}

/// A window's estimated truncation error from `widened`, the `change` its
/// doubling makes: an error falling with the window's inverse square is
/// four thirds of that change.
pub fn windowTail(widened: f64) f64 {
    assert(!(widened < 0.0));
    return widened * 4.0 / 3.0;
}
