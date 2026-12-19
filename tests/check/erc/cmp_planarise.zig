//! `density_cmp` with a planarisation (report D48): the effective density
//! through the elliptic and Gaussian kernels, and the predicted thickness's
//! step and gradient between neighbouring windows. New in GPurify: the
//! Rust original reads each window's own density.
//!
//! Contents:
//! - tests: uniform field, a density step's kernel response, the rule on a step

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const testgen = @import("testgen");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const at = erc.antenna.tables;
const density = erc.antenna.density;
const LayoutBuilder = testgen.shapes.LayoutBuilder;

/// A drawn layer-0 layout and its store.
const Drawn = struct {
    store: geom.GeometryStore = .empty,
    ids: testgen.shapes.Ids = .{},

    fn deinit(d: *Drawn) void {
        d.store.deinit(gpa);
        d.ids.deinit(gpa);
    }
};

// ---- private ----

fn drawn(boxes: []const [4]i64) !Drawn {
    var lb = LayoutBuilder.init(1);
    defer lb.deinit(gpa);
    for (boxes) |b| _ = try lb.rect(gpa, 0, b[0], b[1], b[2], b[3]);
    var d: Drawn = .{};
    try lb.finish(gpa, &d.store, &d.ids);
    return d;
}

fn plan(kernel: at.Kernel, length: i64, max_step: i64, max_gradient: f64) at.Planarise {
    return .{ .length = length, .kernel = kernel, .max_step = max_step, .max_gradient = max_gradient };
}

/// Rule 1: windows `window` stepping by themselves over layer 0, every
/// window held, CMP model target 0.5, sensitivity 1000, excursion limit
/// 500, and `p`.
fn table(window: [2]i64, p: at.Planarise) !at.DensityCmpTable {
    var t: at.DensityCmpTable = .{ .head = try common.head(common.rule(1)) };
    try t.layer.append(gpa, @fromBackingInt(0));
    try t.window.append(gpa, window);
    try t.step.append(gpa, window);
    try t.min_density.append(gpa, null);
    try t.max_density.append(gpa, null);
    try t.max_neighbour_delta.append(gpa, null);
    try t.cmp.append(gpa, .{ .target_density = 0.5, .thickness_sensitivity = 1_000, .max_abs_thickness_delta = 500 });
    try t.planarise.append(gpa, p);
    try t.include_partial_windows.append(gpa, true);
    return t;
}

fn run(sink: *common.Sink, store: *const geom.GeometryStore, die: geom.Bbox, t: *const at.DensityCmpTable) !void {
    var scratch: erc.scratch.Scratch = .{};
    defer scratch.deinit(gpa);
    var nets: check.topology.NetTable = .{};
    defer nets.deinit(gpa);
    var devices: check.topology.DeviceTable = .{};
    defer devices.deinit(gpa);
    try erc.antenna.checkDensityCmp(sink.record(), .{ .store = store, .nets = &nets, .devices = &devices }, die, t, &scratch);
}

// ---- tests ----

test "a uniform density field reads as itself, with no step or gradient" {
    // Oracle: law. Under either kernel the effective density is a weighted
    // mean of the windows' densities, so a field of 0.5 everywhere stays
    // 0.5 (halves sum exactly); through the rule, a die of 4 x 4 windows
    // each half covered at the model's target has no excursion, no step and
    // no gradient above limits of one unit.
    var field: [16]f64 = @splat(0.5);
    const held: [16]bool = @splat(true);
    var eff: [16]f64 = undefined;
    for ([_]at.Kernel{ .elliptic, .gaussian }) |kernel| {
        density.effectiveInto(&field, &held, 4, .{ 1_000, 1_000 }, plan(kernel, 3_000, 1, 1e-9), &eff);
        for (eff) |e| try testing.expectEqual(@as(f64, 0.5), e);
        var d = try drawn(&.{ .{ 0, 0, 500, 4_000 }, .{ 1_000, 0, 1_500, 4_000 }, .{ 2_000, 0, 2_500, 4_000 }, .{ 3_000, 0, 3_500, 4_000 } });
        defer d.deinit();
        var t = try table(.{ 1_000, 1_000 }, plan(kernel, 3_000, 1, 1e-9));
        defer erc.rule_set.deinitTable(gpa, &t);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try run(&sink, &d.store, .{ .xlo = 0, .ylo = 0, .xhi = 4_000, .yhi = 4_000 }, &t);
        try testgen.assertClean(sink.runs.items, &sink.out, common.rule(1));
        try testing.expectEqual(@as(u64, 16), (try testgen.assertRuleRan(sink.runs.items, common.rule(1))).examined);
    }
    // Any constant, the weights' rounding aside.
    field = @splat(0.3);
    density.effectiveInto(&field, &held, 4, .{ 1_000, 700 }, plan(.gaussian, 2_500, 1, 1e-9), &eff);
    for (eff) |e| try testing.expectApproxEqRel(@as(f64, 0.3), e, 1e-15);
}

test "a density step reads the kernel's response, symmetric about the step" {
    // Oracle: reference implementation and metamorphic relation. Eight
    // windows in a row, 1000 apart, densities 0.2 then 0.8: each effective
    // density is the test's own double sum over every window of the
    // kernel formula (no reach cut-off), normalised; and the response to
    // a step is antisymmetric, `eff[i] + eff[7 - i] = 1`, and rising.
    const field = [8]f64{ 0.2, 0.2, 0.2, 0.2, 0.8, 0.8, 0.8, 0.8 };
    const held: [8]bool = @splat(true);
    for ([_]at.Kernel{ .elliptic, .gaussian }) |kernel| for ([_]i64{ 1_500, 3_000, 5_000 }) |length| {
        var eff: [8]f64 = undefined;
        density.effectiveInto(&field, &held, 8, .{ 1_000, 1_000 }, plan(kernel, length, 1, 1e-9), &eff);
        for (0..8) |i| {
            var sum: f64 = 0;
            var norm: f64 = 0;
            for (0..8) |j| {
                const r: f64 = @floatFromInt(1_000 * @as(i64, @intCast(@max(i, j) - @min(i, j))));
                const u = 2 * r / @as(f64, @floatFromInt(length));
                const w = switch (kernel) {
                    .elliptic => if (u < 1) @sqrt(1 - u * u) else 0,
                    .gaussian => if (u <= 2) @exp(-u * u) else 0,
                };
                sum += w * field[j];
                norm += w;
            }
            try testing.expectApproxEqRel(sum / norm, eff[i], 1e-14);
            try testing.expectApproxEqAbs(@as(f64, 1), eff[i] + eff[7 - i], 1e-14);
            if (i > 0) try testing.expect(eff[i] >= eff[i - 1]);
        }
    };
}

test "the rule flags the predicted step and gradient where the kernel leaves them" {
    // Oracle: hand-worked. Eight 1000-wide windows, the left four full and
    // the right four empty; model target 0.5, sensitivity 1000, excursion
    // limit 500. Elliptic, L = 5000: weights 1, sqrt(0.84), 0.6 at 0, 1, 2
    // windows; window 3 reads (0.6 + sqrt(0.84) + 1)/(1.2 + 2 sqrt(0.84) +
    // 1) = 0.62398 and window 2 0.85123, windows 4 and 5 the mirror. The
    // thickness steps 1000 * |Δ| are 148.8, 227.3, 248.0, 227.3, 148.8:
    // above 200, windows 2, 3, 4 (floored 227, 247, 227); the gradient
    // 248.0 / 1000 passes 0.24 at window 3 alone; no excursion passes 500.
    // With L = 1000 the kernel reaches no neighbour: one step of 1000.
    var d = try drawn(&.{.{ 0, 0, 4_000, 1_000 }});
    defer d.deinit();
    const die: geom.Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 8_000, .yhi = 1_000 };
    var t = try table(.{ 1_000, 1_000 }, plan(.elliptic, 5_000, 200, 0.24));
    defer erc.rule_set.deinitTable(gpa, &t);
    var sink: common.Sink = .{};
    defer sink.deinit();
    try run(&sink, &d.store, die, &t);
    try testing.expectEqual(@as(u32, 4), sink.out.len());
    const want = [4]struct { i64, check.report.Measurement }{ .{ 2_500, .length(227) }, .{ 3_500, .length(247) }, .{ 3_500, .ratio(0.24795251487680002) }, .{ 4_500, .length(227) } };
    for (want, 0..) |w, k| {
        const v = sink.out.get(@intCast(k));
        try testing.expectEqual(w[0], v.at.x);
        if (w[1].kind == .ratio) {
            try testing.expectApproxEqRel(w[1].float(), v.measured.float(), 1e-12);
        } else try testing.expect(w[1].eql(v.measured));
    }
    var sharp = try table(.{ 1_000, 1_000 }, plan(.elliptic, 1_000, 999, 2));
    defer erc.rule_set.deinitTable(gpa, &sharp);
    var again: common.Sink = .{};
    defer again.deinit();
    try run(&again, &d.store, die, &sharp);
    try testing.expectEqual(@as(u32, 1), again.out.len());
    try testing.expect(again.out.get(0).measured.eql(.length(1_000)));
    try testing.expectEqual(@as(i64, 3_500), again.out.get(0).at.x);
}
