//! What the field-solver differentials (fastcap.zig, fasthenry.zig) share:
//! another tool's answers at three refinements → its value and its own
//! uncertainty per entry; a class of compared entries → its bound and its
//! error statistics, printed for the accuracy page.
//!
//! Contents:
//! - `pub fn extrapolate(levels: [3][]const f64, value: []f64, uncertainty: []f64) void`:
//!   Richardson over three refinements, entry by entry.
//! - `pub fn holdClass(out: *std.Io.Writer, measured: []values.Measured, bounds: []const f64, floor: f64, name: []const u8) std.Io.Writer.Error!f64`:
//!   sets every entry's tolerance to the class bound, prints the statistics, returns the bound.

const std = @import("std");
const assert = std.debug.assert;
const values = @import("../foundry/values.zig");

/// Each entry's value and uncertainty from its three successive answers
/// `F₁, F₂, F₃`: with `r = (F₃ − F₂)/(F₂ − F₁)` in (0, 1) the changes
/// shrink geometrically, the value is the limit `F₃ + (F₃ − F₂)·r/(1 − r)`
/// and the uncertainty that correction's size; otherwise the value is `F₃`
/// and the uncertainty `|F₃ − F₂|`.
pub fn extrapolate(levels: [3][]const f64, value: []f64, uncertainty: []f64) void {
    assert(value.len == uncertainty.len);
    for (levels) |l| assert(l.len == value.len);
    for (value, uncertainty, 0..) |*v, *u, i| {
        const f1 = levels[0][i];
        const f2 = levels[1][i];
        const f3 = levels[2][i];
        const r = (f3 - f2) / (f2 - f1);
        if (r > 0 and r < 1) {
            v.* = f3 + (f3 - f2) * r / (1 - r);
            u.* = @abs(v.* - f3);
        } else {
            v.* = f3;
            u.* = @abs(f3 - f2);
        }
    }
}

/// The class bound, the largest of `bounds` and `floor` (the tool's printed
/// precision), set as every entry's tolerance; prints the class's count,
/// bound, mean and largest relative error of ours and the worst entry to
/// `out`.
pub fn holdClass(out: *std.Io.Writer, measured: []values.Measured, bounds: []const f64, floor: f64, name: []const u8) std.Io.Writer.Error!f64 {
    assert(measured.len == bounds.len and measured.len != 0);
    assert(floor > 0);
    var bound = floor;
    for (bounds) |b| bound = @max(bound, b);
    var sum: f64 = 0;
    var worst: usize = 0;
    var worst_off: f64 = -1;
    for (measured, 0..) |*m, k| {
        m.tolerance = bound;
        const off = values.relative(m.got.value, m.want);
        sum += off;
        if (off > worst_off) {
            worst_off = off;
            worst = k;
        }
    }
    const count: f64 = @floatFromInt(measured.len);
    try out.print("class {s}: {d} entries, bound {d:.4} %, ours mean {d:.3} %, max {d:.3} % ({s})\n", .{ name, measured.len, bound * 100, sum / count * 100, worst_off * 100, measured[worst].key });
    return bound;
}
