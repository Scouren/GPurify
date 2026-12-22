//! Substrate noise on a solve's ports (reports E30, P31): the circuit's
//! response against a hand-worked two-port, reciprocity, and the face map
//! against a merged-port solve.
//!
//! Contents: helpers `solvedOf`, `respond`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const substrate = extract.substrate;
const noise = substrate.noise;
const Complex = noise.Complex;
const gpa = testing.allocator;

// ---- private ----

/// A solve of `nets.len` ports with admittance `y` (row-major), the last
/// `ff.len` of them junctions of those capacitances (fF).
fn solvedOf(nets: []const u32, y: []const f64, ff: []const f64, out: *substrate.Solved) !void {
    try out.net.appendSlice(gpa, nets);
    out.contacts = @intCast(nets.len - ff.len);
    try out.junction_ff.appendSlice(gpa, ff);
    for (ff) |_| try out.junction_row.append(gpa, 0);
    out.admittance.ports = @intCast(nets.len);
    try out.admittance.y.appendSlice(gpa, y);
}

/// `solved`'s response to 1 A at each of `drive` with `quiet` at 0 V.
fn respond(solved: *const substrate.Solved, quiet: []const u32, drive: []const u32, omega: f64, circuit: *noise.Circuit, out: *std.ArrayList(Complex)) !void {
    try noise.circuitInto(gpa, solved, circuit);
    var singular: u32 = 0;
    try noise.responseInto(gpa, solved, circuit, quiet, drive, omega, out, &singular);
}

/// Root.zig's three ports over its epi at level 1, by `admittanceInto`.
fn threePortSolve(out: *substrate.Admittance) !void {
    const profile: substrate.Profile = .{ .layers = &.{ .{ 3.0, 1e5 }, .{ 30.0, 100.0 } }, .backside = .grounded };
    const rects = [_][4]f64{ .{ 0.0, 0.0, 2.0, 1.0 }, .{ 5.0, 0.0, 6.0, 3.0 }, .{ -6.0, 4.0, -5.0, 5.0 } };
    var s: substrate.Solved = .empty;
    defer s.deinit(gpa);
    try faceSolve(profile, &rects, &.{ 0, 1, 2 }, &s);
    out.ports = s.admittance.ports;
    try out.y.appendSlice(gpa, s.admittance.y.items);
}

/// `rects` as contacts, rectangle `k` on port `port[k]`, over the die of
/// root.zig at level 1, keeping the face.
fn faceSolve(profile: substrate.Profile, rects: []const [4]f64, port: []const u32, out: *substrate.Solved) !void {
    var xs: [8]f64 = undefined;
    var ys: [8]f64 = undefined;
    for (rects, 0..) |r, k| {
        xs[2 * k] = r[0];
        xs[2 * k + 1] = r[2];
        ys[2 * k] = r[1];
        ys[2 * k + 1] = r[3];
    }
    var refusal: substrate.Refusal = .{};
    try substrate.linesInto(gpa, profile, .{ -10.0, -4.0, 12.0, 9.0 }, xs[0 .. 2 * rects.len], ys[0 .. 2 * rects.len], &.{}, 1, &out.lines, &refusal);
    const ny = out.lines.y.items.len;
    const held = try gpa.alloc(u32, out.lines.x.items.len * ny);
    defer gpa.free(held);
    @memset(held, substrate.no_port);
    for (out.lines.x.items, 0..) |x, i| for (out.lines.y.items, 0..) |y, j| {
        for (rects, port) |r, p| if (r[0] <= x and x <= r[2] and r[1] <= y and y <= r[3]) {
            held[i * ny + j] = p;
        };
    };
    const ports = std.mem.max(u32, port) + 1;
    for (0..ports) |p| try out.net.append(gpa, @intCast(p));
    out.contacts = ports;
    try substrate.admittanceInto(gpa, 8, profile, &out.lines, .{ .held = held }, ports, &out.admittance, &out.face);
}

test "two contacts over a grounded backside are their resistors' divider" {
    // Oracle: hand-worked two-port: 1 mS and 2 mS to the backside and 0.5
    // mS between give `Y = [[1.5, −0.5], [−0.5, 2.5]] mS`, `det = 3.5e-6`;
    // 1 A into the first reads `2.5e-3 / 3.5e-6 = 714.2857 Ω` on it and
    // `0.5e-3 / 3.5e-6 = 142.857 Ω` on the second, any frequency (no
    // junction). With the second quiet, the first reads `1 / 1.5 mS`.
    var s: substrate.Solved = .empty;
    defer s.deinit(gpa);
    try solvedOf(&.{ 7, 9 }, &.{ 1.5e-3, -0.5e-3, -0.5e-3, 2.5e-3 }, &.{}, &s);
    var c: noise.Circuit = .empty;
    defer c.deinit(gpa);
    var v: std.ArrayList(Complex) = .empty;
    defer v.deinit(gpa);
    for ([_]f64{ 0.0, 1e9 }) |omega| {
        try respond(&s, &.{}, &.{0}, omega, &c, &v);
        try testing.expectApproxEqRel(2.5e-3 / 3.5e-6, v.items[0].re, 1e-12);
        try testing.expectApproxEqRel(0.5e-3 / 3.5e-6, v.items[1].re, 1e-12);
        try testing.expectEqual(0.0, v.items[0].im);
    }
    try respond(&s, &.{1}, &.{0}, 0.0, &c, &v);
    try testing.expectApproxEqRel(1.0 / 1.5e-3, v.items[0].re, 1e-12);
    try testing.expectEqual(0.0, v.items[1].re);
}

test "a junction couples through its capacitance at frequency" {
    // Oracle: hand-worked: an aggressor contact and a well's silicon side
    // with `Y = [[2, −1], [−1, 2]] mS`, the well's net quiet, its junction
    // 1 pF: at ω = 1e9 rad/s the silicon node's row gains `jωC = 1j mS`,
    // so 1 A at the aggressor reads `V_s = 1 / det · 1 mS` with `det =
    // 2(2 + 1j) − 1 = 3 + 2j` (mS²), `V_s = 1000 / (3 + 2j) Ω =
    // (230.769 − 153.846j) Ω`; at DC the well's net, not quiet, has no path
    // and is refused.
    var s: substrate.Solved = .empty;
    defer s.deinit(gpa);
    try solvedOf(&.{ 3, 5 }, &.{ 2e-3, -1e-3, -1e-3, 2e-3 }, &.{1000.0}, &s);
    var c: noise.Circuit = .empty;
    defer c.deinit(gpa);
    var v: std.ArrayList(Complex) = .empty;
    defer v.deinit(gpa);
    try respond(&s, &.{1}, &.{0}, 1e9, &c, &v);
    // Nodes: net 3, net 5, the junction's silicon side.
    try testing.expectEqual(3, c.nodeCount());
    const expected = Complex.init(1000.0, 0.0).div(.init(3.0, 2.0));
    try testing.expectApproxEqRel(expected.re, v.items[2].re, 1e-12);
    try testing.expectApproxEqRel(expected.im, v.items[2].im, 1e-12);
    var singular: u32 = 0;
    try testing.expectError(error.Singular, noise.responseInto(gpa, &s, &c, &.{}, &.{0}, 0.0, &v, &singular));
    try testing.expectEqual(1, singular);
}

test "the transfer impedance is reciprocal" {
    // Oracle: reciprocity (a passive network of resistors and capacitors
    // has a symmetric impedance matrix): over a real three-port solve with
    // its third port a junction, `Z_ij = Z_ji` at every frequency.
    var y: substrate.Admittance = .empty;
    defer y.deinit(gpa);
    try threePortSolve(&y);
    var s: substrate.Solved = .empty;
    defer s.deinit(gpa);
    try solvedOf(&.{ 10, 20, 30 }, y.y.items, &.{250.0}, &s);
    var c: noise.Circuit = .empty;
    defer c.deinit(gpa);
    var v: std.ArrayList(Complex) = .empty;
    defer v.deinit(gpa);
    for ([_]f64{ 1e6, 1e9, 1e11 }) |omega| {
        try respond(&s, &.{}, &.{ 0, 1, 2, 3 }, omega, &c, &v);
        const n = c.nodeCount();
        for (0..n) |i| for (0..n) |j| {
            const a = v.items[i * n + j];
            const b = v.items[j * n + i];
            try testing.expect(a.sub(b).magnitude() <= 1e-9 * v.items[0].magnitude());
        };
    }
}

test "the face map superposes the ports' solutions" {
    // Oracle: superposition, against an independent solve: the face with
    // two contacts at 1 V each (`Σ V_p φ_p`) is the face of one solve with
    // the two drawn as a single port at 1 V, to the conjugate gradients'
    // tolerance.
    const profile: substrate.Profile = .{ .layers = &.{ .{ 3.0, 1e5 }, .{ 30.0, 100.0 } }, .backside = .grounded };
    const rects = [_][4]f64{ .{ 0.0, 0.0, 2.0, 1.0 }, .{ 5.0, 0.0, 6.0, 3.0 } };
    var two: substrate.Solved = .empty;
    defer two.deinit(gpa);
    var one: substrate.Solved = .empty;
    defer one.deinit(gpa);
    try faceSolve(profile, &rects, &.{ 0, 1 }, &two);
    try faceSolve(profile, &rects, &.{ 0, 0 }, &one);
    var c: noise.Circuit = .empty;
    defer c.deinit(gpa);
    try noise.circuitInto(gpa, &two, &c);
    const n = two.lines.x.items.len * two.lines.y.items.len;
    const face = try gpa.alloc(Complex, n);
    defer gpa.free(face);
    noise.faceInto(&two, &c, &.{ .init(1.0, 0.0), .init(1.0, 0.0) }, face);
    for (face, one.face.items) |f, g| {
        try testing.expect(@abs(f.re - g) < 1e-9);
        try testing.expectEqual(0.0, f.im);
    }
}
