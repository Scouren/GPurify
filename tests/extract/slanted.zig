//! A conductor with 45-degree edges, extracted instead of refused (report
//! P15, catalog PEX-001): the closed forms on the true polygon, held to
//! the values written out by hand from the drawn vertices, and to the
//! plane's symmetries. The resistance solves on the true outline are
//! slanted_resist.zig's.
//!
//! The bars here are drawn in the rotated frame `u = x + y`, `v = y - x`:
//! a bar `0 <= u <= 2a`, `0 <= v <= 2b` is `a√2` long and `b√2` wide, so
//! its squares are `a / b` and its area `2ab`, with no square root in the
//! drawn vertices.
//!
//! Layers as fixture.zig numbers them: `m1` 0, `v1` 1 (cuts), `m2` 2.
//!
//! Contents: helpers `extractWith`, `sumOf`, `bar`, `Sorted`; then the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const LayerId = geom.LayerId;
const extract = @import("extract");
const analytical = extract.analytical;
const network = extract.network;
const ParasiticNetwork = network.ParasiticNetwork;
const fixture = @import("fixture.zig");
const Box = fixture.Box;
const Case = fixture.Case;
const Rows = fixture.Rows;
const Poly = fixture.Poly;
const gpa = testing.allocator;

/// The lateral coupling reach, in thicknesses: the shipped decks'.
const halo: f64 = 10.0;
/// Vacuum permittivity in aF/µm, written out (CODATA 2018).
const eps0: f64 = 8.8541878128;

const m1_only = [_]LayerId{@fromBackingInt(0)};
const conductors = [_]LayerId{ @fromBackingInt(0), @fromBackingInt(2) };
const vias: extract.Vias = .{ .cut = &.{@fromBackingInt(1)}, .connects = &.{.{ @fromBackingInt(0), @fromBackingInt(2) }} };
const no_vias: extract.Vias = .{ .cut = &.{}, .connects = &.{} };

/// A network's elements as `(kind, value)`, sorted: what a placement of
/// the same layout must reproduce whatever its node numbering.
const Sorted = struct {
    kind: std.ArrayList(network.Kind) = .empty,
    value: std.ArrayList(f64) = .empty,

    fn of(n: *const ParasiticNetwork) !Sorted {
        var s: Sorted = .{};
        errdefer s.deinit();
        const order = try gpa.alloc(u32, n.kind.items.len);
        defer gpa.free(order);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sortUnstable(u32, order, n, less);
        for (order) |i| {
            try s.kind.append(gpa, n.kind.items[i]);
            try s.value.append(gpa, n.value.items[i]);
        }
        return s;
    }

    fn less(n: *const ParasiticNetwork, a: u32, b: u32) bool {
        const ka = @backingInt(n.kind.items[a]);
        const kb = @backingInt(n.kind.items[b]);
        return ka < kb or (ka == kb and n.value.items[a] < n.value.items[b]);
    }

    fn deinit(s: *Sorted) void {
        s.kind.deinit(gpa);
        s.value.deinit(gpa);
    }
};

// ---- private ----

fn extractWith(c: *const Case, rows: *const Rows, layers: []const LayerId, v: extract.Vias, out: *ParasiticNetwork) analytical.Error!void {
    const problem: analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = layers, .global = &.{}, .vias = v, .stack = rows.stack(), .halo = halo, .grid = fixture.grid };
    var refusal: analytical.Refusal = .{};
    return analytical.extractInto(gpa, problem, out, &refusal);
}

/// Every element of `kind`, summed.
fn sumOf(n: *const ParasiticNetwork, kind: network.Kind) f64 {
    var total: f64 = 0.0;
    for (n.kind.items, n.value.items) |k, v| {
        if (k == kind) total += v;
    }
    return total;
}

/// The bar `0 <= x + y <= 2a`, `0 <= y - x <= 2b`, moved by `d`, as a
/// ring counter-clockwise.
fn bar(a: i64, b: i64, d: [2]i64) [4][2]i64 {
    return .{ .{ d[0], d[1] }, .{ d[0] + a, d[1] + a }, .{ d[0] + a - b, d[1] + a + b }, .{ d[0] - b, d[1] + b } };
}

/// `coarse` (500 nm layers 500 nm apart) with `m1` 0.1 Ω/□, `v1` 5 Ω a
/// cut, `m2` 0.08 Ω/□.
fn viaRows() Rows {
    var r = fixture.coarse;
    r.sheet = .{ 0.1, 5.0, 0.08 };
    return r;
}

// ---- tests ----

test "slanted: a 45-degree bar is sheet L/W and Ca A + Cf P on its true outline" {
    // Oracle: closed form by hand. The bar `a` = 7 µm, `b` = 1 µm in the
    // rotated frame is 7√2 µm long and √2 µm wide: 7 squares, so 0.7 Ω
    // at 0.1 Ω/□; area 2ab = 14 µm², perimeter 2√2(a + b) = 16√2 µm, so
    // 25 aF/µm² and 40 aF/µm give (25·14 + 40·16√2) aF. Before P15 the
    // layer was refused.
    const ring = bar(7_000, 1_000, .{ 0, 0 });
    const xs = [_]i64{ ring[0][0], ring[1][0], ring[2][0], ring[3][0] };
    const ys = [_]i64{ ring[0][1], ring[1][1], ring[2][1], ring[3][1] };
    var c = try Case.init(&.{}, &.{.{ .layer = 0, .net = 0, .xs = &xs, .ys = &ys }}, 3);
    defer c.deinit();
    const rows = fixture.uniformRows(25.0, 40.0);
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extractWith(&c, &rows, &m1_only, no_vias, &n);
    try testing.expectApproxEqRel(0.7, sumOf(&n, .resistance), 1e-12);
    try testing.expectApproxEqRel((25.0 * 14.0 + 40.0 * 16.0 * std.math.sqrt2) / 1e3, sumOf(&n, .ground_cap), 1e-12);
}

test "slanted: a bar drawn in pieces is the bar drawn whole" {
    // Oracle: metamorphic. Cutting the bar of the test above across its
    // length into a triangle-capped half and the rest changes no value:
    // the pieces merge into one region before anything is measured.
    const whole = bar(7_000, 1_000, .{ 0, 0 });
    var one = try Case.init(&.{}, &.{.{ .layer = 0, .net = 0, .xs = &.{ whole[0][0], whole[1][0], whole[2][0], whole[3][0] }, .ys = &.{ whole[0][1], whole[1][1], whole[2][1], whole[3][1] } }}, 3);
    defer one.deinit();
    // Cut along u = 8000: (4000, 4000) to (3000, 5000).
    var two = try Case.init(&.{}, &.{
        .{ .layer = 0, .net = 0, .xs = &.{ 0, 4_000, 3_000, -1_000 }, .ys = &.{ 0, 4_000, 5_000, 1_000 } },
        .{ .layer = 0, .net = 0, .xs = &.{ 4_000, 7_000, 6_000, 3_000 }, .ys = &.{ 4_000, 7_000, 8_000, 5_000 } },
    }, 3);
    defer two.deinit();
    const rows = fixture.uniformRows(25.0, 40.0);
    var a: ParasiticNetwork = .empty;
    defer a.deinit(gpa);
    var b: ParasiticNetwork = .empty;
    defer b.deinit(gpa);
    try extractWith(&one, &rows, &m1_only, no_vias, &a);
    try extractWith(&two, &rows, &m1_only, no_vias, &b);
    try testing.expectEqualSlices(network.Kind, a.kind.items, b.kind.items);
    try testing.expectEqualSlices(f64, a.value.items, b.value.items);
}

test "slanted: two parallel 45-degree bars couple as eps t L over their perpendicular gap" {
    // Oracle: closed form by hand, `ε₀ εr t L / S`. Bar 1 is bar 0 moved
    // by (-1.5, 1.5) µm: 1 µm apart in `v`, so S = 1/√2 µm, and facing
    // over their whole length L = 7√2 µm: L/S = 14. k 3.9, t 0.1 µm.
    // Their collinear ends do not face (no gap); the far sides face away.
    const r0 = bar(7_000, 1_000, .{ 0, 0 });
    const r1 = bar(7_000, 1_000, .{ -1_500, 1_500 });
    var c = try Case.init(&.{}, &.{
        .{ .layer = 0, .net = 0, .xs = &.{ r0[0][0], r0[1][0], r0[2][0], r0[3][0] }, .ys = &.{ r0[0][1], r0[1][1], r0[2][1], r0[3][1] } },
        .{ .layer = 0, .net = 1, .xs = &.{ r1[0][0], r1[1][0], r1[2][0], r1[3][0] }, .ys = &.{ r1[0][1], r1[1][1], r1[2][1], r1[3][1] } },
    }, 3);
    defer c.deinit();
    const rows = fixture.uniformRows(25.0, 40.0);
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extractWith(&c, &rows, &m1_only, no_vias, &n);
    var couplings: u32 = 0;
    for (n.kind.items) |k| couplings += @intFromBool(k == .coupling_cap);
    try testing.expectEqual(1, couplings);
    try testing.expectApproxEqRel(eps0 * 3.9 * 0.1 * 14.0 / 1e3, sumOf(&n, .coupling_cap), 1e-12);
}

test "slanted: a plate over a 45-degree bar couples by the area they share" {
    // Oracle: closed form by hand, `ε₀ εr A / d`. The `m2` band 2 µm to
    // 4 µm in y crosses the bar (`0 <= y - x <= 2 µm`) where x runs over
    // 2 µm at every y, so A = 4 µm², not its 15 x 2 µm box overlap;
    // `coarse` puts `m2` 500 nm over `m1`'s top, k 3.9.
    const r0 = bar(7_000, 1_000, .{ 0, 0 });
    var c = try Case.init(&.{.{ .layer = 2, .net = 1, .r = .{ -5_000, 2_000, 10_000, 4_000 } }}, &.{
        .{ .layer = 0, .net = 0, .xs = &.{ r0[0][0], r0[1][0], r0[2][0], r0[3][0] }, .ys = &.{ r0[0][1], r0[1][1], r0[2][1], r0[3][1] } },
    }, 3);
    defer c.deinit();
    const rows = fixture.coarse;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extractWith(&c, &rows, &conductors, no_vias, &n);
    try testing.expectApproxEqRel(eps0 * 3.9 / 0.5 * 4.0 / 1e3, sumOf(&n, .coupling_cap), 1e-12);
}

test "slanted: a cut lands where it meets the bar, not the bar's box" {
    // Oracle: definition, by hand. Both cuts lie in the box of the bar's
    // middle slab, but only the first meets the bar (`y - x` from 0.4 to
    // 0.6 µm, inside 0 to 2 µm); the second's `y - x` is near -5 µm. One
    // cut lands: one 5 Ω via, not two in parallel (2.5 Ω).
    const r0 = bar(7_000, 1_000, .{ 0, 0 });
    var c = try Case.init(&.{
        .{ .layer = 2, .net = 0, .r = .{ -1_000, 0, 7_000, 8_000 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 3_000, 3_500, 3_100, 3_600 } },
        .{ .layer = 1, .net = extract.none, .r = .{ 5_500, 500, 5_600, 600 } },
    }, &.{
        .{ .layer = 0, .net = 0, .xs = &.{ r0[0][0], r0[1][0], r0[2][0], r0[3][0] }, .ys = &.{ r0[0][1], r0[1][1], r0[2][1], r0[3][1] } },
    }, 3);
    defer c.deinit();
    const rows = viaRows();
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extractWith(&c, &rows, &conductors, vias, &n);
    var via_ohm: std.ArrayList(f64) = .empty;
    defer via_ohm.deinit(gpa);
    // The plates' own resistors are under 1 Ω (0.7 and 0.08).
    for (n.kind.items, n.value.items) |k, v| if (k == .resistance and v > 1.0) try via_ohm.append(gpa, v);
    try testing.expectEqualSlices(f64, &.{5.0}, via_ohm.items);
}

test "slanted: a turn, mirror or move of the layout leaves every value unchanged" {
    // Oracle: metamorphic, the plane's eight symmetries and a move. A
    // slanted bar, a triangle facing it across a 45-degree gap and a box
    // across an axis gap on `m1`, an `m2` band over all three tied to the
    // box by a cut: each symmetry turns 45-degree edges into 135-degree
    // ones and changes every slab cut, but no resistance, ground,
    // lateral or interlayer value moves past rounding (1e-12 relative).
    const bar0 = bar(7_000, 1_000, .{ 0, 0 });
    const polys = [_]Poly{
        .{ .layer = 0, .net = 0, .pts = &bar0 },
        .{ .layer = 0, .net = 1, .pts = &.{ .{ 3_000, 0 }, .{ 9_000, 0 }, .{ 9_000, 6_000 } } },
        .{ .layer = 0, .net = 2, .pts = &.{ .{ 10_000, 0 }, .{ 12_000, 0 }, .{ 12_000, 8_000 }, .{ 10_000, 8_000 } } },
        .{ .layer = 2, .net = 2, .pts = &.{ .{ -2_000, 3_000 }, .{ 12_000, 3_000 }, .{ 12_000, 4_000 }, .{ -2_000, 4_000 } } },
        .{ .layer = 1, .net = extract.none, .pts = &.{ .{ 10_500, 3_200 }, .{ 10_700, 3_200 }, .{ 10_700, 3_400 }, .{ 10_500, 3_400 } } },
    };
    const rows = viaRows();
    var base_case = try fixture.placed(&polys, fixture.Symmetry.all[0], .{ 0, 0 });
    defer base_case.deinit();
    var base: ParasiticNetwork = .empty;
    defer base.deinit(gpa);
    try extractWith(&base_case, &rows, &conductors, vias, &base);
    var want = try Sorted.of(&base);
    defer want.deinit();
    // Every kind is present: the case exercises each join.
    for ([_]network.Kind{ .resistance, .ground_cap, .coupling_cap }) |kind| try testing.expect(sumOf(&base, kind) > 0.0);
    for (fixture.Symmetry.all) |s| for (fixture.offsets) |d| {
        var c = try fixture.placed(&polys, s, d);
        defer c.deinit();
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try extractWith(&c, &rows, &conductors, vias, &n);
        var got = try Sorted.of(&n);
        defer got.deinit();
        try testing.expectEqualSlices(network.Kind, want.kind.items, got.kind.items);
        for (want.value.items, got.value.items) |w, g| try testing.expectApproxEqRel(w, g, 1e-12);
    };
}
