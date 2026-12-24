//! One FastCap 2.0 run: panels written as its `.qui` input, the tool run,
//! its printed Maxwell matrix read back in fF. Shared by the differentials
//! (fastcap.zig, ../gpurify/fastcap_3d.zig, fastcap_fringe.zig, fastcap_mim.zig),
//! which choose the panels.
//!
//! Coordinates are written in µm, which FastCap reads as metres, so its
//! picofarads are attofarads here (C scales with length). FastCap solves
//! in vacuum and the matrix is multiplied by εr, exact in one dielectric;
//! with interfaces between dielectrics it solves for them.
//! With images, each panel is written again mirrored below z = 0 as
//! conductor `i<net>`, and the grounded-plane matrix is read by the method
//! of images (exact for a grounded plane in one dielectric): `C =
//! M[real][real] − M[real][image]`.
//!
//! Contents:
//! - `pub const Input = struct`, `init`, `quad`, `tri`, `box`: the panels
//! - `pub const Interface = struct`, `init`, `quad`: a face between two dielectrics
//! - `pub fn solve(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, k: f64, order: u8) ![]f64`
//! - `pub fn solveCoated(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, faces: []Interface, k: f64, order: u8) ![]f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const oracle = @import("testgen").oracle;
const io = std.testing.io;

/// FastCap's input under construction: conductors `0 .. nets`, imaged in
/// the grounded plane z = 0 or not.
pub const Input = struct {
    text: std.Io.Writer.Allocating,
    nets: u32,
    imaged: bool,

    /// An input of `nets` conductors.
    pub fn init(a: Allocator, nets: u32, imaged: bool) !Input {
        assert(nets >= 1 and nets <= max_nets);
        var in: Input = .{ .text = .init(a), .nets = nets, .imaged = imaged };
        try in.text.writer.writeAll("0 GPurify comparison structure\n");
        return in;
    }

    /// A quadrilateral panel of conductor `net`, corners in µm in order
    /// around it.
    pub fn quad(in: *Input, net: u32, corners: [4][3]f64) !void {
        try in.panel('Q', net, &corners);
    }

    /// A triangular panel of conductor `net`, corners in µm.
    pub fn tri(in: *Input, net: u32, corners: [3][3]f64) !void {
        try in.panel('T', net, &corners);
    }

    /// The six faces of the box `lo` to `hi`, nm, of conductor `net`, in
    /// equal panels of at most `h` nm a side.
    pub fn box(in: *Input, net: u32, lo: [3]f64, hi: [3]f64, h: f64) !void {
        assert(h > 0);
        for (0..3) |axis| for ([_]f64{ lo[axis], hi[axis] }) |plane| {
            const u = (axis + 1) % 3;
            const v = (axis + 2) % 3;
            assert(hi[axis] > lo[axis]);
            const nu: usize = @intFromFloat(@ceil((hi[u] - lo[u]) / h - 1e-9));
            const nv: usize = @intFromFloat(@ceil((hi[v] - lo[v]) / h - 1e-9));
            const du = (hi[u] - lo[u]) / @as(f64, @floatFromInt(nu));
            const dv = (hi[v] - lo[v]) / @as(f64, @floatFromInt(nv));
            for (0..nu) |iu| for (0..nv) |iv| {
                var corner: [4][3]f64 = undefined;
                for (&corner, [_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*c, d| {
                    c[axis] = plane / 1e3;
                    c[u] = (lo[u] + @as(f64, @floatFromInt(iu + d[0])) * du) / 1e3;
                    c[v] = (lo[v] + @as(f64, @floatFromInt(iv + d[1])) * dv) / 1e3;
                }
                try in.quad(net, corner);
            };
        };
    }

    fn panel(in: *Input, card: u8, net: u32, corners: []const [3]f64) !void {
        assert(net < in.nets);
        const mirrors = [_]f64{ 1, -1 };
        for (mirrors[0..if (in.imaged) 2 else 1]) |mirror| {
            try in.text.writer.print("{c} {s}{d}", .{ card, if (mirror > 0) "c" else "i", net });
            for (corners) |c| try in.text.writer.print(" {e} {e} {e}", .{ c[0], c[1], mirror * c[2] });
            try in.text.writer.writeByte('\n');
        }
    }
};

/// The face between two dielectrics, `outer` and `inner`: panels in planes
/// that all have `outside` on their outer side. The caller draws a face's
/// mirror image itself, `outside` mirrored with it.
pub const Interface = struct {
    text: std.Io.Writer.Allocating,
    outer: f64,
    inner: f64,
    outside: [3]f64,

    /// A face without panels.
    pub fn init(a: Allocator, outer: f64, inner: f64, outside: [3]f64) !Interface {
        assert(outer >= 1 and inner >= 1);
        var face: Interface = .{ .text = .init(a), .outer = outer, .inner = inner, .outside = outside };
        try face.text.writer.writeAll("0 GPurify dielectric interface\n");
        return face;
    }

    /// A quadrilateral panel, corners in µm in order around it.
    pub fn quad(face: *Interface, corners: [4][3]f64) !void {
        try face.text.writer.writeAll("Q d");
        for (corners) |c| try face.text.writer.print(" {e} {e} {e}", .{ c[0], c[1], c[2] });
        try face.text.writer.writeByte('\n');
    }
};

/// Bound on conductors per structure (FastCap sees twice as many imaged).
const max_nets = 10;

/// FastCap (iteration tolerance 1e-5, multipole `order`) on `input`,
/// written to `name` in `dir`: the Maxwell matrix in fF, row-major over
/// the conductors, in dielectric `k`, symmetrised; with images the
/// grounded-plane matrix.
pub fn solve(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, k: f64, order: u8) ![]f64 {
    assert(order >= 1 and order <= 9);
    try dir.writeFile(io, .{ .sub_path = name, .data = input.text.written() });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(a, io, dir, &.{ "fastcap", "-t1e-5", try std.fmt.allocPrint(a, "-o{d}", .{order}), name }, 1800, &diag);
    return matrixOf(a, out, input.nets, input.imaged, k);
}

/// As `solve`, the conductors all in dielectric `k` and `faces` between
/// other dielectrics round them; an imaged input's faces are drawn with
/// their images. Writes `name`.qui, `name`.lst and `name`<i>.qui.
pub fn solveCoated(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, faces: []Interface, k: f64, order: u8) ![]f64 {
    assert(order >= 1 and order <= 9);
    assert(faces.len != 0);
    var list: std.Io.Writer.Allocating = .init(a);
    try dir.writeFile(io, .{ .sub_path = try a.print("{s}.qui", .{name}), .data = input.text.written() });
    try list.writer.print("C {s}.qui {d} 0 0 0\n", .{ name, k });
    for (faces, 0..) |*f, i| {
        const file = try a.print("{s}{d}.qui", .{ name, i });
        try dir.writeFile(io, .{ .sub_path = file, .data = f.text.written() });
        try list.writer.print("D {s} {d} {d} 0 0 0 {d} {d} {d}\n", .{ file, f.outer, f.inner, f.outside[0], f.outside[1], f.outside[2] });
    }
    try dir.writeFile(io, .{ .sub_path = try a.print("{s}.lst", .{name}), .data = list.written() });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(a, io, dir, &.{ "fastcap", "-t1e-5", try a.print("-o{d}", .{order}), try a.print("-l{s}.lst", .{name}) }, 1800, &diag);
    return matrixOf(a, out, input.nets, input.imaged, 1);
}

// ---- private ----

/// FastCap's printed matrix (rows `c<k>%GROUP1` and `i<k>%GROUP1` in the
/// order it met the conductors, columns in the same order, in its unit) →
/// `C = M[real][real] − M[real][image]` (no image term without images) in
/// fF, times `k`, symmetrised.
fn matrixOf(a: Allocator, out: []const u8, nets: u32, imaged: bool, k: f64) ![]f64 {
    const head = "CAPACITANCE MATRIX, ";
    const at = std.mem.lastIndexOf(u8, out, head) orelse return error.TestFastCapOutput;
    var lines = std.mem.splitScalar(u8, out[at + head.len ..], '\n');
    const unit = std.mem.trim(u8, lines.next().?, " \r");
    // µm read as metres scale every length by 1e6, so one printed
    // picofarad is one attofarad.
    const af: f64 = if (std.mem.eql(u8, unit, "femtofarads")) 1e-3 else if (std.mem.eql(u8, unit, "picofarads")) 1 else if (std.mem.eql(u8, unit, "nanofarads")) 1e3 else if (std.mem.eql(u8, unit, "microfarads")) 1e6 else return error.TestFastCapUnit;
    _ = lines.next(); // the column numbers
    const per: u32 = if (imaged) 2 else 1;
    const side = per * nets;
    const printed = try a.alloc(f64, side * side);
    const order = try a.alloc(usize, side);
    var n: usize = 0;
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const label = f.next() orelse break;
        if (n == side) return error.TestFastCapOutput;
        order[n] = slot(label, nets, imaged) orelse return error.TestFastCapOutput;
        _ = f.next(); // the row number
        for (printed[n * side ..][0..side]) |*v| v.* = try std.fmt.parseFloat(f64, f.next() orelse return error.TestFastCapOutput);
        n += 1;
    }
    if (n != side) return error.TestFastCapOutput;
    // By slot: real conductor k is per·k, its image per·k + 1.
    const m = try a.alloc(f64, side * side);
    @memset(m, std.math.nan(f64));
    for (0..side) |r| for (0..side) |col| {
        m[order[r] * side + order[col]] = printed[r * side + col];
    };
    const c = try a.alloc(f64, nets * nets);
    for (0..nets) |i| for (0..nets) |j| {
        const rr = (m[(per * i) * side + per * j] + m[(per * j) * side + per * i]) / 2;
        const ri = if (imaged) (m[(2 * i) * side + 2 * j + 1] + m[(2 * j) * side + 2 * i + 1]) / 2 else 0.0;
        c[i * nets + j] = (rr - ri) * af / 1e3 * k;
    };
    for (c) |v| if (std.math.isNan(v)) return error.TestFastCapOutput;
    return c;
}

/// `c<k>%GROUP1` → row k (2k imaged), `i<k>%GROUP1` → row 2k + 1.
fn slot(label: []const u8, nets: u32, imaged: bool) ?usize {
    const end = std.mem.indexOfScalar(u8, label, '%') orelse return null;
    if (end < 2) return null;
    const k = std.fmt.parseInt(u32, label[1..end], 10) catch return null;
    if (k >= nets) return null;
    return switch (label[0]) {
        'c' => if (imaged) 2 * k else k,
        'i' => if (imaged) 2 * k + 1 else null,
        else => null,
    };
}
