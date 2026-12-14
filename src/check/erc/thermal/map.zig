//! The die's steady-state heat conduction (catalog ERC-E15): a grid of
//! square cells over the die, one slab per layer of the stack (the
//! substrate first), each cell a node of a thermal resistor network; a heat
//! sink at a fixed temperature under the substrate and a film coefficient
//! to an ambient temperature on top; the sides adiabatic. In: a `Stack` and
//! the power dissipated in each cell. Out: each cell's temperature.
//!
//! The network is the finite-volume form of `∇·(k ∇T) + q = 0`: a lateral
//! conductance `k t` between neighbours of one slab (a cell's face `t × a`
//! over the centre distance `a`), a vertical one `a² / (t₁/2k₁ + t₂/2k₂)`
//! between slabs, `a² / (t₀/2k₀)` from the bottom slab to the sink and
//! `a² / (t/2k + 1/h)` from the top slab to the ambient. Its Laplacian
//! plus the boundary conductances is symmetric positive definite (an
//! M-matrix: the sink anchors every cell through positive conductances).
//!
//! Solve: power/solve.zig's IC(0)-preconditioned conjugate gradient on the
//! rise above the sink, assembled and factorised once by `factor`, so a
//! coupled run that changes only the power pays one CG per iteration.
//! Roofline: one iteration is a 7-point CSR mat-vec (2 flops per nonzero,
//! 12 bytes streamed per nonzero plus an 8-byte gather) and two triangular
//! sweeps of the same pattern: about 0.1 flop per byte, memory bound on any
//! CPU, so the cost is about 3 × 20 bytes × 7 nonzeros per cell per
//! iteration. IC(0) on a 3-D Laplacian keeps CG's O(n^(1/3)) iteration
//! order (n cells) and shrinks its constant; the factor costs about one
//! iteration's traffic and is paid once. Reductions are geom.linalg's
//! strict left folds, so the bytes are fixed by the input.
//!
//! Stop and accuracy: CG stops at ‖r‖₂ ≤ 1e-10 ‖b‖₂, b the cell powers
//! (plus the film's pull toward the ambient), from a start of every cell at
//! the sink. Each temperature is then within ‖A⁻¹‖∞ · 1e-10 ‖b‖₂ of the
//! exact network's, and the heat leaving through the boundaries differs
//! from the power put in by the sum of the residual, at most
//! √n · 1e-10 ‖b‖₂ (the columns of a Laplacian sum to their boundary
//! conductance, so `Σ (A x − b)` is heat out minus heat in).
//!
//! ponytail: the solve stays on the CPU with the grid solve it shares
//! (IC(0)'s triangular sweeps are sequential); a device path would
//! precondition by Jacobi and keep the folds.
//!
//! Contents:
//! - `pub const Stack = struct`, `slabs(s) u32`, `cellCount(s) u32`, `cellAt(s, p: Point, slab: u32) u32`, `cellMetres(s) f64`
//! - `pub const max_cells: u32`, `pub const no_slab: u8`
//! - `pub fn factor(gpa: Allocator, s: Stack, scratch: *SolveScratch) Allocator.Error!void`
//! - `pub fn solveInto(gpa: Allocator, s: Stack, power_w: []const f64, scratch: *SolveScratch, out: []f64, diag: *PowerDiag) (PowerError || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const Point = geom.Point;
const power = @import("../power/root.zig");
const solve = power.solve;
const SolveScratch = solve.SolveScratch;
const PowerError = power.grid.PowerError;
const PowerDiag = power.grid.PowerDiag;
const not_an_unknown = power.grid.not_a_node;

/// The most cells a map holds: past it the cell is too small for the die
/// and the row refuses (32 MiB of temperatures, about 1 GiB of factor and
/// workspace).
pub const max_cells: u32 = 1 << 22;

/// A layer the map holds no slab for.
pub const no_slab: u8 = std.math.maxInt(u8);

/// The map's geometry and materials. Invariant: `nx`, `ny`, `cell` and
/// every thickness and conductivity positive and finite, `thickness_m` and
/// `conductivity` the same length (one to `no_slab - 1` slabs), the cell
/// count at most `max_cells`, `film >= 0`, the temperatures positive.
pub const Stack = struct {
    /// Database units to metres.
    grid: Grid,
    /// The die's lower-left corner: cell (0, 0)'s.
    origin: Point,
    /// A cell's edge, database units.
    cell: Dbu,
    nx: u32,
    ny: u32,
    /// Per slab, the substrate first: metres, and W/(m·K).
    thickness_m: []const f64,
    conductivity: []const f64,
    /// Under the substrate, K.
    sink_k: f64,
    /// W/(m²·K) from the top slab to `ambient_k`; zero for an adiabatic top.
    film: f64,
    ambient_k: f64,

    pub fn slabs(s: Stack) u32 {
        return @intCast(s.thickness_m.len);
    }

    pub fn cellCount(s: Stack) u32 {
        return s.nx * s.ny * s.slabs();
    }

    /// The cell of slab `slab` holding `p`; a point off the die takes the
    /// nearest edge cell.
    pub fn cellAt(s: Stack, p: Point, slab: u32) u32 {
        assert(slab < s.slabs());
        const i = std.math.clamp(@divFloor(p.x - s.origin.x, s.cell), 0, s.nx - 1);
        const j = std.math.clamp(@divFloor(p.y - s.origin.y, s.cell), 0, s.ny - 1);
        return (slab * s.ny + @as(u32, @intCast(j))) * s.nx + @as(u32, @intCast(i));
    }

    /// A cell's edge in metres.
    pub fn cellMetres(s: Stack) f64 {
        return s.grid.toLength(s.cell).raw * 1e-9;
    }
};

/// Assembles the network's matrix into `scratch` and factorises it, once
/// per stack; `solveInto` then reuses it for any powers.
pub fn factor(gpa: Allocator, s: Stack, scratch: *SolveScratch) Allocator.Error!void {
    assertStack(s);
    const n = s.cellCount();
    const a = s.cellMetres();
    const area = a * a;
    const nz = s.slabs();
    const branch = &scratch.branch;
    branch.clearRetainingCapacity();
    try branch.ensureTotalCapacity(gpa, 4 * @as(usize, n));
    for (0..nz) |zu| {
        const z: u32 = @intCast(zu);
        const t = s.thickness_m[z];
        const k = s.conductivity[z];
        const lateral = k * t;
        const half = t / (2.0 * k);
        const up: ?f64 = if (z + 1 < nz) area / (half + s.thickness_m[z + 1] / (2.0 * s.conductivity[z + 1])) else null;
        for (0..s.ny) |j| for (0..s.nx) |i| {
            const c: u32 = @intCast((z * s.ny + j) * s.nx + i);
            if (i + 1 < s.nx) branch.appendAssumeCapacity(.{ .a = c, .b = c + 1, .g = lateral });
            if (j + 1 < s.ny) branch.appendAssumeCapacity(.{ .a = c, .b = c + s.nx, .g = lateral });
            if (up) |g| branch.appendAssumeCapacity(.{ .a = c, .b = c + s.nx * s.ny, .g = g });
            if (z == 0) branch.appendAssumeCapacity(.{ .a = c, .b = not_an_unknown, .g = area / half });
        };
    }
    if (s.film > 0.0) {
        const top = nz - 1;
        const g = area / (s.thickness_m[top] / (2.0 * s.conductivity[top]) + 1.0 / s.film);
        try branch.ensureUnusedCapacity(gpa, s.nx * s.ny);
        for (top * s.nx * s.ny..n) |c| branch.appendAssumeCapacity(.{ .a = @intCast(c), .b = not_an_unknown, .g = g });
    }
    try solve.assembleInto(gpa, scratch, n);
    try solve.factoriseInto(gpa, scratch, n);
}

/// Each cell's temperature, K, into `out`, with `power_w[c]` watts
/// dissipated in cell `c`, on the matrix `factor` left in `scratch`.
/// Refusals, `diag` naming the cell: `NotFinite` for a non-finite power or
/// result, `NotConverged` past power/solve.zig's iteration cap.
pub fn solveInto(gpa: Allocator, s: Stack, power_w: []const f64, scratch: *SolveScratch, out: []f64, diag: *PowerDiag) (PowerError || Allocator.Error)!void {
    const n = s.cellCount();
    assert(power_w.len == n and out.len == n);
    assert(scratch.row_start.items.len == n + 1);
    for (power_w, 0..) |p, c| if (!std.math.isFinite(p)) {
        diag.at = @intCast(c);
        return error.NotFinite;
    };
    // Unknowns are rises above the sink; the film pulls the top slab toward
    // the ambient's rise.
    try scratch.rhs.resize(gpa, n);
    @memcpy(scratch.rhs.items, power_w);
    if (s.film > 0.0) {
        const a = s.cellMetres();
        const top = s.slabs() - 1;
        const g = a * a / (s.thickness_m[top] / (2.0 * s.conductivity[top]) + 1.0 / s.film);
        for (scratch.rhs.items[top * s.nx * s.ny ..]) |*b| b.* += g * (s.ambient_k - s.sink_k);
    }
    try scratch.x.resize(gpa, n);
    @memset(scratch.x.items, 0.0);
    try solve.conjugateGradient(gpa, scratch, diag);
    for (out, scratch.x.items, 0..) |*t, x, c| {
        t.* = s.sink_k + x;
        if (std.math.isFinite(t.*)) continue;
        diag.at = @intCast(c);
        return error.NotFinite;
    }
}

// ---- private ----

/// The `Stack` invariant.
fn assertStack(s: Stack) void {
    assert(s.nx > 0 and s.ny > 0 and s.cell > 0);
    assert(s.thickness_m.len == s.conductivity.len);
    assert(s.thickness_m.len > 0 and s.thickness_m.len < no_slab);
    assert(@as(u64, s.nx) * s.ny * s.thickness_m.len <= max_cells);
    for (s.thickness_m, s.conductivity) |t, k| assert(t > 0.0 and std.math.isFinite(t) and k > 0.0 and std.math.isFinite(k));
    assert(s.film >= 0.0 and std.math.isFinite(s.film));
    assert(s.sink_k > 0.0 and s.ambient_k > 0.0);
}
