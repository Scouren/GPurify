//! The field solve's refinement and its own error estimate
//! (field/estimate.zig, `capacitance.extractRefinedInto`): the estimate's
//! arithmetic against the geometric series it sums, and the refined solve
//! against the levels it is made of. The estimate against an independent
//! limit (Richardson over finer levels, the unit cube's published value,
//! the random walk) is in slow.zig: those need meshes Debug cannot afford.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const Case = fixture.Case;
const capacitance = extract.capacitance;
const estimate = extract.estimate;
const gpa = testing.allocator;

test "the estimate's tail is the remainder of a geometric series" {
    // Oracle: closed form. Errors `e_ℓ = E ρ^ℓ` change by
    // `Δ_ℓ = e_(ℓ−1) − e_ℓ`, and `e_ℓ = Δ_ℓ ρ/(1 − ρ)` exactly; a ratio
    // under `assumed_ratio` is not credited (the tail then exceeds the
    // remainder), one of 1 or more has no finite remainder.
    for ([_]f64{ 0.5, 0.63, 0.9 }) |rho| {
        const e = [_]f64{ 1.0, rho, rho * rho, rho * rho * rho };
        const got = estimate.tail(e[2] - e[3], e[1] - e[2]);
        try testing.expectApproxEqRel(e[3], got, 1e-12);
    }
    const fast = 0.2;
    try testing.expect(estimate.tail(fast * fast - fast * fast * fast, fast - fast * fast) >= fast * fast * fast);
    try testing.expectEqual(@as(f64, 0.25), estimate.tail(0.25, null));
    try testing.expect(std.math.isInf(estimate.tail(0.3, 0.2)));
    try testing.expect(std.math.isNan(estimate.tail(std.math.nan(f64), 0.2)));
}

test "a level's change is its largest entry change against the diagonals" {
    // Oracle: spec example, by hand: the coupling moves 0.02 against
    // diagonals 2 and 0.5 (√1 = 1), a diagonal 0.05 against itself 2.
    const coarse = [_]f64{ 1.95, -0.30, -0.30, 0.50 };
    const fine = [_]f64{ 2.00, -0.32, -0.32, 0.50 };
    try testing.expectApproxEqRel(@as(f64, 0.025), estimate.change(&coarse, &fine, 2), 1e-12);
    const poisoned = [_]f64{ 2.00, -0.32, std.math.inf(f64), 0.50 };
    try testing.expect(std.math.isNan(estimate.change(&coarse, &poisoned, 2)));
}

test "a refined solve reports its finest level and stops at its target" {
    // Oracle: the spine against its parts. The refined matrix is, to the
    // bit, `extractMeshedInto` at `refinedMeshOptions` and the finest level the
    // accuracy names; at least three levels are solved (the default
    // `min_level`), and the estimate meets the target or the level cap.
    const long: i64 = if (paths.slow_tests) 2_000 else 500;
    var c = try Case.init(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, long, 500 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 1_000, long, 1_500 } },
    }, &.{}, 3);
    defer c.deinit();
    const problem = c.problem(&fixture.coarse);
    const selected = [_]u32{ 0, 1 };
    var refined: capacitance.CapMatrix = .empty;
    defer refined.deinit(gpa);
    var diag: capacitance.Diagnostic = .{};
    const accuracy = try capacitance.extractRefinedInto(gpa, fixture.device, problem, &selected, .default, &refined, &diag);
    try testing.expect(accuracy.levels >= 3);
    try testing.expect(accuracy.estimate <= capacitance.Refinement.default.target or accuracy.levels == @as(u8, capacitance.Refinement.default.max_level) + 1);
    var meshing = try capacitance.refinedMeshOptions(gpa, problem, &selected);
    meshing.level = @intCast(accuracy.levels - 1);
    var direct: capacitance.CapMatrix = .empty;
    defer direct.deinit(gpa);
    _ = try capacitance.extractMeshedInto(gpa, fixture.device, problem, &selected, meshing, &direct, &diag);
    try testing.expectEqualSlices(f64, direct.value.items, refined.value.items);
}
