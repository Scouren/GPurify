//! Through-silicon vias (catalog PEX-015, the TSV part of 3D-IC
//! extraction). In: the network, the layout, its per-polygon net column, the
//! deck's via rows and its `pex_tsv` lines. Out: every TSV cut's capacitance
//! to the grounded silicon on its net's first node, and the coupling of
//! every two cuts of different nets within the line's reach. Ported from
//! crates/extract/src/tsv.rs; the depletion and the coupling are new.
//!
//! A cut on a `pex_tsv` layer is a copper cylinder through the silicon
//! inside an oxide liner, `r = √(A/π)` the radius of the circle of the
//! cut's drawn area. The liner is a coaxial capacitor, `C_ox = 2π ε₀ k L /
//! ln((r + t) / r)` (Katti, Stucchi, De Meyer and Dehaene, IEEE Trans.
//! Electron Devices 57(1), 2010, eq. 2). With the line's `doping`,
//! `substrate` and `bias`, the cylinder, liner and silicon are a MOS
//! capacitor (Katti et al., section II-B): a depletion region from the
//! liner's outer radius `r_ox` to `r_d`, of charge `q N π (r_d² − r_ox²)`
//! per length, holds `V = ψ_s + V_ox` with `ψ_s = (q N / 2ε_si) (r_d²
//! ln(r_d/r_ox) − (r_d² − r_ox²)/2)` across the silicon and `V_ox` across
//! the liner, and `r_d` stops growing where `ψ_s = 2 φ_F` (the
//! high-frequency capacitance in inversion). Its capacitance, `C_dep = 2π
//! ε_si L / ln(r_d / r_ox)`, is in series with the liner's; a bias that
//! accumulates leaves the liner's alone. The silicon at 300 K: `ε_si =
//! 11.9`, `n_i = 9.65·10⁹ cm⁻³` (Sze and Ng, Physics of Semiconductor
//! Devices, 3rd ed., 2007, Appendix G).
//!
//! Two cuts of one layer whose centres are at most `coupling_reach` apart
//! couple through the silicon by Xu, Pavlidis and De Micheli's pair model
//! (IEEE Trans. Electron Devices 57(12), 2010) in its lossless,
//! high-frequency limit: each cut's capacitance above in series with the
//! silicon between the two depletion edges, the capacitance of two
//! parallel cylinders of radii `a` and `b` at pitch `p`, `2π ε_si L /
//! acosh((p² − a² − b²) / 2ab)` (Smythe, Static and Dynamic Electricity,
//! 1950, §4.13). The coupling is pairwise: a third cut between two does
//! not shield them, and each cut's capacitance to the grounded silicon
//! stays as it is.
//!
//! Contents:
//! - `pub const Tsv = struct { layer, length_nm, liner_nm, liner_k, resistivity_ohm_um, depletion, coupling_reach_nm }`, `pub const Depletion`
//! - `pub fn linerCapacitanceFf(tsv: Tsv, area_um2: f64) f64`
//! - `pub fn depletionRadiusUm(tsv: Tsv, area_um2: f64) f64`
//! - `pub fn capacitanceFf(tsv: Tsv, area_um2: f64) f64`
//! - `pub const silicon_k: f64`, `pub fn cylindersFf(k: f64, length_um: f64, a_um: f64, b_um: f64, pitch_um: f64) f64`
//! - `pub fn cutLawsInto(gpa: Allocator, tsvs: []const Tsv, out: *std.ArrayList(CutLaw)) Allocator.Error!void`
//! - `pub const Error = error{Overlap} || Allocator.Error`, `pub const Refusal = struct { a: PolyId, b: PolyId }`
//! - `pub fn addInto(gpa: Allocator, network: *ParasiticNetwork, store: *const GeometryStore, poly_net: []const u32, vias: Vias, tsvs: []const Tsv, grid: Grid, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const stack_mod = @import("stack.zig");
const Vias = stack_mod.Vias;
const ParasiticNetwork = @import("network.zig").ParasiticNetwork;
const CutLaw = @import("analytical.zig").CutLaw;

/// The silicon around a TSV (`doping`, `substrate`, `bias`).
pub const Depletion = ingest.deck.TsvDepletion;

/// One `pex_tsv` line, its layer resolved; an optional part null when
/// the line states none.
pub const Tsv = struct {
    layer: LayerId,
    length_nm: f64,
    liner_nm: f64,
    liner_k: f64,
    resistivity_ohm_um: ?f64 = null,
    depletion: ?Depletion = null,
    coupling_reach_nm: ?f64 = null,
};

pub const Error = error{
    /// Two coupled cuts' depletion edges meet or overlap, where the pair
    /// model has no value; `Refusal` names them.
    Overlap,
} || Allocator.Error;

pub const Refusal = struct { a: PolyId = @fromBackingInt(0), b: PolyId = @fromBackingInt(0) };

/// Silicon's relative permittivity (Sze and Ng, 2007, Appendix G).
pub const silicon_k: f64 = 11.9;

/// ε₀ in F/m, the elementary charge in C, Boltzmann's constant in J/K.
const epsilon0: f64 = 8.8541878128e-12;
const charge: f64 = 1.602176634e-19;
const boltzmann: f64 = 1.380649e-23;
/// Silicon's intrinsic carrier density at 300 K, m⁻³ (Sze and Ng, 2007,
/// Appendix G).
const silicon_ni: f64 = 9.65e15;
const kelvin: f64 = 300.0;
const um: f64 = 1e-6;
const ff_per_farad: f64 = 1e15;
/// Bisection halvings: a bracket of the liner's radius closes to round-off.
const max_halvings: u32 = 200;

/// One landed cut: its node and net, its centre in grid units, where its
/// depletion ends and its capacitance to the silicon.
const Cut = struct { poly: PolyId, node: u32, net: u32, x: geom.Dbu, y: geom.Dbu, radius_um: f64, ff: f64 };

/// The MOS capacitor's columns in SI units: the doping, m⁻³, the metal's
/// and the liner's outer radii, m, the liner's relative permittivity.
const Mos = struct {
    n: f64,
    r_m: f64,
    r_ox: f64,
    k_ox: f64,

    const Side = enum { silicon, total };

    /// The potential across the depletion region ending at `r_d`, V.
    fn silicon(m: Mos, r_d: f64) f64 {
        const r2 = r_d * r_d;
        const o2 = m.r_ox * m.r_ox;
        return charge * m.n / (2.0 * epsilon0 * silicon_k) * (r2 * @log(r_d / m.r_ox) - (r2 - o2) / 2.0);
    }

    /// The bias that holds the depletion region ending at `r_d`, V: the
    /// silicon's potential plus the liner's, which carries its charge.
    fn total(m: Mos, r_d: f64) f64 {
        const per_length = charge * m.n * std.math.pi * (r_d * r_d - m.r_ox * m.r_ox);
        return m.silicon(r_d) + per_length / (2.0 * std.math.pi * epsilon0 * m.k_ox) * @log(m.r_ox / m.r_m);
    }
};

/// The liner capacitance, fF, of one TSV whose cut covers `area_um2` µm²; a
/// liner of zero thickness reads infinite.
pub fn linerCapacitanceFf(tsv: Tsv, area_um2: f64) f64 {
    const r = @sqrt(area_um2 / std.math.pi);
    return coaxialFf(tsv.liner_k, tsv.length_nm / 1000.0, r, r + tsv.liner_nm / 1000.0);
}

/// Where the silicon's depletion ends, µm from the cut's axis: the liner's
/// outer radius with no `depletion` or a bias that accumulates, the
/// radius that holds the bias below inversion, the inversion radius past
/// it.
pub fn depletionRadiusUm(tsv: Tsv, area_um2: f64) f64 {
    assert(area_um2 > 0.0 and tsv.liner_nm > 0.0);
    const r_m = @sqrt(area_um2 / std.math.pi) * um;
    const r_ox = r_m + tsv.liner_nm * 1e-9;
    const d = tsv.depletion orelse return r_ox / um;
    const volts = d.bias_mv / 1000.0 * @as(f64, switch (d.substrate) {
        .p => 1.0,
        .n => -1.0,
    });
    if (!(volts > 0.0)) return r_ox / um;
    const mos: Mos = .{ .n = d.doping_per_cm3 * 1e6, .r_m = r_m, .r_ox = r_ox, .k_ox = tsv.liner_k };
    const inversion = 2.0 * boltzmann * kelvin / charge * @log(mos.n / silicon_ni);
    // The inversion radius, then the bias's radius inside it.
    var hi = 2.0 * r_ox;
    var doublings: u32 = 0;
    while (mos.silicon(hi) < inversion) : (doublings += 1) {
        assert(doublings < max_halvings);
        hi *= 2.0;
    }
    const r_max = bisect(mos, .silicon, inversion, r_ox, hi);
    if (mos.total(r_max) <= volts) return r_max / um;
    return bisect(mos, .total, volts, r_ox, r_max) / um;
}

/// One TSV's capacitance to the silicon beyond its depletion, fF: the
/// liner's in series with the depletion's.
pub fn capacitanceFf(tsv: Tsv, area_um2: f64) f64 {
    const liner = linerCapacitanceFf(tsv, area_um2);
    const r_ox = @sqrt(area_um2 / std.math.pi) + tsv.liner_nm / 1000.0;
    const r_d = depletionRadiusUm(tsv, area_um2);
    if (r_d <= r_ox) return liner;
    const depletion = coaxialFf(silicon_k, tsv.length_nm / 1000.0, r_ox, r_d);
    return 1.0 / (1.0 / liner + 1.0 / depletion);
}

/// The capacitance, fF, through a medium of permittivity `k` between two
/// parallel cylinders `length_um` long of radii `a_um` and `b_um`, their axes `pitch_um` apart (more than
/// `a + b`).
pub fn cylindersFf(k: f64, length_um: f64, a_um: f64, b_um: f64, pitch_um: f64) f64 {
    assert(k > 0.0 and a_um > 0.0 and b_um > 0.0 and pitch_um > a_um + b_um);
    const x = (pitch_um * pitch_um - a_um * a_um - b_um * b_um) / (2.0 * a_um * b_um);
    return 2.0 * std.math.pi * epsilon0 * k * length_um * um / std.math.acosh(x) * ff_per_farad;
}

/// Appends the cut resistance law of every TSV that states a
/// `resistivity`: `ρ·L` in Ω·µm², each cut reading it over its own area.
pub fn cutLawsInto(gpa: Allocator, tsvs: []const Tsv, out: *std.ArrayList(CutLaw)) Allocator.Error!void {
    for (tsvs) |tsv| if (tsv.resistivity_ohm_um) |rho| {
        assert(rho > 0.0 and tsv.length_nm > 0.0);
        try out.append(gpa, .{ .layer = tsv.layer, .ohm_um2 = rho * tsv.length_nm / 1000.0 });
    };
}

/// Adds every TSV cut's capacitance to ground on the first node of the net
/// of the conductor shape its centre lands on (the plates its layer joins,
/// in deck order, each layer's first shape holding the point), and every
/// coupling the line's reach asks for, then restores canonical order. A
/// cut on no net's shape, or on a net with no node, adds nothing. Errors:
/// `Overlap`, `network` then holding the ground capacitances unsorted.
pub fn addInto(gpa: Allocator, network: *ParasiticNetwork, store: *const GeometryStore, poly_net: []const u32, vias: Vias, tsvs: []const Tsv, grid: Grid, refusal: *Refusal) Error!void {
    if (tsvs.len == 0) return;
    assert(poly_net.len == store.polyCount());
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    var cuts: std.ArrayList(Cut) = .empty;
    defer cuts.deinit(gpa);
    for (tsvs) |tsv| {
        cuts.clearRetainingCapacity();
        const rows = store.polysOnLayer(tsv.layer);
        for (rows.start..rows.end) |row| {
            const cut: PolyId = @fromBackingInt(@intCast(row));
            const centre = geom.ops.centre(store.polyBbox(cut));
            const net = landing(store, poly_net, vias, tsv.layer, centre) orelse continue;
            const node = network.firstNode(net) orelse continue;
            const ring = store.polyVerts(cut);
            const area = @as(f64, @floatFromInt(@abs(geom.ops.area2(ring.xs, ring.ys)) / 2)) / (per_um * per_um);
            const ff = capacitanceFf(tsv, area);
            try network.push(gpa, node, .ground, .ground_cap, ff);
            try cuts.append(gpa, .{ .poly = cut, .node = @backingInt(node), .net = net, .x = centre.x, .y = centre.y, .radius_um = depletionRadiusUm(tsv, area), .ff = ff });
        }
        if (tsv.coupling_reach_nm) |reach_nm| try couple(gpa, network, cuts.items, tsv.length_nm / 1000.0, reach_nm / 1000.0 * per_um, per_um, refusal);
    }
    try network.sortCanonical(gpa);
}

// ---- private ----

/// The coaxial capacitance, fF, of `length_um` of a dielectric of relative
/// permittivity `k` between radii `inner_um` and `outer_um`.
fn coaxialFf(k: f64, length_um: f64, inner_um: f64, outer_um: f64) f64 {
    return 2.0 * std.math.pi * epsilon0 * k * length_um * um / @log(outer_um / inner_um) * ff_per_farad;
}

/// The radius in `[lo, hi]` where `side` of `m` reaches `target`; both
/// sides grow with the radius.
fn bisect(m: Mos, side: Mos.Side, target: f64, lo_in: f64, hi_in: f64) f64 {
    var lo = lo_in;
    var hi = hi_in;
    assert(lo < hi);
    for (0..max_halvings) |_| {
        const mid = lo + (hi - lo) / 2.0;
        if (mid <= lo or mid >= hi) break;
        const v = switch (side) {
            .silicon => m.silicon(mid),
            .total => m.total(mid),
        };
        if (v < target) lo = mid else hi = mid;
    }
    assert(lo <= hi);
    return lo + (hi - lo) / 2.0;
}

/// The net of the first conductor shape, in the via rows' order, that
/// holds `centre` on a plate `cut_layer` joins.
fn landing(store: *const GeometryStore, poly_net: []const u32, vias: Vias, cut_layer: LayerId, centre: geom.Point) ?u32 {
    for (vias.cut, vias.connects) |via_cut, plates| {
        if (via_cut != cut_layer) continue;
        for (plates) |on| {
            const rows = store.polysOnLayer(on);
            const hit = for (rows.start..rows.end) |p| {
                if (store.polyContainsPoint(@fromBackingInt(@intCast(p)), centre)) break p;
            } else continue;
            if (poly_net[hit] != stack_mod.none) return poly_net[hit];
        }
    }
    return null;
}

/// Every pair of `cuts` of different nets whose centres are at most
/// `reach_dbu` apart: the two capacitances in series with the silicon's
/// between their depletion edges, as a coupling. Sorts `cuts` by `x`.
fn couple(gpa: Allocator, network: *ParasiticNetwork, cuts: []Cut, length_um: f64, reach_dbu: f64, per_um: f64, refusal: *Refusal) Error!void {
    std.mem.sortUnstable(Cut, cuts, {}, struct {
        fn less(_: void, a: Cut, b: Cut) bool {
            return a.x < b.x or (a.x == b.x and @backingInt(a.poly) < @backingInt(b.poly));
        }
    }.less);
    for (cuts, 0..) |a, i| {
        for (cuts[i + 1 ..]) |b| {
            const dx: f64 = @floatFromInt(b.x - a.x);
            if (dx > reach_dbu) break;
            const dy: f64 = @floatFromInt(b.y - a.y);
            const d = @sqrt(dx * dx + dy * dy);
            if (d > reach_dbu or a.net == b.net) continue;
            const pitch = d / per_um;
            if (pitch <= a.radius_um + b.radius_um) {
                refusal.* = .{ .a = a.poly, .b = b.poly };
                return error.Overlap;
            }
            const silicon = cylindersFf(silicon_k, length_um, a.radius_um, b.radius_um, pitch);
            const ff = 1.0 / (1.0 / a.ff + 1.0 / silicon + 1.0 / b.ff);
            try network.push(gpa, .at(@min(a.node, b.node)), .at(@max(a.node, b.node)), .coupling_cap, ff);
        }
    }
}

// ---- tests ----

test "a tsv liner is the coaxial closed form" {
    // Oracle: closed form (Katti et al. 2010, eq. 2), written out: a 5 × 5
    // µm cut is a cylinder of radius `5/√π`; 50 µm long in a 0.2 µm liner of
    // k = 3.9 it is `2π ε₀ k L / ln((r + t)/r)`.
    const r = 5.0 / @sqrt(std.math.pi);
    const want = 2.0 * std.math.pi * 8.8541878128e-3 * 3.9 * 50.0 / @log((r + 0.2) / r);
    try std.testing.expectApproxEqRel(want, linerCapacitanceFf(.{ .layer = @fromBackingInt(0), .length_nm = 50_000, .liner_nm = 200, .liner_k = 3.9 }, 25.0), 1e-12);
}

test "a bias that accumulates leaves the liner alone" {
    // Oracle: the MOS capacitor's definition (Katti et al. 2010, II-B): a
    // p substrate under a negative bias, or an n one under a positive,
    // accumulates and depletes nothing.
    const base: Tsv = .{ .layer = @fromBackingInt(0), .length_nm = 50_000, .liner_nm = 200, .liner_k = 3.9 };
    var p = base;
    p.depletion = .{ .doping_per_cm3 = 1e15, .substrate = .p, .bias_mv = -500 };
    var n = base;
    n.depletion = .{ .doping_per_cm3 = 1e15, .substrate = .n, .bias_mv = 500 };
    try std.testing.expectEqual(linerCapacitanceFf(base, 25.0), capacitanceFf(p, 25.0));
    try std.testing.expectEqual(linerCapacitanceFf(base, 25.0), capacitanceFf(n, 25.0));
}
