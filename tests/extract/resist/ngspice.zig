//! ngspice on a network `resistance path` extracts (catalog PEX-001, P25):
//! the DC current it drives between two pins of a tee is the Laplace
//! solve's (laplace.zig). Runs under `-Dcomparison-tests=true`, inside
//! `nix develop .#comparison`; without ngspice it fails, never skips.
//!
//! Contents: helper `measure`; then the test.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const analytical = extract.analytical;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const oracle = @import("testgen").oracle;
const fixture = @import("../fixture.zig");
const Case = fixture.Case;
const Laplace = @import("laplace.zig").Laplace;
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

test "ngspice: a tee's extracted resistance network drives the Laplace solve's current" {
    // Oracle: ngspice 45's operating point of the written network, 1 V
    // across the tee's arm-end pins, the stem's pin floating, against the
    // reference Laplace solve of the tee between those end blocks at 0.1
    // Ω/□ (a floating pin at the stem's dead end carries no current).
    // Tolerance: the reference's step from 8 to 16 cells per block plus
    // the path model's 0.005 squares, and ngspice's ten printed digits.
    const blocks = [_][2]u32{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 0 }, .{ 3, 0 }, .{ 4, 0 }, .{ 5, 0 }, .{ 6, 0 }, .{ 7, 0 }, .{ 8, 0 }, .{ 4, 1 }, .{ 4, 2 }, .{ 4, 3 }, .{ 4, 4 } };
    var boxes: [blocks.len]fixture.Box = undefined;
    for (&boxes, blocks) |*b, k| {
        const r = Laplace.box(k, 1_000);
        b.* = .{ .layer = 0, .net = 0, .r = .{ r.xlo, r.ylo, r.xhi, r.yhi } };
    }
    var c = try Case.init(&boxes, &.{}, 3);
    defer c.deinit();
    var r = fixture.coarse;
    r.sheet = .{ 0.1, 5.0, 0.08 };
    const m1: @import("geom").LayerId = @fromBackingInt(0);
    const options: extract.resist.spine.Options = .{ .model = .path, .cell = 1_000, .pins = .{ .at = &.{ .{ 500, 500 }, .{ 8_500, 500 }, .{ 4_500, 4_500 } }, .layer = &.{ m1, m1, m1 } } };
    const problem: analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = &.{m1}, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = r.stack(), .halo = 0, .grid = fixture.grid, .resistance = options };
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try analytical.extractInto(gpa, problem, &n, &refusal);
    // One region, its pins in order: nodes 0, 1 and 2.
    try testing.expectEqual(3, n.nodeCount());

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var deck: std.Io.Writer.Allocating = .init(a);
    const w = &deck.writer;
    try w.writeAll("* GPurify resistance path\n");
    for (n.from.items, n.to.items, n.kind.items, n.value.items, 0..) |from, to, kind, v, i| {
        if (kind != .resistance) continue;
        try w.print("R{d} n{d} n{d} {e}\n", .{ i, @backingInt(from), @backingInt(to), v });
    }
    try w.writeAll("V1 n0 0 DC 1\nV2 n1 0 DC 0\n.control\nset numdgt=10\nop\nlet amps = -i(V1)\nprint amps\n.endc\n.end\n");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "tee.cir", .data = deck.written() });
    var diag: oracle.Diagnostic = .{};
    const stdout = try oracle.run(a, io, tmp.dir, &.{ "ngspice", "-b", "tee.cir" }, 120, &diag);
    const amps = measure(stdout, "amps") orelse return error.TestNgspiceOutput;

    const l: Laplace = .{ .blocks = &blocks, .high = &.{.{ 0, 0 }}, .low = &.{.{ 8, 0 }} };
    const r8 = try l.squares(8);
    const r16 = try l.squares(16);
    try testing.expectApproxEqAbs(0.1 * r16, 1.0 / amps, 0.1 * (@abs(r16 - r8) + 0.005) + 1e-8);
}
