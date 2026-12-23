//! One wire side's fringe over the metal around it, per µm of run and over
//! `ε₀εr`: the closed forms fringe.zig prices strips by. Lengths in µm.
//!
//! - A side with a neighbour at gap `s`, over a plane at `h` or between two:
//!   forms of the kind of S.-C. Wong, G.-Y. Lee, D.-J. Ma, "Modeling of
//!   interconnect capacitance, delay, and crosstalk in VLSI", IEEE Trans.
//!   Semiconductor Manufacturing 13(1), 2000, powers of `s/(s + c·h)` and
//!   `w/(w + c·s)` beside the plate `t/s`. The constants are not the
//!   paper's: they are fitted here to the exact two-dimensional field of
//!   five equal wires over one plane, and midway between two
//!   (tools/wire_fringe_fit.py solves it and fits them again). They depend on
//!   ratios alone, so none is a stack's.
//! - A side alone: T. Sakurai, K. Tamaru, "Simple formulas for two- and
//!   three-dimensional capacitances", IEEE Trans. Electron Devices 30(2),
//!   1983: `1.4 (t/h)^0.222`, half the fringe of its lone line.
//! - The fraction that lands within `x` of the side, on a plane `h` away:
//!   `(2/π) atan(x/h)`, the flux of a line charge over a plane, by which
//!   Magic shares a fringe too (its `fringeshieldhalo`, extract/ExtCouple.c).
//!
//! The ground forms keep a wire's total: what it couples past its nearest
//! neighbour is charged to the planes, for no strip looks past a neighbour.
//!
//! Fitted over `t/h` 0.09 to 2.5, `s/h` 0.05 to 25 with `s` up to `10 t`,
//! and `w/h` 0.06 to 25, which hold the shipped stacks' metals. The largest
//! errors there are 12 % of a coupling over one plane and 17 % between two,
//! where it is a tenth of the side's total or more, and 11 % and 6 % of a
//! side's total for the ground; tests/extract/facing/forms.zig holds them
//! to FastCap. Outside that range the forms are evaluated as they stand,
//! nothing is clamped; fringe.zig caps the ground's by the deck's own.
//!
//! Contents:
//! - `pub fn nearness(s: f64, reach: f64) f64`
//! - `pub fn landed(x: f64, h: f64) f64`, `pub fn alone(t: f64, h: f64) f64`
//! - `pub fn overPlane(s: f64, h: f64, t: f64) f64`, `pub fn betweenPlanes(s: f64, h: f64, t: f64) f64`
//! - `pub fn facingOverPlane(s: f64, h: f64, t: f64, w: f64) f64`, `pub fn facingBetweenPlanes(s: f64, h: f64, t: f64, w: f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const pow = std.math.pow;

/// How much of a neighbour at `s` a side sees that looks as far as `reach`:
/// all of it to nine tenths of the reach, then less in a straight line to
/// none at the reach, so nothing jumps as a neighbour crosses the edge. A
/// deck states the reach for the neighbours inside it to couple, so the
/// ramp is no wider than that needs.
pub fn nearness(s: f64, reach: f64) f64 {
    assert(s >= 0.0 and reach > 0.0);
    return @max(0.0, @min(1.0, 10.0 * (1.0 - s / reach)));
}

/// The fraction of a side's fringe to a plane at `h` landing within `x`.
pub fn landed(x: f64, h: f64) f64 {
    assert(x >= 0.0 and h > 0.0);
    return std.math.atan(x / h) / (std.math.pi / 2.0);
}

/// A side with no neighbour, over a plane at `h`.
pub fn alone(t: f64, h: f64) f64 {
    assert(t > 0.0 and h > 0.0);
    return 1.4 * pow(f64, t / h, 0.222);
}

/// The ground fringe of a side with a neighbour at `s`, over one plane.
pub fn overPlane(s: f64, h: f64, t: f64) f64 {
    assert(s > 0.0 and h > 0.0 and t > 0.0);
    return 0.593 * @exp(-2.45 * h / s) + 1.29 * pow(f64, s / (s + 27.6 * h), 0.219) * pow(f64, t / h, 0.0927);
}

/// The fringe to one of two planes, that one at `h`; `s` may be infinite.
pub fn betweenPlanes(s: f64, h: f64, t: f64) f64 {
    assert(s > 0.0 and h > 0.0 and t > 0.0);
    const open = if (std.math.isInf(s)) 1.0 else pow(f64, s / (s + 2.1 * h), 0.694);
    return 1.04 * open * pow(f64, t / h, 0.153);
}

/// The whole coupling to a neighbour at `s`, over one plane; `w` the width.
pub fn facingOverPlane(s: f64, h: f64, t: f64, w: f64) f64 {
    assert(s > 0.0 and h > 0.0 and t > 0.0 and w > 0.0);
    return t / s * @exp(-0.0546 * s / h) + 1.3 * w / (w + 5.33 * s) + 0.868 * pow(f64, w / (w + s), 0.235) * @exp(-0.644 * s / h);
}

/// The whole coupling to a neighbour at `s`, between two planes at `h`.
pub fn facingBetweenPlanes(s: f64, h: f64, t: f64, w: f64) f64 {
    assert(s > 0.0 and h > 0.0 and t > 0.0 and w > 0.0);
    const screen = 1.02 * s / (t + 2.0 * h);
    return t / s * @exp(-screen * screen) + 1.54 * pow(f64, w / (w + s), 0.364) * @exp(-1.38 * s / h);
}
