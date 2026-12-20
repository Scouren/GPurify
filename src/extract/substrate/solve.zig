//! The substrate solve: a silicon's port admittance matrix. In: the
//! profile (layers top-down, the backside), the die's extent and every port
//! and region edge and depth, and the medium on the grid: which port holds
//! each top-face node and how deep (a contact, or a doped volume), each
//! top-face cell's contact film, each region cell's resistivity. Out: `Y`,
//! the current into each port with one port at 1 V and the rest (and a
//! grounded backside) at 0 V, and on request each port's top-face
//! potential. Ported from crates/extract/src/substrate.rs (`admittance`);
//! the region, the volumes and the films are new (report P30).
//!
//! Laplace's equation `∇·(σ∇V) = 0` on a tensor-product grid by box
//! integration: every cell contributes to each of its twelve edges `σ ·
//! (face area / 4) / (edge length)`, a resistor network (Verghese,
//! Schmerbeck and Allstot, Kluwer 1995) on a graded grid. Lines lie on every
//! port edge and layer interface; between them the cells grow from `h₀` by
//! `r`: refinement `k` takes `h₀ = shortest gap / 4^(k+1)` and `r = 1 +
//! 2^-(k+1)` (Rust's docs said `2^(k+1)`; its code, kept here, is
//! `4^(k+1)`). Below the region (the lines down to the deepest held volume
//! or override) `σ` is a function of depth alone and the operator
//! separates: in the modes of the two lateral axes each mode `(a, b)` is a
//! tridiagonal system in depth whose elimination to the region's last line
//! is one number `s_ab`, so that line carries `S = (Ux⊗Uy) diag(s)
//! (Ux⊗Uy)ᵀ` exactly; above it the region's cells are the stencil
//! (operator.zig). Conjugate gradients, preconditioned by the depth
//! columns, solve the free nodes, each port held at 1 V in turn. With no
//! region the system is the top face alone and the preconditioner Jacobi,
//! the layered engine bit for bit; so is a region of one column under
//! every cell with no insulator, folded into the profile's layers. A
//! contact film of conductance `g` per µm² ties each top-face node under it
//! to its port by `g` times the node's share of the film (a quarter of each
//! film cell at its corner).
//!
//! Contents:
//! - `pub const Backside = enum { grounded, floating }`, `pub const Profile = struct { layers: []const [2]f64, backside: Backside }`
//! - `pub const Lines = struct`, `Lines.empty`, `deinit`
//! - `pub const Admittance = struct`, `Admittance.empty`, `deinit`, `at`, `toBackside`, `between`
//! - `pub const Override = struct { depth: f64, resistivity: f64 }`, `pub const Medium = struct`
//! - `pub const Error = error{ TooLarge, NoConvergence } || Allocator.Error`, `pub const Refusal = struct { lines: usize }`
//! - `pub const max_lines: usize`, `pub const no_port: u32`
//! - `pub fn linesInto(gpa: Allocator, profile: Profile, domain: [4]f64, xs: []const f64, ys: []const f64, depths: []const f64, level: u32, out: *Lines, refusal: *Refusal) Error!void`
//! - `pub fn admittanceInto(gpa: Allocator, threads: u16, profile: Profile, lines: *const Lines, medium: Medium, ports: u32, out: *Admittance, face: ?*std.ArrayList(f64)) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const modes = @import("modes.zig");
const operator = @import("operator.zig");
const Spectral = operator.Spectral;
const System = operator.System;
const Columns = operator.Columns;

pub const Backside = enum { grounded, floating };

/// A layered substrate: each layer's `(thickness µm, resistivity Ω·µm)`,
/// top-down, both positive; and its backside, a grounded contact or one
/// that carries no current.
pub const Profile = struct { layers: []const [2]f64, backside: Backside };

/// A solve's grid lines, µm: the two lateral axes and depth from the top.
pub const Lines = struct {
    x: std.ArrayList(f64) = .empty,
    y: std.ArrayList(f64) = .empty,
    z: std.ArrayList(f64) = .empty,

    pub const empty: Lines = .{};

    pub fn deinit(l: *Lines, gpa: Allocator) void {
        l.x.deinit(gpa);
        l.y.deinit(gpa);
        l.z.deinit(gpa);
    }
};

/// A solve's port admittance matrix: `y[p * ports + q]`, the current (A)
/// into the silicon at port `p` with port `q` at 1 V and every other port
/// (and a grounded backside) at 0 V; `nodes`, the grid's node count.
pub const Admittance = struct {
    ports: u32 = 0,
    y: std.ArrayList(f64) = .empty,
    nodes: usize = 0,

    pub const empty: Admittance = .{};

    pub fn deinit(a: *Admittance, gpa: Allocator) void {
        a.y.deinit(gpa);
    }

    /// `Y[p][q]`, siemens.
    pub fn at(a: *const Admittance, p: usize, q: usize) f64 {
        return a.y.items[p * a.ports + q];
    }

    /// The conductance from port `p` to the backside, siemens: the row sum,
    /// symmetrised with the column's.
    pub fn toBackside(a: *const Admittance, p: usize) f64 {
        var sum: f64 = 0.0;
        for (0..a.ports) |q| sum += 0.5 * (a.at(p, q) + a.at(q, p));
        return sum;
    }

    /// The conductance between ports `p` and `q`, siemens, symmetrised.
    pub fn between(a: *const Admittance, p: usize, q: usize) f64 {
        return -0.5 * (a.at(p, q) + a.at(q, p));
    }
};

/// One override of a region column: down to `depth` µm from the top the
/// silicon has `resistivity` Ω·µm, `inf` for an insulator (a trench).
pub const Override = struct { depth: f64, resistivity: f64 };

/// What the silicon holds beyond its layers, on a solve's grid. Nodes are
/// `i * ny + j`, cells `ci * (ny - 1) + cj`. Every list but `held` may be
/// empty, which reads as none.
pub const Medium = struct {
    /// Each top-face node's port, `no_port` for none.
    held: []const u32,
    /// Each top-face node's held depth, µm: its port holds every line down
    /// to it (a doped volume); 0 holds the face alone.
    held_depth: []const f64 = &.{},
    /// Each top-face cell's contact film: its port (`no_port` for none) and
    /// conductance per µm², S/µm².
    film_port: []const u32 = &.{},
    film_g: []const f64 = &.{},
    /// Each top-face cell's column: 0 for the profile alone, `c` for the
    /// overrides `columns[c - 1]`, the first whose depth is below a cell's
    /// middle setting its resistivity.
    column: []const u16 = &.{},
    columns: []const []const Override = &.{},
};

pub const Error = error{
    /// A lateral axis would hold more than `max_lines` lines; `Refusal.lines`
    /// is how many.
    TooLarge,
    /// An axis's modes, or conjugate gradients, did not converge.
    NoConvergence,
} || Allocator.Error;

pub const Refusal = struct { lines: usize = 0 };

/// The most lines on one lateral axis: the axis's modes are dense, `n²`
/// values found in `O(n³)`, which bounds a design's ports to some hundreds.
pub const max_lines: usize = 1500;

/// A top-face node no port covers, in `held`.
pub const no_port: u32 = std.math.maxInt(u32);

/// A node held at 0 V that is no port's: the grounded backside on the
/// region's last line.
const ground_hold: u32 = no_port - 1;

/// The grid under `domain` (`[x0, y0, x1, y1]`, µm) at refinement `level`
/// into `out`: lines on the domain's edges, every port edge in `xs` and `ys`
/// inside it, every layer interface and every depth in `depths` (µm from
/// the top) inside the slab, graded between. Errors: `TooLarge`.
pub fn linesInto(gpa: Allocator, profile: Profile, domain: [4]f64, xs: []const f64, ys: []const f64, depths: []const f64, level: u32, out: *Lines, refusal: *Refusal) Error!void {
    var xb: std.ArrayList(f64) = .empty;
    defer xb.deinit(gpa);
    var yb: std.ArrayList(f64) = .empty;
    defer yb.deinit(gpa);
    for ([2]*std.ArrayList(f64){ &xb, &yb }, [2][]const f64{ xs, ys }, [2][2]f64{ .{ domain[0], domain[2] }, .{ domain[1], domain[3] } }) |b, cuts, span| {
        try b.appendSlice(gpa, &span);
        for (cuts) |v| if (v > span[0] and v < span[1]) try b.append(gpa, v);
        b.shrinkRetainingCapacity(modes.distinct(b.items).len);
    }
    var zb: std.ArrayList(f64) = .empty;
    defer zb.deinit(gpa);
    try zb.append(gpa, 0.0);
    for (profile.layers) |layer| try zb.append(gpa, zb.items[zb.items.len - 1] + layer[0]);
    const slab = zb.items[zb.items.len - 1];
    for (depths) |d| if (d > 0.0 and d < slab) try zb.append(gpa, d);
    zb.shrinkRetainingCapacity(modes.distinct(zb.items).len);
    var shortest = std.math.inf(f64);
    for ([2][]const f64{ xb.items, yb.items }) |b| {
        for (b[0 .. b.len - 1], b[1..]) |lo, hi| shortest = @min(shortest, hi - lo);
    }
    const halving: f64 = @floatFromInt(@as(u32, 1) << @intCast(@min(level, 14)));
    const h0 = shortest / (4.0 * halving * halving);
    const ratio = 1.0 + 0.5 / halving;
    try modes.gradedInto(gpa, xb.items, h0, ratio, &out.x);
    try modes.gradedInto(gpa, yb.items, h0, ratio, &out.y);
    try modes.gradedInto(gpa, zb.items, h0, ratio, &out.z);
    const most = @max(out.x.items.len, out.y.items.len);
    if (most > max_lines) {
        refusal.lines = most;
        return error.TooLarge;
    }
}

/// Solves the grid `lines` with `medium` for `ports` ports into `out`, and
/// each port's top-face potential into `face` (`[p * nx * ny + node]`)
/// when it is not null. Asserts `medium`'s lists fit the grid. The mode
/// transforms run on up to `threads` threads, row by row, so the result is
/// the same for any thread count. Errors: `NoConvergence`.
pub fn admittanceInto(gpa: Allocator, threads: u16, given_profile: Profile, lines: *const Lines, given_medium: Medium, ports: u32, out: *Admittance, face: ?*std.ArrayList(f64)) Error!void {
    const x = lines.x.items;
    const y = lines.y.items;
    const z = lines.z.items;
    const nx = x.len;
    const ny = y.len;
    const n = nx * ny;
    const cells = (nx - 1) * (ny - 1);
    assert(given_medium.held.len == n and given_profile.layers.len > 0);
    assert(given_medium.held_depth.len == 0 or given_medium.held_depth.len == n);
    assert(given_medium.film_port.len == given_medium.film_g.len and (given_medium.film_port.len == 0 or given_medium.film_port.len == cells));
    assert(given_medium.column.len == 0 or given_medium.column.len == cells);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A column under every cell is a profile.
    const uniform = try foldedProfile(arena, given_profile, given_medium);
    const profile = uniform orelse given_profile;
    var medium = given_medium;
    if (uniform != null) {
        medium.column = &.{};
        medium.columns = &.{};
    }
    const planes = regionLines(medium, z) + 1;
    const total = n * planes;
    // Each node's hold: a port, `no_port`, or `ground_hold` (a grounded
    // backside on the region's last line).
    const hold = try arena.alloc(u32, total);
    @memset(hold, no_port);
    for (medium.held, 0..) |port, ij| {
        if (port == no_port) continue;
        const depth = if (medium.held_depth.len == 0) 0.0 else medium.held_depth[ij];
        for (0..planes) |k| {
            if (k > 0 and z[k] > depth) break;
            hold[k * n + ij] = port;
        }
    }
    const below = planes < z.len;
    if (!below and profile.backside == .grounded) for (hold[(planes - 1) * n ..]) |*h| {
        if (h.* == no_port) h.* = ground_hold;
    };
    const film_port, const film = try filmNodes(arena, medium, x, y);
    var spectral: ?Spectral = null;
    if (below) {
        var lx: std.ArrayList(f64) = .empty;
        var ux: std.ArrayList(f64) = .empty;
        var ly: std.ArrayList(f64) = .empty;
        var uy: std.ArrayList(f64) = .empty;
        if (!try modes.modesInto(arena, x, &lx, &ux) or !try modes.modesInto(arena, y, &ly, &uy)) return error.NoConvergence;
        const s = try depthEliminated(arena, profile, z, planes - 1, lx.items, ly.items);
        spectral = .{ .nx = nx, .ny = ny, .ux = ux.items, .uy = uy.items, .s = s, .work = try arena.alloc(f64, n), .threads = threads };
    }
    var sys: System = .{ .x = x, .y = y, .z = z, .planes = planes, .sigma = try regionSigma(arena, profile, medium, x, y, z, planes - 1), .film = film, .spectral = if (spectral) |*op| op else null };
    const diag = try sys.diagonal(arena);
    const held = try arena.alloc(bool, total);
    for (held, hold) |*b, h| b.* = h != no_port;
    const columns = try Columns.init(arena, &sys, diag, held);
    const v = try arena.alloc(f64, total);
    const r = try arena.alloc(f64, total);
    const zv = try arena.alloc(f64, total);
    const p = try arena.alloc(f64, total);
    const ap = try arena.alloc(f64, total);
    try out.y.resize(gpa, @as(usize, ports) * ports);
    @memset(out.y.items, 0.0);
    out.ports = ports;
    out.nodes = n * z.len;
    if (face) |f| try f.resize(gpa, @as(usize, ports) * n);
    for (0..ports) |driven| {
        // The held nodes at their voltages; r = −A v on the free ones, and
        // the driven port's films' current.
        for (v, hold) |*value, h| value.* = @floatFromInt(@intFromBool(h == driven));
        sys.apply(v, r);
        for (r) |*value| value.* = -value.*;
        for (film_port, film, r[0..film.len]) |fp, g, *value| {
            if (fp == driven) value.* += g;
        }
        free(held, r);
        const norm_b = @sqrt(dot(r, r));
        if (norm_b > 0.0) {
            columns.solve(r, zv);
            free(held, zv);
            @memcpy(p, zv);
            var rz = dot(r, zv);
            var converged = false;
            for (0..10 * @max(total, 100)) |_| {
                sys.apply(p, ap);
                free(held, ap);
                const alpha = rz / dot(p, ap);
                for (v, r, p, ap) |*vk, *rk, pk, apk| {
                    vk.* += alpha * pk;
                    rk.* -= alpha * apk;
                }
                if (@sqrt(dot(r, r)) <= 1e-12 * norm_b) {
                    converged = true;
                    break;
                }
                columns.solve(r, zv);
                free(held, zv);
                const next = dot(r, zv);
                const beta = next / rz;
                rz = next;
                for (p, zv) |*pk, zk| pk.* = zk + beta * pk.*;
            }
            if (!converged) return error.NoConvergence;
        }
        // The current into the silicon at each port's nodes and films.
        sys.apply(v, ap);
        for (hold, ap) |h, current| {
            if (h < ports) out.y.items[@as(usize, h) * ports + driven] += current;
        }
        for (film_port, film, v[0..film.len]) |fp, g, value| {
            if (fp != no_port) out.y.items[@as(usize, fp) * ports + driven] += g * (@as(f64, @floatFromInt(@intFromBool(fp == driven))) - value);
        }
        if (face) |f| @memcpy(f.items[driven * n ..][0..n], v[0..n]);
    }
}

// ---- private ----

/// The line index the region reaches down to: the deepest held volume or
/// override on a line of `z` (each is a break there), the last line past
/// the slab, 0 for none.
fn regionLines(medium: Medium, z: []const f64) usize {
    var deepest: f64 = 0.0;
    for (medium.held_depth, 0..) |d, ij| {
        if (medium.held[ij] != no_port) deepest = @max(deepest, d);
    }
    for (medium.columns) |column| for (column) |o| {
        deepest = @max(deepest, o.depth);
    };
    if (!(deepest > 0.0)) return 0;
    for (z, 0..) |line, k| if (line >= deepest) return k;
    return z.len - 1;
}

/// Each top-face node's film: its port (the first of its cells', in
/// index order) and its conductance, a quarter of each of its cells of
/// that port. Both empty with no films.
fn filmNodes(arena: Allocator, medium: Medium, x: []const f64, y: []const f64) Allocator.Error!struct { []u32, []f64 } {
    if (medium.film_port.len == 0) return .{ &.{}, &.{} };
    const nx = x.len;
    const ny = y.len;
    const port = try arena.alloc(u32, nx * ny);
    @memset(port, no_port);
    const g = try arena.alloc(f64, nx * ny);
    @memset(g, 0.0);
    for (0..nx - 1) |ci| {
        for (0..ny - 1) |cj| {
            const c = ci * (ny - 1) + cj;
            const fp = medium.film_port[c];
            if (fp == no_port) continue;
            const quarter = medium.film_g[c] * (x[ci + 1] - x[ci]) * (y[cj + 1] - y[cj]) / 4.0;
            for ([4]usize{ ci * ny + cj, ci * ny + cj + 1, (ci + 1) * ny + cj, (ci + 1) * ny + cj + 1 }) |node| {
                if (port[node] == no_port) port[node] = fp;
                if (port[node] == fp) g[node] += quarter;
            }
        }
    }
    for (medium.held, port, g) |h, *fp, *value| {
        // A held node's potential is its port's: no film current.
        if (h == no_port) continue;
        fp.* = no_port;
        value.* = 0.0;
    }
    return .{ port, g };
}

/// The profile with the one column every cell has folded into its layers,
/// or null: no column, two, or one with an insulator (the explicit region
/// keeps it). Every override depth and layer bottom in the slab is a layer
/// bottom; each layer takes what a cell there would.
fn foldedProfile(arena: Allocator, profile: Profile, medium: Medium) Allocator.Error!?Profile {
    if (medium.column.len == 0 or medium.column[0] == 0) return null;
    const c = medium.column[0];
    for (medium.column) |k| if (k != c) return null;
    const column = medium.columns[c - 1];
    for (column) |o| if (std.math.isInf(o.resistivity)) return null;
    var breaks: std.ArrayList(f64) = .empty;
    var slab: f64 = 0.0;
    for (profile.layers) |layer| {
        slab += layer[0];
        try breaks.append(arena, slab);
    }
    for (column) |o| if (o.depth < slab) try breaks.append(arena, o.depth);
    const bottoms = modes.distinct(breaks.items);
    const layers = try arena.alloc([2]f64, bottoms.len);
    var top: f64 = 0.0;
    for (bottoms, layers) |bottom, *layer| {
        const mid = 0.5 * (top + bottom);
        const rho = for (column) |o| {
            if (mid < o.depth) break o.resistivity;
        } else profileResistivity(profile, mid);
        layer.* = .{ bottom - top, rho };
        top = bottom;
    }
    assert(layers.len >= profile.layers.len);
    return .{ .layers = layers, .backside = profile.backside };
}

/// Each region cell's conductivity, S/µm, for the lines above `last`:
/// its column's first override below the cell's middle, else the profile.
fn regionSigma(arena: Allocator, profile: Profile, medium: Medium, x: []const f64, y: []const f64, z: []const f64, last: usize) Allocator.Error![]f64 {
    const cells = (x.len - 1) * (y.len - 1);
    const out = try arena.alloc(f64, last * cells);
    for (0..last) |k| {
        const mid = 0.5 * (z[k] + z[k + 1]);
        const plain = profileSigma(profile, mid);
        for (out[k * cells ..][0..cells], 0..) |*sigma, c| {
            const column = if (medium.column.len == 0) 0 else medium.column[c];
            sigma.* = plain;
            if (column == 0) continue;
            for (medium.columns[column - 1]) |o| if (mid < o.depth) {
                sigma.* = 1.0 / o.resistivity;
                break;
            };
        }
    }
    assert(out.len == last * cells);
    return out;
}

/// The profile's conductivity at depth `mid`: its layer whose bottom is
/// the first below it, the last layer past the slab.
fn profileSigma(profile: Profile, mid: f64) f64 {
    return 1.0 / profileResistivity(profile, mid);
}

/// The resistivity `profileSigma` inverts.
fn profileResistivity(profile: Profile, mid: f64) f64 {
    assert(profile.layers.len > 0);
    var bottom: f64 = 0.0;
    for (profile.layers) |layer| {
        bottom += layer[0];
        if (!(bottom < mid)) return layer[1];
    }
    return profile.layers[profile.layers.len - 1][1];
}

/// A strict left fold.
fn dot(a: []const f64, b: []const f64) f64 {
    var sum: f64 = 0.0;
    for (a, b) |p, q| sum += p * q;
    return sum;
}

/// Zeroes the held entries.
fn free(held: []const bool, out: []f64) void {
    for (held, out) |h, *value| {
        if (h) value.* = 0.0;
    }
}

/// Each lateral mode's depth system `Kz + (λa + λb) Bz` below line `top`
/// eliminated onto it: one number per mode `ab = a * ny + b`. A grounded
/// backside holds the last line, which leaves the system; its gap's
/// conductance stays on the line above. Asserts silicon lies below `top`.
fn depthEliminated(arena: Allocator, profile: Profile, z: []const f64, top: usize, lx: []const f64, ly: []const f64) Allocator.Error![]f64 {
    const nz = z.len;
    const cells = nz - 1;
    assert(top < cells);
    const sigma = try arena.alloc(f64, cells);
    const edge = try arena.alloc(f64, cells);
    for (sigma, edge, z[0..cells], z[1..]) |*sg, *e, upper, low| {
        sg.* = profileSigma(profile, 0.5 * (upper + low));
        e.* = sg.* / (low - upper);
    }
    const bz = try arena.alloc(f64, nz);
    for (bz, 0..) |*b, k| b.* = 0.5 * ((if (k > top) sigma[k - 1] * (z[k] - z[k - 1]) else 0.0) + (if (k < cells) sigma[k] * (z[k + 1] - z[k]) else 0.0));
    const last = switch (profile.backside) {
        .grounded => nz - 2,
        .floating => nz - 1,
    };
    assert(last >= top);
    const s = try arena.alloc(f64, lx.len * ly.len);
    for (s, 0..) |*out, ab| {
        const mu = lx[ab / ly.len] + ly[ab % ly.len];
        var q = diagAt(edge, bz, mu, last, top);
        var k = last;
        while (k > top + 1) {
            k -= 1;
            q = diagAt(edge, bz, mu, k, top) - edge[k] * edge[k] / q;
        }
        out.* = if (last == top) diagAt(edge, bz, mu, top, top) else diagAt(edge, bz, mu, top, top) - edge[top] * edge[top] / q;
    }
    return s;
}

fn diagAt(edge: []const f64, bz: []const f64, mu: f64, k: usize, top: usize) f64 {
    return (if (k > top) edge[k - 1] else 0.0) + (if (k < edge.len) edge[k] else 0.0) + mu * bz[k];
}
