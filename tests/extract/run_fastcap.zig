//! One FastCap 2.0 run: panels written as its `.qui` input, the tool run,
//! its printed Maxwell matrix read back in fF. Shared by the differentials
//! (fastcap.zig, ../gpurify/fastcap_3d.zig), which choose the panels.
//!
//! Coordinates are written in µm, which FastCap reads as metres, so its
//! picofarads are attofarads here (C scales with length). FastCap solves
//! in vacuum and the matrix is multiplied by εr, exact in one dielectric.
//! With images, each panel is written again mirrored below z = 0 as
//! conductor `i<net>`, and the grounded-plane matrix is read by the method
//! of images (exact for a grounded plane in one dielectric): `C =
//! M[real][real] − M[real][image]`. Flat dielectric layers over the wires
//! are panels too (`Layers`), mirrored with the conductors, which keeps the
//! images exact; FastCap then holds the permittivities itself.
//!
//! Contents:
//! - `pub const Input = struct`, `init`, `quad`, `tri`: the panels
//! - `pub const Layers = struct`, `Face`: flat dielectric faces over the conductors
//! - `pub fn solve(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, k: f64, order: u8) ![]f64`
//! - `pub fn solveLayered(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, k: f64, layers: Layers, order: u8) ![]f64`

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

/// Flat dielectric faces above every conductor, each cut into the panels
/// `xs × ys` (µm, ascending), which must reach far past the conductors.
pub const Layers = struct {
    faces: []const Face,
    xs: []const f64,
    ys: []const f64,

    /// The plane `z`, µm, and the relative permittivity from it upward.
    pub const Face = struct { z: f64, above: f64 };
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

/// `solve` with imaged conductors in dielectric `k` under `layers`, faces
/// ascending: FastCap's list file `<name>.lst` names the conductors, then
/// each face and its image as a dielectric boundary.
pub fn solveLayered(a: Allocator, dir: std.Io.Dir, name: []const u8, input: *Input, k: f64, layers: Layers, order: u8) ![]f64 {
    assert(input.imaged and order >= 1 and order <= 9);
    assert(layers.faces.len != 0 and layers.xs.len > 1 and layers.ys.len > 1);
    try dir.writeFile(io, .{ .sub_path = name, .data = input.text.written() });
    var list: std.Io.Writer.Allocating = .init(a);
    try list.writer.print("C {s} {d} 0 0 0\n", .{ name, k });
    var below = k;
    for (layers.faces, 0..) |face, i| {
        for ([_]f64{ 1, -1 }) |mirror| {
            const file = try std.fmt.allocPrint(a, "{s}.{d}{c}", .{ name, i, @as(u8, if (mirror > 0) 'p' else 'm') });
            var text: std.Io.Writer.Allocating = .init(a);
            try text.writer.writeAll("0 dielectric face\n");
            for (layers.xs[0 .. layers.xs.len - 1], layers.xs[1..]) |x0, x1| for (layers.ys[0 .. layers.ys.len - 1], layers.ys[1..]) |y0, y1| {
                const z = mirror * face.z;
                try text.writer.print("Q d {e} {e} {e} {e} {e} {e} {e} {e} {e} {e} {e} {e}\n", .{ x0, y0, z, x1, y0, z, x1, y1, z, x0, y1, z });
            };
            try dir.writeFile(io, .{ .sub_path = file, .data = text.written() });
            // The last three words are a point on the `above` side.
            try list.writer.print("D {s} {d} {d} 0 0 0 0 0 {e}\n", .{ file, face.above, below, mirror * (face.z + 1) });
        }
        below = face.above;
    }
    const lst = try std.fmt.allocPrint(a, "{s}.lst", .{name});
    try dir.writeFile(io, .{ .sub_path = lst, .data = list.written() });
    var diag: oracle.Diagnostic = .{};
    const out = try oracle.run(a, io, dir, &.{ "fastcap", "-t1e-5", try std.fmt.allocPrint(a, "-o{d}", .{order}), try std.fmt.allocPrint(a, "-l{s}", .{lst}) }, 1800, &diag);
    return matrixOf(a, out, input.nets, true, 1);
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
