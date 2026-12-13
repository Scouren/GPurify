//! A region's resistance along the current path and by mesh (catalog
//! PEX-001 limits, PEX-016; report P25, P26), held to closed forms, to a
//! Laplace solve written here, and to the network laws. New in the Zig
//! port: the Rust original has no such model.
//!
//! The reference solve (`Laplace`) is not the package's: a uniform grid of
//! square cells, red-black successive over-relaxation, no elimination and
//! no grading. Each reference is solved at two resolutions; the tolerance
//! is the step between them, the reference's own convergence.
//!
//! Contents: helpers `Laplace`, `conductance`, `twoTerminal`, `effective`,
//! `stepExcess`, `randomPolygon`; then the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const extract = @import("extract");
const region_ = extract.resist.region;
const Region = region_.Region;
const Model = region_.Model;
const gpa = testing.allocator;

/// A Laplace solve on a uniform grid of `n` square cells per unit: the
/// region a union of unit blocks, each contact a set of blocks held at a
/// potential, between them the two-point flux of unit-square cells, by
/// red-black successive over-relaxation.
const Laplace = struct {
    /// Blocks `[x, y]` of the region, and of the two contacts.
    blocks: []const [2]u32,
    high: []const [2]u32,
    low: []const [2]u32,

    /// The resistance between the contacts, in squares.
    fn squares(l: Laplace, n: u32) !f64 {
        var w: u32 = 0;
        var h: u32 = 0;
        for (l.blocks) |b| {
            w = @max(w, b[0] + 1);
            h = @max(h, b[1] + 1);
        }
        const nx = w * n;
        const ny = h * n;
        // 0 outside, 1 free, 2 held high, 3 held low.
        const kind = try gpa.alloc(u8, nx * ny);
        defer gpa.free(kind);
        @memset(kind, 0);
        inline for (.{ .{ l.blocks, 1 }, .{ l.high, 2 }, .{ l.low, 3 } }) |set| {
            for (set[0]) |b| for (0..n) |dy| for (0..n) |dx| {
                kind[(b[1] * n + dy) * nx + b[0] * n + dx] = set[1];
            };
        }
        const v = try gpa.alloc(f64, nx * ny);
        defer gpa.free(v);
        for (kind, v) |k, *p| p.* = if (k == 2) 1.0 else 0.0;
        const omega = 2.0 / (1.0 + std.math.sin(std.math.pi / @as(f64, @floatFromInt(@max(nx, ny)))));
        var sweep: u32 = 0;
        while (sweep < 200_000) : (sweep += 1) {
            var change: f64 = 0.0;
            for (0..2) |colour| for (0..ny) |y| for (0..nx) |x| {
                if ((x + y) % 2 != colour or kind[y * nx + x] != 1) continue;
                var sum: f64 = 0.0;
                var weight: f64 = 0.0;
                for ([_][2]i64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
                    const xx = @as(i64, @intCast(x)) + d[0];
                    const yy = @as(i64, @intCast(y)) + d[1];
                    if (xx < 0 or yy < 0 or xx >= nx or yy >= ny) continue;
                    const at: usize = @intCast(yy * nx + xx);
                    // A held cell's edge is the equipotential: half a cell away.
                    const g: f64 = switch (kind[at]) {
                        0 => continue,
                        1 => 1.0,
                        else => 2.0,
                    };
                    sum += g * v[at];
                    weight += g;
                }
                const next = v[y * nx + x] + omega * (sum / weight - v[y * nx + x]);
                change = @max(change, @abs(next - v[y * nx + x]));
                v[y * nx + x] = next;
            };
            if (change < 1e-13) break;
        }
        try testing.expect(sweep < 200_000);
        // The current out of the high contact into free cells.
        var current: f64 = 0.0;
        for (0..ny) |y| for (0..nx) |x| {
            if (kind[y * nx + x] != 2) continue;
            for ([_][2]i64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
                const xx = @as(i64, @intCast(x)) + d[0];
                const yy = @as(i64, @intCast(y)) + d[1];
                if (xx < 0 or yy < 0 or xx >= nx or yy >= ny) continue;
                const at: usize = @intCast(yy * nx + xx);
                if (kind[at] == 1) current += 2.0 * (1.0 - v[at]);
                if (kind[at] == 3) current += 1.0;
            }
        };
        return 1.0 / current;
    }

    /// The same region for the package: each block `unit` dbu square.
    fn region(l: Laplace, arena: std.mem.Allocator, unit: Dbu) !Region {
        const rects = try arena.alloc(Bbox, l.blocks.len);
        for (l.blocks, rects) |b, *r| r.* = box(b, unit);
        const contacts = try arena.alloc(Bbox, l.high.len + l.low.len);
        const terminal = try arena.alloc(u32, contacts.len);
        for (l.high, 0..) |b, i| {
            contacts[i] = box(b, unit);
            terminal[i] = 0;
        }
        for (l.low, l.high.len..) |b, i| {
            contacts[i] = box(b, unit);
            terminal[i] = 1;
        }
        return .{ .rects = rects, .contacts = contacts, .contact_terminal = terminal, .terminals = 2 };
    }

    fn box(b: [2]u32, unit: Dbu) Bbox {
        const x: Dbu = @intCast(b[0]);
        const y: Dbu = @intCast(b[1]);
        return .{ .xlo = x * unit, .ylo = y * unit, .xhi = (x + 1) * unit, .yhi = (y + 1) * unit };
    }
};

// ---- private ----

/// The conductance matrix of `region`, into `g` (`terminals²`).
fn conductance(region: Region, model: Model, pitch: Dbu, sheet: f64, g: []f64) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const alias = try arena.allocator().alloc(u32, region.terminals);
    var count: u64 = 0;
    try region_.conductanceInto(arena.allocator(), region, model, pitch, sheet, g, alias, &count);
}

/// The resistance between the two terminals of `region`.
fn twoTerminal(region: Region, model: Model, pitch: Dbu, sheet: f64) !f64 {
    var g: [4]f64 = undefined;
    try conductance(region, model, pitch, sheet, &g);
    return -1.0 / g[1];
}

/// The effective resistance between terminals `a` and `b` of the Laplacian
/// `g` (`k²`), every other terminal floating: `1 / (G_aa - G_a,rest
/// G_rest^-1 G_rest,a)` with `b` grounded, by Gaussian elimination here.
fn effective(g: []const f64, k: usize, a: usize, b: usize) !f64 {
    var m = try gpa.alloc(f64, k * k);
    defer gpa.free(m);
    @memcpy(m, g);
    // Eliminate every terminal but `a` and `b`, then the two left.
    for (0..k) |v| {
        if (v == a or v == b) continue;
        const d = m[v * k + v];
        for (0..k) |r| for (0..k) |c| {
            if (r == v or c == v) continue;
            m[r * k + c] -= m[r * k + v] * m[v * k + c] / d;
        };
        for (0..k) |i| {
            m[v * k + i] = 0;
            m[i * k + v] = 0;
        }
    }
    return 1.0 / m[a * k + a];
}

/// The excess squares of a one-sided width step from `a` to `b > a`, by
/// the Schwarz-Christoffel map of the step: with `α = a / b`, `(1/π) ((α +
/// 1/α) ln((1 + α) / (1 - α)) - 2 ln(4α / (1 - α²)))` (the step of P. M.
/// Hall, Thin Solid Films 1 (1967) 277; checked here against the Laplace
/// solve). A centred step is two one-sided halves in parallel: half of it.
fn stepExcess(alpha: f64) f64 {
    return ((alpha + 1.0 / alpha) * @log((1.0 + alpha) / (1.0 - alpha)) - 2.0 * @log(4.0 * alpha / (1.0 - alpha * alpha))) / std.math.pi;
}

/// A random edge-connected polygon of unit blocks on a 5 x 5 lattice, the
/// blocks a walk visits; its first and last blocks are the contacts.
fn randomPolygon(rng: std.Random, out: *std.ArrayList([2]u32)) !void {
    out.clearRetainingCapacity();
    var at: [2]u32 = .{ rng.uintLessThan(u32, 5), rng.uintLessThan(u32, 5) };
    try out.append(gpa, at);
    var steps: u32 = 0;
    while (out.items.len < 9 and steps < 1000) : (steps += 1) {
        const d = rng.uintLessThan(u32, 4);
        const next: [2]i64 = .{ @as(i64, at[0]) + @as(i64, if (d == 0) 1 else if (d == 1) -1 else 0), @as(i64, at[1]) + @as(i64, if (d == 2) 1 else if (d == 3) -1 else 0) };
        if (next[0] < 0 or next[1] < 0 or next[0] > 4 or next[1] > 4) continue;
        at = .{ @intCast(next[0]), @intCast(next[1]) };
        const seen = for (out.items) |b| {
            if (b[0] == at[0] and b[1] == at[1]) break true;
        } else false;
        if (!seen) try out.append(gpa, at);
    }
}

// ---- tests ----

test "resist: the reference solve gives a bar's squares" {
    // Oracle: closed form, `L / W`: four blocks in a row with the end
    // blocks held is two squares, at any resolution. It checks the
    // reference, so its tolerance is the relaxation's stopping test.
    const l: Laplace = .{ .blocks = &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 0 }, .{ 3, 0 } }, .high = &.{.{ 0, 0 }}, .low = &.{.{ 3, 0 }} };
    try testing.expectApproxEqAbs(2.0, try l.squares(4), 1e-9);
    try testing.expectApproxEqAbs(2.0, try l.squares(8), 1e-9);
}

test "resist: a width step counts its conformal excess, not the region's box" {
    // Oracle: the conformal map of a one-sided step (`stepExcess`, written
    // out here): a 1 µm wide run 8 µm long, then 2 µm wide 8 µm long,
    // contacts covering the ends' last 0.1 µm, is 7.9 + 3.95 + 0.2498
    // squares; a centred step, half the excess. Tolerance 0.005 squares,
    // the path model's own extrapolation residual on the bend.
    const narrow: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 8000, .yhi = 1000 };
    const one_sided: Region = .{
        .rects = &.{ narrow, .{ .xlo = 8000, .ylo = 0, .xhi = 16000, .yhi = 2000 } },
        .contacts = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 100, .yhi = 1000 }, .{ .xlo = 15900, .ylo = 0, .xhi = 16000, .yhi = 2000 } },
        .contact_terminal = &.{ 0, 1 },
        .terminals = 2,
    };
    const runs = 7.9 + 3.95;
    try testing.expectApproxEqAbs(runs + stepExcess(0.5), try twoTerminal(one_sided, .path, 0, 1.0), 0.005);
    const centred: Region = .{
        .rects = &.{ .{ .xlo = 0, .ylo = 500, .xhi = 8000, .yhi = 1500 }, .{ .xlo = 8000, .ylo = 0, .xhi = 16000, .yhi = 2000 } },
        .contacts = &.{ .{ .xlo = 0, .ylo = 500, .xhi = 100, .yhi = 1500 }, .{ .xlo = 15900, .ylo = 0, .xhi = 16000, .yhi = 2000 } },
        .contact_terminal = &.{ 0, 1 },
        .terminals = 2,
    };
    try testing.expectApproxEqAbs(runs + stepExcess(0.5) / 2.0, try twoTerminal(centred, .path, 0, 1.0), 0.005);
    // The mesh converges on it as its pitch halves.
    const coarse = try twoTerminal(one_sided, .mesh, 200, 1.0) - runs - stepExcess(0.5);
    const fine = try twoTerminal(one_sided, .mesh, 100, 1.0) - runs - stepExcess(0.5);
    try testing.expect(@abs(fine) < @abs(coarse));
    try testing.expect(@abs(fine) < 0.02);
}

test "resist: a tee follows the current into its stem" {
    // Oracle: the reference Laplace solve of a tee (no published value is
    // at hand offline): a bar of nine blocks with a stem of four up from
    // its middle block, current from the bar's left end block to the
    // stem's top block, the right arm floating. Tolerance: the reference's
    // step from 8 to 16 cells per block. The region's box would read the
    // stem's path as a chain of thirteen blocks.
    const l: Laplace = .{
        .blocks = &.{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 0 }, .{ 3, 0 }, .{ 4, 0 }, .{ 5, 0 }, .{ 6, 0 }, .{ 7, 0 }, .{ 8, 0 }, .{ 4, 1 }, .{ 4, 2 }, .{ 4, 3 }, .{ 4, 4 } },
        .high = &.{.{ 0, 0 }},
        .low = &.{.{ 4, 4 }},
    };
    const r8 = try l.squares(8);
    const r16 = try l.squares(16);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const region = try l.region(arena.allocator(), 1000);
    try testing.expectApproxEqAbs(r16, try twoTerminal(region, .path, 0, 1.0), @abs(r16 - r8));
    try testing.expectApproxEqAbs(r16, try twoTerminal(region, .mesh, 62, 1.0), @abs(r16 - r8));
}

test "resist: random Manhattan polygons agree with the reference solve" {
    // Oracle: the reference Laplace solve, at 8 and 16 cells per block,
    // on random walks of nine blocks with the first and last held; the
    // tolerance is its step between the two, plus the extrapolation's
    // residual (0.005 squares) for the path model.
    var prng: std.Random.DefaultPrng = .init(0x9e3779b97f4a7c15);
    var blocks: std.ArrayList([2]u32) = .empty;
    defer blocks.deinit(gpa);
    for (0..6) |_| {
        try randomPolygon(prng.random(), &blocks);
        const b = blocks.items;
        const l: Laplace = .{ .blocks = b, .high = b[0..1], .low = b[b.len - 1 ..] };
        const r8 = try l.squares(8);
        const r16 = try l.squares(16);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const region = try l.region(arena.allocator(), 1600);
        const tolerance = @abs(r16 - r8);
        try testing.expectApproxEqAbs(r16, try twoTerminal(region, .mesh, 100, 1.0), tolerance);
        try testing.expectApproxEqAbs(r16, try twoTerminal(region, .path, 0, 1.0), tolerance + 0.005);
    }
}

test "resist: the transfer resistances are reciprocal and passive" {
    // Oracle: laws. A plate's conductance matrix at four contacts is
    // symmetric, its off-diagonals non-positive, its rows summing to zero;
    // with one contact grounded its inverse, the transfer resistances, is
    // symmetric and positive definite (a Cholesky factor exists).
    const plate: Region = .{
        .rects = &.{.{ .xlo = 0, .ylo = 0, .xhi = 20_000, .yhi = 12_000 }},
        .contacts = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 500, .yhi = 500 }, .{ .xlo = 19_000, .ylo = 0, .xhi = 20_000, .yhi = 1000 }, .{ .xlo = 9_000, .ylo = 11_500, .xhi = 9_500, .yhi = 12_000 }, .{ .xlo = 6_000, .ylo = 5_000, .xhi = 7_000, .yhi = 6_000 } },
        .contact_terminal = &.{ 0, 1, 2, 3 },
        .terminals = 4,
    };
    for ([_]Model{ .mesh, .path }) |model| {
        var g: [16]f64 = undefined;
        try conductance(plate, model, 250, 0.05, &g);
        for (0..4) |r| {
            var sum: f64 = 0.0;
            for (0..4) |c| {
                sum += g[r * 4 + c];
                try testing.expectApproxEqRel(g[r * 4 + c], g[c * 4 + r], 1e-12);
                if (r != c) try testing.expect(g[r * 4 + c] < 0.0);
            }
            try testing.expectApproxEqAbs(0.0, sum, 1e-12 * g[r * 4 + r]);
        }
        // Ground contact 0: the 3 x 3 block's inverse by Gauss-Jordan.
        var m: [3][6]f64 = undefined;
        for (0..3) |r| for (0..6) |c| {
            m[r][c] = if (c < 3) g[(r + 1) * 4 + c + 1] else @floatFromInt(@intFromBool(c - 3 == r));
        };
        for (0..3) |p| {
            const d = m[p][p];
            for (&m[p]) |*v| v.* /= d;
            for (0..3) |r| if (r != p) {
                const f = m[r][p];
                for (0..6) |c| m[r][c] -= f * m[p][c];
            };
        }
        // Reciprocity, then a Cholesky factor of the transfer matrix.
        var z: [3][3]f64 = undefined;
        for (0..3) |r| for (0..3) |c| {
            z[r][c] = m[r][c + 3];
        };
        for (0..3) |r| for (0..3) |c| try testing.expectApproxEqRel(z[r][c], z[c][r], 1e-10);
        var l: [3][3]f64 = @splat(@splat(0.0));
        for (0..3) |i| for (0..i + 1) |j| {
            var s = z[i][j];
            for (0..j) |q| s -= l[i][q] * l[j][q];
            if (i == j) {
                try testing.expect(s > 0.0);
                l[i][i] = @sqrt(s);
            } else l[i][j] = s / l[j][j];
        };
    }
}

test "resist: scaling and rotating a region change nothing" {
    // Oracle: metamorphic. Squares are dimensionless, so a polygon scaled
    // by 3 with its pitch scaled by 3 is the same network; rotated a
    // quarter turn, the same field on a transposed grid.
    var prng: std.Random.DefaultPrng = .init(7);
    var blocks: std.ArrayList([2]u32) = .empty;
    defer blocks.deinit(gpa);
    for (0..4) |_| {
        try randomPolygon(prng.random(), &blocks);
        const b = blocks.items;
        const l: Laplace = .{ .blocks = b, .high = b[0..1], .low = b[b.len - 1 ..] };
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const base = try l.region(a, 1000);
        const big = try l.region(a, 3000);
        for ([_]Model{ .mesh, .path }) |model| {
            const r = try twoTerminal(base, model, 125, 0.2);
            try testing.expectApproxEqRel(r, try twoTerminal(big, model, 375, 0.2), 1e-12);
            const turned_rects = try a.alloc(Bbox, base.rects.len);
            for (base.rects, turned_rects) |q, *t| t.* = .{ .xlo = -q.yhi, .ylo = q.xlo, .xhi = -q.ylo, .yhi = q.xhi };
            const turned_contacts = try a.alloc(Bbox, base.contacts.len);
            for (base.contacts, turned_contacts) |q, *t| t.* = .{ .xlo = -q.yhi, .ylo = q.xlo, .xhi = -q.ylo, .yhi = q.xhi };
            const turned: Region = .{ .rects = turned_rects, .contacts = turned_contacts, .contact_terminal = base.contact_terminal, .terminals = 2 };
            try testing.expectApproxEqRel(r, try twoTerminal(turned, model, 125, 0.2), 1e-9);
        }
    }
}

test "resist: a contact across the whole path is a series node; a ring's halves are in parallel" {
    // Oracle: metamorphic, the series and parallel laws. An L run into a
    // step through a strip contact across the whole width: between its
    // ends the floating strip is a node every path crosses, so the region
    // reads the L's resistance plus the step's, each solved alone. A
    // square ring held on its whole left and right sides reads its top
    // and bottom halves (each a U with its share of the two sides) in
    // parallel. Tolerance 0.005 squares: the two solves' cells differ.
    const l_part = [_]Bbox{ .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 6000 }, .{ .xlo = 1000, .ylo = 0, .xhi = 6000, .yhi = 1000 } };
    const step_part = [_]Bbox{ .{ .xlo = 6000, .ylo = 0, .xhi = 12_000, .yhi = 1000 }, .{ .xlo = 12_000, .ylo = 0, .xhi = 18_000, .yhi = 3000 } };
    const top: Bbox = .{ .xlo = 0, .ylo = 5900, .xhi = 1000, .yhi = 6000 };
    const strip: Bbox = .{ .xlo = 5900, .ylo = 0, .xhi = 6100, .yhi = 1000 };
    const end: Bbox = .{ .xlo = 17_900, .ylo = 0, .xhi = 18_000, .yhi = 3000 };
    const whole: Region = .{ .rects = &(l_part ++ step_part), .contacts = &.{ top, strip, end }, .contact_terminal = &.{ 0, 2, 1 }, .terminals = 3 };
    var g: [9]f64 = undefined;
    try conductance(whole, .path, 0, 1.0, &g);
    const series = try effective(&g, 3, 0, 1);
    const first = try twoTerminal(.{ .rects = &l_part, .contacts = &.{ top, .{ .xlo = 5900, .ylo = 0, .xhi = 6000, .yhi = 1000 } }, .contact_terminal = &.{ 0, 1 }, .terminals = 2 }, .path, 0, 1.0);
    const second = try twoTerminal(.{ .rects = &step_part, .contacts = &.{ .{ .xlo = 6000, .ylo = 0, .xhi = 6100, .yhi = 1000 }, end }, .contact_terminal = &.{ 0, 1 }, .terminals = 2 }, .path, 0, 1.0);
    try testing.expectApproxEqAbs(first + second, series, 0.005);

    const ring = [_]Bbox{ .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 8000 }, .{ .xlo = 1000, .ylo = 0, .xhi = 7000, .yhi = 1000 }, .{ .xlo = 1000, .ylo = 7000, .xhi = 7000, .yhi = 8000 }, .{ .xlo = 7000, .ylo = 0, .xhi = 8000, .yhi = 8000 } };
    const left: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 8000 };
    const right: Bbox = .{ .xlo = 7000, .ylo = 0, .xhi = 8000, .yhi = 8000 };
    const both = try twoTerminal(.{ .rects = &ring, .contacts = &.{ left, right }, .contact_terminal = &.{ 0, 1 }, .terminals = 2 }, .path, 0, 1.0);
    const lower = [_]Bbox{ .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 4000 }, .{ .xlo = 1000, .ylo = 0, .xhi = 7000, .yhi = 1000 }, .{ .xlo = 7000, .ylo = 0, .xhi = 8000, .yhi = 4000 } };
    const half = try twoTerminal(.{ .rects = &lower, .contacts = &.{ .{ .xlo = 0, .ylo = 0, .xhi = 1000, .yhi = 4000 }, .{ .xlo = 7000, .ylo = 0, .xhi = 8000, .yhi = 4000 } }, .contact_terminal = &.{ 0, 1 }, .terminals = 2 }, .path, 0, 1.0);
    // The ring is symmetric about its middle row: two equal halves.
    try testing.expectApproxEqAbs(half / 2.0, both, 0.005);
}
