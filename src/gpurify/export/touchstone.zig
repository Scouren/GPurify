//! Touchstone version 1 (`.sNp`): an N-port's scattering parameters over
//! frequency. In: `Z(f)`, `ports × ports` per frequency (row-major, as
//! `extract.henry.PortMatrix.z` holds it), the frequencies, a reference
//! impedance and a name per port. Out: the file text, or a refusal.
//!
//! The model is checked before a byte is written: reciprocity, then
//! passivity (`henry.sparams.checkInto`); a refusal names the worst
//! frequency and, for passivity, the smallest eigenvalue of `Re Z`.
//!
//! Layout (Touchstone File Format Specification 1.1, EIA/IBIS 2002): the
//! option line `# Hz S RI R <Z0>`, then one record per frequency, the
//! frequency first and each `S_ij` as its real and imaginary parts. One
//! and two ports put a record on one line, two ports in the order `S11
//! S21 S12 S22`; three and more ports write the matrix row by row, each
//! row on its own line and wrapped after four pairs. Numbers are Zig's
//! shortest round-trip form, so a reader recovers every bit.
//!
//! Contents:
//! - `pub const Error = sparams.Error || std.Io.Writer.Error`
//! - `pub const Model = struct { frequencies_hz, z, ports, z0_ohm, names }`
//! - `pub fn write(gpa: Allocator, w: *std.Io.Writer, model: Model, worst: *sparams.Worst) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const henry = @import("extract").henry;
const sparams = henry.sparams;
const Complex = henry.Complex;

/// `sparams.Error` (the model's refusal: not reciprocal, not passive,
/// `Z + Z₀I` singular), or the writer's failure.
pub const Error = sparams.Error || Writer.Error;

/// What `write` prints: `z` holds `frequencies_hz.len` blocks of `ports ×
/// ports`; `names` one per port, written as comments.
pub const Model = struct {
    frequencies_hz: []const f64,
    z: []const Complex,
    ports: usize,
    z0_ohm: f64 = 50.0,
    names: []const []const u8,
};

/// Checks `model` and writes it as Touchstone v1 S-parameters to `w`. A
/// model that is not reciprocal or not passive is refused before any
/// output, with `worst` naming the frequency index and value; on success
/// `worst` holds the smallest eigenvalue of `Re Z` seen. Asserts the
/// shapes agree, the frequencies ascend, and `z0_ohm` is positive.
pub fn write(gpa: Allocator, w: *Writer, model: Model, worst: *sparams.Worst) Error!void {
    const n = model.ports;
    assert(n >= 1 and model.names.len == n);
    assert(model.z.len == model.frequencies_hz.len * n * n);
    assert(model.z0_ohm > 0.0);
    for (model.frequencies_hz[0..model.frequencies_hz.len -| 1], model.frequencies_hz[@min(1, model.frequencies_hz.len)..]) |f0, f1| assert(f0 < f1);
    try sparams.checkInto(gpa, model.z, n, worst);
    const s = try gpa.alloc(Complex, model.z.len);
    defer gpa.free(s);
    try sparams.scatteringInto(gpa, model.z, n, model.z0_ohm, s);

    try w.print("! {d}-port S-parameters from the quasi-static inductance solve\n", .{n});
    try w.print("! reference impedance {e} ohm at every port\n", .{model.z0_ohm});
    for (model.names, 1..) |name, k| try w.print("! port {d}: {s}\n", .{ k, name });
    try w.print("# Hz S RI R {e}\n", .{model.z0_ohm});
    for (model.frequencies_hz, 0..) |f, k| try record(w, f, s[k * n * n ..][0 .. n * n], n);
    assert(s.len == model.z.len);
}

// ---- private ----

/// One frequency's record: `f`, then `block` (`n × n`, row-major) as real
/// and imaginary pairs, two ports in the order `S11 S21 S12 S22`.
fn record(w: *Writer, f: f64, block: []const Complex, n: usize) Writer.Error!void {
    assert(block.len == n * n);
    assert(f >= 0.0);
    try w.print("{e}", .{f});
    if (n == 2) {
        for ([_]usize{ 0, 2, 1, 3 }) |at| try pair(w, block[at]);
        try w.writeByte('\n');
        return;
    }
    for (0..n) |i| {
        for (0..n) |j| {
            if (j > 0 and j % 4 == 0) try w.writeByte('\n');
            try pair(w, block[i * n + j]);
        }
        try w.writeByte('\n');
    }
}

fn pair(w: *Writer, c: Complex) Writer.Error!void {
    try w.print(" {e} {e}", .{ c.re, c.im });
}

// ---- tests ----

/// An independent reader: the option line's reference impedance and every
/// record as `(f, S row-major)`, records split by counting numbers.
const Read = struct { z0: f64, freqs: [8]f64, s: [8 * 25]Complex, records: usize };

fn readTouchstone(text: []const u8, ports: usize) !Read {
    var out: Read = .{ .z0 = 0, .freqs = undefined, .s = undefined, .records = 0 };
    var numbers: [8 * 51]f64 = undefined;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '!') continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (line[0] == '#') {
            var last: []const u8 = "";
            while (words.next()) |word| last = word;
            out.z0 = try std.fmt.parseFloat(f64, last);
            continue;
        }
        while (words.next()) |word| {
            numbers[count] = try std.fmt.parseFloat(f64, word);
            count += 1;
        }
    }
    const per = 1 + 2 * ports * ports;
    try std.testing.expectEqual(0, count % per);
    out.records = count / per;
    for (0..out.records) |k| {
        const rec = numbers[k * per ..][0..per];
        out.freqs[k] = rec[0];
        for (0..ports * ports) |e| {
            // Two ports store S11 S21 S12 S22: column-major.
            const at = if (ports == 2) (e % 2) * 2 + e / 2 else e;
            out.s[k * ports * ports + at] = .{ .re = rec[1 + 2 * e], .im = rec[2 + 2 * e] };
        }
    }
    return out;
}

test "a two-port round trips through an independent reader" {
    // Oracle: round trip and closed form. The reader parses the text with
    // no help from the writer; the two-port conversion back to Z is the
    // closed form `Z11 = Z0((1+S11)(1−S22) + S12S21)/Δ`, `Z12 = 2Z0·S12/Δ`,
    // `Δ = (1−S11)(1−S22) − S12S21`, never the writer's elimination. Z comes
    // back to 1e-12 of its largest entry at both frequencies.
    const gpa = std.testing.allocator;
    const z = [_]Complex{
        .{ .re = 1.5, .im = 6.0 },  .{ .re = 0.3, .im = 2.0 },  .{ .re = 0.3, .im = 2.0 },  .{ .re = 2.5, .im = 7.0 },
        .{ .re = 3.0, .im = 60.0 }, .{ .re = 0.9, .im = 21.0 }, .{ .re = 0.9, .im = 21.0 }, .{ .re = 4.0, .im = 70.0 },
    };
    var buf: [4096]u8 = undefined;
    var w: Writer = .fixed(&buf);
    var worst: sparams.Worst = .{};
    try write(gpa, &w, .{ .frequencies_hz = &.{ 1e8, 1e9 }, .z = &z, .ports = 2, .z0_ohm = 50.0, .names = &.{ "a", "b" } }, &worst);
    const text = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "# Hz S RI R 5e1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "! port 2: b\n") != null);
    const got = try readTouchstone(text, 2);
    try std.testing.expectEqual(2, got.records);
    try std.testing.expectEqual(50.0, got.z0);
    for (0..2) |k| {
        try std.testing.expectEqual(([_]f64{ 1e8, 1e9 })[k], got.freqs[k]);
        const s = got.s[k * 4 ..][0..4];
        const one: Complex = .{ .re = 1, .im = 0 };
        const z0: Complex = .{ .re = got.z0, .im = 0 };
        const delta = one.sub(s[0]).mul(one.sub(s[3])).sub(s[1].mul(s[2]));
        const back = [4]Complex{
            z0.mul(one.add(s[0]).mul(one.sub(s[3])).add(s[1].mul(s[2]))).div(delta),
            z0.mul(.{ .re = 2.0 * s[1].re, .im = 2.0 * s[1].im }).div(delta),
            z0.mul(.{ .re = 2.0 * s[2].re, .im = 2.0 * s[2].im }).div(delta),
            z0.mul(one.sub(s[0]).mul(one.add(s[3])).add(s[1].mul(s[2]))).div(delta),
        };
        for (back, z[k * 4 ..][0..4]) |b, want| try std.testing.expect(b.sub(want).norm() <= 1e-12 * 70.0);
    }
}

test "three and five ports write rows, wrapped after four pairs" {
    // Oracle: closed form and spec example. Uncoupled ports of impedance
    // `z_k` scatter as `S_kk = (z_k − Z0)/(z_k + Z0)` with every other entry
    // zero; the reader finds each `S_kk` on the diagonal (row-major), and
    // five ports take two lines per row (four pairs, then one).
    const gpa = std.testing.allocator;
    inline for (.{ 3, 5 }) |n| {
        var z: [n * n]Complex = @splat(Complex.zero);
        for (0..n) |k| z[k * n + k] = .{ .re = 25.0 * @as(f64, @floatFromInt(k + 1)), .im = 10.0 };
        var buf: [4096]u8 = undefined;
        var w: Writer = .fixed(&buf);
        var worst: sparams.Worst = .{};
        const names: [n][]const u8 = @splat("p");
        try write(gpa, &w, .{ .frequencies_hz = &.{1e9}, .z = &z, .ports = n, .names = &names }, &worst);
        const got = try readTouchstone(w.buffered(), n);
        try std.testing.expectEqual(1, got.records);
        for (0..n) |i| for (0..n) |j| {
            const s = got.s[i * n + j];
            if (i != j) {
                try std.testing.expect(s.norm() < 1e-15);
                continue;
            }
            const zk = z[i * n + i];
            const want = zk.sub(.{ .re = 50, .im = 0 }).div(zk.add(.{ .re = 50, .im = 0 }));
            try std.testing.expect(s.sub(want).norm() < 1e-15);
        };
        var data_lines: usize = 0;
        var lines = std.mem.splitScalar(u8, w.buffered(), '\n');
        while (lines.next()) |line| {
            if (line.len > 0 and line[0] != '!' and line[0] != '#') data_lines += 1;
        }
        try std.testing.expectEqual(if (n == 3) 3 else 10, data_lines);
    }
}

test "a model that is not passive or not reciprocal writes nothing" {
    // Oracle: closed form. `Re Z = [[1, 2], [2, 1]]` has eigenvalues −1 and
    // 3: not passive, refused at its frequency with −1; a `Z12 ≠ Z21` is not
    // reciprocal. Neither writes a byte.
    const gpa = std.testing.allocator;
    const passive = [_]Complex{ .{ .re = 1, .im = 1 }, .{ .re = 0.5, .im = 0 }, .{ .re = 0.5, .im = 0 }, .{ .re = 1, .im = 1 } };
    const active = [_]Complex{ .{ .re = 1, .im = 1 }, .{ .re = 2, .im = 0 }, .{ .re = 2, .im = 0 }, .{ .re = 1, .im = 1 } };
    var both: [8]Complex = undefined;
    @memcpy(both[0..4], &passive);
    @memcpy(both[4..8], &active);
    var buf: [4096]u8 = undefined;
    var w: Writer = .fixed(&buf);
    var worst: sparams.Worst = .{};
    try std.testing.expectError(error.NotPassive, write(gpa, &w, .{ .frequencies_hz = &.{ 1e6, 1e7 }, .z = &both, .ports = 2, .names = &.{ "a", "b" } }, &worst));
    try std.testing.expectEqual(1, worst.frequency);
    try std.testing.expect(@abs(worst.value + 1.0) < 1e-12);
    var skew = passive;
    skew[1].re = 0.75;
    try std.testing.expectError(error.NotReciprocal, write(gpa, &w, .{ .frequencies_hz = &.{1e6}, .z = &skew, .ports = 2, .names = &.{ "a", "b" } }, &worst));
    try std.testing.expectEqual(0, w.buffered().len);
}

test "a two-port record puts S21 before S12" {
    // Oracle: spec example (Touchstone 1.1, two-port data line: `S11 S21
    // S12 S22`), on a non-reciprocal block the writer's own check would
    // refuse: row-major `S11 = 1, S12 = 2, S21 = 3, S22 = 4` (imaginary
    // parts tenths) prints 1, 3, 2, 4.
    const block = [_]Complex{ .{ .re = 1, .im = 0.1 }, .{ .re = 2, .im = 0.2 }, .{ .re = 3, .im = 0.3 }, .{ .re = 4, .im = 0.4 } };
    var buf: [256]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try record(&w, 1e9, &block, 2);
    try std.testing.expectEqualStrings("1e9 1e0 1e-1 3e0 3e-1 2e0 2e-1 4e0 4e-1\n", w.buffered());
}
