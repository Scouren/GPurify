//! Laplace potential rows: the panel potential-coefficient matrix times a
//! charge vector, without forming the matrix. In: the mesh's panels and each
//! one's permittivity. Out: `y = P x`, one potential per row. Ported from
//! crates/extract/src/field/matvec.rs. A kernel-owning file: the row body
//! `potentialRow` runs on host threads (`Potential.apply`) and as the device
//! kernel `extract_potential_rows` (`gpu.zig` launches it), so the two agree
//! bit for bit.
//!
//! The substrate is a grounded plane at `z = 0`, by the method of images:
//! each panel's charge `q` at height `z` is paired with `−q` at `−z`, so the
//! potential vanishes on the plane and a conductor's charge is its
//! capacitance to the substrate (Jackson, *Classical Electrodynamics*, 3e,
//! §2.1). A far pair interacts centroid to centroid, `1/r` less `1/r̄` to the
//! image. A near pair, and each panel with itself, is integrated over both
//! rectangles, the Galerkin coefficient of potential (Ruehli & Brennan,
//! 1973; `integrals.zig`), and held in the near pairs (`near.zig`); the
//! far sum skips it, on the test `near.within` makes for both. Integrated, a
//! cube's capacitance rises monotonically toward its published value as the
//! panels shrink (testing-plan F77). Past `tree_min_panels` the far sum is
//! the tree's (`tree.zig`), within its stated bound of the dense one.
//!
//! Contents:
//! - `pub const vacuum_permittivity: f64`, `pub const near_factor: f64`, `pub const gpu_block: u32`, `pub const tree_min_panels: u32`
//! - `pub const Far = enum { dense, tree }`
//! - `pub const Potential = struct`, `deinit`,
//!   `init(gpa: Allocator, threads: u16, panels: Panels.Slice, epsilon: []const f64, rows: u32, far: Far) Allocator.Error!Potential`,
//!   `apply(m: *const Potential, x: []const f64, y: []f64) void`, `cols(m: *const Potential) Cols`
//! - `pub const Cols = struct { n, cx, cy, cz, half_diagonal, k, factor, near_start, near_col, near_val }`
//! - `pub fn potentialRow(c: anytype, i: usize, x: anytype) f64`
//! - `pub fn potentialDense(comptime W: comptime_int, c: anytype, i: usize, x: anytype) lanes.Lane(W)`
//! - private `Rule.count`, `Rule.fill`: the near-pair rule interface `near.zig` calls

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const g = @import("gompute");
const panel = @import("panel.zig");
const Ref = panel.Ref;
const Panels = panel.Panels;
const integrals = @import("integrals.zig");
const near_mod = @import("near.zig");
const NearPairs = near_mod.NearPairs;
const row_threads = @import("rows.zig");
const lanes = @import("lanes.zig");
const tree_mod = @import("tree.zig");
const Tree = tree_mod.Tree;
const P = g.GlobalPtr;

/// Vacuum permittivity, F/m. CODATA 2018.
pub const vacuum_permittivity: f64 = 8.854_187_812_8e-12;

/// A pair is near, and integrated over both rectangles, when its centroids
/// are closer than this many times the sum of the two panels' half-diagonals.
/// At 3.05 a 1 µm cube's capacitance rises monotonically under refinement (2
/// to 63 panels a side). The limit is kept off a lattice distance: every
/// squared centroid distance between equal squares of side `a` is a multiple
/// of `a²/4`, and were the limit one, round-off in the absolute centroids
/// would decide the pair (the F46 class). `2 · 3.05² a² = 18.605 a²` is
/// `0.105 a²` from the nearest.
pub const near_factor: f64 = 3.05;

/// Threads per device block of the row kernels.
pub const gpu_block: u32 = 128;

/// Panels from which `capacitance.zig` sums the far field by the tree.
/// The tree is faster from 4096 panels, but its matrix is reciprocal only
/// to its bound while the dense rows give one symmetric to the solve's
/// tolerance, which a network written from the matrix relies on; so the
/// dense rows are kept while one apply stays near a few seconds. `zig
/// build bench` (bem far field, 4 host threads) measured one apply at
/// 32768 panels as 2855 ms dense and 1005 ms by the tree.
pub const tree_min_panels: u32 = 32768;

/// How a product sums the far pairs: every one (`potentialDense`, the
/// oracle, and the device's) or by the tree's expansions.
pub const Far = enum { dense, tree };

/// The panels as SoA columns, reduced to what the kernel reads, and the near
/// pairs of the rows `apply` writes. Owns its columns.
pub const Potential = struct {
    /// Centroids, metres.
    cx: []f64,
    cy: []f64,
    cz: []f64,
    /// `√(half_u² + half_v²)`: with `near_factor`, what makes a pair near.
    half_diagonal: []f64,
    /// `1 / (4π ε₀ ε_r)` for the dielectric around each panel.
    k: []f64,
    near: NearPairs,
    /// The far field's tree, when `init` was asked for one; its moments are
    /// scratch each `apply` rewrites, so one `Potential` serves one solve
    /// at a time.
    tree: ?Tree = null,
    threads: u16,

    /// The kernel over `panels`, each in the dielectric `epsilon` gives it
    /// (all 1 for the total-charge formulation of a stratified stack, where
    /// every charge sits in vacuum), and the near pairs of its first `rows`
    /// panels: the rows `apply` writes. With `far = .tree`, asserts every
    /// `epsilon` one value (the tree factors the kernel constant out).
    /// O(`rows` · P) distance tests, or with the tree its walk's O(P log P),
    /// then a closed form for each near pair.
    pub fn init(gpa: Allocator, threads: u16, panels: Panels.Slice, epsilon: []const f64, rows: u32, far: Far) Allocator.Error!Potential {
        const n = panels.len;
        assert(epsilon.len == n and rows <= n and n < std.math.maxInt(u32));
        var m: Potential = .{ .cx = &.{}, .cy = &.{}, .cz = &.{}, .half_diagonal = &.{}, .k = &.{}, .near = .empty, .threads = threads };
        errdefer m.deinit(gpa);
        m.cx = try gpa.dupe(f64, panels.items(.cx));
        m.cy = try gpa.dupe(f64, panels.items(.cy));
        m.cz = try gpa.dupe(f64, panels.items(.cz));
        m.half_diagonal = try gpa.alloc(f64, n);
        for (m.half_diagonal, panels.items(.half_u), panels.items(.half_v)) |*h, u, v| h.* = integrals.hypot(u, v);
        m.k = try gpa.alloc(f64, n);
        for (m.k, epsilon) |*k, eps| k.* = 1.0 / (four_pi_eps0 * eps);
        if (far == .tree) {
            for (epsilon) |eps| assert(eps == epsilon[0]);
            m.tree = .empty;
            try m.tree.?.buildInto(gpa, m.cx, m.cy, m.cz, m.half_diagonal, tree_mod.default_theta);
        }
        try m.near.buildInto(gpa, threads, rows, @intCast(n), Rule{ .m = &m, .panels = panels });
        return m;
    }

    pub fn deinit(m: *Potential, gpa: Allocator) void {
        gpa.free(m.cx);
        gpa.free(m.cy);
        gpa.free(m.cz);
        gpa.free(m.half_diagonal);
        gpa.free(m.k);
        m.near.deinit(gpa);
        if (m.tree) |*t| t.deinit(gpa);
    }

    /// The columns the row body reads.
    pub fn cols(m: *const Potential) Cols {
        return .{
            .n = m.cx.len,
            .cx = m.cx.ptr,
            .cy = m.cy.ptr,
            .cz = m.cz.ptr,
            .half_diagonal = m.half_diagonal.ptr,
            .k = m.k.ptr,
            .factor = near_factor,
            .near_start = m.near.start.items.ptr,
            .near_col = m.near.column.items.ptr,
            .near_val = m.near.value.items.ptr,
        };
    }

    /// `y := P x` on the host threads: row by row through `potentialRow`,
    /// or with a tree, its moments of `x` and then each row's walk and near
    /// pairs. Writes the first `rows` entries of `y` and reads one entry of
    /// `x` per panel; asserts both long enough, so a short vector never
    /// solves a prefix.
    pub fn apply(m: *const Potential, x: []const f64, y: []f64) void {
        const rows = m.near.rows();
        assert(x.len >= m.cx.len and y.len >= rows);
        if (m.tree) |*t| {
            t.momentsOf(m.cx, m.cy, m.cz, x);
            const Walk = struct {
                c: Cols,
                t: *const Tree,
                x: []const f64,
                y: [*]f64,
                fn run(b: @This(), lo: u32, hi: u32) void {
                    for (lo..hi) |i| {
                        const far = b.c.k[i] * tree_mod.farRow(b.t, b.c, i, b.x);
                        b.y[i] = near_mod.foldRow(b.c.near_start, b.c.near_col, b.c.near_val, i, b.x, far);
                    }
                }
            };
            // The walk visits O(log P) cells and leaves of a row.
            row_threads.forBlocks(m.threads, rows, @as(u64, rows) * 64 * tree_mod.leaf, Walk{ .c = m.cols(), .t = t, .x = x, .y = y.ptr }, Walk.run);
            return;
        }
        const Body = struct {
            c: Cols,
            x: [*]const f64,
            y: [*]f64,
            fn run(b: @This(), lo: u32, hi: u32) void {
                const W = lanes.host_lanes;
                var i: usize = lo;
                while (i + W <= hi) : (i += W) {
                    const dense_rows: [W]f64 = potentialDense(W, b.c, i, b.x);
                    for (dense_rows, i..) |d, row| b.y[row] = near_mod.foldRow(b.c.near_start, b.c.near_col, b.c.near_val, row, b.x, d);
                }
                while (i < hi) : (i += 1) b.y[i] = potentialRow(b.c, i, b.x);
            }
        };
        row_threads.forBlocks(m.threads, rows, @as(u64, rows) * m.cx.len, Body{ .c = m.cols(), .x = x.ptr, .y = y.ptr }, Body.run);
    }
};

/// What `potentialRow` reads: host many-pointers here, the same fields as
/// device pointers in the kernel.
pub const Cols = struct {
    n: usize,
    cx: [*]const f64,
    cy: [*]const f64,
    cz: [*]const f64,
    half_diagonal: [*]const f64,
    k: [*]const f64,
    factor: f64,
    near_start: [*]const u32,
    near_col: [*]const u32,
    near_val: [*]const f64,
};

/// `4πε₀`, the denominator of the free-space Green's function.
const four_pi_eps0: f64 = 4.0 * std.math.pi * vacuum_permittivity;

/// The potential operator's near pairs: column `j` of row `i` is near when
/// it is the diagonal or within `near_factor`; its value is `w_ij` times the
/// mean of the two quadratures (panel `j`'s potential averaged over `i` and
/// `i`'s over `j`, equal but for the quadrature's error, so the matrix stays
/// symmetric and the solve reciprocal). The far sum skips every such pair.
const Rule = struct {
    m: *const Potential,
    panels: Panels.Slice,

    pub fn count(r: Rule, i: u32) u32 {
        if (r.m.tree) |*t| return tree_mod.nearRow(t, r.m.cols(), i, null);
        const a = r.ref(i);
        var n: u32 = 0;
        for (0..r.panels.len) |j| n += @intFromBool(j == i or near_mod.near(a, r.ref(j), near_factor));
        return n;
    }

    pub fn fill(r: Rule, i: u32, column: []u32, value: []f64) void {
        const a = r.ref(i);
        var slot: usize = 0;
        // With the tree, its walk lists the pairs and they are visited in
        // the same ascending order the scan would.
        if (r.m.tree) |*t| assert(tree_mod.nearRow(t, r.m.cols(), i, column) == column.len);
        for (0..if (r.m.tree != null) column.len else r.panels.len) |at| {
            const j = if (r.m.tree != null) column[at] else at;
            const b = r.ref(j);
            if (j != i and !near_mod.near(a, b, near_factor)) continue;
            const ik = r.m.k[i];
            const jk = r.m.k[j];
            const weight = 2.0 * ik * jk / (ik + jk);
            column[slot] = @intCast(j);
            value[slot] = if (j == i)
                weight * integrals.galerkin(b, b, true)
            else
                weight * 0.5 * (integrals.galerkin(a, b, false) + integrals.galerkin(b, a, false));
            slot += 1;
        }
        assert(slot == column.len);
    }

    fn ref(r: Rule, j: usize) Ref {
        return .of(r.panels.get(j));
    }
};

/// Row `i` of `P x`: `Σ_j w_ij x_j (1/|c_i − c_j| − 1/|c_i − c̄_j|)` over
/// the far pairs (`near.within` false; the diagonal is near),
/// `w_ij = 2 k_i k_j / (k_i + k_j)`, `c̄_j` panel `j`'s image in the plane
/// `z = 0`, then the near pairs' exact entries. A strict ascending-j fold
/// with separate multiply and add (Zig's strict float mode never contracts
/// to an FMA), then the near pairs in column order: the output bits depend
/// on it. The harmonic mean of `k` is exact in a uniform stack, where every
/// `k` is one value. `c` is a `Cols` or the kernel's device columns.
pub inline fn potentialRow(c: anytype, i: usize, x: anytype) f64 {
    return near_mod.foldRow(c.near_start, c.near_col, c.near_val, i, x, potentialDense(1, c, i, x));
}

/// The far sums of rows `i..i + W`, lane `k` row `i + k`'s exact sequence
/// of `potentialRow`'s fold (`lanes.zig`): the host's tiles at
/// `W = host_lanes`, the device and the oracle at `W = 1`. A near pair's
/// lane keeps its sum, as the scalar fold skips it (its own `1/0` is
/// computed and discarded).
pub inline fn potentialDense(comptime W: comptime_int, c: anytype, i: usize, x: anytype) lanes.Lane(W) {
    const V = lanes.Lane(W);
    const ix = lanes.load(W, c.cx, i);
    const iy = lanes.load(W, c.cy, i);
    const iz = lanes.load(W, c.cz, i);
    const ih = lanes.load(W, c.half_diagonal, i);
    const ik = lanes.load(W, c.k, i);
    const two_ik = lanes.splat(W, 2.0) * ik;
    const factor = lanes.splat(W, c.factor);
    var potential: V = lanes.splat(W, 0.0);
    var j: usize = 0;
    while (j < c.n) : (j += 1) {
        const jz = lanes.splat(W, c.cz[j]);
        const dx = ix - lanes.splat(W, c.cx[j]);
        const dy = iy - lanes.splat(W, c.cy[j]);
        const dz = iz - jz;
        // Panel j's image sits at -cz[j].
        const image_z = iz + jz;
        const plane = dx * dx + dy * dy;
        const r2 = plane + dz * dz;
        const image2 = plane + image_z * image_z;
        // `near.within`, lane by lane.
        const limit = factor * (ih + lanes.splat(W, c.half_diagonal[j]));
        const jk = lanes.splat(W, c.k[j]);
        const weight = two_ik * jk * lanes.splat(W, x[j]) / (ik + jk);
        const next = potential + (weight / @sqrt(r2) - weight / @sqrt(image2));
        if (W == 1) {
            if (!(r2 < limit * limit)) potential = next;
        } else {
            potential = @select(f64, r2 < limit * limit, potential, next);
        }
    }
    return potential;
}

// ---- private ----

fn potentialKernel(n: u64, rows: u64, cx: P(f64), cy: P(f64), cz: P(f64), half_diagonal: P(f64), k: P(f64), near_start: P(u32), near_col: P(u32), near_val: P(f64), x: P(f64), y: P(f64)) callconv(g.kernel_callconv) void {
    const i = g.globalIdX(gpu_block);
    if (i >= rows) return;
    const c = .{ .n = n, .cx = cx, .cy = cy, .cz = cz, .half_diagonal = half_diagonal, .k = k, .factor = near_factor, .near_start = near_start, .near_col = near_col, .near_val = near_val };
    y[i] = potentialRow(c, i, x);
}

comptime {
    if (g.is_device) g.exportRaw("extract_potential_rows", &potentialKernel);
}
