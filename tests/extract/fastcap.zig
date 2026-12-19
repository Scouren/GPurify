//! The field solve against FastCap 2.0 (report P06): canonical structures,
//! generated here at three sizes each, solved by GPurify's refined
//! boundary-element solve (`capacitance.extractRefinedInto` at
//! `Refinement.default`, through fixture.zig) and by FastCap on the
//! same boxes; every Maxwell-matrix entry that matters held to the ledger
//! `tests/xcheck/fastcap.tsv` (values.zig), keyed `<class> s<size> C<i><j>`.
//! Built only with `-Dcomparison-tests=true`; a missing `fastcap` fails.
//!
//! The problem both solve: conductors in one dielectric (`fixture.coarse`,
//! k 3.9 everywhere) over a grounded substrate at z = 0. GPurify images
//! every panel in that plane; FastCap has no ground plane, so each
//! conductor is given its mirror image below z = 0 and the grounded-plane
//! matrix is read from FastCap's doubled one by the method of images (exact
//! for a grounded plane in one dielectric): `C = M[real][real] −
//! M[real][image]`. Coordinates are written in µm, which FastCap reads as
//! metres, so its picofarads are attofarads here (C scales with length).
//! FastCap solves in vacuum and the matrix is multiplied by εr, exact in
//! one dielectric: its own `-p` factor scales this build's matrix by the
//! factor's square (measured: `-p3.9` gave 15.21 times the vacuum matrix).
//!
//! FastCap's own accuracy: it is run on uniform square panels of edge 250,
//! 125 and 62.5 nm (every coordinate is a multiple of 250 nm, so each panel
//! lies wholly on one face), with an iteration tolerance of 1e-5 and
//! multipole order 3. Its value is the Richardson extrapolation of the three
//! (the observed ratio of successive changes `r`, the limit `F₃ + (F₃ −
//! F₂)·r/(1 − r)`), and its uncertainty the size of that last correction;
//! where the changes do not shrink (`r` outside (0, 1)) the value is `F₃`
//! and the uncertainty `|F₃ − F₂|`. A class is held to the largest relative
//! uncertainty among its entries: ours agrees when it is within that of
//! FastCap's value. An entry under 5 % of the smaller of its two diagonals
//! is not compared (its relative error says nothing a diagonal does not).
//!
//! Closed forms beside it, so agreement cannot be two wrong answers: the
//! flux tube straight across a gap is a lower bound on the coupling it
//! carries (Thomson's principle), `ε₀ εr A / d` between two overlapping
//! plates, `ε₀ εr t L / s` between two facing sidewalls, `ε₀ εr w L / h` from
//! a wire to the substrate; FastCap's value and ours must both exceed it.
//!
//! Contents: the test, and for pattern/fastcap.zig (P02's subset):
//! - `pub const Class = enum { plates, wire, coupled, crossing, comb }`
//! - `pub fn boxesOf(a: Allocator, class: Class, s: i64) ![]const Box`
//! - `pub fn fastcap(a: Allocator, dir: std.Io.Dir, boxes: []const Box, nets: u32) !struct { []const f64, []const f64 }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const oracle = @import("testgen").oracle;
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const values = @import("../foundry/values.zig");
const differential = @import("differential.zig");
const Problems = @import("../foundry/ledger.zig").Problems;
const gpa = testing.allocator;
const io = testing.io;

/// The structure classes, each a function of its size `s` (1, 2 or 4).
pub const Class = enum { plates, wire, coupled, crossing, comb };

/// The panel edges FastCap is run at, nm, coarse to fine.
const edges_nm = [_]f64{ 250, 125, 62.5 };

/// ε₀ in aF/µm (CODATA 2018).
const epsilon0_af_per_um = 8.854_187_812_8;

/// Entries under this fraction of the smaller diagonal are not compared.
const negligible = 0.05;

/// Bound on conductors per structure (FastCap sees twice as many).
const max_nets = 8;

/// One structure's matrices, row-major, fF.
const Solved = struct { nets: u32, ours: []const f64, theirs: []const f64, uncertainty: []const f64 };

/// The boxes of class `class` at size `s`; lengths in nm on `fixture.coarse`
/// (`m1` layer 0 at 250 to 750 nm, `m2` layer 2 at 1250 to 1750 nm).
pub fn boxesOf(a: Allocator, class: Class, s: i64) ![]const Box {
    var out: std.ArrayList(Box) = .empty;
    switch (class) {
        // Two overlapping squares, m1 under m2.
        .plates => try out.appendSlice(a, &.{
            .{ .layer = 0, .net = 0, .r = .{ 0, 0, 1000 * s, 1000 * s } },
            .{ .layer = 2, .net = 1, .r = .{ 0, 0, 1000 * s, 1000 * s } },
        }),
        // One m1 wire over the substrate.
        .wire => try out.append(a, .{ .layer = 0, .net = 0, .r = .{ 0, 0, 2500 * s, 500 } }),
        // Two parallel m1 wires a 500 nm gap apart.
        .coupled => try out.appendSlice(a, &.{
            .{ .layer = 0, .net = 0, .r = .{ 0, 0, 2500 * s, 500 } },
            .{ .layer = 0, .net = 1, .r = .{ 0, 1000, 2500 * s, 1500 } },
        }),
        // Two m1 bars along x, 2 s µm long, crossed near their ends by
        // two m2 bars along y.
        .crossing => {
            for (0..2) |k| {
                const at: i64 = @intCast(k);
                try out.append(a, .{ .layer = 0, .net = @intCast(k), .r = .{ 0, 1000 * at, 2000 * s, 1000 * at + 500 } });
                const x = 250 + (2000 * s - 1000) * at;
                try out.append(a, .{ .layer = 2, .net = @intCast(2 + k), .r = .{ x, -500, x + 500, 2000 } });
            }
        },
        // Two interdigitated m1 combs, two fingers each, `s` µm long.
        .comb => {
            const span = 1000 * s;
            for (0..2) |k| {
                const net: u32 = @intCast(k);
                const at: i64 = @intCast(k);
                // Comb 0's spine at the bottom, comb 1's at the top.
                const spine_y = at * (span + 1000);
                try out.append(a, .{ .layer = 0, .net = net, .r = .{ 0, spine_y, 3500, spine_y + 500 } });
                // Comb 0's fingers rise from its spine to 1 µm under comb
                // 1's; comb 1's hang from its spine to 0.5 µm over comb 0's.
                const y: [2]i64 = if (k == 0) .{ 500, span } else .{ 1000, span + 1000 };
                for (0..2) |f| {
                    const x = @as(i64, @intCast(f)) * 2000 + at * 1000;
                    try out.append(a, .{ .layer = 0, .net = net, .r = .{ x, y[0], x + 500, y[1] } });
                }
            }
        },
    }
    return out.items;
}

/// FastCap's grounded-plane matrix of `boxes` (fF, row-major over nets),
/// extrapolated over `edges_nm`, and its uncertainty per entry.
pub fn fastcap(a: Allocator, dir: std.Io.Dir, boxes: []const Box, nets: u32) !struct { []const f64, []const f64 } {
    var levels: [edges_nm.len][]const f64 = undefined;
    for (edges_nm, &levels) |h, *level| level.* = try fastcapAt(a, dir, boxes, nets, h);
    const value = try a.alloc(f64, nets * nets);
    const uncertainty = try a.alloc(f64, nets * nets);
    differential.extrapolate(levels, value, uncertainty);
    return .{ value, uncertainty };
}

// ---- private ----

/// One FastCap run on panels of edge `h` nm: the conductors and their
/// images → the grounded-plane matrix in fF.
fn fastcapAt(a: Allocator, dir: std.Io.Dir, boxes: []const Box, nets: u32, h: f64) ![]f64 {
    assert(nets <= max_nets and h > 0);
    var text: std.Io.Writer.Allocating = .init(a);
    const w = &text.writer;
    try w.writeAll("0 GPurify comparison structure\n");
    const rows = fixture.coarse;
    for (boxes, 0..) |b, i| {
        const z0 = rows.height[b.layer];
        const lo = [3]f64{ @floatFromInt(b.r[0]), @floatFromInt(b.r[1]), z0 };
        const hi = [3]f64{ @floatFromInt(b.r[2]), @floatFromInt(b.r[3]), z0 + rows.thickness[b.layer] };
        // Each face: the axis it is normal to, and its side.
        for (0..3) |axis| for ([_]bool{ false, true }) |high| {
            const u = (axis + 1) % 3;
            const v = (axis + 2) % 3;
            const nu: usize = @intFromFloat(@round((hi[u] - lo[u]) / h));
            const nv: usize = @intFromFloat(@round((hi[v] - lo[v]) / h));
            assert(@abs(@as(f64, @floatFromInt(nu)) * h - (hi[u] - lo[u])) < 1e-6);
            for (0..nu) |iu| for (0..nv) |iv| {
                var corner: [4][3]f64 = undefined;
                for (&corner, [_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*c, d| {
                    c[axis] = if (high) hi[axis] else lo[axis];
                    c[u] = lo[u] + @as(f64, @floatFromInt(iu + d[0])) * h;
                    c[v] = lo[v] + @as(f64, @floatFromInt(iv + d[1])) * h;
                }
                const mid = [3]f64{ (corner[0][0] + corner[2][0]) / 2, (corner[0][1] + corner[2][1]) / 2, (corner[0][2] + corner[2][2]) / 2 };
                if (inside(boxes, i, mid)) continue;
                for ([_]f64{ 1, -1 }) |mirror| {
                    try w.print("Q {s}{d}", .{ if (mirror > 0) "c" else "i", b.net });
                    for (corner) |c| try w.print(" {e} {e} {e}", .{ c[0] / 1e3, c[1] / 1e3, mirror * c[2] / 1e3 });
                    try w.writeByte('\n');
                }
            };
        };
    }
    const name = try std.fmt.allocPrint(a, "h{d}.qui", .{h});
    try dir.writeFile(io, .{ .sub_path = name, .data = text.written() });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(a, io, dir, &.{ "fastcap", "-t1e-5", "-o3", name }, 1800, &diag);
    return matrixOf(a, out, nets);
}

/// Whether `p`, on a face of box `own`, lies in another box of the same
/// net: a face inside the conductor, which carries no panel.
fn inside(boxes: []const Box, own: usize, p: [3]f64) bool {
    const rows = fixture.coarse;
    for (boxes, 0..) |b, j| {
        if (j == own or b.net != boxes[own].net) continue;
        const z0 = rows.height[b.layer];
        const lo = [3]f64{ @floatFromInt(b.r[0]), @floatFromInt(b.r[1]), z0 };
        const hi = [3]f64{ @floatFromInt(b.r[2]), @floatFromInt(b.r[3]), z0 + rows.thickness[b.layer] };
        if (lo[0] <= p[0] and p[0] <= hi[0] and lo[1] <= p[1] and p[1] <= hi[1] and lo[2] <= p[2] and p[2] <= hi[2]) return true;
    }
    return false;
}

/// FastCap's printed matrix (rows `c<k>%GROUP1` and `i<k>%GROUP1` in the
/// order it met the conductors, columns in the same order, in its unit) →
/// `C = M[real][real] − M[real][image]` in fF, symmetrised.
fn matrixOf(a: Allocator, out: []const u8, nets: u32) ![]f64 {
    const head = "CAPACITANCE MATRIX, ";
    const at = std.mem.lastIndexOf(u8, out, head) orelse return error.TestFastCapOutput;
    var lines = std.mem.splitScalar(u8, out[at + head.len ..], '\n');
    const unit = std.mem.trim(u8, lines.next().?, " \r");
    // µm read as metres scale every length by 1e6, so one printed
    // picofarad is one attofarad.
    const af: f64 = if (std.mem.eql(u8, unit, "femtofarads")) 1e-3 else if (std.mem.eql(u8, unit, "picofarads")) 1 else if (std.mem.eql(u8, unit, "nanofarads")) 1e3 else if (std.mem.eql(u8, unit, "microfarads")) 1e6 else return error.TestFastCapUnit;
    _ = lines.next(); // the column numbers
    const side = 2 * nets;
    const printed = try a.alloc(f64, side * side);
    const order = try a.alloc(usize, side);
    var n: usize = 0;
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const label = f.next() orelse break;
        if (n == side) return error.TestFastCapOutput;
        order[n] = slot(label, nets) orelse return error.TestFastCapOutput;
        _ = f.next(); // the row number
        for (printed[n * side ..][0..side]) |*v| v.* = try std.fmt.parseFloat(f64, f.next() orelse return error.TestFastCapOutput);
        n += 1;
    }
    if (n != side) return error.TestFastCapOutput;
    // By slot: real conductor k is 2k, its image 2k + 1.
    const m = try a.alloc(f64, side * side);
    @memset(m, std.math.nan(f64));
    for (0..side) |r| for (0..side) |col| {
        m[order[r] * side + order[col]] = printed[r * side + col];
    };
    const c = try a.alloc(f64, nets * nets);
    for (0..nets) |i| for (0..nets) |j| {
        const rr = (m[(2 * i) * side + 2 * j] + m[(2 * j) * side + 2 * i]) / 2;
        const ri = (m[(2 * i) * side + 2 * j + 1] + m[(2 * j) * side + 2 * i + 1]) / 2;
        c[i * nets + j] = (rr - ri) * af / 1e3 * fixture.coarse.k[0];
    };
    for (c) |v| if (std.math.isNan(v)) return error.TestFastCapOutput;
    return c;
}

/// `c<k>%GROUP1` → row 2k, `i<k>%GROUP1` → row 2k + 1.
fn slot(label: []const u8, nets: u32) ?usize {
    const end = std.mem.indexOfScalar(u8, label, '%') orelse return null;
    if (end < 2) return null;
    const k = std.fmt.parseInt(u32, label[1..end], 10) catch return null;
    if (k >= nets) return null;
    return switch (label[0]) {
        'c' => 2 * k,
        'i' => 2 * k + 1,
        else => null,
    };
}

/// The closed-form lower bound in fF on entry (0, 1), or (0, 0) for the
/// wire, of class `class` at size `s`; null where the class has none.
fn lowerBound(class: Class, s: f64) ?f64 {
    const r = fixture.coarse;
    const k = r.k[0];
    return switch (class) {
        // A = (s µm)², d = m2 bottom − m1 top.
        .plates => epsilon0_af_per_um * k * s * s / ((r.height[2] - r.height[0] - r.thickness[0]) / 1e3) / 1e3,
        // w = 0.5 µm, L = 2.5 s µm, h = m1 bottom.
        .wire => epsilon0_af_per_um * k * 0.5 * 2.5 * s / (r.height[0] / 1e3) / 1e3,
        // t = m1 thickness, L = 2.5 s µm, gap 0.5 µm.
        .coupled => epsilon0_af_per_um * k * r.thickness[0] / 1e3 * 2.5 * s / 0.5 / 1e3,
        .crossing, .comb => null,
    };
}

test "fastcap: the field solve's Maxwell matrices against FastCap's, class by class" {
    // Oracle: FastCap 2.0 on the same boxes, its grounded-plane matrix by
    // the method of images, Richardson-extrapolated over three panel edges
    // (the module doc), each class held to FastCap's own largest relative
    // uncertainty in it, row by row of tests/xcheck/fastcap.tsv; and the
    // closed-form flux-tube lower bounds, which both must exceed.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rel = "tests/xcheck/fastcap.tsv";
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
        for ([_]i64{ 1, 2, 4 }) |s| {
            const boxes = try boxesOf(a, class, s);
            var nets: u32 = 0;
            for (boxes) |b| nets = @max(nets, b.net + 1);
            const theirs, const uncertainty = try fastcap(a, tmp.dir, boxes, nets);
            var c = try Case.init(boxes, &.{}, 3);
            defer c.deinit();
            const ours = try a.alloc(f64, nets * nets);
            var selected: [max_nets]u32 = undefined;
            for (selected[0..nets], 0..) |*x, i| x.* = @intCast(i);
            _ = try fixture.solveRefinedFf(&c, &fixture.coarse, selected[0..nets], .default, ours);
            if (lowerBound(class, @floatFromInt(s))) |floor| {
                const at: usize = if (nets == 1) 0 else 1;
                for ([_]f64{ @abs(theirs[at]), @abs(ours[at]) }, [_][]const u8{ "FastCap", "ours" }) |v, who| if (!(v > floor))
                    try problems.append(a, try a.print("{t} s{d}: {s}'s {d:.4} fF is under the closed-form lower bound {d:.4} fF", .{ class, s, who, v, floor }));
            }
            for (0..nets) |i| for (i..nets) |j| {
                const want = theirs[i * nets + j];
                if (@abs(want) < negligible * @min(theirs[i * nets + i], theirs[j * nets + j])) continue;
                try bounds.append(a, uncertainty[i * nets + j] / @abs(want));
                const got = ours[i * nets + j];
                try log.print("{t:<9} s{d} C{d}{d}  fastcap {d:>10.4} ± {d:.4}  ours {d:>10.4}  {d:>7.2} %\n", .{ class, s, i, j, want, uncertainty[i * nets + j], got, (got - want) / @abs(want) * 100 });
                try measured.append(a, .{ .key = try a.print("{t} s{d} C{d}{d}", .{ class, s, i, j }), .want = want, .tolerance = 1, .got = .{ .value = got } });
            };
        }
        // The class's bound, now that every entry's uncertainty is known;
        // FastCap prints six significant digits.
        _ = try differential.holdClass(log, measured.items[first..], bounds.items, 1e-5, @tagName(class));
    }
    try values.judgeInto(a, rel, rows, measured.items, &problems);
    if (problems.items.len != 0) std.debug.print("{s}", .{report.written()});
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqualDeep(@as([]const []const u8, &.{}), problems.items);
}
