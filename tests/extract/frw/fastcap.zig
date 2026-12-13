//! The floating-random-walk solve against FastCap 2.0 (Nabors and White's
//! multipole-accelerated boundary-element solver, an independent method
//! and code) on conductors in free space: an L of three unit cubes, whose
//! Gaussian surface is a union of boxes, beside a fourth cube. Built only
//! with `-Dcomparison-tests=true`; it fails, never skips, when `fastcap` is
//! not on `PATH`.
//!
//! FastCap runs at expansion order 4 and an iteration tolerance of 1e-4
//! (its defaults, 2 and 1e-2, leave errors near a percent), at 8, 16, 24
//! and 32 panels a cube edge. Its error is then its uniform panelling's,
//! `C(h) = C₀ + a·h^p`; measured here p ≈ 1.25 (edge singularities). The
//! limit C₀ is extrapolated twice, from 8, 16, 32 (closed form) and from
//! 16, 24, 32 (p by bisection); the latter is the reference, and the gap
//! between the two plus FastCap's 1e-4 tolerance twice is its error.
//!
//! Contents: helpers `quads`, `fastcap`, `extrapolate`; then the test.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testgen = @import("testgen");
const extract = @import("extract");
const frw = extract.frw;
const gpa = testing.allocator;
const io = testing.io;

/// Unit cubes: their low corners (metres) and conductors.
const cubes = [_]struct { at: [3]f64, conductor: u32 }{
    .{ .at = .{ 0, 0, 0 }, .conductor = 0 },
    .{ .at = .{ 1, 0, 0 }, .conductor = 0 },
    .{ .at = .{ 0, 1, 0 }, .conductor = 0 },
    .{ .at = .{ 1.5, 1.5, 0 }, .conductor = 1 },
};

/// Standard errors a comparison allows (a two-sided normal tail of 6e-7).
const z = 5.0;

// ---- private ----

/// FastCap's quadrilateral input: every cube face not shared with another
/// cube of its conductor, as `n × n` panels.
fn quads(arena: Allocator, n: u32) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll("0 frw comparison\n");
    for (cubes, 0..) |c, k| for (0..3) |axis| for ([_]f64{ 0, 1 }) |side| {
        const shared = for (cubes, 0..) |o, m| {
            if (m == k or o.conductor != c.conductor) continue;
            var d: [3]f64 = undefined;
            for (&d, o.at, c.at) |*x, a, b| x.* = a - b;
            const across = d[axis] == 2.0 * side - 1.0 and d[(axis + 1) % 3] == 0 and d[(axis + 2) % 3] == 0;
            if (across) break true;
        } else false;
        if (shared) continue;
        const u = (axis + 1) % 3;
        const v = (axis + 2) % 3;
        const nf: f64 = @floatFromInt(n);
        for (0..n) |i| for (0..n) |j| {
            const corners = [4][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
            try out.writer.print("Q c{d}", .{c.conductor});
            for (corners) |q| {
                var p = c.at;
                p[axis] += side;
                p[u] += (@as(f64, @floatFromInt(i)) + q[0]) / nf;
                p[v] += (@as(f64, @floatFromInt(j)) + q[1]) / nf;
                try out.writer.print(" {e} {e} {e}", .{ p[0], p[1], p[2] });
            }
            try out.writer.writeAll("\n");
        };
    };
    return out.written();
}

/// FastCap's 2×2 Maxwell matrix in farads at `n` panels an edge.
fn fastcap(arena: Allocator, n: u32) ![4]f64 {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cubes.qui", .data = try quads(arena, n) });
    var diag: testgen.oracle.Diagnostic = .{};
    const text = try testgen.oracle.run(arena, io, tmp.dir, &.{ "fastcap", "-o4", "-t0.0001", "cubes.qui" }, 600, &diag);
    const head = "CAPACITANCE MATRIX, picofarads";
    const at = std.mem.find(u8, text, head) orelse return error.TestNoMatrix;
    var lines = std.mem.tokenizeScalar(u8, text[at + head.len ..], '\n');
    _ = lines.next(); // the column numbers
    var out: [4]f64 = undefined;
    for (0..2) |row| {
        var words = std.mem.tokenizeAny(u8, lines.next() orelse return error.TestNoMatrix, " \t");
        _ = words.next(); // the conductor's name
        _ = words.next(); // its number
        for (0..2) |col| out[row * 2 + col] = try std.fmt.parseFloat(f64, words.next() orelse return error.TestNoMatrix) * 1e-12;
    }
    return out;
}

/// The limit of `c` (values at 8, 16, 24 and 32 panels an edge) as the
/// panel goes to zero, and that limit's error (the header's).
fn extrapolate(c: [4]f64) [2]f64 {
    const h = [4]f64{ 1.0 / 8.0, 1.0 / 16.0, 1.0 / 24.0, 1.0 / 32.0 };
    assert((c[1] - c[0]) * (c[3] - c[1]) > 0.0);
    // Halving steps: the order from the ratio of successive changes.
    const p_halving = std.math.log2((c[1] - c[0]) / (c[3] - c[1]));
    const by_halving = c[3] + (c[3] - c[1]) / (std.math.pow(f64, 2.0, p_halving) - 1.0);
    // 16, 24, 32: the order where the changes' ratio matches h^p's.
    const ratio = (c[2] - c[1]) / (c[3] - c[2]);
    var lo: f64 = 0.2;
    var hi: f64 = 4.0;
    for (0..100) |_| {
        const p = (lo + hi) / 2.0;
        const model = (std.math.pow(f64, h[2], p) - std.math.pow(f64, h[1], p)) / (std.math.pow(f64, h[3], p) - std.math.pow(f64, h[2], p));
        // The model ratio rises with p.
        if (model < ratio) lo = p else hi = p;
    }
    const p = (lo + hi) / 2.0;
    assert(p > 0.2 and p < 4.0);
    const a = (c[3] - c[2]) / (std.math.pow(f64, h[3], p) - std.math.pow(f64, h[2], p));
    const limit = c[3] - a * std.math.pow(f64, h[3], p);
    return .{ limit, @abs(limit - by_halving) + 2e-4 * @abs(limit) };
}

test "an L of cubes beside a cube in free space: the random walk against FastCap" {
    // Oracle: FastCap 2.0's matrix of the same conductors, an independent
    // solver, extrapolated to zero panel size with its error as the header
    // says.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var runs: [4][4]f64 = undefined;
    for (&runs, [_]u32{ 8, 16, 24, 32 }) |*r, n| r.* = try fastcap(arena.allocator(), n);

    var s: frw.Scene = .empty;
    defer s.deinit(gpa);
    for (cubes) |c| try s.addBox(gpa, c.conductor, c.at, .{ c.at[0] + 1, c.at[1] + 1, c.at[2] + 1 });
    var tables = try frw.Tables.init(gpa, frw.green.default_cells);
    defer tables.deinit(gpa);
    var result: frw.Result = .empty;
    defer result.deinit(gpa);
    var diag: frw.Diagnostic = .{};
    const report = try frw.solveInto(gpa, &s, &tables, &.{ 0, 1 }, &.{}, .{ .target = 0.005, .threads = 4 }, &result, &diag);
    try testing.expect(!report.stopped_early);
    for (0..2) |i| for (0..2) |j| {
        const k = i * 2 + j;
        const limit, const err = extrapolate(.{ runs[0][k], runs[1][k], runs[2][k], runs[3][k] });
        const ok = @abs(result.value(i, j) - limit) <= z * result.sigma(i, j) + err;
        if (!ok) std.debug.print("C[{d}][{d}]: walk {e} ± {e}, FastCap {e} ± {e} (32 panels: {e})\n", .{ i, j, result.value(i, j), result.sigma(i, j), limit, err, runs[3][k] });
        try testing.expect(ok);
    };
}
