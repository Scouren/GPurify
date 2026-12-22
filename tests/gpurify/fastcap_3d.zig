//! The 3D-IC extraction against FastCap 2.0 (catalog PEX-015): a TSV's
//! liner capacitance and a face-to-face bond's joint field solve, each
//! against FastCap on the same conductors (../extract/fastcap/run.zig),
//! held to FastCap's own uncertainty (Richardson over three refinements,
//! ../extract/differential.zig) by the ledger `tests/xcheck/fastcap_3d.tsv`.
//! Built only with `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! The TSV: a copper cylinder of radius 1 µm in a 0.5 µm liner of k 3.9,
//! the silicon beyond it grounded, as extract/tsv.zig models it with no
//! depletion. FastCap sees the cylinder as an N-gon prism, its ends capped,
//! and the silicon's inner face as a grounded N-gon tube reaching 1 µm past
//! each end, open. The closed form has no ends, so the two are compared on
//! the difference between an 8 µm and a 4 µm TSV, where the ends cancel.
//! FastCap's three levels double N (32, 64, 128) and halve every panel
//! (0.25, 0.125, 0.0625 µm along the axis), at multipole order 5: at order
//! 3 its expansion error (0.1 %, measured on this TSV) outweighs its
//! discretisation's.
//!
//! The bond: system_joint.zig's two 1 µm plates across the bond, through
//! `gpurify.system.checkSystem`. FastCap sees plates `a` (250 to 500 nm),
//! `b` (1000 to 1250 nm) and die B's substrate plate `s` (7 µm square, 1500
//! to 1750 nm), imaged in die A's grounded substrate, in k 4, on panels of
//! at most 250, 125 and 62.5 nm (multipole order 3: order 5 moves them by
//! 0.002 %). Compared: the Maxwell entries of `a` and
//! `b` with `s` grounded, ours read from the assembled network (`C_aa =
//! ground + coupling`, `C_ab = −coupling`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const fastcap_run = @import("../extract/fastcap/run.zig");
const differential = @import("../extract/differential.zig");
const values = @import("../foundry/values.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const system_joint = @import("system_joint.zig");
const gpa = testing.allocator;
const io = testing.io;

/// The TSV's radius, liner and lengths, µm, and the tube's reach past each
/// end.
const tsv_r = 1.0;
const tsv_liner = 0.5;
const tsv_lengths = [2]f64{ 4.0, 8.0 };
const tube_reach = 1.0;
const liner_k = 3.9;

/// The bond's plate side, nm, and its conductors' boxes, nm: `{ xlo, ylo,
/// zlo, xhi, yhi, zhi }`, `a`, `b`, then `s` grown by system_joint.zig's
/// plate reach of 3 µm.
const bond_w = 1_000;
const bond_boxes = [3][6]f64{
    .{ -500, -500, 250, 500, 500, 500 },
    .{ -500, -500, 1_000, 500, 500, 1_250 },
    .{ -3_500, -3_500, 1_500, 3_500, 3_500, 1_750 },
};
const bond_k = 4.0;

// ---- private ----

/// The TSV of `length` µm and its tube as FastCap's input at level `l`:
/// `16·2^l` facets, panels `0.5/2^l` µm along the axis; conductor 0 the
/// cut, 1 the tube.
fn tsvInput(a: Allocator, length: f64, l: u5) !fastcap_run.Input {
    var in: fastcap_run.Input = try .init(a, 2, false);
    const n: usize = @as(usize, 16) << l;
    const h = 0.5 / @as(f64, @floatFromInt(@as(u32, 1) << l));
    const rings: usize = @as(usize, 2) << l;
    try sides(&in, 0, n, tsv_r, 0.0, length, h);
    try sides(&in, 1, n, tsv_r + tsv_liner, -tube_reach, length + tube_reach, h);
    for ([_]f64{ 0.0, length }) |z| for (0..n) |j| for (0..rings) |i| {
        const ri = tsv_r * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(rings));
        const ro = tsv_r * @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(rings));
        if (i == 0) try in.tri(0, .{ .{ 0, 0, z }, at(ro, j, n, z), at(ro, j + 1, n, z) }) else try in.quad(0, .{ at(ri, j, n, z), at(ri, j + 1, n, z), at(ro, j + 1, n, z), at(ro, j, n, z) });
    };
    return in;
}

/// An N-gon tube of radius `r` from `z0` to `z1`, panels at most `h` long.
fn sides(in: *fastcap_run.Input, net: u32, n: usize, r: f64, z0: f64, z1: f64, h: f64) !void {
    const rows: usize = @intFromFloat(@ceil((z1 - z0) / h - 1e-9));
    const step = (z1 - z0) / @as(f64, @floatFromInt(rows));
    for (0..rows) |k| for (0..n) |j| {
        const lo = z0 + step * @as(f64, @floatFromInt(k));
        try in.quad(net, .{ at(r, j, n, lo), at(r, j + 1, n, lo), at(r, j + 1, n, lo + step), at(r, j, n, lo + step) });
    };
}

/// Vertex `j` of an N-gon of radius `r` at height `z`.
fn at(r: f64, j: usize, n: usize, z: f64) [3]f64 {
    const t = 2.0 * std.math.pi * @as(f64, @floatFromInt(j % n)) / @as(f64, @floatFromInt(n));
    return .{ r * @cos(t), r * @sin(t), z };
}

/// The bond's boxes as FastCap's input on panels at most `h` nm, imaged.
fn bondInput(a: Allocator, h: f64) !fastcap_run.Input {
    var in: fastcap_run.Input = try .init(a, 3, true);
    for (bond_boxes, 0..) |b, net| {
        const lo = [3]f64{ b[0], b[1], b[2] };
        const hi = [3]f64{ b[3], b[4], b[5] };
        for (0..3) |axis| for ([_]bool{ false, true }) |high| {
            const u = (axis + 1) % 3;
            const v = (axis + 2) % 3;
            const nu: usize = @intFromFloat(@ceil((hi[u] - lo[u]) / h - 1e-9));
            const nv: usize = @intFromFloat(@ceil((hi[v] - lo[v]) / h - 1e-9));
            const du = (hi[u] - lo[u]) / @as(f64, @floatFromInt(nu));
            const dv = (hi[v] - lo[v]) / @as(f64, @floatFromInt(nv));
            for (0..nu) |iu| for (0..nv) |iv| {
                var corner: [4][3]f64 = undefined;
                for (&corner, [_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*c, d| {
                    c[axis] = (if (high) hi[axis] else lo[axis]) / 1e3;
                    c[u] = (lo[u] + @as(f64, @floatFromInt(iu + d[0])) * du) / 1e3;
                    c[v] = (lo[v] + @as(f64, @floatFromInt(iv + d[1])) * dv) / 1e3;
                }
                try in.quad(@intCast(net), corner);
            };
        };
    }
    return in;
}

// ---- tests ----

test "fastcap: a TSV's liner and a face-to-face bond against FastCap" {
    // Oracle: FastCap 2.0 on the same conductors, Richardson-extrapolated
    // over three refinements (the module doc), each structure held to
    // FastCap's own largest relative uncertainty in it, row by row of
    // tests/xcheck/fastcap_3d.tsv.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/fastcap_3d.tsv";
    var problems: Problems = .empty;
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited);
    const rows = try values.read(a, rel, text, &problems);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    // The TSV: FastCap's liner capacitance of the longer less the shorter.
    var tsv_levels: [3][]const f64 = undefined;
    for (&tsv_levels, 0..) |*level, l| {
        var c: [2]f64 = undefined;
        for (tsv_lengths, &c) |length, *slot| {
            var in = try tsvInput(a, length, @intCast(l + 1));
            slot.* = (try fastcap_run.solve(a, tmp.dir, try a.print("tsv{d}_{d}.qui", .{ l, length }), &in, liner_k, 5))[0];
        }
        level.* = try a.dupe(f64, &.{c[1] - c[0]});
    }
    var theirs: [4]f64 = undefined;
    var uncertainty: [4]f64 = undefined;
    differential.extrapolate(tsv_levels, theirs[0..1], uncertainty[0..1]);
    var ours: [2]f64 = undefined;
    for (tsv_lengths, &ours) |length, *slot| slot.* = extract.tsv.linerCapacitanceFf(.{ .layer = @fromBackingInt(0), .length_nm = length * 1e3, .liner_nm = tsv_liner * 1e3, .liner_k = liner_k }, std.math.pi * tsv_r * tsv_r);
    try measured.append(a, .{ .key = "tsv r1um dC", .want = theirs[0], .tolerance = 1, .got = .{ .value = ours[1] - ours[0] } });
    try log.print("tsv  dC  fastcap {d:.5} ± {d:.5}  ours {d:.5}\n", .{ theirs[0], uncertainty[0], ours[1] - ours[0] });
    _ = try differential.holdClass(log, measured.items[0..1], &.{uncertainty[0] / @abs(theirs[0])}, 1e-5, "tsv");

    // The bond: the Maxwell entries of a and b, s grounded.
    var bond_levels: [3][]const f64 = undefined;
    for (&bond_levels, [_]f64{ 250, 125, 62.5 }) |*level, h| {
        var in = try bondInput(a, h);
        const m = try fastcap_run.solve(a, tmp.dir, try a.print("bond{d}.qui", .{h}), &in, bond_k, 3);
        level.* = try a.dupe(f64, &.{ m[0], m[1], m[4] });
    }
    differential.extrapolate(bond_levels, theirs[0..3], uncertainty[0..3]);
    const p = try system_joint.bonded(a, bond_w);
    const got = [3]f64{ p.ground[0] + p.coupling, -p.coupling, p.ground[1] + p.coupling };
    const first = measured.items.len;
    var bounds: [3]f64 = undefined;
    for ([_][]const u8{ "C00", "C01", "C11" }, theirs[0..3], uncertainty[0..3], got, &bounds) |entry, want, u, value, *bound| {
        bound.* = u / @abs(want);
        try measured.append(a, .{ .key = try a.print("bond w1um {s}", .{entry}), .want = want, .tolerance = 1, .got = .{ .value = value } });
        try log.print("bond {s}  fastcap {d:.5} ± {d:.5}  ours {d:.5}  {d:>7.2} %\n", .{ entry, want, u, value, (value - want) / @abs(want) * 100 });
    }
    _ = try differential.holdClass(log, measured.items[first..], &bounds, 1e-5, "bond");

    try values.judgeInto(a, rel, rows, measured.items, &problems);
    std.debug.print("{s}", .{report.written()});
    for (problems.items) |q| std.debug.print("{s}\n", .{q});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
