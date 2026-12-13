//! The windowed solve (extract.window): one net's row from its window of
//! the layout against the untiled solve of every net, as the halo grows.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const Case = fixture.Case;
const capacitance = extract.capacitance;
const gpa = testing.allocator;

test "a windowed row converges to the untiled row as the halo grows" {
    // Oracle: reference solve, the untiled solve of all seven wires of a
    // bus (1 um pitch) on the same mesh; and a certificate: a halo that
    // takes every wire in is that solve, to the bit. Relative to the middle
    // wire's own capacitance, the largest gap of its row falls strictly as
    // the halo takes in one, two and three neighbours a side, and with two
    // a side it is under the stated 2 % (docs/src/reference/pex/accuracy.md).
    var boxes: [7]fixture.Box = undefined;
    for (&boxes, 0..) |*b, k| {
        const y: i64 = @intCast(k * 1_000);
        b.* = .{ .layer = 0, .net = @intCast(k), .r = .{ 0, y, 4_000, y + 500 } };
    }
    var c = try Case.init(&boxes, &.{}, 3);
    defer c.deinit();
    const problem = c.problem(&fixture.coarse);
    const all = [_]u32{ 0, 1, 2, 3, 4, 5, 6 };
    const meshing = try capacitance.meshOptions(gpa, problem, &all);
    var full: capacitance.CapMatrix = .empty;
    defer full.deinit(gpa);
    var diag: capacitance.Diagnostic = .{};
    _ = try capacitance.extractColumnsInto(gpa, fixture.device, problem, &all, &.{&.{3}}, meshing, .default, &full, &diag);
    const own = full.value.items[3];
    var gaps: [3]f64 = undefined;
    for (&gaps, [_]i64{ 600, 1_600, 2_600 }, 1..) |*gap, halo, side| {
        var row: capacitance.CapMatrix = .empty;
        defer row.deinit(gpa);
        _ = try extract.window.rowInto(gpa, fixture.device, problem, 3, halo, meshing, &row, &diag);
        try testing.expectEqual(2 * side + 1, row.dim());
        var worst: f64 = 0.0;
        for (row.net.items, row.value.items) |net, v| worst = @max(worst, @abs(v - full.value.items[net]) / own);
        gap.* = worst;
        if (side == 3) try testing.expectEqualSlices(f64, full.value.items, row.value.items);
    }
    try testing.expect(gaps[0] > gaps[1] and gaps[1] > gaps[2] and gaps[2] == 0.0);
    try testing.expect(gaps[1] < 0.02);
}
