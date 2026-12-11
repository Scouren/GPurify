//! The inductance solve against FastHenry 3.0 (report P06): a straight
//! wire, a parallel pair and a square spiral, generated here at three
//! sizes each, solved by GPurify's quasi-static solve (`extract.henry`,
//! through fixture.zig) and by FastHenry on the same wires; each port's
//! self inductance and resistance and the pair's mutual inductance held to
//! the ledger `tests/xcheck/fasthenry.tsv` (values.zig), keyed `<class>
//! s<size> <entry>` (`L<i><j>` in pH, `R<i>` in Ω). Built only with
//! `-Dcomparison-tests=true`; a missing `fasthenry` fails.
//!
//! The problem both solve: wires on one layer (`fixture.uniformRows`, 100 nm
//! thick at 300 nm, 0.1 Ω/□, so σ = 1/(0.1 Ω · 0.1 µm) = 100 S/µm), no
//! return path, at 1 MHz (`henry.frequency_hz`); the partial impedance
//! between each wire's two ends. FastHenry reads each wire as segments
//! along its centre line, node to node, and the ports as its first and last
//! node. GPurify's port runs between the net's two most distant rectangle
//! ends: on the bar and the pair the same two ends, on the spiral the
//! wire's start and its far outer corner (the ledger records the spiral as
//! differing, with that note).
//!
//! FastHenry's own accuracy: it is solved directly (`-s ludecomp -m
//! direct`: no iteration or multipole error) with each segment cut into 1,
//! 3 and 9 filaments across both its width and its height (`nwinc`,
//! `nhinc`); its
//! value is the Richardson extrapolation of the three and its uncertainty
//! that last correction (differential.zig), floored at its printed six
//! significant digits. A class is held to its largest relative uncertainty.
//!
//! Closed forms beside it: a wire's resistance is `sheet · squares` exactly
//! (the straight wire and the pair have no corner, so FastHenry's and the
//! squares count agree to its print); Grover's mutual inductance of two
//! filaments bounds the pair's coupling from below in neither direction,
//! so it is not used as a bound, only the resistance is.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const extract = @import("extract");
const oracle = @import("testgen").oracle;
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const values = @import("../foundry/values.zig");
const differential = @import("differential.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const henry = extract.henry;
const gpa = testing.allocator;
const io = testing.io;

/// The structure classes, each a function of its size `s` (1, 2 or 4).
const Class = enum { bar, pair, spiral };

/// Filaments across a segment's width and height, coarse to fine.
const filaments = [_]u32{ 1, 3, 9 };

/// Bound on wires per structure and segments per wire.
const max_wires = 2;
const max_segments = 8;

/// One wire: its centre line's points in µm, start to end, 1 µm wide.
const Wire = struct { points: []const [2]f64 };

/// One structure's port matrix: `L` row-major in pH and `R` per port in Ω.
const Ports = struct { l_ph: []f64, r_ohm: []f64 };

// ---- private ----

/// The wires of class `class` at size `s`, each 1 µm wide.
fn wiresOf(a: Allocator, class: Class, s: f64) ![]const Wire {
    return switch (class) {
        // One straight wire, 10 s µm.
        .bar => try a.dupe(Wire, &.{.{ .points = try a.dupe([2]f64, &.{ .{ 0, 0.5 }, .{ 10 * s, 0.5 } }) }}),
        // Two wires 20 s µm long, centre lines 3 µm apart, drawn the same way.
        .pair => try a.dupe(Wire, &.{
            .{ .points = try a.dupe([2]f64, &.{ .{ 0, 0.5 }, .{ 20 * s, 0.5 } }) },
            .{ .points = try a.dupe([2]f64, &.{ .{ 0, 3.5 }, .{ 20 * s, 3.5 } }) },
        }),
        // A square spiral of five legs, the outer side 10 s µm, a 2 µm
        // pitch: right, up, left, down, right, each pair 2 µm shorter.
        .spiral => spiral: {
            const side = 10 * s;
            const legs = [_][2]f64{ .{ side, 0 }, .{ 0, side }, .{ -(side - 2), 0 }, .{ 0, -(side - 2) }, .{ side - 4, 0 } };
            var points: std.ArrayList([2]f64) = .empty;
            try points.append(a, .{ -0.5, 0.5 });
            var at: [2]f64 = .{ 0, 0.5 };
            for (legs) |d| {
                at = .{ at[0] + d[0], at[1] + d[1] };
                try points.append(a, at);
            }
            // The last leg runs to the wire's end, half a width on.
            points.items[points.items.len - 1][0] += 0.5;
            break :spiral try a.dupe(Wire, &.{.{ .points = points.items }});
        },
    };
}

/// The wires as GPurify's boxes: each segment a rectangle 1 µm wide, run
/// on half a width past each inner node so legs overlap at the corners
/// (one region; fixture.zig merges a net's shapes).
fn boxesOf(a: Allocator, wires: []const Wire) ![]const Box {
    var out: std.ArrayList(Box) = .empty;
    for (wires, 0..) |w, net| for (w.points[0 .. w.points.len - 1], w.points[1..], 0..) |p, q, k| {
        const first = k == 0;
        const last = k + 2 == w.points.len;
        const lo = [2]f64{ @min(p[0], q[0]), @min(p[1], q[1]) };
        const hi = [2]f64{ @max(p[0], q[0]), @max(p[1], q[1]) };
        const along: usize = if (p[1] == q[1]) 0 else 1;
        var r: [2][2]f64 = .{ lo, hi };
        // Across: half a width each side; along: half a width past an inner node.
        r[0][1 - along] -= 0.5;
        r[1][1 - along] += 0.5;
        const p_low = p[along] < q[along];
        if (!(first and p_low) and !(last and !p_low)) r[0][along] -= 0.5;
        if (!(first and !p_low) and !(last and p_low)) r[1][along] += 0.5;
        try out.append(a, .{ .layer = 0, .net = @intCast(net), .r = .{ nm(r[0][0]), nm(r[0][1]), nm(r[1][0]), nm(r[1][1]) } });
    };
    return out.items;
}

fn nm(um: f64) i64 {
    return @intFromFloat(@round(um * 1000));
}

/// FastHenry's port matrix of `wires` with `n` filaments across each
/// segment's width and height.
fn fasthenryAt(a: Allocator, dir: std.Io.Dir, wires: []const Wire, n: u32) !Ports {
    assert(wires.len <= max_wires and n >= 1);
    var text: std.Io.Writer.Allocating = .init(a);
    const w = &text.writer;
    const rows = fixture.uniformRows(1.0, 0.25);
    const z = (rows.height[0] + rows.thickness[0] / 2) / 1e3;
    const sigma = 1 / (rows.sheet[0] * rows.thickness[0] / 1e3);
    try w.print("* GPurify comparison structure\n.units um\n.default sigma={d} nhinc={d} nwinc={d}\n", .{ sigma, n, n });
    for (wires, 0..) |wire, i| {
        assert(wire.points.len <= max_segments + 1);
        for (wire.points, 0..) |p, k| try w.print("N{d}_{d} x={d} y={d} z={d}\n", .{ i, k, p[0], p[1], z });
        for (0..wire.points.len - 1) |k| try w.print("E{d}_{d} N{d}_{d} N{d}_{d} w=1 h={d}\n", .{ i, k, i, k, i, k + 1, rows.thickness[0] / 1e3 });
    }
    for (wires, 0..) |wire, i| try w.print(".external N{d}_0 N{d}_{d}\n", .{ i, i, wire.points.len - 1 });
    try w.print(".freq fmin={d} fmax={d} ndec=1\n.end\n", .{ henry.frequency_hz, henry.frequency_hz });
    const name = try std.fmt.allocPrint(a, "n{d}.inp", .{n});
    try dir.writeFile(io, .{ .sub_path = name, .data = text.written() });
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(a, io, dir, &.{ "fasthenry", name, "-s", "ludecomp", "-m", "direct" }, 1800, &diag);
    return portsOf(a, try dir.readFileAlloc(io, "Zc.mat", a, .limited(1 << 20)), wires.len);
}

/// `Zc.mat` (`Impedance matrix for frequency = f n x n`, then a row per
/// port of `re +imj` pairs) → `L = Im Z/ω` in pH, `R = Re Z_ii`.
fn portsOf(a: Allocator, mat: []const u8, n: usize) !Ports {
    const head = "Impedance matrix for frequency = ";
    const at = std.mem.indexOf(u8, mat, head) orelse return error.TestFastHenryOutput;
    var lines = std.mem.splitScalar(u8, mat[at..], '\n');
    _ = lines.next();
    const omega = 2 * std.math.pi * henry.frequency_hz;
    const out: Ports = .{ .l_ph = try a.alloc(f64, n * n), .r_ohm = try a.alloc(f64, n) };
    for (0..n) |i| {
        var f = std.mem.tokenizeAny(u8, lines.next() orelse return error.TestFastHenryOutput, " \t");
        for (0..n) |j| {
            const re = try std.fmt.parseFloat(f64, f.next() orelse return error.TestFastHenryOutput);
            const im_text = f.next() orelse return error.TestFastHenryOutput;
            if (im_text[im_text.len - 1] != 'j') return error.TestFastHenryOutput;
            const im = try std.fmt.parseFloat(f64, im_text[0 .. im_text.len - 1]);
            out.l_ph[i * n + j] = im / omega * 1e12;
            if (i == j) out.r_ohm[i] = re;
        }
    }
    return out;
}

/// GPurify's port matrix of `boxes`.
fn oursOf(a: Allocator, boxes: []const Box, n: u32) !Ports {
    var c = try Case.init(boxes, &.{}, 1);
    defer c.deinit();
    const rows = fixture.uniformRows(1.0, 0.25);
    const problem: henry.Problem = .{ .store = &c.store, .nets = &c.nets, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = rows.stack(), .grid = fixture.grid };
    var m: henry.InductMatrix = .empty;
    defer m.deinit(gpa);
    var refusal: henry.Refusal = .{};
    const selected = [_]u32{ 0, 1 };
    try henry.extractInductanceInto(gpa, 4, problem, selected[0..n], &m, &refusal);
    const out: Ports = .{ .l_ph = try a.alloc(f64, n * n), .r_ohm = try a.dupe(f64, m.r_ohm.items) };
    for (out.l_ph, m.m_henry.items) |*o, v| o.* = v * 1e12;
    return out;
}

test "fasthenry: the inductance solve's port matrices against FastHenry's, class by class" {
    // Oracle: FastHenry 3.0 on the same wires, Richardson-extrapolated over
    // 1, 3 and 9 filaments a side (the module doc), each class held to
    // FastHenry's own largest relative uncertainty in it, row by row of
    // tests/xcheck/fasthenry.tsv; and the straight wires' resistance,
    // `sheet · squares` by hand, which FastHenry must give to its print.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/fasthenry.tsv";
    var problems: Problems = .empty;
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited);
    const rows = try values.read(a, rel, text, &problems);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (std.enums.values(Class)) |class| {
        const first = measured.items.len;
        var bounds: std.ArrayList(f64) = .empty;
        for ([_]u32{ 1, 2, 4 }) |s| {
            const wires = try wiresOf(a, class, @floatFromInt(s));
            const n: u32 = @intCast(wires.len);
            var levels: [filaments.len]Ports = undefined;
            for (filaments, &levels) |k, *l| l.* = try fasthenryAt(a, tmp.dir, wires, k);
            const ours = try oursOf(a, try boxesOf(a, wires), n);
            // Entries: L over i <= j, then R per port; one column each.
            var theirs: std.ArrayList(f64) = .empty;
            var uncertainty: std.ArrayList(f64) = .empty;
            var got: std.ArrayList(f64) = .empty;
            var keys: std.ArrayList([]const u8) = .empty;
            var columns: [filaments.len]std.ArrayList(f64) = @splat(.empty);
            for (0..n) |i| for (i..n) |j| {
                for (&columns, levels) |*col, l| try col.append(a, l.l_ph[i * n + j]);
                try got.append(a, ours.l_ph[i * n + j]);
                try keys.append(a, try a.print("{t} s{d} L{d}{d}", .{ class, s, i, j }));
            };
            for (0..n) |i| {
                for (&columns, levels) |*col, l| try col.append(a, l.r_ohm[i]);
                try got.append(a, ours.r_ohm[i]);
                try keys.append(a, try a.print("{t} s{d} R{d}", .{ class, s, i }));
            }
            try theirs.resize(a, got.items.len);
            try uncertainty.resize(a, got.items.len);
            differential.extrapolate(.{ columns[0].items, columns[1].items, columns[2].items }, theirs.items, uncertainty.items);
            if (class != .spiral) for (0..n) |i| {
                // A straight wire 1 µm wide: its length in squares.
                const wire = wires[i].points;
                const squares = wire[wire.len - 1][0] - wire[0][0];
                const r = levels[2].r_ohm[i];
                if (!(values.relative(r, 0.1 * squares) <= 1e-5))
                    try problems.append(a, try a.print("{t} s{d}: FastHenry's R{d} {d} Ω is not 0.1 Ω/□ · {d} squares", .{ class, s, i, r, squares }));
            };
            for (keys.items, theirs.items, uncertainty.items, got.items) |key, want, u, g| {
                try log.print("{s:<16} fasthenry {d:>12.5} ± {d:.5}  ours {d:>12.5}  {d:>7.3} %\n", .{ key, want, u, g, (g - want) / @abs(want) * 100 });
                try bounds.append(a, u / @abs(want));
                try measured.append(a, .{ .key = key, .want = want, .tolerance = 1, .got = .{ .value = g } });
            }
        }
        // FastHenry prints six significant digits.
        _ = try differential.holdClass(log, measured.items[first..], bounds.items, 1e-5, @tagName(class));
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
