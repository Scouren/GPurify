//! Dielectrics beside a wire in the field solve (P08): a layer's side
//! dielectric (`Stack.side_k`), its band from the layer's height to its top.
//! The stratified solve it reduces to is held to closed forms, and the side
//! dielectric to the random walk, in slow.zig.
//!
//! Contents: helper `pairFf`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const Case = fixture.Case;
const Rows = fixture.Rows;
const capacitance = extract.capacitance;
const gpa = testing.allocator;

/// Two `m1` wires 3 um long, 500 nm wide, 500 nm apart.
const pair = [_]fixture.Box{
    .{ .layer = 0, .net = 0, .r = .{ 0, 0, 3_000, 500 } },
    .{ .layer = 0, .net = 1, .r = .{ 0, 1_000, 3_000, 1_500 } },
};

// ---- private ----

/// `pair`'s Maxwell matrix in fF, row-major, on the refined solve's first
/// level alone (a law holds on any one mesh).
fn pairFf(rows: *const Rows, out: *[4]f64) !capacitance.Accuracy {
    var c = try Case.init(&pair, &.{}, 3);
    defer c.deinit();
    return fixture.solveRefinedFf(&c, rows, &.{ 0, 1 }, .single, out);
}

test "a side dielectric equal to the layer's own changes nothing" {
    // Oracle: metamorphic identity. Stating the layer's own dielectric
    // beside its shapes leaves the profile one band, so the solve is the
    // same bits; stating a different one changes it.
    var plain: [4]f64 = undefined;
    _ = try pairFf(&fixture.coarse, &plain);
    var same = fixture.coarse;
    same.side[0] = 3.9;
    var got: [4]f64 = undefined;
    _ = try pairFf(&same, &got);
    try testing.expectEqualSlices(f64, &plain, &got);
    same.side[0] = 7.0;
    _ = try pairFf(&same, &got);
    try testing.expect(got[1] != plain[1]);
}

test "a side band is the stratified stack it states" {
    // Oracle: metamorphic identity with the stratified solve, whose series
    // and parallel closed forms are slow.zig's: `m1` 3.9 with 7 beside its
    // shapes, under `v1` at its top, states 7 up to 750 nm and 3.9 above,
    // the profile the rows (7, 3.9, 3.9) state without a side band; the two
    // solve to the same bits. Fails if the band ends anywhere but the top,
    // or the row's own dielectric does not yield to `v1` there.
    var side = fixture.coarse;
    side.side[0] = 7.0;
    var rows = fixture.coarse;
    rows.k[0] = 7.0;
    var want: [4]f64 = undefined;
    _ = try pairFf(&rows, &want);
    var got: [4]f64 = undefined;
    _ = try pairFf(&side, &got);
    try testing.expectEqualSlices(f64, &want, &got);
}

test "a side dielectric raises the coupling between its two uniform stacks" {
    // Oracle: law. Capacitance grows with every permittivity, strictly
    // where the field is: two wires with 7 beside them (and so under them:
    // the lowest band reaches the substrate) and 3.9 above couple more than
    // in the all-3.9 stack and less than in the all-7 one, and so does each
    // wire's total. Fails if the band is not stratified (no change) or
    // reaches over the wires (all 7).
    var low: [4]f64 = undefined;
    _ = try pairFf(&fixture.coarse, &low);
    var high: [4]f64 = undefined;
    _ = try pairFf(&fixture.coarse.uniform(7.0), &high);
    var side = fixture.coarse;
    side.side[0] = 7.0;
    var mid: [4]f64 = undefined;
    const accuracy = try pairFf(&side, &mid);
    try testing.expect(accuracy.reciprocity > accuracy.tolerance);
    for ([_]usize{ 0, 1 }) |k| {
        try testing.expect(@abs(low[k]) < @abs(mid[k]));
        try testing.expect(@abs(mid[k]) < @abs(high[k]));
    }
}

test "the window's estimate bounds what a far wider window changes" {
    // Oracle: reference solve, the same first-level mesh with the
    // interfaces' window 16 times wider (margin 128, past which the
    // polarisation left out is under 1/256 of the default's): the default
    // window's matrix is within `estimate.windowTail` of the change one
    // doubling makes, times the diagonals, of that one. Fails if the
    // window is truncated harder than the inverse square the estimate
    // assumes.
    var side = fixture.coarse;
    side.side[0] = 7.0;
    var c = try Case.init(&pair, &.{}, 3);
    defer c.deinit();
    const problem = c.problem(&side);
    const selected = [_]u32{ 0, 1 };
    var at: [3]capacitance.CapMatrix = @splat(.empty);
    defer for (&at) |*m| m.deinit(gpa);
    var diag: capacitance.Diagnostic = .{};
    for (&at, [_]f64{ 1, 2, 16 }) |*m, wider| {
        var meshing = try capacitance.refinedMeshOptions(gpa, problem, &selected);
        meshing.margin *= wider;
        _ = try capacitance.extractMeshedInto(gpa, fixture.device, problem, &selected, meshing, m, &diag);
    }
    const tail = extract.estimate.windowTail(extract.estimate.change(at[0].value.items, at[1].value.items, 2));
    try testing.expect(tail > 0.0);
    try testing.expect(extract.estimate.change(at[2].value.items, at[0].value.items, 2) <= tail);
}
