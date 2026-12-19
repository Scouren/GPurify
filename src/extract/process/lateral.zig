//! The lateral coupling of two facing sidewalls of one layer under a
//! cross-section `Profile` (report P10), per µm of run. In: the profile,
//! the layer's permittivity and thickness, the gap. Out: aF/µm, or null
//! where the profile leaves the pair's coupling the plain `ε₀εr·t/S`.
//!
//! Air gap: a gap under `air_gap_nm` is air (εr 1) instead of the
//! dielectric. Damaged sidewalls: a film `d` thick of permittivity `k_d`
//! on each wall, in series with the gap's bulk, `ε₀ t / (2d/k_d + (S −
//! 2d)/k)` (capacitors in series), `d` at most `S/2`. Sloped sidewalls at
//! `θ` from the substrate: the two walls are planes meeting at an apex at
//! angle `φ = π − 2θ`, whose field is azimuthal, so `C/L = ε₀ k ln(1 +
//! 2t·cot θ / S) / φ` exactly (Smythe, Static and Dynamic Electricity,
//! the capacitance of inclined planes), the plain `ε₀ k t / S` its limit
//! at θ = 90°. A sloped damaged wall is the deck's to refuse.
//!
//! Contents:
//! - `pub fn lateralAfPerUm(p: Profile, k: f64, thickness_um: f64, gap_um: f64) ?f64`
//! - `pub fn meanWidthLoss(p: Profile, thickness_um: f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const Profile = @import("root.zig").Profile;
const epsilon0_af_per_um = @import("../closed_form.zig").epsilon0_af_per_um;

/// The coupling per µm of run between two facing walls `gap_um` apart
/// (module doc); null when `p` leaves it plain; `inf` when sloped walls
/// meet within the layer's thickness.
pub fn lateralAfPerUm(p: Profile, k: f64, thickness_um: f64, gap_um: f64) ?f64 {
    assert(k > 0.0 and thickness_um > 0.0 and gap_um > 0.0);
    assert(p.damage_nm == 0.0 or p.sidewall_deg == 90.0);
    const air = p.air_gap_nm > 0.0 and gap_um * 1000.0 < p.air_gap_nm;
    if (p.damage_nm == 0.0 and p.sidewall_deg == 90.0 and !air) return null;
    const bulk = if (air) 1.0 else k;
    if (p.damage_nm > 0.0) {
        const d = @min(p.damage_nm / 1000.0, gap_um / 2.0);
        return epsilon0_af_per_um * thickness_um / (2.0 * d / p.damage_k + (gap_um - 2.0 * d) / bulk);
    }
    if (p.sidewall_deg == 90.0) return epsilon0_af_per_um * bulk * thickness_um / gap_um;
    const theta = std.math.degreesToRadians(p.sidewall_deg);
    const opening = 2.0 * thickness_um / @tan(theta);
    if (gap_um + opening <= 0.0) return std.math.inf(f64);
    return epsilon0_af_per_um * bulk * std.math.log1p(opening / gap_um) / (std.math.pi - 2.0 * theta);
}

/// How much narrower a line's mean width is than its bottom under `p`:
/// `t·cot θ` (negative for walls leaning out).
pub fn meanWidthLoss(p: Profile, thickness_um: f64) f64 {
    if (p.sidewall_deg == 90.0) return 0.0;
    return thickness_um / @tan(std.math.degreesToRadians(p.sidewall_deg));
}

// ---- tests ----

test "plain walls are no effect; air and damage are series plates" {
    // Oracle: closed forms. Parallel plates t = 0.2 µm tall, S = 0.1 µm
    // apart in k 3.9: an air gap below 150 nm reads ε₀·1·t/S; a 10 nm film
    // of k 6 on each wall reads ε₀ t / (0.02/6 + 0.08/3.9).
    const e0 = 8.8541878128;
    try std.testing.expectEqual(@as(?f64, null), lateralAfPerUm(.{}, 3.9, 0.2, 0.1));
    try std.testing.expectEqual(@as(?f64, null), lateralAfPerUm(.{ .air_gap_nm = 50 }, 3.9, 0.2, 0.1));
    try std.testing.expectApproxEqRel(e0 * 0.2 / 0.1, lateralAfPerUm(.{ .air_gap_nm = 150 }, 3.9, 0.2, 0.1).?, 1e-14);
    try std.testing.expectApproxEqRel(e0 * 0.2 / (0.02 / 6.0 + 0.08 / 3.9), lateralAfPerUm(.{ .damage_nm = 10, .damage_k = 6 }, 3.9, 0.2, 0.1).?, 1e-14);
    // A film of the bulk's own permittivity is no film: the plain plates.
    try std.testing.expectApproxEqRel(e0 * 3.9 * 0.2 / 0.1, lateralAfPerUm(.{ .damage_nm = 10, .damage_k = 3.9 }, 3.9, 0.2, 0.1).?, 1e-14);
}

test "sloped walls are the inclined-plane closed form, the plates at 90 degrees" {
    // Oracle: closed form and its limit. At 80° the walls open by
    // 2t·cot 80° over the thickness: ε₀k ln(1 + that/S)/(π − 2·80°); by
    // 89.999999° it is within 1e-6 of the parallel plates ε₀kt/S.
    const e0 = 8.8541878128;
    const theta = std.math.degreesToRadians(80.0);
    const opening = 2.0 * 0.2 / @tan(theta);
    const want = e0 * 3.9 * @log((0.1 + opening) / 0.1) / (std.math.pi - 2.0 * theta);
    try std.testing.expectApproxEqRel(want, lateralAfPerUm(.{ .sidewall_deg = 80 }, 3.9, 0.2, 0.1).?, 1e-12);
    try std.testing.expectApproxEqRel(e0 * 3.9 * 0.2 / 0.1, lateralAfPerUm(.{ .sidewall_deg = 89.999999 }, 3.9, 0.2, 0.1).?, 1e-6);
    try std.testing.expect(lateralAfPerUm(.{ .sidewall_deg = 80 }, 3.9, 0.2, 0.1).? < e0 * 3.9 * 0.2 / 0.1);
    try std.testing.expectEqual(std.math.inf(f64), lateralAfPerUm(.{ .sidewall_deg = 100 }, 3.9, 0.2, 0.05).?);
    try std.testing.expectApproxEqRel(0.2 / @tan(theta), meanWidthLoss(.{ .sidewall_deg = 80 }, 0.2), 1e-15);
}
