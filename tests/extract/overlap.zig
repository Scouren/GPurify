//! Interlayer coupling with metal between the plates (PEX-003): what the
//! analytical extraction gives each pair of nets against the plan view
//! counted square by square, and hand values with a 45 degree shape.
//!
//! Contents: `extracted`, `between`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("fixture.zig");
const Poly = fixture.Poly;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

const none = std.math.maxInt(u32);
const layers = 6;
/// Heights and thicknesses, nm: layer 3 stands inside layer 2's height, so
/// it faces nothing below that 2 is over and hides 2 from what is above;
/// layer 5 stands wholly inside 2's, so it faces nothing where 2 is drawn.
const height = [layers]f64{ 100, 500, 1_000, 1_100, 2_000, 1_050 };
const thickness = [layers]f64{ 200, 100, 400, 600, 300, 300 };
const k = [layers]f64{ 3.9, 4.2, 4.5, 4.0, 3.9, 4.1 };
const sheet: [layers]f64 = @splat(0.1);
const zero: [layers]f64 = @splat(0.0);
const stack: extract.Stack = .{ .thickness_nm = &thickness, .height_nm = &height, .sheet_res_ohm_sq = &sheet, .area_cap_af_um2 = &zero, .fringe_cap_af_um = &zero, .dielectric_k = &k };
const conductors = blk: {
    var c: [layers]@import("geom").LayerId = undefined;
    for (&c, 0..) |*l, i| l.* = @fromBackingInt(i);
    break :blk c;
};

// ---- private ----

/// The network of `polys` placed by `s`, without lateral coupling.
fn extracted(polys: []const Poly, s: fixture.Symmetry, d: [2]i64, out: *ParasiticNetwork) !void {
    var c = try fixture.placed(polys, s, d);
    defer c.deinit();
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = conductors[0..@min(layers, c.store.layerCount())], .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = stack, .halo = 0.0, .grid = fixture.grid }, out, &refusal);
}

/// The coupling between nets `a` and `b`, fF, every element summed.
fn between(n: *const ParasiticNetwork, a: u32, b: u32) f64 {
    var total: f64 = 0.0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap) continue;
        const nets = [2]u32{ n.node_net.items[@backingInt(from)], n.node_net.items[@backingInt(to)] };
        if ((nets[0] == a and nets[1] == b) or (nets[0] == b and nets[1] == a)) total += v;
    }
    return total;
}

/// `ε₀ εr A / d` from layer `l` up to layer `u` over `area` nm², fF; 0
/// when they do not stand one above the other.
fn plateFf(l: usize, u: usize, area: f64) f64 {
    const gap = height[u] - height[l] - thickness[l];
    return if (gap > 0.0) 8.8541878128 * k[l] * area / 1e6 / (gap / 1e3) / 1e3 else 0.0;
}

fn box(b: [4]i64) [4][2]i64 {
    return .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
}

test "metal between two plates hides what it covers, on random layouts square by square" {
    // Oracle: the definition, counted on every 100 nm square of the plan
    // view: two layers there face each other when the gap between them
    // holds no part of a third. Boxes on six layers of a 64 x 64 square
    // plane, each a net of its own but every seventh, which joins the one
    // before; enough boxes that the plane is cut into windows.
    const side = 64;
    for (0..4) |seed| {
        var prng: std.Random.DefaultPrng = .init(0x6f76_6572 + seed);
        const r = prng.random();
        var at: [layers][side][side]u32 = @splat(@splat(@splat(none)));
        var polys: std.ArrayList(Poly) = .empty;
        defer polys.deinit(gpa);
        var rings: std.ArrayList([4][2]i64) = .empty;
        defer rings.deinit(gpa);
        var nets: u32 = 0;
        for (0..layers) |layer| for (0..80) |_| {
            const x = r.uintLessThan(usize, side - 1);
            const y = r.uintLessThan(usize, side - 1);
            const x1 = @min(x + 1 + r.uintLessThan(usize, 24), side);
            const y1 = @min(y + 1 + r.uintLessThan(usize, 24), side);
            // Clear of the layer's others, corners too.
            const free = for (y -| 1..@min(y1 + 1, side)) |j| {
                if (!std.mem.allEqual(u32, at[layer][j][x -| 1..@min(x1 + 1, side)], none)) break false;
            } else true;
            if (!free) continue;
            const net = if (nets % 7 == 6 and polys.items.len > 0) polys.items[polys.items.len - 1].net else nets;
            nets = @max(nets, net) + 1;
            for (y..y1) |j| @memset(at[layer][j][x..x1], net);
            try rings.append(gpa, box(.{ 100 * @as(i64, @intCast(x)), 100 * @as(i64, @intCast(y)), 100 * @as(i64, @intCast(x1)), 100 * @as(i64, @intCast(y1)) }));
            try polys.append(gpa, .{ .layer = @intCast(layer), .net = net, .pts = &.{} });
        };
        for (polys.items, rings.items) |*p, *ring| p.pts = ring;
        try testing.expect(polys.items.len > 64);
        const want = try gpa.alloc(f64, nets * nets);
        defer gpa.free(want);
        @memset(want, 0.0);
        for (0..side) |j| for (0..side) |i| for (0..layers) |l| for (0..layers) |u| {
            const a = at[l][j][i];
            const b = at[u][j][i];
            if (a == none or b == none or a == b or height[u] <= height[l] + thickness[l]) continue;
            const hidden = for (0..layers) |m| {
                if (m != l and m != u and at[m][j][i] != none and height[m] + thickness[m] > height[l] + thickness[l] and height[m] < height[u]) break true;
            } else false;
            if (!hidden) want[@min(a, b) * nets + @max(a, b)] += plateFf(l, u, 1e4);
        };
        for (fixture.Symmetry.all) |s| {
            var n: ParasiticNetwork = .empty;
            defer n.deinit(gpa);
            try extracted(polys.items, s, fixture.offsets[1], &n);
            for (0..nets) |a| for (a + 1..nets) |b| {
                try testing.expectApproxEqAbs(want[a * nets + b], between(&n, @intCast(a), @intCast(b)), 1e-9);
            };
        }
    }
}

test "a 45 degree shape between two plates hides its own area and no more" {
    // Oracle: by hand. Two 4 x 4 um plates, layers 0 and 4, with a right
    // triangle of 2 um legs (2 um^2) and 40 squares of 0.1 um (0.4 um^2)
    // on layer 1 between them: 16 - 2.4 um^2 of each plate see the other,
    // and the triangle sees 2 um^2 of both. A plate covered whole, by its
    // own net or another, couples nothing past the cover.
    const plate = box(.{ 0, 0, 4_000, 4_000 });
    const triangle = [_][2]i64{ .{ 500, 500 }, .{ 2_500, 500 }, .{ 500, 2_500 } };
    var polys: [43]Poly = undefined;
    var squares: [40][4][2]i64 = undefined;
    for (&squares, 0..) |*q, i| {
        const x: i64 = 200 + 300 * @as(i64, @intCast(i % 10));
        const y: i64 = 2_700 + 300 * @as(i64, @intCast(i / 10));
        q.* = box(.{ x, y, x + 100, y + 100 });
        polys[i] = .{ .layer = 1, .net = @intCast(3 + i), .pts = q };
    }
    polys[40] = .{ .layer = 0, .net = 0, .pts = &plate };
    polys[41] = .{ .layer = 4, .net = 1, .pts = &plate };
    polys[42] = .{ .layer = 1, .net = 2, .pts = &triangle };
    for (fixture.Symmetry.all) |s| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try extracted(&polys, s, .{ 0, 0 }, &n);
        try testing.expectApproxEqRel(plateFf(0, 4, 13.6e6), between(&n, 0, 1), 1e-12);
        try testing.expectApproxEqRel(plateFf(0, 1, 2e6), between(&n, 0, 2), 1e-12);
        try testing.expectApproxEqRel(plateFf(1, 4, 2e6), between(&n, 1, 2), 1e-12);
    }
    const cover = box(.{ -100, 0, 4_000, 4_100 });
    for ([_]u32{ 0, 1, 2 }) |net| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try extracted(&.{ polys[40], polys[41], .{ .layer = 2, .net = net, .pts = &cover } }, fixture.Symmetry.all[0], .{ 0, 0 }, &n);
        const through = if (net == 2) 0.0 else if (net == 0) plateFf(2, 4, 16e6) else plateFf(0, 2, 16e6);
        try testing.expectApproxEqAbs(through, between(&n, 0, 1), 1e-12);
    }
}
