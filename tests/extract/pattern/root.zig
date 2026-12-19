//! The pattern capacitance lookup (P01) through the analytical spine:
//! hand-built tables over the fixture's `m1`, `v1`, `m2` rows, each case's
//! ground and coupling capacitance summed by hand from the table's
//! definition (pattern/table.zig, pattern/price.zig), and the coverage
//! flags that send a net to the field solver (P04). The tables measured by
//! the field solver and their accuracy against it are slow.zig's.
//!
//! Contents: `table`, helpers `extracted`, `groundOn`, `coupling`; the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const paths = @import("paths");
const fixture = @import("../fixture.zig");
const p = fixture.params;
const pattern = extract.pattern;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

/// Hand-built tables: `m1` (layer 0) 100 nm wide with three spacings, `m2`
/// (layer 2) with two, and `m2` over `m1`.
const table: pattern.Table = .{
    .layer = &.{ @fromBackingInt(0), @fromBackingInt(2) },
    .width_nm = &.{ 100, 100 },
    .area_af_um2 = &.{ 30, 20 },
    .fringe_af_um = &.{ 40, 35 },
    .end_af = &.{ 0, 0 },
    .spacing_start = &.{ 0, 3, 5 },
    .spacing_nm = &.{ 100, 200, 400, 100, 200 },
    .coupling_af_um = &.{ 80, 40, 10, 70, 30 },
    .shielded_af_um = &.{ 5, 15, 25, 6, 16 },
    .pair_upper = &.{1},
    .pair_lower = &.{0},
    .plate_af_um2 = &.{50},
    .down_af_um = &.{12},
    .up_af_um = &.{9},
    .under_af_um = &.{22},
    .corner_af = &.{-0.3},
    .corner_upper_af = &.{0},
    .corner_lower_af = &.{0},
};

// ---- private ----

/// `boxes`' network with the tables, every net's shapes its own.
fn extracted(boxes: []const fixture.Box, out: *ParasiticNetwork) !void {
    return extractedWith(table, boxes, out);
}

/// `boxes`' network with tables `t`.
fn extractedWith(t: pattern.Table, boxes: []const fixture.Box, out: *ParasiticNetwork) !void {
    var c = try fixture.Case.init(boxes, &.{}, 3);
    defer c.deinit();
    var refusal: extract.analytical.Refusal = .{};
    const problem: extract.analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = p.stack(), .halo = 10.0, .grid = fixture.grid, .patterns = t };
    try extract.analytical.extractInto(gpa, problem, out, &refusal);
}

/// The ground capacitance on `net`'s nodes, aF.
fn groundOn(n: *const ParasiticNetwork, net: u32) f64 {
    var total: f64 = 0.0;
    for (n.from.items, n.kind.items, n.value.items) |from, k, v| {
        if (k == .ground_cap and n.node_net.items[@backingInt(from)] == net) total += v;
    }
    return total * 1000.0;
}

/// Every coupling element, summed, aF.
fn coupling(n: *const ParasiticNetwork) f64 {
    var total: f64 = 0.0;
    for (n.kind.items, n.value.items) |k, v| {
        if (k == .coupling_cap) total += v;
    }
    return total * 1000.0;
}

// ---- tests ----

test "two lines at a stated spacing take its coupling and its shielded fringe" {
    // Oracle: hand-summed from the table's definition. Two m1 lines 10 um
    // by 0.2 um, 200 nm apart: each takes area 30 aF/um2 x 2 um2 = 60, its
    // outer edge 40 x 10 = 400, its inner edge the 200 nm row's fringe 15 x
    // 10 = 150 and its two ends 40 x 0.2 x 2 = 16: 626 aF to ground; the
    // pair couples 40 aF/um x 10 um = 400 aF. No closed form is added.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extracted(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 400, 10_000, 600 } },
    }, &n);
    try testing.expectApproxEqRel(626.0, groundOn(&n, 0), 1e-12);
    try testing.expectApproxEqRel(626.0, groundOn(&n, 1), 1e-12);
    try testing.expectApproxEqRel(400.0, coupling(&n), 1e-12);
}

test "between and past the stated spacings the lookup interpolates, then leaves a line isolated" {
    // Oracle: hand-summed. At 283 nm (between 200 and 400 nm) the coupling
    // is the power law through (200, 40) and (400, 10) and the fringe the
    // log-linear one; past 400 nm the lines are isolated: 60 + 2 x 400 + 16
    // = 876 aF each and no coupling.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extracted(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 483, 10_000, 683 } },
    }, &n);
    const u = @log(283.0 / 200.0) / @log(2.0);
    const c = 40.0 * std.math.pow(f64, 10.0 / 40.0, u);
    const f = 15.0 + 10.0 * u;
    try testing.expectApproxEqRel(c * 10.0, coupling(&n), 1e-12);
    try testing.expectApproxEqRel(60.0 + 400.0 + f * 10.0 + 16.0, groundOn(&n, 0), 1e-12);
    var far: ParasiticNetwork = .empty;
    defer far.deinit(gpa);
    try extracted(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 601, 10_000, 801 } },
    }, &far);
    try testing.expectEqual(0.0, coupling(&far));
    try testing.expectApproxEqRel(876.0, groundOn(&far, 0), 1e-12);
}

test "a crossing takes the plate, the fringes down and up, and four corners" {
    // Oracle: hand-summed. m2 (0.3 um wide, 10 um long, along y) crosses m1
    // (0.2 um, 10 um, along x): coupling = plate 50 x 0.06 + down 12 x 2 x
    // 0.2 + up 9 x 2 x 0.3 + 4 corners x -0.3 = 12 aF. m1's ground: area
    // 60, its long edges 40 x 9.7 x 2 + under 22 x 0.3 x 2, its ends 16:
    // 865.2. m2's: its bare area 20 x 2.94, its long edges 35 x 9.8 x 2
    // (the 0.2 um over m1 goes down to it), its ends 35 x 0.3 x 2: 765.8.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extracted(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 2, .net = 1, .r = .{ 5_000, -4_900, 5_300, 5_100 } },
    }, &n);
    try testing.expectApproxEqRel(12.0, coupling(&n), 1e-12);
    try testing.expectApproxEqRel(865.2, groundOn(&n, 0), 1e-12);
    try testing.expectApproxEqRel(765.8, groundOn(&n, 1), 1e-12);
}

test "a plate over a wider plate of its own net is shielded and makes no element" {
    // Oracle: hand-summed. m2 0.3 x 10 um entirely over an m1 plate of the
    // same net: its area and both long edges meet its own net (none), its
    // ends hang over the plate too; only m1's own area and fringe reach
    // the substrate: 30 x (2 x 12) + 40 x (2 x 12 + 2 x 2) = 1840 aF.
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try extracted(&.{
        .{ .layer = 0, .net = 0, .r = .{ -1_000, -1_000, 11_000, 1_000 } },
        .{ .layer = 2, .net = 0, .r = .{ 0, -150, 10_000, 150 } },
    }, &n);
    try testing.expectEqual(0.0, coupling(&n));
    try testing.expectApproxEqRel(720.0 + 1120.0, groundOn(&n, 0), 1e-12);
}

test "the coverage flags name a narrow line, a close pair and a layer with no row" {
    // Oracle: the flag rules (pattern/pieces.zig `Reason`): a 50 nm line is
    // under the 100 nm width; two lines 50 nm apart are nearer than the
    // first 100 nm spacing (both nets); a shape on v1 (layer 1, above the
    // substrate, no row) is uncovered; a line at the table's width and
    // spacing is covered.
    var c = try fixture.Case.init(&.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 50 } },
        .{ .layer = 0, .net = 1, .r = .{ 0, 1_000, 10_000, 1_100 } },
        .{ .layer = 0, .net = 2, .r = .{ 0, 1_150, 10_000, 1_250 } },
        .{ .layer = 1, .net = 3, .r = .{ 0, 3_000, 100, 3_100 } },
        .{ .layer = 0, .net = 4, .r = .{ 0, 5_000, 10_000, 5_100 } },
    }, &.{}, 3);
    defer c.deinit();
    var refusal: extract.analytical.Refusal = .{};
    const problem: extract.analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(1), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = p.stack(), .halo = 10.0, .grid = fixture.grid, .patterns = table };
    var flags: std.ArrayList(pattern.pieces.Flag) = .empty;
    defer flags.deinit(gpa);
    try extract.analytical.patternFlagsInto(gpa, problem, table, &flags, &refusal);
    var seen: [5]?pattern.pieces.Reason = @splat(null);
    for (flags.items) |f| {
        if (seen[f.net] == null) seen[f.net] = f.reason;
    }
    try testing.expectEqual(pattern.pieces.Reason.narrow, seen[0].?);
    try testing.expectEqual(pattern.pieces.Reason.close, seen[1].?);
    try testing.expectEqual(pattern.pieces.Reason.close, seen[2].?);
    try testing.expectEqual(pattern.pieces.Reason.layer, seen[3].?);
    try testing.expectEqual(null, seen[4]);
}

test "a conductor on another layer beside an edge, neither over nor under it, flags both nets" {
    // Oracle: the flag rule (pattern/pieces.zig `Reason.beside`): an m2
    // line parallel to an m1 line, 200 nm outside its edge, couples in a
    // way no pattern prices; an m2 line crossing over the m1 line is a
    // crossing, priced, and flags nothing.
    for ([_]struct { [4]i64, ?pattern.pieces.Reason }{
        .{ .{ 0, 300, 10_000, 400 }, .beside },
        .{ .{ 4_000, -2_000, 4_100, 2_000 }, null },
    }) |case| {
        var c = try fixture.Case.init(&.{
            .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 100 } },
            .{ .layer = 2, .net = 1, .r = case[0] },
        }, &.{}, 3);
        defer c.deinit();
        var refusal: extract.analytical.Refusal = .{};
        const problem: extract.analytical.Problem = .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = p.stack(), .halo = 10.0, .grid = fixture.grid, .patterns = table };
        var flags: std.ArrayList(pattern.pieces.Flag) = .empty;
        defer flags.deinit(gpa);
        try extract.analytical.patternFlagsInto(gpa, problem, table, &flags, &refusal);
        var seen: [2]?pattern.pieces.Reason = @splat(null);
        for (flags.items) |f| {
            if (seen[f.net] == null) seen[f.net] = f.reason;
        }
        try testing.expectEqual(case[1], seen[0]);
        try testing.expectEqual(case[1], seen[1]);
    }
}

test "a crossing corner counts only where both wires' sides are exposed there" {
    // Oracle: hand-counted corners. An m2 line 0.3 um wide along y crosses
    // an m1 line 0.2 um wide along x; a second m2 shape of the same net,
    // 1 um by 0.4 um, abuts the m2 line's left side over the crossing (the
    // region's rectangles split at that side). The m1 line crosses both m2
    // rectangles: at the m2 line's left corners its side is covered by the
    // shape, at the shape's right corners by the line, so only the line's
    // right two and the shape's left two count: 4. The coupling with 1 aF
    // per corner less the coupling with none is that count.
    const boxes = [_]fixture.Box{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 2, .net = 1, .r = .{ 5_000, -4_900, 5_300, 5_100 } },
        .{ .layer = 2, .net = 1, .r = .{ 4_000, -100, 5_000, 300 } },
    };
    var one = table;
    one.corner_af = &.{1};
    var none = table;
    none.corner_af = &.{0};
    var with: ParasiticNetwork = .empty;
    defer with.deinit(gpa);
    try extractedWith(one, &boxes, &with);
    var without: ParasiticNetwork = .empty;
    defer without.deinit(gpa);
    try extractedWith(none, &boxes, &without);
    try testing.expectApproxEqAbs(4.0, coupling(&with) - coupling(&without), 1e-9);
}

test "every exposed convex corner takes the layer's end term: four on a line, five on an L" {
    // Oracle: hand-summed. With 2 aF per corner, a lone 10 um by 0.2 um m1
    // line is 60 + 2 x 400 + 16 = 876 aF plus 4 x 2; an L of the same line
    // and a 0.2 by 4.8 um arm on its left end, one net, has area 2.96 um2 x
    // 30 = 88.8, its outline 30 um x 40 = 1200, and five convex corners
    // (its concave one and the joint take none): 1298.8 aF.
    var ends = table;
    ends.end_af = &.{ 2, 2 };
    var line: ParasiticNetwork = .empty;
    defer line.deinit(gpa);
    try extractedWith(ends, &.{.{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } }}, &line);
    try testing.expectApproxEqRel(876.0 + 8.0, groundOn(&line, 0), 1e-12);
    var l: ParasiticNetwork = .empty;
    defer l.deinit(gpa);
    try extractedWith(ends, &.{
        .{ .layer = 0, .net = 0, .r = .{ 0, 0, 10_000, 200 } },
        .{ .layer = 0, .net = 0, .r = .{ 0, 200, 200, 5_000 } },
    }, &l);
    try testing.expectApproxEqRel(1298.8, groundOn(&l, 0), 1e-12);
}

test {
    if (paths.slow_tests) _ = @import("slow.zig");
    if (paths.comparison_tests) _ = @import("fastcap.zig");
}
