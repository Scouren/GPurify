//! ngspice on the distributed gate (report P13, catalog PEX-011): a finger
//! drawn as a 1000-step RC ladder, fed where its contacts are, reads at low
//! frequency as `device_region.gateSquares` times its sheet resistance in
//! series with its capacitance. Runs under `-Dcomparison-tests=true`,
//! inside `nix develop .#comparison`; without ngspice it fails, never
//! skips.
//!
//! Contents: helpers `measure`, `ladderInto`, `nodeName`; then the test.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const oracle = @import("testgen").oracle;
const gpa = testing.allocator;
const io = testing.io;

/// The ladder's steps along the finger.
const steps = 1000;

/// The finger's whole resistance along its width (Ω) and capacitance (F).
const line_ohm = 300.0;
const line_farad = 1e-12;

// ---- private ----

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

/// The ladder deck: `steps` resistors of `line_ohm/steps`, each node's
/// share of `line_farad` to ground (half at the two ends), every node in
/// `fed` named `in` and driven by a 1 V AC source; it prints the real part
/// of the input impedance at 5.3 MHz, where `ωRC` is 0.01.
fn ladderInto(w: *std.Io.Writer, fed: []const u32) !void {
    try w.writeAll("* GPurify distributed gate\n");
    var near: [16]u8 = undefined;
    var far: [16]u8 = undefined;
    for (0..steps) |k| try w.print("R{d} {s} {s} {e}\n", .{ k, try nodeName(&near, k, fed), try nodeName(&far, k + 1, fed), line_ohm / @as(f64, steps) });
    for (0..steps + 1) |k| {
        const share: f64 = if (k == 0 or k == steps) 0.5 else 1.0;
        try w.print("C{d} {s} 0 {e}\n", .{ k, try nodeName(&near, k, fed), share * line_farad / @as(f64, steps) });
    }
    try w.writeAll("V1 in 0 DC 0 AC 1\n.control\nset numdgt=10\nac lin 1 5.3e6 5.3e6\nlet y = -i(V1)\nlet zr = real(y)/(real(y)*real(y)+imag(y)*imag(y))\nprint zr\n.endc\n.end\n");
}

/// Ladder node `k`'s name: `in` where it is fed, else `n<k>`.
fn nodeName(buf: *[16]u8, k: usize, fed: []const u32) ![]const u8 {
    if (std.mem.findScalar(u32, fed, @intCast(k)) != null) return "in";
    return std.fmt.bufPrint(buf, "n{d}", .{k});
}

// ---- tests ----

test "ngspice: a fed RC ladder's low-frequency resistance is the gate's effective squares" {
    // Oracle: ngspice 45's AC analysis of a 1000-step RC ladder, the real
    // part of its input impedance, against `gateSquares` times the line's
    // sheet resistance per square (`line_ohm`: width and length 1).
    // Contacts at one end (R/3), both ends (R/12), the middle and one end,
    // and two inner points. Tolerance 5e-5 relative: the ladder's own
    // error, which falls as the square of the steps in the shortest
    // stretch (1.8e-5 measured at its 200 steps, 9.5e-5 at 40); the
    // frequency's series term is below 1e-6 (no change from 1.06 to 5.3
    // MHz). Red first: a parallel sum of the stretches' resistances gave
    // 10.0 Ω where ngspice reads 15.62 Ω with the middle and one end fed.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // Width 1, length 1: the line is one square, so `line_ohm` per square.
    const cases = [_][]const u32{ &.{0}, &.{ 0, steps }, &.{ steps / 2, steps }, &.{ 200, 700 } };
    for (cases) |fed| {
        var deck: std.Io.Writer.Allocating = .init(a);
        try ladderInto(&deck.writer, fed);
        try tmp.dir.writeFile(io, .{ .sub_path = "gate.cir", .data = deck.written() });
        var diag: oracle.Diagnostic = .{};
        const stdout = try oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "gate.cir" }, 120, &diag);
        const got = measure(stdout, "zr") orelse return error.TestNgspiceOutput;
        const at = try a.alloc(f64, fed.len);
        for (fed, at) |k, *p| p.* = @as(f64, @floatFromInt(k)) / steps;
        const want = line_ohm * extract.device_region.gateSquares(1.0, 1.0, at);
        try testing.expectApproxEqRel(want, got, 5e-5);
    }
}
