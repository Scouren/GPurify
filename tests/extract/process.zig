//! Process effects through the closed-form extraction (report P10, P11,
//! P12): each effect against a hand-worked closed form, and every effect
//! at zero magnitude against the run without it, byte for byte.
//!
//! Contents: helpers `run`, `runOn`, `sumOf`, `bytesOf`, `bars`; then the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const extract = @import("extract");
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const analytical = extract.analytical;
const process = extract.process;
const network = extract.network;
const ParasiticNetwork = network.ParasiticNetwork;
const gpa = testing.allocator;
/// Layer 0: 500 nm thick, 0.1 Ω/□, k 3.9, 25 aF/µm², 40 aF/µm.
const rows = fixture.coarse;
/// `rows` with no fringe stated, so sidewalls couple as plates alone.
const plates: fixture.Rows = blk: {
    var r = rows;
    r.fringe = @splat(0.0);
    break :blk r;
};

const l0: geom.LayerId = @fromBackingInt(0);
const conductors = [_]geom.LayerId{ l0, @fromBackingInt(2) };
/// Mask layers 3 and 4 are global: shapes, never conductors.
const masks = [_]geom.LayerId{ @fromBackingInt(3), @fromBackingInt(4) };
const vias: extract.Vias = .{ .cut = &.{@fromBackingInt(1)}, .connects = &.{.{ l0, @fromBackingInt(2) }} };

// ---- private ----

fn run(c: *const Case, effects: process.Effects, clamps: ?*process.Clamps, out: *ParasiticNetwork, refusal: *analytical.Refusal) analytical.Error!void {
    return runOn(&rows, c, effects, clamps, out, refusal);
}

fn runOn(on: *const fixture.Rows, c: *const Case, effects: process.Effects, clamps: ?*process.Clamps, out: *ParasiticNetwork, refusal: *analytical.Refusal) analytical.Error!void {
    const problem: analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = &conductors, .global = &masks, .vias = vias, .stack = on.stack(), .halo = 10, .grid = fixture.grid, .effects = effects, .clamps = clamps };
    return analytical.extractInto(gpa, problem, out, refusal);
}

/// Every element of `kind` in element order.
fn valuesOf(n: *const ParasiticNetwork, kind: network.Kind, out: []f64) usize {
    var k: usize = 0;
    for (n.kind.items, n.value.items) |e, v| if (e == kind) {
        out[k] = v;
        k += 1;
    };
    return k;
}

/// Fails unless some element of `kind` is `want` to 1e-12.
fn expectHas(n: *const ParasiticNetwork, kind: network.Kind, want: f64) !void {
    for (n.kind.items, n.value.items) |e, v| if (e == kind and @abs(v - want) <= 1e-12 * @abs(want)) return;
    std.debug.print("no {t} of {d} in {any}\n", .{ kind, want, n.value.items });
    return error.TestExpectedEqual;
}

fn bytesOf(n: *const ParasiticNetwork, out: *std.ArrayList(u8)) !void {
    out.clearRetainingCapacity();
    inline for (.{ "node_net", "node_layer", "from", "to", "kind", "value" }) |f| try out.appendSlice(gpa, std.mem.sliceAsBytes(@field(n, f).items));
}

/// Two 2000 × 200 nm bars on layer 0, nets 0 and 1, 100 nm apart in y,
/// each under its own mask (3, then 4), and two 100 × 100 cuts on layer 1
/// joining bar 0 to a plate on layer 2.
fn bars() !Case {
    const boxes = [_]Box{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 2_000, 200 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 300, 2_000, 500 } },
        .{ .layer = 3, .net = extract.none, .r = .{ 0, 0, 2_000, 200 } },
        .{ .layer = 4, .net = extract.none, .r = .{ 0, 300, 2_000, 500 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 100, 50, 200, 150 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 300, 50, 400, 150 } },
        .{ .layer = 2, .net = 0, .r = .{ 0, 0, 600, 200 } },
    };
    return Case.init(&boxes, &.{}, 5);
}

test "every effect at zero magnitude gives the plain run's bytes" {
    // Oracle: metamorphic. A zero bias table, a sheet table equal to the
    // stack's sheet, a density table of the stack's own thickness, equal
    // mask sheets with no shift, a plain profile and a via table of the
    // stack's per-cut value at every area leave the network bit for bit.
    var c = try bars();
    defer c.deinit();
    var plain: ParasiticNetwork = .empty;
    defer plain.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try run(&c, .{}, null, &plain, &refusal);
    const zero = [_]f64{ 0, 0, 0, 0 };
    const same = [_]f64{ 0.1, 0.1, 0.1, 0.1 };
    const layers = [_]process.Layer{.{
        .layer = l0,
        .bias = .{ .widths = &.{ 0.1, 0.4 }, .spacings = &.{ 0.05, 1 }, .values = &zero },
        .density = .{ .window_nm = 1000, .thickness = .{ .xs = &.{ 0, 1 }, .ys = &.{ 500, 500 } } },
        .colour = .{ .masks = masks, .sheet_ohm_sq = .{ 0.1, 0.1 } },
    }};
    const sheet_layers = [_]process.Layer{.{ .layer = l0, .sheet = .{ .widths = &.{ 0.1, 0.4 }, .spacings = &.{ 0.05, 1 }, .values = &same } }};
    const via_rows = [_]process.Via{.{ .layer = @fromBackingInt(1), .area = .{ .xs = &.{ 0.001, 1 }, .ys = &.{ 5, 5 } } }};
    var a: std.ArrayList(u8) = .empty;
    defer a.deinit(gpa);
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(gpa);
    try bytesOf(&plain, &a);
    for ([_]process.Effects{ .{ .layers = &layers }, .{ .layers = &sheet_layers } }) |effects| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try run(&c, effects, null, &n, &refusal);
        try bytesOf(&n, &b);
        try testing.expectEqualSlices(u8, a.items, b.items);
    }
    // Two equal cuts in parallel: R/2 by either formula, to the last bit
    // here (5/2 is exact).
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try run(&c, .{ .vias = &via_rows }, null, &n, &refusal);
    try bytesOf(&n, &b);
    try testing.expectEqualSlices(u8, a.items, b.items);
}

test "etch bias, sheet and density tables give the hand-worked resistance" {
    // Oracle: closed form, hand-worked. Bar 0 is 2 µm by 0.2 µm, its
    // neighbour 0.1 µm away. Bias +40 nm at (0.2, 0.1): R = 0.1 · 2 / 0.24.
    // Sheet table 0.15 at (0.2, 0.1): R = 0.15 · 10. Density: the 1 µm
    // window on bar 0's centre (1000, 100) spans y −400..600 and holds
    // bar 0 (x 500..1500, y 0..200) and bar 1 (y 300..500): 0.4; the
    // table (0 → 600 nm, 0.8 → 200 nm) gives 400 nm, so R = 0.1 · 10 · 500/400.
    var c = try bars();
    defer c.deinit();
    var refusal: analytical.Refusal = .{};
    const grid_w = [_]f64{ 0.1, 0.2 };
    const grid_s = [_]f64{ 0.1, 0.3 };
    const cases = [_]struct { process.Layer, f64 }{
        .{ .{ .layer = l0, .bias = .{ .widths = &grid_w, .spacings = &grid_s, .values = &.{ 0, 0, 40, 10 } } }, 0.1 * 2.0 / 0.24 },
        .{ .{ .layer = l0, .sheet = .{ .widths = &grid_w, .spacings = &grid_s, .values = &.{ 0.1, 0.1, 0.15, 0.12 } } }, 0.15 * 10.0 },
        .{ .{ .layer = l0, .density = .{ .window_nm = 1000, .thickness = .{ .xs = &.{ 0, 0.8 }, .ys = &.{ 600, 200 } } } }, 0.1 * 10.0 * 500.0 / 400.0 },
    };
    for (cases) |case| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        var clamps: process.Clamps = .{};
        defer clamps.layers.deinit(gpa);
        try run(&c, .{ .layers = &.{case[0]} }, &clamps, &n, &refusal);
        try expectHas(&n, .resistance, case[1]);
        try testing.expectEqual(@as(usize, 0), clamps.layers.items.len);
    }
}

test "mask colours give each mask's sheet; a shift moves mask 2 off its gap" {
    // Oracle: closed form, sidewalls as plates. Mask sheets 0.1 and 0.3: bar 0 reads 1 Ω,
    // bar 1 3 Ω. Shifting mask 2 by +50 nm in y widens the 100 nm gap to
    // 150 nm: the lateral coupling scales by 100/150. A −100 nm shift
    // closes it: refused, the layer named.
    var c = try bars();
    defer c.deinit();
    var refusal: analytical.Refusal = .{};
    var plain: ParasiticNetwork = .empty;
    defer plain.deinit(gpa);
    try runOn(&plates, &c, .{}, null, &plain, &refusal);
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    const colour: process.Colour = .{ .masks = masks, .sheet_ohm_sq = .{ 0.1, 0.3 }, .shift_nm = .{ 0, 50 } };
    try runOn(&plates, &c, .{ .layers = &.{.{ .layer = l0, .colour = colour }} }, null, &n, &refusal);
    try expectHas(&n, .resistance, 1.0);
    try expectHas(&n, .resistance, 0.3 * 10.0);
    var cc: [2]f64 = undefined;
    var cc0: [2]f64 = undefined;
    try testing.expectEqual(@as(usize, 1), valuesOf(&n, .coupling_cap, &cc));
    try testing.expectEqual(@as(usize, 1), valuesOf(&plain, .coupling_cap, &cc0));
    try testing.expectApproxEqRel(cc0[0] * 100.0 / 150.0, cc[0], 1e-12);
    var closed = colour;
    closed.shift_nm = .{ 0, -100 };
    var m: ParasiticNetwork = .empty;
    defer m.deinit(gpa);
    try testing.expectError(error.Shorted, runOn(&plates, &c, .{ .layers = &.{.{ .layer = l0, .colour = closed }} }, null, &m, &refusal));
    try testing.expectEqual(l0, refusal.layer);
}

test "an air gap couples through air; a bias that eats the line is refused" {
    // Oracle: closed form, sidewalls as plates. Under an air gap of 150 nm the 100 nm gap is
    // air: the coupling is the plain one over k = 3.9. A −300 nm bias on a
    // 200 nm line leaves no width.
    var c = try bars();
    defer c.deinit();
    var refusal: analytical.Refusal = .{};
    var plain: ParasiticNetwork = .empty;
    defer plain.deinit(gpa);
    try runOn(&plates, &c, .{}, null, &plain, &refusal);
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try runOn(&plates, &c, .{ .layers = &.{.{ .layer = l0, .profile = .{ .air_gap_nm = 150 } }} }, null, &n, &refusal);
    var cc: [2]f64 = undefined;
    var cc0: [2]f64 = undefined;
    _ = valuesOf(&n, .coupling_cap, &cc);
    _ = valuesOf(&plain, .coupling_cap, &cc0);
    try testing.expectApproxEqRel(cc0[0] / 3.9, cc[0], 1e-12);
    var m: ParasiticNetwork = .empty;
    defer m.deinit(gpa);
    const eat: process.Layer = .{ .layer = l0, .bias = .{ .widths = &.{0.2}, .spacings = &.{0.1}, .values = &.{-300} } };
    try testing.expectError(error.NoWidth, runOn(&plates, &c, .{ .layers = &.{eat} }, null, &m, &refusal));
}

test "a via area table sets each cut; a current table without current is refused" {
    // Oracle: hand-worked. Two 0.01 µm² cuts at 4 Ω (area table 0.01 →
    // 4, 0.04 → 1) in parallel: 2 Ω. Read past the grid (one point at
    // 0.04 µm² → 1 Ω): 0.5 Ω and the via layer noted clamped once. A
    // current factor table refuses: PEX has no current through a via.
    var c = try bars();
    defer c.deinit();
    var refusal: analytical.Refusal = .{};
    const cut: geom.LayerId = @fromBackingInt(1);
    const cases = [_]struct { process.Table1, f64, usize }{
        .{ .{ .xs = &.{ 0.01, 0.04 }, .ys = &.{ 4, 1 } }, 2.0, 0 },
        .{ .{ .xs = &.{0.04}, .ys = &.{1} }, 0.5, 1 },
    };
    for (cases) |case| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        var clamps: process.Clamps = .{};
        defer clamps.layers.deinit(gpa);
        try run(&c, .{ .vias = &.{.{ .layer = cut, .area = case[0] }} }, &clamps, &n, &refusal);
        try expectHas(&n, .resistance, case[1]);
        try testing.expectEqual(case[2], clamps.layers.items.len);
    }
    var m: ParasiticNetwork = .empty;
    defer m.deinit(gpa);
    try testing.expectError(error.NoCurrent, run(&c, .{ .vias = &.{.{ .layer = cut, .current = .{ .xs = &.{0}, .ys = &.{1} } }} }, null, &m, &refusal));
    try testing.expectEqual(cut, refusal.layer);
}

test "a layer's cross-section moves the plates of a coupling and not its fringe" {
    // Oracle: metamorphic. With a fringe stated the two bars couple by the
    // plate between their walls and the fringe; an air gap takes the plate,
    // `ε₀·3.9·0.5 µm·2 µm / 0.1 µm`, to 1/3.9 of itself and leaves the rest.
    var c = try bars();
    defer c.deinit();
    var refusal: analytical.Refusal = .{};
    var sums: [2]f64 = @splat(0.0);
    for (&sums, [_]process.Effects{ .{}, .{ .layers = &.{.{ .layer = l0, .profile = .{ .air_gap_nm = 150 } }} } }) |*sum, effects| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try run(&c, effects, null, &n, &refusal);
        for (n.kind.items, n.value.items) |kind, v| if (kind == .coupling_cap) {
            sum.* += v;
        };
    }
    const plate = 8.8541878128 * 3.9 * 0.5 * 2.0 / 0.1 / 1e3;
    try testing.expectApproxEqRel(plate * (1.0 - 1.0 / 3.9), sums[0] - sums[1], 1e-9);
    try testing.expect(sums[0] > 1.1 * plate);
}
