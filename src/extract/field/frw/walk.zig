//! The floating random walk of one chunk of walks of one row. In: a
//! conductor's Gaussian surface, the scene, the tables, the walk indices.
//! Out: per walk, the column it ended on (a conductor, the enclosure, or
//! `rejected`), its weight there, and its weight after the first hop's
//! draw (a control variate: its expectation is exactly zero). Every number a walk draws is Philox at
//! (walk, step, purpose) under its net's key, so a walk's outcome is a pure
//! function of its index: lanes refill in any order without changing a bit.
//!
//! Estimator (Le Coz and Iverson 1992): the charge on conductor i is
//! `Q_i = −∮_G ε ∂_n φ dS`. A walk draws `r` uniformly on the surface `G`
//! (total area A), takes the cube of half-side `a` centred there, draws the
//! first exit `r₁ ∝ |∂_n P|` (green.zig) and so carries the weight
//! `ω = −ε(r)·A·K/(2a)·sign ∂_n P(r₁)`; from `r₁` it walks cube to cube
//! (each exit drawn from `P`) until it ends on conductor j or the enclosure.
//! Then `E[ω·1{ends on j}] = C_ij`, the Maxwell matrix's row i.
//!
//! Each step's cube is the largest centred one that holds no conductor,
//! crosses no grounded wall, no interface, and no far reflecting wall
//! (reach.zig); a walk within the capture distance of a conductor or a
//! grounded wall ends there (bias of order the capture distance over the
//! feature size; derive's `capture_ratio`).
//!
//! Dielectric interfaces: interface stopping, exact. Off an interface the
//! cube stops at it, so a walk lands on it exactly with probability at
//! least 1/6 a step. On it, the cube is centred on the interface and holds
//! no other; the exit is drawn from the homogeneous P and put above with
//! probability `ε_above/(ε_above + ε_below)`, else below (its height
//! mirrored). This is exact, not a finite-difference rule: with `v(z) =
//! p₁u(z) + p₂u(−z)` on the upper half (heights from the interface), flux
//! continuity makes `∂_z v = 0` there, so v's even extension is harmonic
//! in the whole cube, equals u at the centre, and takes exactly those
//! boundary values. The first hop near an interface (closer than half the
//! cube Q centred on its foot point could be) uses the same cube Q: with
//! `w(z) = u(z) − u(−z)`, odd and harmonic, `u = V + p₂W` holds on the
//! walk's own side (medium 1), so `∂_n u(r) = ∂_n(V + p₂W)(r)`, a
//! homogeneous problem in Q. The first hop is drawn in the cube centred at
//! `r` inside Q, then the walk continues homogeneously, ignoring the
//! interface, to Q's surface; there `V + p₂W` takes `f(q)` on side 1 and
//! `(p₁ − p₂) f(q↑) + 2p₂ f(q)` on side 2, drawn as one term with weight
//! `|p₁ − p₂| + 2p₂` (1 when `ε₁ ≥ ε₂`, at most 3). No hop is approximated:
//! the bias left is the capture distance's and the tables' O(h⁴).
//!
//! Open space (scene.zig): beyond twice the sphere holding every
//! conductor, a walk returns to the sphere with probability `R/r` at a
//! point drawn exactly from the exterior Poisson kernel (the interior one
//! at the Kelvin image `R²/r`, whose CDF in `cos θ` inverts in closed
//! form), else it ends at infinity, on the enclosure. Over a grounded plane
//! the images below it carry the opposite potential: a return below the
//! plane is mirrored up and its weight negated.
//!
//! Contents:
//! - `pub const rejected: u32`, `pub const max_steps: u32`
//! - `pub const Error = error{WalkTooLong}`
//! - `pub const Ctx = struct { scene, derived, tables, surface, key }`
//! - `pub const Ends = struct { column: []u32, weight: []f64, first: []f64 }`
//! - `pub fn runChunk(comptime W: comptime_int, ctx: *const Ctx, first: u32, ends: Ends, failed: *u32) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const lanes = @import("../lanes.zig");
const Lane = lanes.Lane;
const vacuum_permittivity = @import("../matvec.zig").vacuum_permittivity;
const philox = @import("philox.zig");
const green = @import("green.zig");
const Tables = green.Tables;
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;
const Derived = scene_mod.Derived;
const reach = @import("reach.zig");
const gauss = @import("gauss.zig");
const Surface = gauss.Surface;

/// The column of a walk whose surface point fell off the surface: it
/// counts, with weight 0, in no column.
pub const rejected: u32 = std.math.maxInt(u32);

/// Steps after which a walk is refused: past every bounded geometry's
/// need (a walk takes tens of steps, a capture near an edge a few dozen
/// more), so reaching it is a scene the walk cannot leave.
pub const max_steps: u32 = 1 << 20;

/// `WalkTooLong`: a walk passed `max_steps` (`failed` names it).
pub const Error = error{WalkTooLong};

/// What every walk of a chunk reads; nothing is written through it.
pub const Ctx = struct {
    scene: *const Scene,
    derived: *const Derived,
    tables: *const Tables,
    surface: *const Surface,
    key: philox.Key,
};

/// Where each walk of a chunk ended: its column, its weight there, and its
/// first-hop weight `ω₀ = −ε·A·K/(2a)·sign`, whose expectation is exactly
/// zero (the gradient table's signed masses cancel), before any later sign
/// or factor. Invariant: the three columns are equally long.
pub const Ends = struct { column: []u32, weight: []f64, first: []f64 };

/// Where a walk ended and what it carried.
const End = struct { column: u32, weight: f64 };

/// A walk after its first hop: walking at `at` with `weight`, or (not
/// walking) ended on `column` already, `rejected` off the surface; `first`
/// is the first hop's draw's weight (`Ends.first`).
const Begun = struct { walking: bool, at: [3]f64, weight: f64, first: f64, column: u32 };

/// What one step did: moved the walk, or ended it.
const Hop = union(enum) { moved: struct { at: [3]f64, weight: f64 }, end: End };

/// Walks `first .. first + ends.column.len`, `W` at a time, writing walk
/// `first + i`'s end into row `i` of `ends`. On error `failed` holds the
/// walk. Asserts `ends` non-empty and its columns equally long.
pub fn runChunk(comptime W: comptime_int, ctx: *const Ctx, first: u32, ends: Ends, failed: *u32) Error!void {
    assert(ends.column.len == ends.weight.len);
    assert(ends.column.len == ends.first.len);
    assert(ends.column.len > 0);
    const column = ends.column;
    const weight = ends.weight;
    const count: u32 = @intCast(column.len);
    var st: State(W) = .{};
    var next: u32 = 0;
    for (0..W) |k| take(W, ctx, &st, k, first, &next, count, ends);
    var bound: u64 = 0;
    while (anyLive(W, &st)) {
        bound += 1;
        assert(bound <= @as(u64, max_steps) * count + count);
        var p: [3]Lane(W) = undefined;
        for (0..3) |a| p[a] = if (W == 1) st.p[a][0] else @as(@Vector(W, f64), st.p[a]);
        const near = reach.nearest(W, ctx.scene, p);
        const dist: [W]f64 = if (W == 1) .{near.d} else near.d;
        for (0..W) |k| {
            if (!st.live[k]) continue;
            const at: [3]f64 = .{ st.p[0][k], st.p[1][k], st.p[2][k] };
            const next_hop = hop(ctx, st.walk[k], st.step[k], at, st.weight[k], dist[k], near.owner[k]) catch |err| {
                failed.* = st.walk[k];
                return err;
            };
            switch (next_hop) {
                .moved => |m| {
                    for (0..3) |a| st.p[a][k] = m.at[a];
                    st.weight[k] = m.weight;
                    st.step[k] += 1;
                },
                .end => |e| {
                    column[st.walk[k] - first] = e.column;
                    weight[st.walk[k] - first] = e.weight;
                    st.live[k] = false;
                    take(W, ctx, &st, k, first, &next, count, ends);
                },
            }
        }
    }
    assert(next == count);
}

// ---- private ----

/// `W` walks in flight, one per lane, as columns: no pointer in the state.
fn State(comptime W: comptime_int) type {
    return struct {
        p: [3][W]f64 = .{ @splat(0.0), @splat(0.0), @splat(0.0) },
        weight: [W]f64 = @splat(0.0),
        walk: [W]u32 = @splat(0),
        step: [W]u32 = @splat(0),
        live: [W]bool = @splat(false),
    };
}

/// Starts walks on lane `k` until one is still walking after its first
/// hop, recording those that ended at once; leaves the lane idle when the
/// chunk has no walk left.
fn take(comptime W: comptime_int, ctx: *const Ctx, st: *State(W), k: usize, first: u32, next: *u32, count: u32, ends: Ends) void {
    assert(!st.live[k]);
    while (next.* < count) {
        const walk = first + next.*;
        next.* += 1;
        const begun = start(ctx, walk);
        ends.first[walk - first] = begun.first;
        if (begun.column != rejected and begun.walking) {
            for (0..3) |a| st.p[a][k] = begun.at[a];
            st.weight[k] = begun.weight;
            st.walk[k] = walk;
            st.step[k] = 1;
            st.live[k] = true;
            return;
        }
        ends.column[walk - first] = begun.column;
        ends.weight[walk - first] = begun.weight;
    }
}

fn anyLive(comptime W: comptime_int, st: *const State(W)) bool {
    for (st.live) |l| if (l) return true;
    return false;
}

/// The first hop of `walk`: a surface point, the cube there (or the cube Q
/// on the interface below it), the exit drawn from the gradient table.
fn start(ctx: *const Ctx, walk: u32) Begun {
    const s = ctx.scene;
    const d = ctx.derived;
    const point = gauss.sample(ctx.surface, s, philox.block(.{ walk, 0, 2, 0 }, ctx.key));
    if (!point.accepted) return .{ .walking = false, .at = point.at, .weight = 0.0, .first = 0.0, .column = rejected };
    const r = point.at;
    const epsilon = scene_mod.epsilonAt(s, r[2]) * vacuum_permittivity;
    const scale = epsilon * ctx.surface.area * ctx.tables.gradient_norm / 2.0;
    const lim = reach.limits(s, d, r);
    const grad = green.gradientPoint(ctx.tables, philox.block(.{ walk, 0, 3, 0 }, ctx.key));
    const dir = orient(grad.point, point.axis, point.outward);

    if (lim.interface != reach.Limits.none) {
        // The cube Q centred on the foot of r on its nearest interface.
        const f = d.interfaces[lim.interface];
        const h = @abs(r[2] - f.z);
        const foot: [3]f64 = .{ r[0], r[1], f.z };
        const foot_lim = reach.limits(s, d, foot);
        const half_q = @min(@min(reach.nearest(1, s, foot).d, foot_lim.ground), @min(foot_lim.cap, foot_lim.iface_second));
        if (h < half_q / 2.0) {
            const a = half_q - h;
            const first = -scale / a * grad.sign;
            var weight = first;
            var q = add(r, a, dir);
            q = toSurfaceOf(ctx, walk, foot, half_q, q);
            // On the far side of the interface Q's boundary value is two
            // terms; one is drawn, the weight carrying their sum.
            const side: f64 = if (r[2] >= f.z) 1.0 else -1.0;
            if ((q[2] - f.z) * side < 0.0) {
                const e1 = if (side > 0.0) f.above else f.below;
                const e2 = if (side > 0.0) f.below else f.above;
                const p1 = e1 / (e1 + e2);
                const p2 = e2 / (e1 + e2);
                const norm = @abs(p1 - p2) + 2.0 * p2;
                const coin = philox.unit(philox.block(.{ walk, 0, 6, 0 }, ctx.key)[0]);
                weight *= norm;
                if (coin >= 2.0 * p2 / norm) {
                    q[2] = 2.0 * f.z - q[2];
                    if (p1 < p2) weight = -weight;
                }
            }
            return .{ .walking = true, .at = reach.fold(s, q), .weight = weight, .first = first, .column = 0 };
        }
    }
    const a = @min(@min(reach.nearest(1, s, r).d, lim.ground), @min(lim.cap, lim.iface_dist));
    assert(a > 0.0);
    const first = -scale / a * grad.sign;
    return .{ .walking = true, .at = reach.fold(s, add(r, a, dir)), .weight = first, .first = first, .column = 0 };
}

/// The walk inside cube Q (centre `centre`, half-side `half`) from `from`
/// to Q's surface, homogeneous: each cube the largest inside Q, which it
/// touches over a whole face, so each step lands on Q's surface with
/// probability at least 1/6.
fn toSurfaceOf(ctx: *const Ctx, walk: u32, centre: [3]f64, half: f64, from: [3]f64) [3]f64 {
    var q = from;
    const limit = 4096;
    for (0..limit) |sub| {
        var inner: f64 = 0.0;
        for (0..3) |a| inner = @max(inner, @abs(q[a] - centre[a]));
        const room = half - inner;
        if (room <= ctx.derived.snap) return q;
        const e = green.exitPoint(ctx.tables, philox.block(.{ walk, @intCast(sub), 4, 0 }, ctx.key));
        q = add(q, room, e);
    } else {
        // (5/6)^4096 is nothing a run will meet.
        unreachable;
    }
}

/// One step of `walk` at `at`, its nearest conductor `d_cond` away
/// (`owner`): capture, escape from open space, a hop on an interface, or a
/// homogeneous hop.
fn hop(ctx: *const Ctx, walk: u32, step: u32, at: [3]f64, weight: f64, d_cond: f64, owner: u32) Error!Hop {
    const s = ctx.scene;
    const d = ctx.derived;
    if (d_cond <= d.capture) return .{ .end = .{ .column = owner, .weight = weight } };
    const lim = reach.limits(s, d, at);
    if (lim.ground <= d.capture) return .{ .end = .{ .column = s.conductors, .weight = weight } };
    if (step >= max_steps) return error.WalkTooLong;
    switch (s.enclosure) {
        .open => |o| {
            const r = distance(at, d.centre);
            if (r >= 2.0 * d.radius) return escape(ctx, walk, step, at, weight, r, o.ground_plane);
        },
        .box => {},
    }
    const e = green.exitPoint(ctx.tables, philox.block(.{ walk, step, 0, 0 }, ctx.key));
    if (lim.interface != reach.Limits.none and lim.iface_dist <= d.snap) {
        // Centred on the interface; the side drawn by the permittivities.
        const f = d.interfaces[lim.interface];
        const a = @min(@min(d_cond, lim.ground), @min(lim.cap, lim.iface_second));
        assert(a > 0.0);
        var q = add(.{ at[0], at[1], f.z }, a, e);
        const coin = philox.unit(philox.block(.{ walk, step, 1, 0 }, ctx.key)[0]);
        const dz = @abs(q[2] - f.z);
        q[2] = if (coin * (f.above + f.below) < f.above) f.z + dz else f.z - dz;
        return .{ .moved = .{ .at = reach.fold(s, q), .weight = weight } };
    }
    const a = @min(@min(d_cond, lim.ground), @min(lim.cap, lim.iface_dist));
    assert(a > 0.0);
    return .{ .moved = .{ .at = reach.fold(s, add(at, a, e)), .weight = weight } };
}

/// From `r ≥ 2R` out in open space: back to the sphere with probability
/// `R/r`, at a point of the exterior Poisson kernel, else ended at infinity.
fn escape(ctx: *const Ctx, walk: u32, step: u32, at: [3]f64, weight: f64, r: f64, ground_plane: bool) Hop {
    const d = ctx.derived;
    const big = d.radius;
    const c = d.centre;
    assert(r >= 2.0 * big);
    const w = philox.block(.{ walk, step, 1, 0 }, ctx.key);
    if (philox.unit(w[0]) * r >= big) return .{ .end = .{ .column = ctx.scene.conductors, .weight = weight } };
    // The Kelvin image at distance rho inside; the interior Poisson kernel's
    // CDF in s = R² + rho² − 2·R·rho·cosθ inverts as s^(−1/2) linear in xi.
    const rho = big * big / r;
    const lo = 1.0 / (big + rho);
    const inv = lo + philox.unit(w[1]) * (1.0 / (big - rho) - lo);
    const s2 = 1.0 / (inv * inv);
    const cos_t = std.math.clamp((big * big + rho * rho - s2) / (2.0 * big * rho), -1.0, 1.0);
    const sin_t = @sqrt(1.0 - cos_t * cos_t);
    const phi = 2.0 * std.math.pi * philox.unit(w[2]);
    const e: [3]f64 = .{ (at[0] - c[0]) / r, (at[1] - c[1]) / r, (at[2] - c[2]) / r };
    // Any unit vector not along e, crossed twice, spans the tangent plane.
    const helper: [3]f64 = if (@abs(e[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    const e1 = normalized(cross(e, helper));
    const e2 = cross(e, e1);
    var q: [3]f64 = undefined;
    for (0..3) |a| q[a] = c[a] + big * (cos_t * e[a] + sin_t * (@cos(phi) * e1[a] + @sin(phi) * e2[a]));
    // Below a grounded plane is the image scene, at minus the potential.
    if (ground_plane and q[2] < 0.0) {
        q[2] = -q[2];
        return .{ .moved = .{ .at = q, .weight = -weight } };
    }
    return .{ .moved = .{ .at = q, .weight = weight } };
}

fn distance(p: [3]f64, q: [3]f64) f64 {
    return @sqrt((p[0] - q[0]) * (p[0] - q[0]) + (p[1] - q[1]) * (p[1] - q[1]) + (p[2] - q[2]) * (p[2] - q[2]));
}

fn cross(u: [3]f64, v: [3]f64) [3]f64 {
    return .{ u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0] };
}

fn normalized(v: [3]f64) [3]f64 {
    const n = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    assert(n > 0.0);
    return .{ v[0] / n, v[1] / n, v[2] / n };
}

/// `p + a·v`.
fn add(p: [3]f64, a: f64, v: [3]f64) [3]f64 {
    return .{ p[0] + a * v[0], p[1] + a * v[1], p[2] + a * v[2] };
}

/// The gradient table's canonical point (derivative along +z) turned so
/// its z is the face's outward normal along `axis`.
fn orient(c: [3]f64, axis: u2, outward: f64) [3]f64 {
    var v: [3]f64 = undefined;
    const ax: usize = axis;
    v[ax] = outward * c[2];
    v[(ax + 1) % 3] = c[0];
    v[(ax + 2) % 3] = c[1];
    return v;
}

// ---- tests ----

test "one face's flux under a plate in a grounded box matches the box's Fourier series" {
    // Oracle: separation of variables in the box [0,1]²×[0,c] under the
    // plate, φ = Σ A_mn sin(mπx) sin(nπy) sinh(γz)/sinh(γc) with the plate's
    // bottom at 1 and the δ-wide rim between it and the walls at 0 or at 1
    // (the true rim lies between; the two sums bracket the answer to 6e-6),
    // integrated in closed form over the face; nothing the walk computes.
    const gpa = std.testing.allocator;
    const c = 0.5;
    const delta = 1e-3;
    const w = 0.2;
    const z0 = 0.25;
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ delta, delta, c }, .{ 1.0 - delta, 1.0 - delta, c + 0.25 });
    s.enclosure = .{ .box = .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 1 }, .wall = @splat(.{ .ground, .ground }) } };
    var diag: scene_mod.Diagnostic = .{};
    var d = try scene_mod.derive(gpa, &s, 1e-5, &diag);
    defer d.deinit(gpa);
    var tables = try Tables.init(gpa, green.default_cells);
    defer tables.deinit(gpa);
    // The face z = z0 over [w, 1 − w]², outward −z (away from the plate).
    var f: Surface = .empty;
    defer f.deinit(gpa);
    for (0..3) |a| {
        try f.lo[a].append(gpa, if (a == 2) z0 else w);
        try f.hi[a].append(gpa, if (a == 2) c else 1.0 - w);
    }
    f.area = (1.0 - 2.0 * w) * (1.0 - 2.0 * w);
    try f.face_box.append(gpa, 0);
    try f.face_axis.append(gpa, 2);
    try f.face_outward.append(gpa, -1.0);
    try f.area_end.append(gpa, f.area);
    const ctx: Ctx = .{ .scene = &s, .derived = &d, .tables = &tables, .surface = &f, .key = philox.keyOf(7, 0) };

    const n = 1 << 15;
    const column = try gpa.alloc(u32, n);
    defer gpa.free(column);
    const weight = try gpa.alloc(f64, n);
    defer gpa.free(weight);
    const first = try gpa.alloc(f64, n);
    defer gpa.free(first);
    var failed: u32 = 0;
    try runChunk(lanes.host_lanes, &ctx, 0, .{ .column = column, .weight = weight, .first = first }, &failed);
    var sum: f64 = 0.0;
    var sum2: f64 = 0.0;
    for (column, weight) |col, wt| {
        const x: f64 = if (col == 0) wt else 0.0;
        sum += x;
        sum2 += x * x;
    }
    const nf: f64 = n;
    const mean = sum / nf;
    const sigma = @sqrt((sum2 / nf - mean * mean) / (nf - 1.0));

    var rim_ground: f64 = 0.0;
    var rim_held: f64 = 0.0;
    var m: f64 = 1.0;
    while (m < 200.0) : (m += 2.0) {
        var q: f64 = 1.0;
        while (q < 200.0) : (q += 2.0) {
            const pi = std.math.pi;
            const gamma = pi * @sqrt(m * m + q * q);
            const face = (2.0 / (m * pi)) * @cos(m * pi * w) * (2.0 / (q * pi)) * @cos(q * pi * w);
            const t = 16.0 / (pi * pi * m * q) * face * gamma * std.math.cosh(gamma * z0) / std.math.sinh(gamma * c);
            rim_held += t;
            rim_ground += t * @cos(m * pi * delta) * @cos(q * pi * delta);
        }
    }
    const expected = vacuum_permittivity * (rim_ground + rim_held) / 2.0;
    const bracket = vacuum_permittivity * @abs(rim_held - rim_ground) / 2.0;
    try std.testing.expect(sigma < 0.03 * expected);
    try std.testing.expect(@abs(mean - expected) <= 5.0 * sigma + bracket);
}
