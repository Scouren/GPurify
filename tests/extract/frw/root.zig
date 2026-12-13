//! The floating-random-walk solve (extract.frw) against closed forms, the
//! laws a Maxwell matrix obeys, and its own statistics (P03). Every
//! comparison is to within a multiple of the solve's own reported error:
//! `z = 5` standard errors (a two-sided normal tail of 6e-7), so a correct
//! solve fails a check less than once in a million runs and a wrong
//! weight, sign or permittivity of a percent or more fails at once.
//!
//! Plates span a window whose side walls reflect, between a grounded floor
//! and ceiling, so the field is exactly one-dimensional: a plate's
//! capacitance per area is `ε₀ Σ 1/Σ(t_k/ε_k)` over its two gaps, layers
//! in series. The isolated unit cube's capacitance is Hwang and Mascagni's
//! (J. Appl. Phys. 95, 2004) 0.66067813·4πε₀, to 1e-8.
//!
//! The layout path is checked against the boundary-element solve.
//!
//! Contents: helpers `plates`, `solve`, `near`; then the tests.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const frw = extract.frw;
const fixture = @import("../fixture.zig");
const gpa = testing.allocator;

/// ε₀ in F/m (CODATA 2018), written out so no solver constant is reused.
const epsilon0 = 8.8541878128e-12;

/// Standard errors a statistical comparison allows.
const z = 5.0;

// ---- private ----

/// Plates `[lo, hi]` in z, conductors in order, spanning the unit square
/// between a grounded floor at 0 and ceiling at `top`, side walls reflecting.
fn plates(s: *frw.Scene, spans: []const [2]f64, top: f64) !void {
    for (spans, 0..) |span, i| try s.addBox(gpa, @intCast(i), .{ 0, 0, span[0] }, .{ 1, 1, span[1] });
    s.enclosure = .{ .box = .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, top }, .wall = .{ .{ .reflect, .reflect }, .{ .reflect, .reflect }, .{ .ground, .ground } } } };
}

/// Every row of `s` solved with `options` into `result`.
fn solve(s: *const frw.Scene, options: frw.Options, result: *frw.Result) !frw.Report {
    var tables = try frw.Tables.init(gpa, frw.green.default_cells);
    defer tables.deinit(gpa);
    var rows: [8]u32 = undefined;
    for (&rows, 0..) |*r, i| r.* = @intCast(i);
    var diag: frw.Diagnostic = .{};
    return frw.solveInto(gpa, s, &tables, rows[0..s.conductors], &.{}, options, result, &diag);
}

/// Whether `value` is within `z` of its error `sigma` from `exact`.
fn near(value: f64, sigma: f64, exact: f64) bool {
    return @abs(value - exact) <= z * sigma;
}

test "a plate between grounded planes: ε₀A(1/d₁ + 1/d₂), to the target" {
    // Oracle: the one-dimensional field between parallel planes, εA/d per gap.
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try plates(&s, &.{.{ 1.0, 2.0 }}, 3.0);
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    const report = try solve(&s, .{ .target = 0.01, .max_walks = 1 << 20 }, &result);
    try testing.expect(!report.stopped_early);
    try testing.expectEqual(frw.Term.resolved, result.term(0, 0));
    try testing.expect(result.sigma(0, 0) <= 0.01 * result.value(0, 0));
    try testing.expect(near(result.value(0, 0), result.sigma(0, 0), 2.0 * epsilon0));
    try testing.expectEqual(frw.Term.enclosure, result.term(0, 1));
    try testing.expectEqual(-result.value(0, 0), result.value(0, 1));
}

test "two dielectric layers in each gap add in series, for both orderings of ε" {
    // Oracle: layers in series, C/A = ε₀ / Σ(t_k/ε_k) per gap. Interfaces at
    // 0.6 and 2.3; the Gaussian surface (offset 0.5) sits 0.1 and 0.2 from
    // them, inside the first-hop scheme's cube, and the second ordering puts
    // the lower permittivity on the walk's side.
    const Case = struct { epsilon: [3]f64, gaps: [2]f64 };
    const cases = [_]Case{
        .{ .epsilon = .{ 4.0, 1.0, 2.0 }, .gaps = .{ 0.6 / 4.0 + 0.4 / 1.0, 0.3 / 1.0 + 0.7 / 2.0 } },
        .{ .epsilon = .{ 1.0, 4.0, 0.5 }, .gaps = .{ 0.6 / 1.0 + 0.4 / 4.0, 0.3 / 4.0 + 0.7 / 0.5 } },
    };
    for (cases) |c| {
        var s: frw.Scene = .empty;
        defer s.deinit(gpa);
        try plates(&s, &.{.{ 1.0, 2.0 }}, 3.0);
        s.band_start = &.{ -std.math.inf(f64), 0.6, 2.3 };
        s.band_epsilon = &c.epsilon;
        var result: frw.Result = .empty;
        defer result.deinit(gpa);
        const report = try solve(&s, .{ .target = 0.01, .max_walks = 1 << 21 }, &result);
        try testing.expect(!report.stopped_early);
        const exact = epsilon0 * (1.0 / c.gaps[0] + 1.0 / c.gaps[1]);
        try testing.expect(near(result.value(0, 0), result.sigma(0, 0), exact));
    }
}

test "three stacked plates: the Maxwell matrix, its laws, and a shielded pair below resolution" {
    // Oracle: the 1-D matrix of gaps 1, ½, ½, 1: ε₀[[3,−2,0],[−2,4,−2],[0,−2,3]]
    // per area, the outer pair shielded exactly by the middle plate. Laws:
    // reciprocity, off-diagonals ≤ 0, each row summing to the capacitance
    // to the enclosure (1, 0, 1).
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try plates(&s, &.{ .{ 1.0, 1.5 }, .{ 2.0, 2.5 }, .{ 3.0, 3.5 } }, 4.5);
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    const report = try solve(&s, .{ .target = 0.02, .max_walks = 1 << 20 }, &result);
    try testing.expect(!report.stopped_early);
    const exact = [3][3]f64{ .{ 3, -2, 0 }, .{ -2, 4, -2 }, .{ 0, -2, 3 } };
    const to_enclosure = [3]f64{ 1, 0, 1 };
    for (0..3) |i| {
        for (0..3) |j| {
            const shielded = (i == 0 and j == 2) or (i == 2 and j == 0);
            if (shielded) {
                try testing.expectEqual(frw.Term.below_resolution, result.term(i, j));
                try testing.expect(result.bound(i, j) > 0.0);
                try testing.expect(result.bound(i, j) <= 1e-3 * result.value(i, i));
            } else {
                try testing.expectEqual(frw.Term.resolved, result.term(i, j));
                try testing.expect(near(result.value(i, j), result.sigma(i, j), exact[i][j] * epsilon0));
            }
            if (i != j) try testing.expect(result.value(i, j) <= z * result.sigma(i, j));
        }
        // The middle row's walks never reach the enclosure: its column is
        // the f64 round-off of a sum that cancels exactly, σ included.
        const round_off = 1e-12 * result.value(i, i);
        try testing.expect(@abs(-result.value(i, 3) - to_enclosure[i] * epsilon0) <= z * result.sigma(i, 3) + round_off);
    }
    try testing.expect(report.asymmetry <= z);
}

test "one thread and four, one lane and the host's, give the same bytes" {
    // Oracle: the result is a function of (seed, net, walk) alone; a model
    // run under another schedule must agree bit for bit.
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try plates(&s, &.{ .{ 1.0, 1.5 }, .{ 2.0, 2.5 } }, 3.5);
    s.band_start = &.{ -std.math.inf(f64), 1.8 };
    s.band_epsilon = &.{ 3.9, 2.5 };
    var one: frw.Result = .empty;
    defer one.deinit(gpa);
    var many: frw.Result = .empty;
    defer many.deinit(gpa);
    const base: frw.Options = .{ .target = 0.03, .chunk = 1 << 10, .first_walks = 1 << 12 };
    var serial = base;
    serial.threads = 1;
    serial.lanes = .scalar;
    var parallel = base;
    parallel.threads = 4;
    parallel.lanes = .host;
    const a = try solve(&s, serial, &one);
    const b = try solve(&s, parallel, &many);
    try testing.expectEqual(a, b);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(one.values.items), std.mem.sliceAsBytes(many.values.items));
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(one.sigmas.items), std.mem.sliceAsBytes(many.sigmas.items));
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(one.bounds.items), std.mem.sliceAsBytes(many.bounds.items));
    try testing.expectEqualSlices(frw.Term, one.terms.items, many.terms.items);
    try testing.expectEqualSlices(u64, one.walks.items, many.walks.items);
}

test "across 64 seeds the reported error covers the truth: chi-square and mean" {
    // Oracle: the exact 2ε₀ and the normal law. With z_k = (C_k − C)/σ_k,
    // Σz² is χ²(64) and Σz/8 is N(0, 1) if σ is the true error and the
    // estimate unbiased; the bounds (Wilson–Hilferty, 22.7 and 135.7; and
    // 4.89) hold with total probability 1 − 1e-6.
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try plates(&s, &.{.{ 1.0, 2.0 }}, 3.0);
    s.band_start = &.{ -std.math.inf(f64), 0.6 };
    s.band_epsilon = &.{ 4.0, 1.0 };
    const exact = epsilon0 * (1.0 / (0.6 / 4.0 + 0.4) + 1.0);
    var squares: f64 = 0.0;
    var total: f64 = 0.0;
    for (1..65) |seed| {
        var result: frw.Result = .empty;
        defer result.deinit(gpa);
        const report = try solve(&s, .{ .seed = seed, .target = 0.0, .max_walks = 1 << 11, .first_walks = 1 << 11, .chunk = 1 << 11 }, &result);
        try testing.expect(report.stopped_early);
        const zk = (result.value(0, 0) - exact) / result.sigma(0, 0);
        squares += zk * zk;
        total += zk;
    }
    try testing.expect(squares >= 22.7 and squares <= 135.7);
    try testing.expect(@abs(total / 8.0) <= 4.89);
}

test "a budget too small for the target stops every row early, unresolved, with its error" {
    // Oracle: the stopping rule's contract: walks never pass the budget, and
    // a row that stops on it says so.
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try plates(&s, &.{ .{ 1.0, 1.5 }, .{ 2.0, 2.5 } }, 3.5);
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    const report = try solve(&s, .{ .target = 1e-4, .max_walks = 3000, .first_walks = 1000, .chunk = 500 }, &result);
    try testing.expect(report.stopped_early);
    try testing.expectEqual(@as(u64, 6000), report.walks);
    for (0..2) |i| {
        try testing.expect(result.early.items[i]);
        try testing.expectEqual(@as(u64, 3000), result.walks.items[i]);
        try testing.expectEqual(frw.Term.unresolved, result.term(i, i));
        try testing.expect(result.sigma(i, i) > 1e-4 * result.value(i, i));
    }
    try testing.expect(report.worst > 1e-4);
}

test "splitting a conductor into abutting or overlapping boxes leaves its capacitance" {
    // Oracle: a metamorphic relation: one bar [0,2]×[0,1]×[0,1] drawn as one
    // box, as two abutting cubes, and as two overlapping boxes is one
    // conductor, so the three solves (independent walks) agree within their
    // joint error. The two-box Gaussian surfaces have coplanar faces that
    // overlap, which must count once.
    const drawings = [_][]const [2][3]f64{
        &.{.{ .{ 0, 0, 0 }, .{ 2, 1, 1 } }},
        &.{ .{ .{ 0, 0, 0 }, .{ 1, 1, 1 } }, .{ .{ 1, 0, 0 }, .{ 2, 1, 1 } } },
        &.{ .{ .{ 0, 0, 0 }, .{ 1.5, 1, 1 } }, .{ .{ 0.5, 0, 0 }, .{ 2, 1, 1 } } },
    };
    var value: [3]f64 = undefined;
    var sigma: [3]f64 = undefined;
    for (drawings, &value, &sigma) |boxes, *v, *e| {
        var s: frw.Scene = .empty;
        defer s.deinit(gpa);
        for (boxes) |b| try s.addBox(gpa, 0, b[0], b[1]);
        var result: frw.Result = .empty;
        defer result.deinit(gpa);
        _ = try solve(&s, .{ .target = 0.02, .threads = 4 }, &result);
        v.* = result.value(0, 0);
        e.* = result.sigma(0, 0);
    }
    for (1..3) |k| try testing.expect(@abs(value[k] - value[0]) <= z * @sqrt(sigma[k] * sigma[k] + sigma[0] * sigma[0]));
}

test "the isolated unit cube in open space: 0.66067813·4πε₀" {
    // Oracle: Hwang and Mascagni's value, by an independent walk-on-spheres
    // method to 1e-8; the capture distance's bias (1e-5) is far below.
    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    const target: f64 = if (paths.slow_tests) 0.002 else 0.01;
    const report = try solve(&s, .{ .target = target, .max_walks = 1 << 24 }, &result);
    try testing.expect(!report.stopped_early);
    const exact = 0.66067813 * 4.0 * std.math.pi * epsilon0;
    try testing.expect(near(result.value(0, 0), result.sigma(0, 0), exact));
}

test "two wires over the substrate by random walk agree with the boundary-element solve" {
    // Oracle: the boundary-element solve (capacitance.zig) of the same
    // problem, a uniform dielectric over a grounded plane, an independent
    // method; its discretisation error bounded by its change from a
    // 250 nm to a 125 nm panel edge (it converges monotonically, F77).
    var c = try fixture.Case.init(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 3_000, 500 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 1_000, 3_000, 1_500 } },
    }, &.{}, 3);
    defer c.deinit();
    const problem = c.problem(&fixture.coarse);
    const selected = [_]u32{ 0, 1 };
    var bem: [2][4]f64 = undefined;
    for (&bem, [_]i64{ 250, 125 }) |*out, edge| {
        var matrix: extract.capacitance.CapMatrix = .empty;
        defer matrix.deinit(gpa);
        var meshing = try extract.capacitance.meshOptions(gpa, problem, &selected);
        meshing.max_edge = edge;
        meshing.proximity_refine = edge;
        var diag: extract.capacitance.Diagnostic = .{};
        _ = try extract.capacitance.extractMeshedInto(gpa, fixture.device, problem, &selected, meshing, &matrix, &diag);
        @memcpy(out, matrix.value.items);
    }
    var matrix: extract.capacitance.CapMatrix = .empty;
    defer matrix.deinit(gpa);
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    var network: extract.network.ParasiticNetwork = .empty;
    defer network.deinit(gpa);
    var diag: frw.ExtractDiagnostic = .{};
    const report = try extract.quasistatic.extractRandomWalkInto(gpa, problem, &selected, .{ .target = 0.01, .threads = 4 }, &matrix, &result, &network, &diag);
    try testing.expect(!report.stopped_early);
    for (0..2) |i| for (0..2) |j| {
        // The matrix entry is the mean of two independent estimates.
        const sigma = if (i == j) result.sigma(i, i) else @sqrt(result.sigma(i, j) * result.sigma(i, j) + result.sigma(j, i) * result.sigma(j, i)) / 2.0;
        const discretisation = @abs(bem[1][i * 2 + j] - bem[0][i * 2 + j]);
        try testing.expect(@abs(matrix.value.items[i * 2 + j] - bem[1][i * 2 + j]) <= z * sigma + discretisation);
    };
    // The network: each net's row sum to ground, the pair's coupling.
    try testing.expectEqual(@as(usize, 3), network.elementCount());
}
