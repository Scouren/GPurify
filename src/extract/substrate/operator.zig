//! The substrate operator: the box-integration conductance matrix of the
//! silicon above the region's last line, and the layered silicon below it
//! eliminated onto that line. In: the grid's lines, each region cell's
//! conductivity, each top-face node's contact-film conductance, the
//! layered part's lateral modes and per-mode depth elimination. Out: `A v`
//! over the region's nodes, `A`'s diagonal, and the column preconditioner.
//! Ported from crates/extract/src/substrate.rs (the operator of
//! `admittance`); the region, the film and the preconditioner are new.
//!
//! The nodes are `(k * nx + i) * ny + j` for the lines `k = 0 .. planes - 1`
//! from the top; the last plane carries `S = (Ux⊗Uy) diag(s) (Ux⊗Uy)ᵀ`,
//! the layered silicon below it eliminated exactly (solve.zig). Each region
//! cell gives each of its twelve edges `σ · (face area / 4) / (edge
//! length)`; a cell of `σ = 0` (a trench) gives nothing. With one plane
//! there is no region and the operator is `S` alone, bit for bit the
//! layered engine's.
//!
//! Contents:
//! - `pub const Spectral = struct`, `Spectral.apply`, `Spectral.diagonal`
//! - `pub const System = struct`, `System.apply`, `System.diagonal`
//! - `pub const Columns = struct`, `Columns.init`, `Columns.solve`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const rows = @import("../field/rows.zig");

/// `S` on one plane: `out = (Ux⊗Uy) diag(s) (Ux⊗Uy)ᵀ v`, `v[i * ny + j]`.
/// Each stage writes disjoint rows, each row's sums folded in index order,
/// so any thread count gives the same bits.
// ponytail: dense mode transforms on host threads, O(nx·ny·(nx+ny)) per apply; GPU row kernels (one body for host and device, as field/rows.zig and field/gpu.zig run the BEM rows) when a profile shows substrate solves dominate.
pub const Spectral = struct {
    nx: usize,
    ny: usize,
    ux: []const f64,
    uy: []const f64,
    s: []const f64,
    work: []f64,
    threads: u16,

    pub fn apply(op: *Spectral, v: []const f64, out: []f64) void {
        assert(v.len == op.nx * op.ny and out.len == v.len);
        const cost: u64 = @intCast(op.nx * op.ny * @max(op.nx, op.ny));
        const rows_x: u32 = @intCast(op.nx);
        // work = Uxᵀ v; out = (work Uy) ∘ s; work = Ux out; out = work Uyᵀ.
        rows.forBlocks(op.threads, rows_x, cost, Stage{ .op = op, .in = v, .out = op.work }, Stage.transposeX);
        rows.forBlocks(op.threads, rows_x, cost, Stage{ .op = op, .in = op.work, .out = out }, Stage.alongYScaled);
        rows.forBlocks(op.threads, rows_x, cost, Stage{ .op = op, .in = out, .out = op.work }, Stage.backX);
        rows.forBlocks(op.threads, rows_x, cost, Stage{ .op = op, .in = op.work, .out = out }, Stage.backY);
    }

    /// `S`'s diagonal, `Σ_ab s_ab Ux[i,a]² Uy[j,b]²`, through `T[a, j] =
    /// Σ_b s_ab Uy[j,b]²` (the same folds as summing per `(i, j)`).
    pub fn diagonal(op: *const Spectral, arena: Allocator) Allocator.Error![]f64 {
        const nx = op.nx;
        const ny = op.ny;
        assert(op.s.len == nx * ny);
        const t = try arena.alloc(f64, nx * ny);
        for (0..nx) |a| {
            for (0..ny) |j| {
                var sum: f64 = 0.0;
                for (0..ny) |b| sum += op.s[a * ny + b] * (op.uy[j * ny + b] * op.uy[j * ny + b]);
                t[a * ny + j] = sum;
            }
        }
        const out = try arena.alloc(f64, nx * ny);
        for (0..nx) |i| {
            for (0..ny) |j| {
                var sum: f64 = 0.0;
                for (0..nx) |a| sum += (op.ux[i * nx + a] * op.ux[i * nx + a]) * t[a * ny + j];
                out[i * ny + j] = sum;
            }
        }
        return out;
    }
};

/// The whole operator over `planes` planes of `nx · ny` nodes: the region
/// cells' stencil on every plane, `S` on the last (none when `spectral` is
/// null: no silicon below, or a grounded backside on the last plane), the
/// contact films on the first.
pub const System = struct {
    x: []const f64,
    y: []const f64,
    z: []const f64,
    planes: usize,
    /// Each region cell's conductivity, S/µm, `(k * (nx - 1) + ci) * (ny -
    /// 1) + cj` for `k < planes - 1`.
    sigma: []const f64,
    /// Each top-face node's contact-film conductance, S; empty for none.
    film: []const f64,
    spectral: ?*Spectral,

    /// `out = A v`. Sequential over the cells, so the bits do not depend
    /// on the thread count.
    pub fn apply(sys: *System, v: []const f64, out: []f64) void {
        const n = sys.x.len * sys.y.len;
        assert(v.len == n * sys.planes and out.len == v.len);
        const last = (sys.planes - 1) * n;
        if (sys.spectral) |op| op.apply(v[last..], out[last..]) else @memset(out[last..], 0.0);
        @memset(out[0..last], 0.0);
        var cells = sys.cellIterator();
        while (cells.next()) |c| {
            for (c.edges) |e| {
                const d = e.g * (v[e.a] - v[e.b]);
                out[e.a] += d;
                out[e.b] -= d;
            }
        }
        for (sys.film, out[0..sys.film.len], v[0..sys.film.len]) |g, *o, value| o.* += g * value;
    }

    /// `A`'s diagonal.
    pub fn diagonal(sys: *const System, arena: Allocator) Allocator.Error![]f64 {
        const n = sys.x.len * sys.y.len;
        const out = try arena.alloc(f64, n * sys.planes);
        const last = (sys.planes - 1) * n;
        if (sys.spectral) |op| @memcpy(out[last..], try op.diagonal(arena)) else @memset(out[last..], 0.0);
        @memset(out[0..last], 0.0);
        var cells = sys.cellIterator();
        while (cells.next()) |c| {
            for (c.edges) |e| {
                out[e.a] += e.g;
                out[e.b] += e.g;
            }
        }
        for (sys.film, out[0..sys.film.len]) |g, *o| o.* += g;
        assert(out.len == n * sys.planes);
        return out;
    }

    fn cellIterator(sys: *const System) CellIterator {
        return .{ .sys = sys };
    }
};

/// The preconditioner: `A`'s tridiagonal blocks along depth, one per
/// lateral node, factored once (Thomas). A held node is its own block,
/// cut from its neighbours. With one plane it is Jacobi, `r / d`.
pub const Columns = struct {
    n: usize,
    planes: usize,
    /// Each node's pivot.
    pivot: []f64,
    /// Each node's coupling to the node below over its pivot.
    upper: []f64,
    /// Each node's coupling to the node above.
    lower: []f64,

    /// Factors `sys`'s columns, `diag` its diagonal, `held` true where a
    /// node is held. Asserts each free pivot of a touched node is positive.
    pub fn init(arena: Allocator, sys: *const System, diag: []const f64, held: []const bool) Allocator.Error!Columns {
        const n = sys.x.len * sys.y.len;
        const total = n * sys.planes;
        assert(diag.len == total and held.len == total);
        const gz = try arena.alloc(f64, total);
        @memset(gz, 0.0);
        var cells = sys.cellIterator();
        while (cells.next()) |c| {
            for (c.edges[8..12]) |e| gz[e.a] += e.g;
        }
        const cols: Columns = .{ .n = n, .planes = sys.planes, .pivot = try arena.alloc(f64, total), .upper = try arena.alloc(f64, total), .lower = try arena.alloc(f64, total) };
        for (0..n) |ij| {
            for (0..sys.planes) |k| {
                const at = k * n + ij;
                const above_free = k > 0 and !held[at - n];
                const below_free = k + 1 < sys.planes and !held[at + n];
                // A held node, or one no conducting cell touches (inside a
                // trench), is its own block and stays 0.
                if (held[at] or diag[at] == 0.0) {
                    cols.pivot[at] = 1.0;
                    cols.upper[at] = 0.0;
                    cols.lower[at] = 0.0;
                    continue;
                }
                cols.lower[at] = if (above_free) -gz[at - n] else 0.0;
                cols.pivot[at] = if (above_free) diag[at] - cols.lower[at] * cols.upper[at - n] else diag[at];
                assert(cols.pivot[at] > 0.0);
                cols.upper[at] = if (below_free) -gz[at] / cols.pivot[at] else 0.0;
            }
        }
        return cols;
    }

    /// `out = M⁻¹ r`.
    pub fn solve(cols: *const Columns, r: []const f64, out: []f64) void {
        assert(r.len == cols.n * cols.planes and out.len == r.len);
        const n = cols.n;
        for (0..n) |ij| {
            out[ij] = r[ij] / cols.pivot[ij];
            for (1..cols.planes) |k| {
                const at = k * n + ij;
                out[at] = (r[at] - cols.lower[at] * out[at - n]) / cols.pivot[at];
            }
            var k = cols.planes - 1;
            while (k > 0) {
                k -= 1;
                const at = k * n + ij;
                out[at] -= cols.upper[at] * out[at + n];
            }
        }
    }
};

/// One transform stage over rows `lo..hi` of its output.
const Stage = struct {
    op: *const Spectral,
    in: []const f64,
    out: []f64,

    /// `out[a, :] = Σ_i Ux[i, a] in[i, :]`.
    fn transposeX(st: Stage, lo: u32, hi: u32) void {
        const nx = st.op.nx;
        const ny = st.op.ny;
        for (lo..hi) |a| {
            const row = st.out[a * ny ..][0..ny];
            @memset(row, 0.0);
            for (0..nx) |i| axpy(row, st.op.ux[i * nx + a], st.in[i * ny ..][0..ny]);
        }
    }

    /// `out[a, :] = (Σ_j in[a, j] Uy[j, :]) ∘ s[a, :]`.
    fn alongYScaled(st: Stage, lo: u32, hi: u32) void {
        const ny = st.op.ny;
        for (lo..hi) |a| {
            const row = st.out[a * ny ..][0..ny];
            @memset(row, 0.0);
            for (0..ny) |j| axpy(row, st.in[a * ny + j], st.op.uy[j * ny ..][0..ny]);
            for (row, st.op.s[a * ny ..][0..ny]) |*o, w| o.* *= w;
        }
    }

    /// `out[i, :] = Σ_a Ux[i, a] in[a, :]`.
    fn backX(st: Stage, lo: u32, hi: u32) void {
        const nx = st.op.nx;
        const ny = st.op.ny;
        for (lo..hi) |i| {
            const row = st.out[i * ny ..][0..ny];
            @memset(row, 0.0);
            for (0..nx) |a| axpy(row, st.op.ux[i * nx + a], st.in[a * ny ..][0..ny]);
        }
    }

    /// `out[i, j] = Σ_b in[i, b] Uy[j, b]`.
    fn backY(st: Stage, lo: u32, hi: u32) void {
        const ny = st.op.ny;
        for (lo..hi) |i| {
            const row = st.in[i * ny ..][0..ny];
            for (0..ny) |j| st.out[i * ny + j] = dot(row, st.op.uy[j * ny ..][0..ny]);
        }
    }
};

/// One edge of a cell: its two nodes and its conductance.
const Edge = struct { a: usize, b: usize, g: f64 };

/// One conducting region cell's twelve edges: four along x, four along y,
/// four along depth (each from the upper node), in that order.
const Cell = struct { edges: [12]Edge };

/// The region's conducting cells in index order.
const CellIterator = struct {
    sys: *const System,
    at: usize = 0,

    fn next(it: *CellIterator) ?Cell {
        const sys = it.sys;
        const nx = sys.x.len;
        const ny = sys.y.len;
        const cx = nx - 1;
        const cy = ny - 1;
        assert(sys.sigma.len == (sys.planes - 1) * cx * cy);
        while (it.at < sys.sigma.len) {
            const c = it.at;
            it.at += 1;
            const sigma = sys.sigma[c];
            if (sigma == 0.0) continue;
            const k = c / (cx * cy);
            const ci = c / cy % cx;
            const cj = c % cy;
            const hx = sys.x[ci + 1] - sys.x[ci];
            const hy = sys.y[cj + 1] - sys.y[cj];
            const hz = sys.z[k + 1] - sys.z[k];
            const gx = sigma * hy * hz / (4.0 * hx);
            const gy = sigma * hx * hz / (4.0 * hy);
            const gz = sigma * hx * hy / (4.0 * hz);
            const n = nx * ny;
            const o = (k * nx + ci) * ny + cj;
            // The corners: `o` plus 0 or `ny` along x, 0 or 1 along y, 0 or `n` down.
            const dx = ny;
            const dy = 1;
            const dz = n;
            return .{ .edges = .{
                .{ .a = o, .b = o + dx, .g = gx },           .{ .a = o + dy, .b = o + dy + dx, .g = gx },
                .{ .a = o + dz, .b = o + dz + dx, .g = gx }, .{ .a = o + dz + dy, .b = o + dz + dy + dx, .g = gx },
                .{ .a = o, .b = o + dy, .g = gy },           .{ .a = o + dx, .b = o + dx + dy, .g = gy },
                .{ .a = o + dz, .b = o + dz + dy, .g = gy }, .{ .a = o + dz + dx, .b = o + dz + dx + dy, .g = gy },
                .{ .a = o, .b = o + dz, .g = gz },           .{ .a = o + dx, .b = o + dx + dz, .g = gz },
                .{ .a = o + dy, .b = o + dy + dz, .g = gz }, .{ .a = o + dx + dy, .b = o + dx + dy + dz, .g = gz },
            } };
        }
        return null;
    }
};

// ---- private ----

fn axpy(row: []f64, c: f64, from: []const f64) void {
    for (row, from) |*r, f| r.* += c * f;
}

/// A strict left fold.
fn dot(a: []const f64, b: []const f64) f64 {
    var sum: f64 = 0.0;
    for (a, b) |p, q| sum += p * q;
    return sum;
}
