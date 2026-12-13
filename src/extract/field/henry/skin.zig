//! Skin and proximity effect: every filament's cross-section cut into
//! parallel sub-filaments between the same two nodes, so the solve finds
//! how the current crowds toward a conductor's faces and away from (or
//! toward) its neighbours as the frequency rises (FastHenry's `nwinc` and
//! `nhinc`; Kamon, Tsuk & White 1994). In: a `FilamentSet`, the highest
//! frequency of the sweep and the face fraction. Out: the subdivided set.
//!
//! The rule, per side of each cross-section: pieces start at the faces at
//! `face_fraction · δ`, δ the skin depth `1/√(π f µ₀ σ)` at the highest
//! frequency, and double toward the middle while two more still leave a
//! middle piece at least as thick as the last; what remains is that middle
//! piece. A side thinner than three face pieces stays whole. So a
//! 1 µm × 100 nm copper-like wire (σ = 10⁸ S/m) at 10 GHz (δ = 0.50 µm)
//! is cut 3 × 1 at the default 1/2, and a 4 µm side at δ = 50 nm into 13.
//! The count grows as `2 log₂(side/δ)`, at most `pieces_max` a side.
//! A sub-filament's resistance is its share of the filament's by area.
//!
//! Contents:
//! - `pub const mu0: f64`, `pub const default_face_fraction: f64`, `pub const pieces_max: u32`
//! - `pub fn skinDepth(frequency_hz: f64, sigma: f64) f64`
//! - `pub fn piecesInto(side: f64, face: f64, out: *[pieces_max]f64) u32`
//! - `pub fn subdivideInto(gpa: Allocator, set: *const FilamentSet, frequency_max_hz: f64, face_fraction: f64, out: *FilamentSet) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const filament = @import("../filament.zig");
const Vec3 = filament.Vec3;
const FilamentSet = @import("solve.zig").FilamentSet;

/// µ₀ = 4π × 10⁻⁷ H/m, as the partial inductances take it.
pub const mu0: f64 = 4e-7 * std.math.pi;

/// The face piece as a fraction of the skin depth at the highest
/// frequency: half, so the outermost sub-filament holds the current's
/// steepest fall (`e^{-1/2}` across it).
pub const default_face_fraction: f64 = 0.5;

/// Pieces a side at most: doubling from the face, 12 layers a face span
/// 4095 face pieces, so the rule holds for sides under 20478 face pieces
/// (about 10000 skin depths at the default fraction), where it would add a
/// 13th; from there the 12 layers stay and the middle piece grows.
pub const pieces_max: u32 = 25;

/// The skin depth `1/√(π f µ₀ σ)`, metres, at `frequency_hz` in a conductor
/// of conductivity `sigma` (S/m). Asserts both are positive.
pub fn skinDepth(frequency_hz: f64, sigma: f64) f64 {
    assert(frequency_hz > 0.0);
    assert(sigma > 0.0);
    const delta = 1.0 / @sqrt(std.math.pi * frequency_hz * mu0 * sigma);
    assert(delta > 0.0);
    return delta;
}

/// The thicknesses of a side `side` thick cut by the rule with face piece
/// `face`, face to face, into `out`; returns their count, odd. They sum to
/// `side`. Asserts both are positive.
pub fn piecesInto(side: f64, face: f64, out: *[pieces_max]f64) u32 {
    assert(side > 0.0);
    assert(face > 0.0);
    var layers: u32 = 0;
    var sum: f64 = 0.0;
    var size = face;
    // A layer a face while two more leave a middle at least as thick.
    while (layers < (pieces_max - 1) / 2 and 2.0 * (sum + size) + size <= side) {
        out[layers] = size;
        sum += size;
        size *= 2.0;
        layers += 1;
    }
    const count = 2 * layers + 1;
    out[layers] = side - 2.0 * sum;
    for (0..layers) |k| out[count - 1 - k] = out[k];
    assert(out[layers] > 0.0);
    assert(count <= pieces_max);
    return count;
}

/// `set` with every filament cut by the rule at `frequency_max_hz` into
/// `out` (cleared): each filament's sub-filaments in row-major order (width
/// pieces outer, thickness inner), each between the filament's own two
/// nodes, offset across its frame, carrying `R · (w t)/(wᵢ tⱼ)`. A
/// filament's conductivity is what its stated resistance makes it. Asserts
/// that `frequency_max_hz` and `face_fraction` are positive and that every
/// filament has a positive length, cross-section and resistance.
pub fn subdivideInto(gpa: Allocator, set: *const FilamentSet, frequency_max_hz: f64, face_fraction: f64, out: *FilamentSet) Allocator.Error!void {
    assert(frequency_max_hz > 0.0);
    assert(face_fraction > 0.0);
    out.fil.clearRetainingCapacity();
    out.r.clearRetainingCapacity();
    out.n1.clearRetainingCapacity();
    out.n2.clearRetainingCapacity();
    var across: [pieces_max]f64 = undefined;
    var up: [pieces_max]f64 = undefined;
    for (set.fil.items, set.r.items, set.n1.items, set.n2.items) |f, r, n1, n2| {
        const length = f.length();
        assert(length > 0.0 and f.w > 0.0 and f.t > 0.0);
        assert(r > 0.0);
        const sigma = length / (r * f.w * f.t);
        const face = face_fraction * skinDepth(frequency_max_hz, sigma);
        const nw = piecesInto(f.w, face, &across);
        const nh = piecesInto(f.t, face, &up);
        const hdir = filament.normalized(filament.cross(f.dir(), f.wdir));
        var u = -f.w / 2.0;
        for (across[0..nw]) |wi| {
            var v = -f.t / 2.0;
            for (up[0..nh]) |tj| {
                const off = f.wdir * @as(Vec3, @splat(u + wi / 2.0)) + hdir * @as(Vec3, @splat(v + tj / 2.0));
                try out.fil.append(gpa, .{ .a = f.a + off, .b = f.b + off, .w = wi, .t = tj, .wdir = f.wdir });
                try out.r.append(gpa, r * (f.w * f.t) / (wi * tj));
                try out.n1.append(gpa, n1);
                try out.n2.append(gpa, n2);
                v += tj;
            }
            u += wi;
        }
    }
    assert(out.len() >= set.len());
}

// ---- tests ----

test "a copper-like skin depth is the textbook one" {
    // Oracle: closed form by hand: sigma = 1e8 S/m at 10 GHz,
    // delta = 1/sqrt(pi * 1e10 * 4e-7 pi * 1e8) = 1/(2 pi sqrt(1e11)) =
    // 0.50329 um.
    try std.testing.expect(@abs(skinDepth(1e10, 1e8) - 0.50329e-6) < 1e-11);
}

test "the rule's pieces for the documented sides" {
    // Oracle: hand-worked from the rule: a 1 um side with 0.25 um faces is
    // 0.25, 0.5, 0.25; a 4 um side with 25 nm faces doubles six times
    // (25 .. 800 nm, 1575 nm a face) and leaves 850 nm in the middle, 13
    // pieces; a side thinner than three face pieces stays whole.
    var out: [pieces_max]f64 = undefined;
    try std.testing.expectEqual(3, piecesInto(1.0, 0.25, &out));
    try std.testing.expectEqualSlices(f64, &.{ 0.25, 0.5, 0.25 }, out[0..3]);
    try std.testing.expectEqual(13, piecesInto(4.0, 0.025, &out));
    try std.testing.expect(@abs(out[6] - 0.85) < 1e-12);
    try std.testing.expect(@abs(out[5] - 0.8) < 1e-12 and out[0] == out[12]);
    try std.testing.expectEqual(1, piecesInto(0.5, 0.25, &out));
    try std.testing.expectEqual(0.5, out[0]);
}

test "the rule stops at twelve layers a face and the middle takes the rest" {
    // Oracle: hand-worked from the rule in face pieces: 12 layers span
    // 4095 a face; a 13th needs 2 (4095 + 4096) + 4096 = 20478, so a side
    // of 20477 is cut by the rule alone into 25 with a 12287 middle and one
    // of 20478 by the cap into 25 with a 12288 middle; a 1 mm side with
    // 10 nm faces (1e5 face pieces, 15 layers uncapped) is 10 nm .. 20.48 um
    // a face and a 918.1 um middle.
    var out: [pieces_max]f64 = undefined;
    for ([_][2]f64{ .{ 20477, 12287 }, .{ 20478, 12288 } }) |c| {
        try std.testing.expectEqual(25, piecesInto(c[0], 1.0, &out));
        try std.testing.expectEqual(c[1], out[12]);
        try std.testing.expectEqual(2048.0, out[11]);
    }
    try std.testing.expectEqual(25, piecesInto(1000.0, 0.01, &out));
    for (0..12) |k| {
        const want = 0.01 * std.math.pow(f64, 2.0, @floatFromInt(k));
        try std.testing.expect(@abs(out[k] - want) < 1e-12 and out[24 - k] == out[k]);
    }
    try std.testing.expect(@abs(out[12] - 918.1) < 1e-9);
}
