//! ngspice on the substrate network `addInto` writes (reports E30, P31):
//! the AC voltage a current injected at one tap drives at another, and at
//! a well's silicon side, is the noise solve's. Runs under
//! `-Dcomparison-tests=true`, inside `nix develop .#comparison`; without
//! ngspice it fails, never skips.
//!
//! Contents: helper `measure`; then the test.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const extract = @import("extract");
const substrate = extract.substrate;
const noise = substrate.noise;
const network = extract.network;
const oracle = @import("testgen").oracle;
const junction = @import("junction.zig");
const gpa = testing.allocator;
const io = testing.io;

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

// ---- tests ----

test "ngspice: the written substrate network carries the noise solve's voltages" {
    // Oracle: ngspice 45's AC analysis of the network `addInto` writes (its
    // resistors and the well's junction capacitance, the well's net held
    // at AC ground), 1 A into tap A at 1 GHz and at DC, against
    // `noise.responseInto` on the same solve: the voltage at tap B and at
    // the well's silicon side, magnitude and phase. Tolerance: ngspice's
    // ten printed digits, and the resistors `addInto` drops (a coupling
    // that rounds below zero), none here.
    const shapes = [_]junction.Shape{
        .{ .layer = 0, .net = 0, .rect = .{ 0, 0, 2_000, 2_000 } },
        .{ .layer = 0, .net = 1, .rect = .{ 10_000, 0, 12_000, 2_000 } },
        .{ .layer = 1, .net = 2, .rect = .{ 4_000, -2_000, 8_000, 6_000 } },
    };
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    try junction.storeOf(&shapes, &store, &nets);
    const well: substrate.Junction = .{ .layer = @fromBackingInt(1), .depth = 1.5, .area = 1.0, .sidewall = 0.2, .grading = 0.5, .potential = 0.8, .bias = 0.0 };
    const model: substrate.Model = .{ .profile = .{ .layers = &.{ .{ 3.0, 1e5 }, .{ 30.0, 100.0 } }, .backside = .grounded }, .ports = &.{@fromBackingInt(0)}, .junctions = &.{well} };
    const die: geom.Bbox = .{ .xlo = -10_000, .ylo = -10_000, .xhi = 22_000, .yhi = 14_000 };
    var refusal: substrate.Refusal = .{};
    var n: network.ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    for ([_]u32{ 0, 1, 2 }) |net| {
        try n.node_net.append(gpa, net);
        try n.node_layer.append(gpa, @fromBackingInt(0));
    }
    try substrate.addInto(gpa, 8, &n, &store, nets.items, model, die, .{ .dbu_per_um = 1000 }, &refusal);
    // Nodes: tap A, tap B, the well's net, the well's silicon side.
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 2 }, n.node_net.items);
    var solved: substrate.Solved = .empty;
    defer solved.deinit(gpa);
    try substrate.solveInto(gpa, 8, &store, nets.items, model, die, .{ .dbu_per_um = 1000 }, null, false, &solved, &refusal);
    var circuit: noise.Circuit = .empty;
    defer circuit.deinit(gpa);
    try noise.circuitInto(gpa, &solved, &circuit);
    // Circuit nodes: nets 0, 1, 2, then the junction's silicon side.
    try testing.expectEqual(4, circuit.nodeCount());

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]f64{ 0.0, 1e9 }) |hz| {
        var deck: std.Io.Writer.Allocating = .init(a);
        const w = &deck.writer;
        try w.writeAll("* GPurify substrate network\n");
        for (n.from.items, n.to.items, n.kind.items, n.value.items, 0..) |from, to, kind, v, i| {
            var far_name: [16]u8 = undefined;
            const far = if (to == .ground) "0" else try std.fmt.bufPrint(&far_name, "n{d}", .{@backingInt(to) + 1});
            switch (kind) {
                .substrate_resistance => try w.print("R{d} n{d} {s} {e}\n", .{ i, @backingInt(from) + 1, far, v }),
                .junction_cap => try w.print("C{d} n{d} {s} {e}f\n", .{ i, @backingInt(from) + 1, far, v }),
                else => return error.TestUnexpectedElement,
            }
        }
        // Spice nodes are `n<node + 1>`: `n1` tap A, `n2` tap B, `n3` the
        // well's net, `n4` its silicon side; ground is `0`.
        try w.print("I1 0 n1 DC 0 AC 1\nVQ n3 0 DC 0 AC 0\n.control\nset numdgt=10\nac lin 1 {e} {e}\nlet bm = vm(n2)\nlet bp = vp(n2)\nlet sm = vm(n4)\nlet sp = vp(n4)\nprint bm\nprint bp\nprint sm\nprint sp\n.endc\n.end\n", .{ @max(hz, 1.0), @max(hz, 1.0) });
        try tmp.dir.writeFile(io, .{ .sub_path = "noise.cir", .data = deck.written() });
        var diag: oracle.Diagnostic = .{};
        const stdout = try oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "noise.cir" }, 120, &diag);
        var z: std.ArrayList(noise.Complex) = .empty;
        defer z.deinit(gpa);
        var singular: u32 = 0;
        try noise.responseInto(gpa, &solved, &circuit, &.{2}, &.{0}, 2.0 * std.math.pi * hz, &z, &singular);
        for ([_][2][]const u8{ .{ "bm", "bp" }, .{ "sm", "sp" } }, [_]usize{ 1, 3 }) |keys, node| {
            const magnitude = measure(stdout, keys[0]) orelse return error.TestNgspiceOutput;
            const phase = measure(stdout, keys[1]) orelse return error.TestNgspiceOutput;
            const v = z.items[node];
            try testing.expectApproxEqRel(magnitude, v.magnitude(), 1e-7);
            try testing.expectApproxEqAbs(phase, std.math.atan2(v.im, v.re), 1e-7);
        }
    }
}
