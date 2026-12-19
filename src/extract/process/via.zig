//! One via cut's resistance under its layer's `Via` effects (report P11).
//! In: the layer's effects, its per-cut resistance, the cut's area, its
//! enclosure coverage and, if known, its current. Out: Ω. The area table
//! replaces the per-cut value; the coverage and current tables are
//! factors on it. A current table with no current is refused.
//!
//! Contents:
//! - `pub fn cutOhm(v: *const Via, per_cut: f64, area_um2: f64, coverage: f64, current_ma: ?f64, clamped: *bool) Error!f64`

const std = @import("std");
const assert = std.debug.assert;
const root = @import("root.zig");
const Via = root.Via;
const Error = root.Error;
const at1 = @import("table.zig").at1;

/// The cut's resistance; `clamped` set when a table was read past its
/// grid. `NoCurrent` for a current table and a null current.
pub fn cutOhm(v: *const Via, per_cut: f64, area_um2: f64, coverage: f64, current_ma: ?f64, clamped: *bool) Error!f64 {
    assert(per_cut > 0.0 and area_um2 > 0.0 and coverage >= 0.0 and coverage <= 1.0);
    var ohm = per_cut;
    if (v.area) |t| {
        const r = at1(t, area_um2);
        clamped.* = clamped.* or r.clamped;
        ohm = r.value;
    }
    if (v.coverage) |t| {
        const r = at1(t, coverage);
        clamped.* = clamped.* or r.clamped;
        ohm *= r.value;
    }
    if (v.current) |t| {
        const r = at1(t, current_ma orelse return error.NoCurrent);
        clamped.* = clamped.* or r.clamped;
        ohm *= r.value;
    }
    assert(!std.math.isNan(ohm));
    return ohm;
}

// ---- tests ----

test "a cut's resistance is the area table times the coverage and current factors" {
    // Oracle: hand-worked. Area table (0.01 µm² → 4 Ω, 0.04 → 1 Ω): a
    // 0.025 µm² cut is halfway, 2.5 Ω; half covered with factor 1.6 at
    // 0.5 gives 4 Ω; at 2 mA with factor 1.1 gives 4.4 Ω. With no
    // current the current table refuses.
    const v: Via = .{
        .layer = @fromBackingInt(0),
        .area = .{ .xs = &.{ 0.01, 0.04 }, .ys = &.{ 4, 1 } },
        .coverage = .{ .xs = &.{ 0.5, 1 }, .ys = &.{ 1.6, 1 } },
        .current = .{ .xs = &.{ 0, 2 }, .ys = &.{ 1, 1.1 } },
    };
    var clamped = false;
    try std.testing.expectApproxEqRel(4.4, try cutOhm(&v, 9, 0.025, 0.5, 2, &clamped), 1e-14);
    try std.testing.expect(!clamped);
    try std.testing.expectError(error.NoCurrent, cutOhm(&v, 9, 0.025, 0.5, null, &clamped));
    const plain: Via = .{ .layer = @fromBackingInt(0), .area = .{ .xs = &.{0.01}, .ys = &.{4} } };
    try std.testing.expectEqual(4.0, try cutOhm(&plain, 9, 0.04, 1, null, &clamped));
    try std.testing.expect(clamped);
}
