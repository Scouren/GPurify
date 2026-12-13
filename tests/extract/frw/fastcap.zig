//! The floating-random-walk solve against FastCap 2.0 (Nabors and White's
//! multipole-accelerated boundary-element solver, an independent method
//! and code) on conductors in free space: an L of three unit cubes, whose
//! Gaussian surface is a union of boxes, beside a fourth cube. Built only
//! with `-Dcomparison-tests=true`; it fails, never skips, when `fastcap` is
//! not on `PATH`.
//!
//! FastCap's error is its uniform panelling's: each entry is solved at 8
//! and 16 panels a cube edge, and the change between the two bounds the
//! finer one's error (its convergence is monotone and at least first
//! order, so the error left is at most the last step).
//!
//! Contents: helpers `quads`, `fastcap`; then the test.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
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
    const text = try testgen.oracle.run(arena, io, tmp.dir, &.{ "fastcap", "cubes.qui" }, 600, &diag);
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

test "an L of cubes beside a cube in free space: the random walk against FastCap" {
    // Oracle: FastCap 2.0's matrix of the same conductors, an independent
    // solver; its discretisation error bounded as the header says.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const coarse = try fastcap(arena.allocator(), 8);
    const fine = try fastcap(arena.allocator(), 16);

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
        const discretisation = @abs(fine[i * 2 + j] - coarse[i * 2 + j]);
        const ok = @abs(result.value(i, j) - fine[i * 2 + j]) <= z * result.sigma(i, j) + discretisation;
        if (!ok) std.debug.print("C[{d}][{d}]: walk {e} ± {e}, FastCap {e} (8 panels: {e})\n", .{ i, j, result.value(i, j), result.sigma(i, j), fine[i * 2 + j], coarse[i * 2 + j] });
        try testing.expect(ok);
    };
}
