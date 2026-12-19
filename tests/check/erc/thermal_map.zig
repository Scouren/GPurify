//! The die's heat conduction solve (thermal/map.zig, catalog ERC-E15)
//! against closed forms that never assemble the engine's network: series
//! thermal resistances through a slab stack, the parabola of a uniformly
//! heated rod between two held ends, and the 1/r field of a point source
//! over a half space; then against a dense solve of the same network, the
//! conservation of heat, and the scaling law of a linear conductor.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const assertClose = testgen.assertClose;
const gauss = @import("multi_feed_spec.zig").gauss;
const thermal = check.erc.thermal;
const Stack = thermal.map.Stack;
const SolveScratch = check.erc.power_solve.SolveScratch;
const PowerDiag = check.erc.power_grid.PowerDiag;
const relative_tolerance = check.erc.power_solve.relative_tolerance;

// ---- private ----

/// A stack on the 1 nm grid with its lower-left corner at the origin.
fn stackOf(cell_nm: i64, nx: u32, ny: u32, thickness_m: []const f64, conductivity: []const f64, film: f64, sink_k: f64, ambient_k: f64) Stack {
    return .{ .grid = common.manufacturingGrid(), .origin = .{ .x = 0, .y = 0 }, .cell = cell_nm, .nx = nx, .ny = ny, .thickness_m = thickness_m, .conductivity = conductivity, .sink_k = sink_k, .film = film, .ambient_k = ambient_k };
}

/// The engine's temperatures, K, for `power_w`; the caller frees them.
fn solved(s: Stack, power_w: []const f64) ![]f64 {
    var scratch: SolveScratch = .{};
    defer scratch.deinit(gpa);
    var diag: PowerDiag = .{};
    try thermal.map.factor(gpa, s, &scratch);
    const out = try gpa.alloc(f64, s.cellCount());
    errdefer gpa.free(out);
    try thermal.map.solveInto(gpa, s, power_w, &scratch, out, &diag);
    return out;
}

/// The dense conductance matrix of `s` and its right-hand side for
/// `power_w`, written from the model's definition (the header of
/// thermal/map.zig) cell by cell, unknowns the rises above the sink.
fn denseOf(arena: Allocator, s: Stack, power_w: []const f64) !struct { a: []f64, b: []f64 } {
    const n: usize = s.cellCount();
    const a = try arena.alloc(f64, n * n);
    const b = try arena.alloc(f64, n);
    @memset(a, 0.0);
    @memcpy(b, power_w);
    const cell = s.cellMetres();
    const area = cell * cell;
    const nz = s.slabs();
    const plane = s.nx * s.ny;
    for (0..n) |c| {
        const z = c / plane;
        const j = (c % plane) / s.nx;
        const i = c % s.nx;
        const t = s.thickness_m[z];
        const k = s.conductivity[z];
        var neighbours: [3]?struct { usize, f64 } = .{ null, null, null };
        if (i + 1 < s.nx) neighbours[0] = .{ c + 1, k * t };
        if (j + 1 < s.ny) neighbours[1] = .{ c + s.nx, k * t };
        if (z + 1 < nz) neighbours[2] = .{ c + plane, area / (t / (2.0 * k) + s.thickness_m[z + 1] / (2.0 * s.conductivity[z + 1])) };
        for (neighbours) |nb| if (nb) |pair| {
            a[c * n + c] += pair[1];
            a[pair[0] * n + pair[0]] += pair[1];
            a[c * n + pair[0]] -= pair[1];
            a[pair[0] * n + c] -= pair[1];
        };
        if (z == 0) a[c * n + c] += area / (t / (2.0 * k));
        if (z == nz - 1 and s.film > 0.0) {
            const g = area / (t / (2.0 * k) + 1.0 / s.film);
            a[c * n + c] += g;
            b[c] += g * (s.ambient_k - s.sink_k);
        }
    }
    return .{ .a = a, .b = b };
}

/// Heat leaving through the sink and the film, W, from solved
/// temperatures: never read from the solve's own sums.
fn heatOut(s: Stack, t: []const f64) f64 {
    const cell = s.cellMetres();
    const area = cell * cell;
    const plane = s.nx * s.ny;
    const top = s.slabs() - 1;
    var out: f64 = 0.0;
    for (t[0..plane]) |v| out += (v - s.sink_k) * area / (s.thickness_m[0] / (2.0 * s.conductivity[0]));
    if (s.film > 0.0) {
        const g = area / (s.thickness_m[top] / (2.0 * s.conductivity[top]) + 1.0 / s.film);
        for (t[top * plane ..]) |v| out += (v - s.ambient_k) * g;
    }
    return out;
}

/// A random stack of up to 4 × 3 cells and 4 slabs, and random powers.
fn randomCase(arena: Allocator, seed: u64) !struct { s: Stack, power_w: []f64 } {
    var prng: std.Random.DefaultPrng = .init(seed);
    const rng = prng.random();
    const nz = rng.intRangeAtMost(u32, 1, 4);
    const thickness = try arena.alloc(f64, nz);
    const conductivity = try arena.alloc(f64, nz);
    for (thickness, conductivity) |*t, *k| {
        t.* = (0.5 + 9.5 * rng.float(f64)) * 1e-6;
        k.* = 0.5 + 150.0 * rng.float(f64);
    }
    const film: f64 = if (rng.boolean()) 0.0 else 1e3 + 1e6 * rng.float(f64);
    const s = stackOf(@as(i64, rng.intRangeAtMost(i64, 1, 20)) * 1_000, rng.intRangeAtMost(u32, 1, 4), rng.intRangeAtMost(u32, 1, 3), thickness, conductivity, film, 300.0 + 100.0 * rng.float(f64), 280.0 + 100.0 * rng.float(f64));
    const power_w = try arena.alloc(f64, s.cellCount());
    for (power_w) |*p| p.* = if (rng.boolean()) 1e-3 * rng.float(f64) else 0.0;
    return .{ .s = s, .power_w = power_w };
}

test "heat through a slab stack meets its series thermal resistances" {
    // Oracle: one-dimensional conduction, by hand. All the heat a top cell
    // makes flows down through the slabs below it to the sink, so its rise
    // is P times the half of its own slab plus every slab under it, each
    // t / (k A); the cells under it rise by the part of that path below
    // them. Six columns heated alike carry no heat sideways. With a film
    // the top cell also loses heat upward: the two paths in parallel.
    const thickness = [_]f64{ 100e-6, 2e-6, 3e-6 };
    const conductivity = [_]f64{ 148.0, 1.4, 2.0 };
    const area = 10e-6 * 10e-6;
    const p = 2e-3;
    for ([_]f64{ 0.0, 5e4 }) |film| {
        const s = stackOf(10_000, 3, 2, &thickness, &conductivity, film, 358.15, 358.15);
        const power_w = try gpa.alloc(f64, s.cellCount());
        defer gpa.free(power_w);
        @memset(power_w, 0.0);
        @memset(power_w[12..], p);
        const t = try solved(s, power_w);
        defer gpa.free(t);
        const below = (thickness[2] / (2.0 * conductivity[2]) + thickness[1] / conductivity[1] + thickness[0] / conductivity[0]) / area;
        const up = if (film > 0.0) (thickness[2] / (2.0 * conductivity[2]) + 1.0 / film) / area else std.math.inf(f64);
        const top = p / (1.0 / below + 1.0 / up);
        const down = top / below;
        for (0..6) |column| {
            try assertClose("top slab", t[12 + column] - 358.15, top, 1e-9 * top);
            try assertClose("middle slab", t[6 + column] - 358.15, down * (thickness[1] / (2.0 * conductivity[1]) + thickness[0] / conductivity[0]) / area, 1e-9 * top);
            try assertClose("substrate", t[column] - 358.15, down * thickness[0] / (2.0 * conductivity[0]) / area, 1e-9 * top);
        }
    }
}

test "a rod heated uniformly between two held ends is a parabola" {
    // Oracle: the closed form of steady conduction with a uniform source q
    // between two ends held at T₀, T = T₀ + q z (L − z) / 2k, sampled at the
    // cell centres. Twelve slabs heated alike form the rod; the sink holds
    // its bottom end and a film of 10¹⁵ W/m²K to an ambient at the sink's
    // temperature its top. The finite-volume form adds one constant: its
    // end cells see the held end half a cell away, which the parabola
    // misses by q dz² / 8k (worked by hand: the end cell's balance
    // 2k θ₁/dz − k (θ₂ − θ₁)/dz = q dz holds for the parabola plus c only
    // at c = q dz² / 8k, and a constant leaves the interior rows exact).
    const n = 12;
    const dz = 1e-6;
    const k = 2.0;
    const q = 1e15;
    const thickness: [n]f64 = @splat(dz);
    const conductivity: [n]f64 = @splat(k);
    const s = stackOf(5_000, 1, 1, &thickness, &conductivity, 1e15, 300.0, 300.0);
    const area = 5e-6 * 5e-6;
    const power_w: [n]f64 = @splat(q * dz * area);
    const t = try solved(s, &power_w);
    defer gpa.free(t);
    const length = n * dz;
    const peak = q * length * length / (8.0 * k);
    for (t, 0..) |v, i| {
        const z = (@as(f64, @floatFromInt(i)) + 0.5) * dz;
        try assertClose("parabola", v - 300.0, q * z * (length - z) / (2.0 * k) + q * dz * dz / (8.0 * k), 1e-7 * peak);
    }
}

test "a point source over a half space falls off as one over distance" {
    // Oracle: the field of a point source P in a medium of conductivity k,
    // P / (4π k r), with the method of images: the adiabatic top mirrors
    // the source (half a cell under the surface) to half a cell above it,
    // the adiabatic side walls 16.5 cells off mirror it with the same sign,
    // and the sink 24 cells down with the opposite sign (images up to three
    // box widths out and two sink periods down). Two cells on the source's
    // row, 4 and 8 cells away, differ by that sum within the grid's stated
    // error: the cubic lattice's Green's function is 1/(4π ρ) plus
    // (5 Σxᵢ⁴/ρ⁴ − 3)/(32π ρ³) (Duffin 1953), at most 1/4 of 1/ρ² relative,
    // taken as 1/2 per image; plus the outermost ring of images kept, as a
    // bound on the ones left out.
    const a = 1e-6;
    const k = 1.0;
    const p = 1e-3;
    const nx = 33;
    const nz = 24;
    const thickness: [nz]f64 = @splat(a);
    const conductivity: [nz]f64 = @splat(k);
    const s = stackOf(1_000, nx, nx, &thickness, &conductivity, 0.0, 300.0, 300.0);
    const power_w = try gpa.alloc(f64, s.cellCount());
    defer gpa.free(power_w);
    @memset(power_w, 0.0);
    const centre = 16;
    const top: usize = (nz - 1) * nx * nx;
    power_w[top + centre * nx + centre] = p;
    const t = try solved(s, power_w);
    defer gpa.free(t);
    const Images = struct {
        field: f64 = 0.0,
        lattice: f64 = 0.0,
        ring: f64 = 0.0,
        /// The images' field at `r` cells along the source's row, in units
        /// of P / (4π k a), their lattice error bound, and the outer ring's.
        fn at(r: f64) @This() {
            // Vertical offsets from the field point and signs: the source,
            // its top mirror, the sink's images and theirs, one period on.
            const depth = [_][2]f64{ .{ 0, 1 }, .{ 1, 1 }, .{ 47, -1 }, .{ 48, -1 }, .{ 48, -1 }, .{ 49, -1 }, .{ 95, 1 }, .{ 96, 1 }, .{ 96, 1 }, .{ 97, 1 } };
            const width = 33.0;
            var out: @This() = .{};
            var m: i32 = -3;
            while (m <= 3) : (m += 1) {
                var n: i32 = -3;
                while (n <= 3) : (n += 1) for (depth) |d| {
                    const x = r - width * @as(f64, @floatFromInt(m));
                    const y = width * @as(f64, @floatFromInt(n));
                    const rho = @sqrt(x * x + y * y + d[0] * d[0]);
                    out.field += d[1] / rho;
                    out.lattice += 0.5 / (rho * rho * rho);
                    if (@abs(m) == 3 or @abs(n) == 3) out.ring += d[1] / rho;
                };
            }
            return out;
        }
    };
    const unit = p / (4.0 * std.math.pi * k * a);
    const near_images = Images.at(4.0);
    const far_images = Images.at(8.0);
    const near = t[top + centre * nx + centre + 4] - 300.0;
    const far = t[top + centre * nx + centre + 8] - 300.0;
    const expected = unit * (near_images.field - far_images.field);
    const tolerance = unit * (near_images.lattice + far_images.lattice + @abs(near_images.ring - far_images.ring));
    try assertClose("1/r", near - far, expected, tolerance);
    // The bound means something: under a tenth of the difference it checks.
    try testing.expect(tolerance < 0.1 * expected);
}

test "the sparse solve agrees with a dense solve of the same network to its residual" {
    // Oracle: Gaussian elimination with partial pivoting on the dense
    // matrix written cell by cell from the model's definition. The bound is
    // the one the solve states: |e|∞ ≤ ‖A⁻¹‖∞ · 1e-10 ‖b‖₂ plus rounding,
    // ‖A⁻¹‖∞ from the dense inverse.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (0..40) |seed| {
        const case = try randomCase(arena, seed);
        const s = case.s;
        const n: usize = s.cellCount();
        const dense = try denseOf(arena, s, case.power_w);
        const inverse = try arena.alloc(f64, n * n);
        @memset(inverse, 0.0);
        for (0..n) |i| inverse[i * n + i] = 1.0;
        const copy = try arena.dupe(f64, dense.a);
        try gauss(copy, inverse, n, n);
        var norm: f64 = 0.0;
        for (0..n) |i| {
            var row: f64 = 0.0;
            for (inverse[i * n ..][0..n]) |v| row += @abs(v);
            norm = @max(norm, row);
        }
        var b2: f64 = 0.0;
        for (dense.b) |v| b2 += v * v;
        try gauss(dense.a, dense.b, n, 1);
        const t = try solved(s, case.power_w);
        defer gpa.free(t);
        var rise: f64 = 0.0;
        for (dense.b) |v| rise = @max(rise, @abs(v));
        const bound = norm * relative_tolerance * @sqrt(b2) + 1e-12 * (s.sink_k + rise);
        for (t, dense.b) |got, want| try assertClose("dense", got - s.sink_k, want, bound);
    }
}

test "the heat leaving through the boundaries is the power put in" {
    // Oracle: conservation of energy in the steady state, the boundary
    // fluxes summed here from the solved temperatures and the boundary
    // conductances. Their difference from the input is the sum of the
    // solve's residual: at most √n · 1e-10 ‖b‖₂, plus rounding.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (100..140) |seed| {
        const case = try randomCase(arena, seed);
        const s = case.s;
        const t = try solved(s, case.power_w);
        defer gpa.free(t);
        const dense = try denseOf(arena, s, case.power_w);
        var b2: f64 = 0.0;
        var b1: f64 = 0.0;
        for (dense.b) |v| {
            b2 += v * v;
            b1 += @abs(v);
        }
        var put: f64 = 0.0;
        for (case.power_w) |p| put += p;
        const n: f64 = @floatFromInt(s.cellCount());
        try assertClose("heat out", heatOut(s, t), put, @sqrt(n) * relative_tolerance * @sqrt(b2) + 1e-12 * (b1 + @abs(put)));
    }
}

test "doubling every conductivity halves every temperature rise" {
    // Oracle: a metamorphic law of linear conduction: the network's
    // conductances all scale by two (the film is a conductance too), so
    // with the ambient at the sink's temperature each rise halves.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (200..230) |seed| {
        const case = try randomCase(arena, seed);
        var s = case.s;
        s.ambient_k = s.sink_k;
        const once = try solved(s, case.power_w);
        defer gpa.free(once);
        const doubled = try arena.alloc(f64, s.slabs());
        for (doubled, s.conductivity) |*d, k| d.* = 2.0 * k;
        var twice_stack = s;
        twice_stack.conductivity = doubled;
        twice_stack.film = 2.0 * s.film;
        const twice = try solved(twice_stack, case.power_w);
        defer gpa.free(twice);
        var rise: f64 = 0.0;
        for (once) |v| rise = @max(rise, v - s.sink_k);
        for (once, twice) |a, b| try assertClose("halved", b - s.sink_k, (a - s.sink_k) / 2.0, 1e-8 * rise + 1e-12 * s.sink_k);
    }
}

test "a cell holds the points inside it, and points off the die take the edge" {
    // Oracle: hand-worked indices on a 3 × 2 grid of 10 µm cells, two slabs.
    const thickness = [_]f64{ 1e-6, 1e-6 };
    const conductivity = [_]f64{ 1.0, 1.0 };
    var s = stackOf(10_000, 3, 2, &thickness, &conductivity, 0.0, 300.0, 300.0);
    s.origin = .{ .x = -5_000, .y = 1_000 };
    try testing.expectEqual(@as(u32, 0), s.cellAt(.{ .x = -5_000, .y = 1_000 }, 0));
    try testing.expectEqual(@as(u32, 1), s.cellAt(.{ .x = 5_000, .y = 10_999 }, 0));
    try testing.expectEqual(@as(u32, 5), s.cellAt(.{ .x = 24_999, .y = 11_000 }, 0));
    try testing.expectEqual(@as(u32, 6 + 3), s.cellAt(.{ .x = -100_000, .y = 100_000 }, 1));
    try testing.expectEqual(@as(u32, 6 + 2), s.cellAt(.{ .x = 100_000, .y = -100_000 }, 1));
}
