//! wire_fringe.zig's four functions against FastCap 2.0 on long parallel
//! wires (PEX-003): five equal ones, 1 um over a plane or midway between
//! two, the middle one's coupling to a neighbour and its fringe to a plane.
//! The constants are fitted to a two-dimensional solve
//! (tools/wire_fringe_fit.py); FastCap is another method in another
//! dimension and sees none of it. Each wire is solved at two lengths and
//! their difference taken, so the ends cancel. Built only with
//! `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! Contents: `points`, helpers `cut`, `box`, `perUm`; the test.

const std = @import("std");
const testing = std.testing;
const wire = @import("extract").wire_fringe;
const run = @import("../run_fastcap.zig");
const gpa = testing.allocator;

/// Spacing, thickness and width over the height, across what the metals of
/// the shipped stacks have; whether there is a plane over the wires too; and
/// the shorter length, over which a wire's field is long settled.
const Point = struct { s: f64, t: f64, w: f64, both: bool, length: f64 };
const points = [_]Point{
    .{ .s = 0.1, .t = 0.1, .w = 0.25, .both = false, .length = 4 },
    .{ .s = 0.1, .t = 0.26, .w = 0.1, .both = false, .length = 4 },
    .{ .s = 0.1, .t = 2.5, .w = 0.25, .both = false, .length = 4 },
    .{ .s = 0.5, .t = 0.5, .w = 0.5, .both = false, .length = 6 },
    .{ .s = 0.9, .t = 0.1, .w = 0.25, .both = false, .length = 8 },
    .{ .s = 2, .t = 1, .w = 1, .both = false, .length = 10 },
    .{ .s = 4, .t = 0.5, .w = 1, .both = false, .length = 16 },
    .{ .s = 0.1, .t = 0.3, .w = 0.1, .both = true, .length = 4 },
    .{ .s = 0.25, .t = 2.5, .w = 0.25, .both = true, .length = 4 },
    .{ .s = 0.5, .t = 0.25, .w = 0.5, .both = true, .length = 5 },
    .{ .s = 1, .t = 1, .w = 1, .both = true, .length = 5 },
    .{ .s = 2, .t = 0.6, .w = 0.3, .both = true, .length = 8 },
};
const wires = 5;

// ---- private ----

/// `n` pieces of `from` to `to`, `graded` into both ends.
fn cut(from: f64, to: f64, i: usize, n: usize, graded: bool) f64 {
    const u = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
    return from + (to - from) * if (graded) (1 - @cos(std.math.pi * u)) / 2 else u;
}

/// Net `net`'s six faces: `across` panels a side, graded into the edges,
/// and half a height of length each.
fn box(in: *run.Input, net: u32, lo: [3]f64, hi: [3]f64, across: usize) !void {
    const along: usize = @round((hi[1] - lo[1]) / 0.5);
    for (0..3) |axis| {
        const u = (axis + 1) % 3;
        const v = (axis + 2) % 3;
        const nu = if (u == 1) along else across;
        const nv = if (v == 1) along else across;
        for (0..nu) |i| for (0..nv) |j| for ([2]f64{ lo[axis], hi[axis] }) |at| {
            var corners: [4][3]f64 = undefined;
            for (&corners, [4][2]usize{ .{ i, j }, .{ i + 1, j }, .{ i + 1, j + 1 }, .{ i, j + 1 } }) |*c, step| {
                c[axis] = at;
                c[u] = cut(lo[u], hi[u], step[0], nu, u != 1);
                c[v] = cut(lo[v], hi[v], step[1], nv, v != 1);
            }
            try in.quad(net, corners);
        };
    }
}

/// The middle wire's total, its coupling to one neighbour and its fringe
/// to a plane, over `ε₀`.
fn perUm(a: std.mem.Allocator, dir: std.Io.Dir, p: Point, across: usize) ![3]f64 {
    const nets: u32 = if (p.both) wires + 1 else wires;
    var of: [2][3]f64 = undefined;
    for (&of, [2]f64{ p.length, 2 * p.length }) |*c, length| {
        var in: run.Input = try .init(a, nets, true);
        for (0..wires) |i| {
            const x = @as(f64, @floatFromInt(i)) * (p.w + p.s);
            try box(&in, @intCast(i), .{ x, 0, 1 }, .{ x + p.w, length, 1 + p.t }, across);
        }
        if (p.both) {
            // The upper plane is a plate that reaches 4 heights past the wires.
            const far = @as(f64, wires) * (p.w + p.s) - p.s + 4;
            const nx: usize = @ceil((far + 4) / 0.25);
            const ny: usize = @ceil((length + 8) / 0.4);
            const z = 2 + p.t;
            for (0..nx) |i| for (0..ny) |j| {
                const x = [2]f64{ cut(-4, far, i, nx, false), cut(-4, far, i + 1, nx, false) };
                const y = [2]f64{ cut(-4, length + 4, j, ny, false), cut(-4, length + 4, j + 1, ny, false) };
                try in.quad(wires, .{ .{ x[0], y[0], z }, .{ x[1], y[0], z }, .{ x[1], y[1], z }, .{ x[0], y[1], z } });
            };
        }
        const m = try run.solve(a, dir, "forms.qui", &in, 1, 3);
        const mid = m[wires / 2 * nets ..][0..nets];
        c.* = .{ mid[wires / 2], -(mid[wires / 2 - 1] + mid[wires / 2 + 1]) / 2, 0 };
    }
    var out: [3]f64 = undefined;
    for (&out, of[0], of[1]) |*o, short, long| o.* = (long - short) / p.length * 1e3 / 8.8541878128;
    const planes: f64 = if (p.both) 2 else 1;
    out[2] = (out[0] - 2 * out[1] - p.w * planes) / 2 / planes;
    return out;
}

test "fastcap: the fringe forms hold on long parallel wires over the shipped stacks' shapes" {
    // Oracle: FastCap 2.0 on the same wires. The largest errors found are
    // 8.6 % of a coupling (the first point, the next is 5.4 %) and 3.8 % of
    // a side's total for a ground, and the bounds stand just over them. The
    // first point is the thinnest and closest, where six panels a side are
    // too few: it has fourteen, by which FastCap has settled to 0.2 %.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var most: [2]f64 = .{ 0, 0 };
    for (points, 0..) |p, i| {
        const total, const side, const ground = try perUm(a, tmp.dir, p, if (i == 0) 14 else 6);
        const planes: f64 = if (p.both) 2 else 1;
        const ours: [2]f64 = if (p.both)
            .{ wire.facingBetweenPlanes(p.s, 1, p.t, p.w), wire.betweenPlanes(p.s, 1, p.t) }
        else
            .{ wire.facingOverPlane(p.s, 1, p.t, p.w), wire.overPlane(p.s, 1, p.t) };
        const off = [2]f64{ ours[0] / side - 1, (ours[1] - ground) * planes / (total / 2) };
        std.debug.print("s {d} t {d} w {d}, {d} planes: coupling {d:.3} FastCap {d:.3} ({d:.1} %), ground {d:.3} FastCap {d:.3} ({d:.1} % of a side)\n", .{ p.s, p.t, p.w, planes, ours[0], side, off[0] * 100, ours[1], ground, off[1] * 100 });
        for (&most, off) |*m, o| m.* = @max(m.*, @abs(o));
    }
    try testing.expect(most[0] < 0.09 and most[1] < 0.04);
}
