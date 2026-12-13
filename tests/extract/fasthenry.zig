//! The inductance solve against FastHenry 3.0 (report P06): a straight
//! wire, a parallel pair, an L bend and a square spiral, generated here at
//! three sizes each, solved by GPurify's quasi-static solve
//! (`extract.henry`, through fixture.zig) and by FastHenry on the same
//! wires; each port's self inductance and resistance and the pair's mutual
//! inductance held to the ledger `tests/xcheck/fasthenry.tsv` (values.zig),
//! keyed `<class> s<size> <entry>` (`L<i><j>` in pH, `R<i>` in Ω). Built
//! only with `-Dcomparison-tests=true`; a missing `fasthenry` fails.
//!
//! The problem both solve: wires on one layer (`fixture.uniformRows`, 100 nm
//! thick at 300 nm, 0.1 Ω/□, so σ = 1/(0.1 Ω · 0.1 µm) = 100 S/µm), no
//! return path, at 1 MHz (`henry.frequency_hz`); the partial impedance
//! between each wire's two ends. FastHenry reads each wire as segments
//! along its centre line, node to node, and the ports as its first and last
//! node; GPurify's port runs between the wire's two electrical ends, the
//! rectangle ends farthest apart along the conductor.
//!
//! The bar's self inductance is the exact uniform-current integral on both
//! sides (`filament.selfInductanceExact`, FastHenry's one filament), so the
//! bars and pairs agree to FastHenry's print. At a corner the two tools
//! model different conductors: FastHenry's segments meet at the centre
//! line, one square of resistance; ours grids the merged corner (Hall's
//! exact 0.559 squares, 0.617 at four cells). FastHenry's corner is that
//! square at every filament count (the test holds its bend and spiral
//! resistance to the centre line's squares at 1, 3 and 9 filaments), so
//! refining FastHenry never moves it toward Hall's value: the corner rows
//! differ by FastHenry's corner model, not by its discretisation. The bend and the spiral are
//! held as differing, and checked against that model: the bend's corner
//! reads inside Hall's bound, and the spiral's resistance deficit is its
//! four corners', four times the bend's.
//!
//! FastHenry's own accuracy: it is solved directly (`-s ludecomp -m
//! direct`: no iteration or multipole error) with each segment cut into 1,
//! 3 and 9 filaments across both its width and its height (`nwinc`,
//! `nhinc`); its value is the Richardson extrapolation of the three and
//! its uncertainty that last correction (differential.zig), floored at its
//! printed six significant digits. A class is held to its largest relative
//! uncertainty.
//!
//! Closed forms beside it: a wire's resistance is `sheet · squares` exactly
//! (the straight wire and the pair have no corner, so FastHenry's and the
//! squares count agree to its print); Grover's mutual inductance of two
//! filaments bounds the pair's coupling from below in neither direction,
//! so it is not used as a bound, only the resistance is.
//!
//! Loops through a return (reports P27, P28): a strip over a return strip
//! of its own width, the far end shorted to the return (`.equiv`), the port
//! between the near ends, solved by both at 1 MHz, 100 MHz and 10 GHz and
//! held to tests/xcheck/fasthenry_loops.tsv the same way. Over a plane
//! (`PlaneClass`): a differential pair over a ground strip and the spiral
//! over a return plane, FastHenry's return a `g` plane whose contact
//! strips are its nodes along the line under each wire end, `.equiv`ed,
//! refined in the plane's cells with the signals' filaments; FastHenry
//! converges slowly there, so these classes hold to its 1.8 % (pair)
//! and 5.1 % (spiral) uncertainty, not to its print, and the pair's DC resistance is held
//! to an independent sheet solve (`pair_dc_ohm`). And the fitted
//! ladder (`henry.ladder`) of that loop's R(f) and L(f), simulated by
//! ngspice against the table it was fitted to.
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
const Class = enum { bar, pair, bend, spiral };

/// Filaments across a segment's width and height, coarse to fine.
const filaments = [_]u32{ 1, 3, 9 };

/// How far the spiral's resistance deficit may stray from four times the
/// bend's: the spiral's other legs put grid lines through its corners
/// that the bend's corner lacks (0.08 % measured).
const corner_tolerance = 0.005;

/// Bound on wires per structure and segments per wire.
const max_wires = 2;
const max_segments = 8;

/// One wire: its centre line's points in µm, start to end, 1 µm wide.
const Wire = struct { points: []const [2]f64 };

/// One structure's port matrix: `L` row-major in pH and `R` per port in Ω.
const Ports = struct { l_ph: []f64, r_ohm: []f64 };

/// The loop classes: a strip over a return strip of its own width.
const LoopClass = enum { loop };

/// The frequencies both tools solve the loops at, Hz: FastHenry's
/// `.freq fmin=1e6 fmax=1e10 ndec=1`, of which these three are held.
const loop_freqs = [_]f64{ 1e6, 1e8, 1e10 };
const loop_decades = 5;

/// A straight run on one layer: x from 0 to `l`, y from `y0` to `y1`, µm.
const Run = struct { y0: f64, y1: f64, signal: bool };

/// The ground-plane classes: signals over a return FastHenry meshes as a
/// plane (`g`). `pair`: two 1 µm strips 10 µm long, 1 µm apart, over a
/// 5 µm ground strip. `spiral`: the two-turn square spiral (`wiresOf`,
/// size 1) over a return plane under all of it.
const PlaneClass = enum { pair, spiral };

/// A plane structure: signal wires (1 µm wide, on `m2`) over a return
/// rectangle (on `m1`) from `lo` to `hi`, µm.
const Planar = struct { wires: []const Wire, lo: [2]f64, hi: [2]f64 };

/// The pair's port 0 loop resistance at DC, Ω: the signal's 10 squares
/// (1 Ω) and the ground strip's spreading resistance between the two
/// contact strips under it, 0.28811 Ω by a finite-volume solve of the
/// 10 × 5 µm sheet at 5, 10, 20, 40 and 80 cells a µm (0.29737, 0.29259,
/// 0.29031, 0.28920, 0.28865 Ω: first order, Richardson to 2e-5). At
/// 1 MHz the current's inductive redistribution is second order in
/// ωL/R ≈ 1e-5. FastHenry's extrapolated value must hold it.
const pair_dc_ohm = 1.28811;

/// FastHenry's planes are solved at a thousand times the size and a
/// millionth of the frequency (`.units mm`, the same numbers): the
/// quasi-static solve is exactly similar under that change (skin depth
/// scales with size), Z scales by 1/1000, and FastHenry's filament
/// distance test, which takes absolute metres, stays quiet (at µm it
/// prints millions of warnings, same six digits).
const plane_scale = 1000.0;

// ---- private ----

/// FastHenry's plane cells per µm, coarse to fine, beside `filaments`
/// for the signals. Solved by GMRES on the direct (exact) matrix to a
/// 1e-8 residual, which gives LU's six digits on the finest pair in a
/// fortieth of its time. The spiral's plane stops at 4 a µm: with it at
/// 8 the test peaked at 6 GB, at 4 at 1 GB (both measured).
fn planeDensity(class: PlaneClass) [3]u32 {
    return switch (class) {
        .pair => .{ 2, 4, 8 },
        .spiral => .{ 1, 2, 4 },
    };
}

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
        // An L: 10 s µm along x, then up to y = 8 s µm, one right-angle
        // corner.
        .bend => try a.dupe(Wire, &.{.{ .points = try a.dupe([2]f64, &.{ .{ 0, 0.5 }, .{ 10 * s, 0.5 }, .{ 10 * s, 8 * s } }) }}),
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
    const at = std.mem.indexOf(u8, mat, "Impedance matrix for frequency = ") orelse return error.TestFastHenryOutput;
    return portsAt(a, mat[at..], n, henry.frequency_hz);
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

/// The loops' stack: return on `m1` (0 to 100 nm), signals on `m2` (200
/// to 300 nm), 0.1 Ω/□ each, so σ = 100 S/µm in both.
fn loopRows() fixture.Rows {
    var r = fixture.uniformRows(1.0, 0.25);
    r.height = .{ 0, 100, 200 };
    return r;
}

fn runsOf(class: LoopClass) []const Run {
    return switch (class) {
        .loop => &.{ .{ .y0 = 0, .y1 = 1, .signal = true }, .{ .y0 = 0, .y1 = 1, .signal = false } },
    };
}

/// FastHenry's loop impedance of `runs`, `l` µm long, at `n` filaments a
/// side: every signal's far end `.equiv` to the return's far end, a port
/// from each signal's near end to the return's near end. One block of
/// `ports × ports` per held frequency, `L` in pH and `R` in Ω.
fn fasthenryLoops(a: Allocator, dir: std.Io.Dir, runs: []const Run, l: f64, n: u32) !Ports {
    var text: std.Io.Writer.Allocating = .init(a);
    const w = &text.writer;
    const rows = loopRows();
    try w.print("* GPurify loop comparison\n.units um\n.default sigma={d} nhinc={d} nwinc={d}\n", .{ 1 / (rows.sheet[0] * rows.thickness[0] / 1e3), n, n });
    var ports: usize = 0;
    for (runs, 0..) |r, i| {
        const z = if (r.signal) (rows.height[2] + rows.thickness[2] / 2) / 1e3 else (rows.height[0] + rows.thickness[0] / 2) / 1e3;
        const y = (r.y0 + r.y1) / 2;
        try w.print("N{d}_0 x=0 y={d} z={d}\nN{d}_1 x={d} y={d} z={d}\n", .{ i, y, z, i, l, y, z });
        try w.print("E{d} N{d}_0 N{d}_1 w={d} h={d}\n", .{ i, i, i, r.y1 - r.y0, rows.thickness[0] / 1e3 });
        if (r.signal) ports += 1;
    }
    const ret = runs.len - 1;
    assert(!runs[ret].signal);
    for (runs[0..ret], 0..) |_, i| try w.print(".equiv N{d}_1 N{d}_1\n", .{ i, ret });
    for (runs[0..ret], 0..) |_, i| try w.print(".external N{d}_0 N{d}_0\n", .{ i, ret });
    try w.print(".freq fmin=1e6 fmax=1e10 ndec=1\n.end\n", .{});
    const name = try std.fmt.allocPrint(a, "loop{d}.inp", .{n});
    try dir.writeFile(io, .{ .sub_path = name, .data = text.written() });
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(a, io, dir, &.{ "fasthenry", name, "-s", "ludecomp", "-m", "direct" }, 1800, &diag);
    const mat = try dir.readFileAlloc(io, "Zc.mat", a, .limited(1 << 20));
    // Blocks in frequency order, one per decade; keep the held ones.
    const out: Ports = .{ .l_ph = try a.alloc(f64, loop_freqs.len * ports * ports), .r_ohm = try a.alloc(f64, loop_freqs.len * ports) };
    var at: usize = 0;
    var kept: usize = 0;
    for (0..loop_decades) |d| {
        const head = "Impedance matrix for frequency = ";
        at = (std.mem.indexOfPos(u8, mat, at, head) orelse return error.TestFastHenryOutput) + head.len;
        const f = std.math.pow(f64, 10, 6 + @as(f64, @floatFromInt(d)));
        if (kept == loop_freqs.len or f != loop_freqs[kept]) continue;
        const one = try portsAt(a, mat[at - head.len ..], ports, f);
        @memcpy(out.l_ph[kept * ports * ports ..][0 .. ports * ports], one.l_ph);
        @memcpy(out.r_ohm[kept * ports ..][0..ports], one.r_ohm);
        kept += 1;
    }
    if (kept != loop_freqs.len) return error.TestFastHenryOutput;
    return out;
}

/// One `Zc.mat` block at `f`, from its header line on.
fn portsAt(a: Allocator, block: []const u8, n: usize, f: f64) !Ports {
    var lines = std.mem.splitScalar(u8, block, '\n');
    _ = lines.next();
    const omega = 2 * std.math.pi * f;
    const out: Ports = .{ .l_ph = try a.alloc(f64, n * n), .r_ohm = try a.alloc(f64, n) };
    for (0..n) |i| {
        var t = std.mem.tokenizeAny(u8, lines.next() orelse return error.TestFastHenryOutput, " \t");
        for (0..n) |j| {
            const re = try std.fmt.parseFloat(f64, t.next() orelse return error.TestFastHenryOutput);
            const im_text = t.next() orelse return error.TestFastHenryOutput;
            if (im_text[im_text.len - 1] != 'j') return error.TestFastHenryOutput;
            out.l_ph[i * n + j] = try std.fmt.parseFloat(f64, im_text[0 .. im_text.len - 1]) / omega * 1e12;
            if (i == j) out.r_ohm[i] = re;
        }
    }
    return out;
}

/// Ours: the runs as boxes (signals on `m2`, the return on `m1`), solved as
/// loops through the return at `freqs`; blocks as `fasthenryLoops`'.
fn oursLoops(a: Allocator, runs: []const Run, l: f64, freqs: []const f64, m: *henry.PortMatrix) !Ports {
    var boxes: std.ArrayList(Box) = .empty;
    var signals: std.ArrayList(u32) = .empty;
    for (runs, 0..) |r, i| {
        try boxes.append(a, .{ .layer = if (r.signal) 2 else 0, .net = @intCast(i), .r = .{ 0, nm(r.y0), nm(l), nm(r.y1) } });
        if (r.signal) try signals.append(a, @intCast(i));
    }
    return oursSolve(a, boxes.items, signals.items, @intCast(runs.len - 1), freqs, m);
}

/// The plane structure of `class`.
fn planarOf(a: Allocator, class: PlaneClass) !Planar {
    return switch (class) {
        .pair => .{ .wires = try a.dupe(Wire, &.{
            .{ .points = try a.dupe([2]f64, &.{ .{ 0, 1.5 }, .{ 10, 1.5 } }) },
            .{ .points = try a.dupe([2]f64, &.{ .{ 0, 3.5 }, .{ 10, 3.5 } }) },
        }), .lo = .{ 0, 0 }, .hi = .{ 10, 5 } },
        // The spiral runs from x = -0.5 to 10.5 and y = 0 to 11.
        .spiral => .{ .wires = try wiresOf(a, .spiral, 1), .lo = .{ -0.5, 0 }, .hi = .{ 10.5, 11 } },
    };
}

/// FastHenry's loop impedance of `p` with `n` filaments a side in each
/// signal and `d` plane cells a µm: each signal a run of segments, the
/// return a `g` plane, each wire end's contact strip the plane nodes along
/// the line under the end's edge, across the wire's width, `.equiv`ed; the
/// far end joined to its strip, the port from the near end to its strip.
fn fasthenryPlane(a: Allocator, dir: std.Io.Dir, p: Planar, n: u32, d: u32) !Ports {
    var text: std.Io.Writer.Allocating = .init(a);
    const w = &text.writer;
    const rows = loopRows();
    const sigma = 1 / (rows.sheet[0] * rows.thickness[0] / 1e3) * plane_scale;
    const z_sig = (rows.height[2] + rows.thickness[2] / 2) / 1e3;
    const z_ret = (rows.height[0] + rows.thickness[0] / 2) / 1e3;
    const h = rows.thickness[0] / 1e3;
    try w.print("* GPurify ground-plane comparison\n.units mm\n.default sigma={d} nhinc={d} nwinc={d}\n", .{ sigma, n, n });
    for (p.wires, 0..) |wire, i| {
        for (wire.points, 0..) |q, k| try w.print("N{d}_{d} x={d} y={d} z={d}\n", .{ i, k, q[0], q[1], z_sig });
        for (0..wire.points.len - 1) |k| try w.print("E{d}_{d} N{d}_{d} N{d}_{d} w=1 h={d}\n", .{ i, k, i, k, i, k + 1, h });
    }
    const df: f64 = @floatFromInt(d);
    try w.print("g1 x1={d} y1={d} z1={d} x2={d} y2={d} z2={d} x3={d} y3={d} z3={d} thick={d} seg1={d} seg2={d} nhinc=1\n", .{ p.lo[0], p.lo[1], z_ret, p.hi[0], p.lo[1], z_ret, p.hi[0], p.hi[1], z_ret, h, @round((p.hi[0] - p.lo[0]) * df), @round((p.hi[1] - p.lo[1]) * df) });
    // A strip per wire end: nodes every 1/d µm across the width.
    for (p.wires, 0..) |wire, i| for ([_]usize{ 0, wire.points.len - 1 }, 0..) |k, e| {
        const end = wire.points[k];
        const next = wire.points[if (k == 0) 1 else k - 1];
        const along_x = end[1] == next[1];
        for (0..d + 1) |t| {
            const off = -0.5 + @as(f64, @floatFromInt(t)) / df;
            const at: [2]f64 = if (along_x) .{ end[0], end[1] + off } else .{ end[0] + off, end[1] };
            try w.print("+ nc{d}_{d}_{d} ({d},{d},{d})\n", .{ i, e, t, at[0], at[1], z_ret });
        }
    };
    for (p.wires, 0..) |wire, i| for (0..2) |e| {
        try w.print(".equiv", .{});
        for (0..d + 1) |t| try w.print(" nc{d}_{d}_{d}", .{ i, e, t });
        if (e == 1) try w.print(" N{d}_{d}", .{ i, wire.points.len - 1 });
        try w.print("\n", .{});
    };
    for (p.wires, 0..) |_, i| try w.print(".external N{d}_0 nc{d}_0_0\n", .{ i, i });
    // 1e6, 1e8 and 1e10 Hz at a millionth.
    try w.print(".freq fmin=1 fmax=1e4 ndec=0.5\n.end\n", .{});
    const name = try std.fmt.allocPrint(a, "plane{d}_{d}.inp", .{ n, d });
    try dir.writeFile(io, .{ .sub_path = name, .data = text.written() });
    var diag: oracle.Diagnostic = .{};
    _ = try oracle.run(a, io, dir, &.{ "fasthenry", name, "-s", "iterative", "-m", "direct", "-t", "1e-8" }, 1800, &diag);
    const mat = try dir.readFileAlloc(io, "Zc.mat", a, .limited(1 << 20));
    const ports = p.wires.len;
    const out: Ports = .{ .l_ph = try a.alloc(f64, loop_freqs.len * ports * ports), .r_ohm = try a.alloc(f64, loop_freqs.len * ports) };
    var at: usize = 0;
    for (loop_freqs, 0..) |f, k| {
        const head = "Impedance matrix for frequency = ";
        at = (std.mem.indexOfPos(u8, mat, at, head) orelse return error.TestFastHenryOutput) + head.len;
        // Back to size: Z = Z' / 1000 at f = f' · 1e6, so L = L' / 1e9 · 1e6.
        const one = try portsAt(a, mat[at - head.len ..], ports, f / (plane_scale * plane_scale));
        for (out.l_ph[k * ports * ports ..][0 .. ports * ports], one.l_ph) |*o, v| o.* = v / plane_scale;
        for (out.r_ohm[k * ports ..][0..ports], one.r_ohm) |*o, v| o.* = v * plane_scale;
    }
    return out;
}

/// Ours: `p`'s wires on `m2` (`boxesOf`) over its return rectangle on
/// `m1`, solved as loops through the return at `freqs`.
fn oursPlane(a: Allocator, p: Planar, freqs: []const f64, m: *henry.PortMatrix) !Ports {
    var boxes: std.ArrayList(Box) = .empty;
    try boxes.appendSlice(a, try boxesOf(a, p.wires));
    for (boxes.items) |*b| b.layer = 2;
    const ret: u32 = @intCast(p.wires.len);
    try boxes.append(a, .{ .layer = 0, .net = ret, .r = .{ nm(p.lo[0]), nm(p.lo[1]), nm(p.hi[0]), nm(p.hi[1]) } });
    var signals: std.ArrayList(u32) = .empty;
    for (0..p.wires.len) |i| try signals.append(a, @intCast(i));
    return oursSolve(a, boxes.items, signals.items, ret, freqs, m);
}

/// `boxes` solved as loops of `signals` through net `ret` at `freqs`: `L`
/// in pH per frequency block, `R` in Ω.
fn oursSolve(a: Allocator, boxes: []const Box, signals: []const u32, ret: u32, freqs: []const f64, m: *henry.PortMatrix) !Ports {
    var c = try Case.init(boxes, &.{}, 3);
    defer c.deinit();
    const rows = loopRows();
    const problem: henry.Problem = .{ .store = &c.store, .nets = &c.nets, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = rows.stack(), .grid = fixture.grid };
    var refusal: henry.Refusal = .{};
    const returns = [_]u32{ret};
    try henry.extractPortsInto(gpa, 4, problem, signals, .{ .frequencies_hz = freqs, .loop = .{ .returns = &returns, .search_m = 5e-6 } }, m, &refusal);
    const n = signals.len;
    const out: Ports = .{ .l_ph = try a.alloc(f64, freqs.len * n * n), .r_ohm = try a.alloc(f64, freqs.len * n) };
    for (freqs, 0..) |f, k| for (0..n) |i| for (0..n) |j| {
        const z = m.at(k, i, j);
        out.l_ph[(k * n + i) * n + j] = z.im / (2 * std.math.pi * f) * 1e12;
        if (i == j) out.r_ohm[k * n + i] = z.re;
    };
    return out;
}

/// `key = value` from an ngspice `print` of a scalar.
fn measure(stdout: []const u8, key: []const u8) ?f64 {
    var lines = std.mem.splitScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t=");
        const k = words.next() orelse continue;
        if (!std.mem.eql(u8, k, key)) continue;
        return std.fmt.parseFloat(f64, words.next() orelse return null) catch null;
    }
    return null;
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
    // The bend's resistance less FastHenry's, per size: one corner's.
    var corner_ohm: [3]f64 = @splat(std.math.nan(f64));
    for (std.enums.values(Class)) |class| {
        const first = measured.items.len;
        var bounds: std.ArrayList(f64) = .empty;
        for ([_]u32{ 1, 2, 4 }, 0..) |s, size| {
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
            if (class == .bar or class == .pair) for (0..n) |i| {
                // A straight wire 1 µm wide: its length in squares.
                const wire = wires[i].points;
                const squares = wire[wire.len - 1][0] - wire[0][0];
                const r = levels[2].r_ohm[i];
                if (!(values.relative(r, 0.1 * squares) <= 1e-5))
                    try problems.append(a, try a.print("{t} s{d}: FastHenry's R{d} {d} Ω is not 0.1 Ω/□ · {d} squares", .{ class, s, i, r, squares }));
            };
            if (class == .bend or class == .spiral) {
                // FastHenry's corner is one square at every filament
                // count: its R is the centre line's length in squares.
                const wire = wires[0].points;
                var squares: f64 = 0;
                for (wire[0 .. wire.len - 1], wire[1..]) |p, q| squares += @abs(q[0] - p[0]) + @abs(q[1] - p[1]);
                for (levels, filaments) |l, k| if (!(values.relative(l.r_ohm[0], 0.1 * squares) <= 1e-5))
                    try problems.append(a, try a.print("{t} s{d}: FastHenry's R0 {d} Ω at {d} filaments is not 0.1 Ω/□ · {d} centre-line squares", .{ class, s, l.r_ohm[0], k, squares }));
            }
            // One port: its R is the last entry. The spiral's four corners
            // are the bend's one four times over, the legs between them
            // straight runs both tools count alike.
            const r_less = got.items[got.items.len - 1] - theirs.items[theirs.items.len - 1];
            if (class == .bend) {
                corner_ohm[size] = r_less;
                // FastHenry's corner is one square; ours must lie between
                // Hall's exact 0.559 and the four-cell grid's ceiling.
                const squares = 1.0 + r_less / 0.1;
                if (!(squares > 0.559 and squares < 0.66))
                    try problems.append(a, try a.print("bend s{d}: the corner reads {d} squares, outside Hall's 0.559 to 0.66", .{ s, squares }));
            }
            if (class == .spiral and !(@abs(r_less - 4 * corner_ohm[size]) <= corner_tolerance * @abs(4 * corner_ohm[size])))
                try problems.append(a, try a.print("spiral s{d}: R less FastHenry's is {d} Ω, not four bend corners' 4 × {d} Ω", .{ s, r_less, corner_ohm[size] }));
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

test "fasthenry: loops through a return against FastHenry's at three frequencies" {
    // Oracle: FastHenry 3.0 on the same signal and return conductors, far
    // ends shorted (`.equiv`), each port from a signal's near end to the
    // return's, Richardson-extrapolated over 1, 3 and 9 filaments a side,
    // at 1 MHz, 100 MHz and 10 GHz; held row by row of
    // tests/xcheck/fasthenry_loops.tsv to FastHenry's own largest
    // uncertainty in the class, floored at its six printed digits.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/fasthenry_loops.tsv";
    var problems: Problems = .empty;
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try a.print("{s}/{s}", .{ paths.root, rel }), a, .unlimited);
    const rows = try values.read(a, rel, text, &problems);
    var measured: std.ArrayList(values.Measured) = .empty;
    var report: std.Io.Writer.Allocating = .init(a);
    const log = &report.writer;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (std.enums.values(LoopClass)) |class| {
        const first = measured.items.len;
        var bounds: std.ArrayList(f64) = .empty;
        const runs = runsOf(class);
        const n = runs.len - 1;
        for ([_]u32{ 1, 2 }) |s| {
            const l = 10 * @as(f64, @floatFromInt(s));
            var levels: [filaments.len]Ports = undefined;
            for (filaments, &levels) |k, *lv| lv.* = try fasthenryLoops(a, tmp.dir, runs, l, k);
            var m: henry.PortMatrix = .empty;
            defer m.deinit(gpa);
            const ours = try oursLoops(a, runs, l, &loop_freqs, &m);
            var keys: std.ArrayList([]const u8) = .empty;
            var got: std.ArrayList(f64) = .empty;
            var columns: [filaments.len]std.ArrayList(f64) = @splat(.empty);
            for (loop_freqs, 0..) |f, k| {
                for (0..n) |i| for (i..n) |j| {
                    for (&columns, levels) |*col, lv| try col.append(a, lv.l_ph[(k * n + i) * n + j]);
                    try got.append(a, ours.l_ph[(k * n + i) * n + j]);
                    try keys.append(a, try a.print("{t} s{d} L{d}{d}@{e}", .{ class, s, i, j, f }));
                };
                for (0..n) |i| {
                    for (&columns, levels) |*col, lv| try col.append(a, lv.r_ohm[k * n + i]);
                    try got.append(a, ours.r_ohm[k * n + i]);
                    try keys.append(a, try a.print("{t} s{d} R{d}@{e}", .{ class, s, i, f }));
                }
            }
            const theirs = try a.alloc(f64, got.items.len);
            const uncertainty = try a.alloc(f64, got.items.len);
            differential.extrapolate(.{ columns[0].items, columns[1].items, columns[2].items }, theirs, uncertainty);
            for (keys.items, theirs, uncertainty, got.items) |key, want, u, g| {
                try log.print("{s:<22} fasthenry {d:>12.5} ± {d:.5}  ours {d:>12.5}  {d:>7.3} %\n", .{ key, want, u, g, (g - want) / @abs(want) * 100 });
                try bounds.append(a, u / @abs(want));
                try measured.append(a, .{ .key = key, .want = want, .tolerance = 1, .got = .{ .value = g } });
            }
        }
        _ = try differential.holdClass(log, measured.items[first..], bounds.items, 1e-5, @tagName(class));
    }
    // Over a plane: FastHenry's `g` refined in the signals' filaments and
    // the plane's cells together, size 1 only (`planeDensity`).
    for (std.enums.values(PlaneClass)) |class| {
        const first = measured.items.len;
        var bounds: std.ArrayList(f64) = .empty;
        const p = try planarOf(a, class);
        const n = p.wires.len;
        var levels: [filaments.len]Ports = undefined;
        for (filaments, planeDensity(class), &levels) |k, d, *lv| lv.* = try fasthenryPlane(a, tmp.dir, p, k, d);
        var m: henry.PortMatrix = .empty;
        defer m.deinit(gpa);
        const ours = try oursPlane(a, p, &loop_freqs, &m);
        var keys: std.ArrayList([]const u8) = .empty;
        var got: std.ArrayList(f64) = .empty;
        var columns: [filaments.len]std.ArrayList(f64) = @splat(.empty);
        for (loop_freqs, 0..) |f, k| {
            for (0..n) |i| for (i..n) |j| {
                for (&columns, levels) |*col, lv| try col.append(a, lv.l_ph[(k * n + i) * n + j]);
                try got.append(a, ours.l_ph[(k * n + i) * n + j]);
                try keys.append(a, try a.print("{t} s1 L{d}{d}@{e}", .{ class, i, j, f }));
            };
            for (0..n) |i| {
                for (&columns, levels) |*col, lv| try col.append(a, lv.r_ohm[k * n + i]);
                try got.append(a, ours.r_ohm[k * n + i]);
                try keys.append(a, try a.print("{t} s1 R{d}@{e}", .{ class, i, f }));
            }
        }
        const theirs = try a.alloc(f64, got.items.len);
        const uncertainty = try a.alloc(f64, got.items.len);
        differential.extrapolate(.{ columns[0].items, columns[1].items, columns[2].items }, theirs, uncertainty);
        // The first block's R0 (after L00, L01, L11) at 1 MHz.
        if (class == .pair and !(@abs(theirs[3] - pair_dc_ohm) <= uncertainty[3]))
            try problems.append(a, try a.print("pair s1: FastHenry's R0@1e6 {d} ± {d} Ω misses the sheet's DC value {d} Ω", .{ theirs[3], uncertainty[3], pair_dc_ohm }));
        for (keys.items, theirs, uncertainty, got.items, 0..) |key, want, u, g, e| {
            try log.print("{s:<22} fasthenry {d:>12.5} ± {d:.5} ({d:.5} {d:.5} {d:.5})  ours {d:>12.5}  {d:>7.3} %\n", .{ key, want, u, columns[0].items[e], columns[1].items[e], columns[2].items[e], g, (g - want) / @abs(want) * 100 });
            try bounds.append(a, u / @abs(want));
            try measured.append(a, .{ .key = key, .want = want, .tolerance = 1, .got = .{ .value = g } });
        }
        _ = try differential.holdClass(log, measured.items[first..], bounds.items, 1e-5, @tagName(class));
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}

test "ngspice: the fitted ladder simulates as the table it was fitted to" {
    // Oracle: ngspice 45's AC analysis of the written subcircuit, driven
    // by a 1 A source: `V = Z`. The table is our loop's R(f) and L(f) (the
    // `loop` class at s1) at ten frequencies from 1 MHz to 100 GHz; the
    // fit's stated error at each (`Ladder.error_r`, `error_l`, at most
    // `ladder.fit_bound`) plus ngspice's printed precision (ten digits,
    // held to 1e-8) bounds the simulated R and L against the table, and the
    // simulation agrees with `Ladder.impedance` to 1e-8.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const freqs = [_]f64{ 1e6, 1e7, 1e8, 1e9, 3e9, 1e10, 2e10, 3e10, 5e10, 1e11 };
    var m: henry.PortMatrix = .empty;
    defer m.deinit(gpa);
    const table = try oursLoops(a, runsOf(.loop), 10, &freqs, &m);
    var l_h: [freqs.len]f64 = undefined;
    for (&l_h, table.l_ph) |*o, v| o.* = v * 1e-12;
    var fit: henry.ladder.Ladder = .empty;
    defer fit.deinit(gpa);
    var worst: usize = 0;
    try henry.ladder.fitInto(gpa, &freqs, table.r_ohm, &l_h, &fit, &worst);
    var deck: std.Io.Writer.Allocating = .init(a);
    const w = &deck.writer;
    try w.writeAll("* GPurify ladder\n");
    try henry.ladder.writeSpice(w, "loop", &fit);
    // One single-point AC analysis per listed frequency, printed to ten
    // digits: no interpolation between analysis points.
    try w.writeAll("X1 a 0 loop\nI1 0 a AC 1\n.control\nset numdgt=10\n");
    for (freqs, 0..) |f, k| try w.print("ac lin 1 {e} {e}\nlet re{d} = real(v(a))\nlet im{d} = imag(v(a))\nprint re{d} im{d}\n", .{ f, f, k, k, k, k });
    try w.writeAll(".endc\n.end\n");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "ladder.cir", .data = deck.written() });
    var diag: oracle.Diagnostic = .{};
    const stdout = try oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "ladder.cir" }, 120, &diag);
    var problems: std.ArrayList([]const u8) = .empty;
    for (freqs, 0..) |f, k| {
        const re = measure(stdout, try a.print("re{d}", .{k})) orelse return error.TestNgspiceOutput;
        const im = measure(stdout, try a.print("im{d}", .{k})) orelse return error.TestNgspiceOutput;
        const sim = [2]f64{ re, im / (2 * std.math.pi * f) };
        const model = fit.impedance(f);
        const want = [2]f64{ table.r_ohm[k], l_h[k] };
        const fit_err = [2]f64{ fit.error_r.items[k], fit.error_l.items[k] };
        for (sim, model, want, fit_err, [_][]const u8{ "R", "L" }) |s, mo, t, e, what| {
            try testing.expect(e <= henry.ladder.fit_bound);
            if (!(values.relative(s, mo) <= 1e-8) or !(values.relative(s, t) <= e + 1e-8))
                try problems.append(a, try a.print("{s} at {e} Hz: ngspice {e}, ladder {e}, table {e}, fit error {e}", .{ what, f, s, mo, t, e }));
        }
    }
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(0, problems.items.len);
}
