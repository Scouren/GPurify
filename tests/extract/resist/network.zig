//! A design's network with each region's resistance solved between its
//! terminals (`resistance path` and `resistance mesh`; catalog PEX-001,
//! PEX-016; report P25, P26), and point-to-point resistance through it.
//! Held to the bar law written out by hand, to the Laplace solve of
//! laplace.zig, to the network laws, and to the deck switch's definition.
//! New in the Zig port: the Rust original has no such model.
//!
//! Layers as fixture.zig numbers them: `m1` 0, `v1` 1 (cuts), `m2` 2.
//!
//! Contents: helpers `rows`, `extractWith`, `resistors`, `groundSum`,
//! `pointsOf`; then the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const extract = @import("extract");
const analytical = extract.analytical;
const Options = extract.resist.spine.Options;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const fixture = @import("../fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const Rows = fixture.Rows;
const Laplace = @import("laplace.zig").Laplace;
const gpa = testing.allocator;

const m1: LayerId = @fromBackingInt(0);
const conductors = [_]LayerId{ @fromBackingInt(0), @fromBackingInt(2) };
const vias: extract.Vias = .{ .cut = &.{@fromBackingInt(1)}, .connects = &.{.{ @fromBackingInt(0), @fromBackingInt(2) }} };

// ---- private ----

/// `m1` 0.1 Ω/□, `v1` 5 Ω a cut, `m2` 0.08 Ω/□; `coarse`'s capacitances.
fn rows() Rows {
    var r = fixture.coarse;
    r.sheet = .{ 0.1, 5.0, 0.08 };
    return r;
}

fn problemOf(c: *const Case, r: *const Rows, options: Options) analytical.Problem {
    return .{ .store = &c.store, .nets = &c.nets, .conductors = &conductors, .global = &.{}, .vias = vias, .stack = r.stack(), .halo = 0, .grid = fixture.grid, .resistance = options };
}

fn extractWith(c: *const Case, options: Options, out: *ParasiticNetwork, refusal: *analytical.Refusal) analytical.Error!void {
    const r = rows();
    try analytical.extractInto(gpa, problemOf(c, &r, options), out, refusal);
}

/// Every resistor's value, ascending, into `out`.
fn resistors(n: *const ParasiticNetwork, out: *std.ArrayList(f64)) !void {
    out.clearRetainingCapacity();
    for (n.kind.items, n.value.items) |k, v| if (k == .resistance) try out.append(gpa, v);
    std.mem.sortUnstable(f64, out.items, {}, std.sort.asc(f64));
}

fn groundSum(n: *const ParasiticNetwork) f64 {
    var total: f64 = 0.0;
    for (n.kind.items, n.value.items) |k, v| if (k == .ground_cap) {
        total += v;
    };
    return total;
}

/// Point-to-point resistances of net 0, `points.len²`; the point on no
/// shape, if one is.
fn pointsOf(c: *const Case, options: Options, points: []const [2]Dbu, out: []f64) !?u32 {
    const r = rows();
    var refusal: analytical.Refusal = .{};
    return extract.resist.points.resistanceInto(gpa, problemOf(c, &r, options), 0, points, out, &refusal);
}

// ---- tests ----

test "resist: a net's nodes sit at its via landings, each piece a bar" {
    // Oracle: closed form, the bar law `Rs L / W` written out here. `m1`
    // 10 µm from a pin to a via, `m2` 21 µm between two vias, `m1` 11 µm
    // from a via to a pin, all 1 µm wide; the pins' contacts (cell 1 µm)
    // and the cuts span the width, so each piece is a bar between its
    // terminals, under `path` and `mesh` (pitch 1 µm) alike: 8 squares
    // of `m1` (0.8 Ω), 19 of `m2` (1.52 Ω), 9 of `m1` (0.9 Ω), and two
    // 5 Ω cuts. The area-perimeter rectangle reads
    // each piece's whole length instead. Ground C is the closed form's
    // either way, split over the nodes: the same total (to 1e-12).
    var c = try Case.init(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 1_000 } },
        .{ .layer = 2, .net = 0, .r = .{ 9_000, 0, 30_000, 1_000 } },
        .{ .layer = 0, .net = 0, .r = .{ 29_000, 0, 40_000, 1_000 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 9_000, 0, 10_000, 1_000 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 29_000, 0, 30_000, 1_000 } },
    }, &.{}, 3);
    defer c.deinit();
    var values: std.ArrayList(f64) = .empty;
    defer values.deinit(gpa);
    var region: ParasiticNetwork = .empty;
    defer region.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try extractWith(&c, .{}, &region, &refusal);
    const pins: Options = .{ .model = .path, .cell = 1_000, .pins = .{ .at = &.{ .{ 500, 500 }, .{ 39_500, 500 } }, .layer = &.{ m1, m1 } } };
    for ([_]extract.resist.spine.Model{ .path, .mesh }) |model| {
        var options = pins;
        options.model = model;
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try extractWith(&c, options, &n, &refusal);
        try resistors(&n, &values);
        try testing.expectEqual(5, values.items.len);
        for (values.items, [_]f64{ 0.8, 0.9, 1.52, 5.0, 5.0 }) |got, want| try testing.expectApproxEqRel(want, got, 1e-9);
        // Three regions, each an anchor and one more terminal.
        try testing.expectEqual(6, n.nodeCount());
        try testing.expectApproxEqRel(groundSum(&region), groundSum(&n), 1e-12);
    }
}

test "resist: a region with one terminal carries no resistor" {
    // Oracle: definition. With one terminal no current crosses the region,
    // so it is one node and no resistor; its ground C stays.
    var c = try Case.init(&.{.{ .layer = 0, .net = 0, .r = .{ 0, 0, 5_000, 1_000 } }}, &.{}, 3);
    defer c.deinit();
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try extractWith(&c, .{ .model = .path, .cell = 100, .pins = .{ .at = &.{.{ 500, 500 }}, .layer = &.{m1} } }, &n, &refusal);
    try testing.expectEqual(1, n.nodeCount());
    for (n.kind.items) |k| try testing.expect(k == .ground_cap);
    try testing.expect(groundSum(&n) > 0.0);
}

test "resist: a plate ratio or a named net meshes a region as mesh does" {
    // Oracle: the switch's definition. A 10 µm square plate (width over
    // length 1) under `path` with `plate 0.5`, or with its net named, is
    // the network `mesh` gives, value for value; plain `path` is not.
    var c = try Case.init(&.{.{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 10_000 } }}, &.{}, 3);
    defer c.deinit();
    const base: Options = .{ .model = .mesh, .cell = 500, .pins = .{ .at = &.{ .{ 250, 250 }, .{ 9_750, 9_750 } }, .layer = &.{ m1, m1 } } };
    var mesh: ParasiticNetwork = .empty;
    defer mesh.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try extractWith(&c, base, &mesh, &refusal);
    var path = base;
    path.model = .path;
    var by_ratio = path;
    by_ratio.plate_ratio = 0.5;
    var by_net = path;
    by_net.mesh_net = &.{true};
    for ([_]Options{ by_ratio, by_net }) |options| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try extractWith(&c, options, &n, &refusal);
        try testing.expectEqualSlices(f64, mesh.value.items, n.value.items);
    }
    var plain: ParasiticNetwork = .empty;
    defer plain.deinit(gpa);
    try extractWith(&c, path, &plain, &refusal);
    try testing.expect(!std.mem.eql(f64, mesh.value.items, plain.value.items));
}

test "resist: a region past its caps is refused, naming its layer" {
    // Oracle: definition (fail closed). 1025 pins on one plate pass
    // `max_terminals`; 300 pins 30 nm apart on the diagonal, each a 10 nm
    // contact meshed at 10 nm, need more than `grid.max_cells` cells.
    var c = try Case.init(&.{.{ .layer = 2, .net = 0, .r = .{ 0, 0, 40_000, 40_000 } }}, &.{}, 3);
    defer c.deinit();
    const at = try gpa.alloc([2]Dbu, 1025);
    defer gpa.free(at);
    const layer = try gpa.alloc(LayerId, at.len);
    defer gpa.free(layer);
    for (at, layer, 0..) |*p, *l, i| {
        const x: Dbu = @intCast(15 + 30 * i);
        p.* = .{ x, x };
        l.* = @fromBackingInt(2);
    }
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    var refusal: analytical.Refusal = .{};
    try testing.expectError(error.TooManyTerminals, extractWith(&c, .{ .model = .path, .cell = 10, .pins = .{ .at = at, .layer = layer } }, &n, &refusal));
    try testing.expectEqual(2, @backingInt(refusal.layer));
    refusal = .{};
    try testing.expectError(error.MeshTooLarge, extractWith(&c, .{ .model = .mesh, .cell = 10, .pins = .{ .at = at[0..300], .layer = layer[0..300] } }, &n, &refusal));
    try testing.expectEqual(2, @backingInt(refusal.layer));
}

test "resist: point to point through a plate matches the Laplace reference" {
    // Oracle: the reference Laplace solve (laplace.zig) of a 5 x 5 µm
    // plate between its corner blocks, each point's 1 µm contact one
    // block, times 0.1 Ω/□. Tolerance: the reference's step from 8 to 16
    // cells per block, plus the path model's 0.005 squares.
    var c = try Case.init(&.{.{ .layer = 0, .net = 0, .r = .{ 0, 0, 5_000, 5_000 } }}, &.{}, 3);
    defer c.deinit();
    var blocks: [25][2]u32 = undefined;
    for (&blocks, 0..) |*b, i| b.* = .{ @intCast(i % 5), @intCast(i / 5) };
    const l: Laplace = .{ .blocks = &blocks, .high = &.{.{ 0, 0 }}, .low = &.{.{ 4, 4 }} };
    const r8 = try l.squares(8);
    const r16 = try l.squares(16);
    var out: [4]f64 = undefined;
    try testing.expectEqual(null, try pointsOf(&c, .{ .model = .path, .cell = 1_000 }, &.{ .{ 500, 500 }, .{ 4_500, 4_500 } }, &out));
    try testing.expectApproxEqAbs(0.1 * r16, out[1], 0.1 * (@abs(r16 - r8) + 0.005));
    try testing.expectEqual(out[1], out[2]);
}

test "resist: point-to-point resistances are a metric and their transfer matrix passive" {
    // Oracle: the network laws. A passive network's effective resistance
    // is symmetric and a metric (the triangle inequality holds), and the
    // transfer resistances from it, `Z_ij = (R_0i + R_0j - R_ij) / 2`,
    // form a positive definite matrix (Cholesky succeeds); a point off the
    // net is named, not placed.
    var c = try Case.init(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 8_000, 2_000 } },
        .{ .layer = 0, .net = 0, .r = .{ 6_000, 2_000, 8_000, 8_000 } },
        .{ .layer = 2, .net = 0, .r = .{ 6_000, 6_000, 20_000, 8_000 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 6_500, 6_500, 7_500, 7_500 } },
    }, &.{}, 3);
    defer c.deinit();
    const points = [_][2]Dbu{ .{ 100, 100 }, .{ 100, 1_900 }, .{ 7_000, 4_000 }, .{ 19_900, 7_000 } };
    const k = points.len;
    var r: [k * k]f64 = undefined;
    const options: Options = .{ .model = .path, .cell = 200 };
    try testing.expectEqual(null, try pointsOf(&c, options, &points, &r));
    for (0..k) |i| for (0..k) |j| {
        try testing.expectApproxEqRel(r[i * k + j], r[j * k + i], 1e-12);
        if (i != j) try testing.expect(r[i * k + j] > 0.0);
        for (0..k) |m| try testing.expect(r[i * k + m] <= r[i * k + j] + r[j * k + m] + 1e-12);
    };
    var z: [(k - 1) * (k - 1)]f64 = undefined;
    for (1..k) |i| for (1..k) |j| {
        z[(i - 1) * (k - 1) + j - 1] = (r[i] + r[j] - r[i * k + j]) / 2.0;
    };
    // Cholesky: every pivot positive.
    const n = k - 1;
    for (0..n) |j| {
        var d = z[j * n + j];
        for (0..j) |q| d -= z[j * n + q] * z[j * n + q];
        try testing.expect(d > 0.0);
        z[j * n + j] = @sqrt(d);
        for (j + 1..n) |i| {
            var s = z[i * n + j];
            for (0..j) |q| s -= z[i * n + q] * z[j * n + q];
            z[i * n + j] = s / z[j * n + j];
        }
    }
    var off: [9]f64 = undefined;
    try testing.expectEqual(2, try pointsOf(&c, options, &.{ .{ 100, 100 }, .{ 100, 1_900 }, .{ 15_000, 100 } }, &off));
}
