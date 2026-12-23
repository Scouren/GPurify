//! Recognised capacitors in the closed forms and the pattern tables (PEX-003):
//! inside a capacitor's marker its two plates do not couple, and nothing
//! else changes, counted square by square on random layouts, by hand with 45
//! degree markers and for the fringe, and against the tables' definition.
//!
//! Contents: `Marker`, `Marked`; helpers `run`, `sum`, `plateFf`, `box`; then
//! the tests.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const LayerId = geom.LayerId;
const extract = @import("extract");
const fixture = @import("fixture.zig");
const Poly = fixture.Poly;
const Capacitors = extract.capacitors.Capacitors;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

const none = std.math.maxInt(u32);
const layers = 4;
const height = [layers]f64{ 100, 500, 1_000, 2_000 };
const thickness = [layers]f64{ 200, 100, 400, 300 };
const k = [layers]f64{ 3.9, 4.2, 4.5, 4.0 };
const sheet: [layers]f64 = @splat(0.1);
const area_cap = [layers]f64{ 90, 40, 20, 10 };
const fringe_cap = [layers]f64{ 50, 45, 40, 35 };
const zero: [layers]f64 = @splat(0.0);
const conductors = blk: {
    var c: [layers]LayerId = undefined;
    for (&c, 0..) |*l, i| l.* = @fromBackingInt(i);
    break :blk c;
};
const bare: extract.Stack = .{ .thickness_nm = &thickness, .height_nm = &height, .sheet_res_ohm_sq = &sheet, .area_cap_af_um2 = &zero, .fringe_cap_af_um = &zero, .dielectric_k = &k };
const fringed: extract.Stack = .{ .thickness_nm = &thickness, .height_nm = &height, .sheet_res_ohm_sq = &sheet, .area_cap_af_um2 = &area_cap, .fringe_cap_af_um = &fringe_cap, .dielectric_k = &k };

/// One marker: its ring, and its plates' layers and nets.
const Marker = struct { pts: []const [2]i64, layers: [2]u16, nets: [2]u32 };

/// Markers drawn in a store of their own, as `Capacitors` takes them.
const Marked = struct {
    drawn: fixture.Case,
    ring: std.ArrayList(geom.PolyId) = .empty,
    layer: std.ArrayList([2]LayerId) = .empty,
    net: std.ArrayList([2]u32) = .empty,

    fn init(markers: []const Marker, s: fixture.Symmetry, d: [2]i64) !Marked {
        var polys: std.ArrayList(Poly) = .empty;
        defer polys.deinit(gpa);
        for (markers, 0..) |m, i| try polys.append(gpa, .{ .layer = 0, .net = @intCast(i), .pts = m.pts });
        var out: Marked = .{ .drawn = try fixture.placed(polys.items, s, d) };
        errdefer out.deinit();
        for (out.drawn.poly_net, 0..) |i, row| {
            try out.ring.append(gpa, @fromBackingInt(@intCast(row)));
            try out.layer.append(gpa, .{ @fromBackingInt(markers[i].layers[0]), @fromBackingInt(markers[i].layers[1]) });
            try out.net.append(gpa, markers[i].nets);
        }
        return out;
    }

    fn deinit(m: *Marked) void {
        m.drawn.deinit();
        m.ring.deinit(gpa);
        m.layer.deinit(gpa);
        m.net.deinit(gpa);
    }

    fn rows(m: *const Marked) Capacitors {
        return .{ .store = &m.drawn.store, .ring = m.ring.items, .layers = m.layer.items, .nets = m.net.items };
    }
};

// ---- private ----

/// The network of `polys` under `markers`, both placed by `s`, on `stack`
/// with a coupling reach of `halo` thicknesses, and the resistances solved
/// between terminals when `path`.
fn run(polys: []const Poly, markers: []const Marker, s: fixture.Symmetry, d: [2]i64, stack: extract.Stack, halo: f64, path: bool, out: *ParasiticNetwork) !void {
    var c = try fixture.placed(polys, s, d);
    defer c.deinit();
    var m = try Marked.init(markers, s, d);
    defer m.deinit();
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = conductors[0..c.store.layerCount()], .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = stack, .halo = halo, .grid = fixture.grid, .capacitors = m.rows(), .resistance = .{ .model = if (path) .path else .region, .cell = 50 } }, out, &refusal);
}

/// The coupling between nets `a` and `b`, or `a`'s ground C when they are
/// one, fF.
fn sum(n: *const ParasiticNetwork, a: u32, b: u32) f64 {
    var total: f64 = 0.0;
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap and kind != .ground_cap) continue;
        const x = n.node_net.items[@backingInt(from)];
        const y = if (kind == .ground_cap) x else n.node_net.items[@backingInt(to)];
        if ((x == a and y == b) or (x == b and y == a)) total += v;
    }
    return total;
}

/// `ε₀ εr A / d` from layer `l` up to layer `u` over `nm2`, fF.
fn plateFf(l: usize, u: usize, nm2: f64) f64 {
    return 8.8541878128 * k[l] * nm2 / 1e6 / ((height[u] - height[l] - thickness[l]) / 1e3) / 1e3;
}

fn box(b: [4]i64) [4][2]i64 {
    return .{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] } };
}

// ---- tests ----

test "inside a capacitor its plates do not couple, and every other pair does, on random layouts square by square" {
    // Oracle: the definition, counted on every 100 nm square of the plan
    // view: the nearest two layers there face each other, but not on a
    // square inside a marker whose plates are those two layers' nets. The
    // markers are drawn over a random square's own facing pair, so most
    // take something off; they overlap each other, some repeated.
    const side = 48;
    var taken: usize = 0;
    for (0..4) |seed| {
        var prng: std.Random.DefaultPrng = .init(0x6d_696d + seed);
        const r = prng.random();
        var at: [layers][side][side]u32 = @splat(@splat(@splat(none)));
        var polys: std.ArrayList(Poly) = .empty;
        defer polys.deinit(gpa);
        var rings: std.ArrayList([4][2]i64) = .empty;
        defer rings.deinit(gpa);
        for (0..layers) |layer| for (0..60) |_| {
            const x = r.uintLessThan(usize, side - 1);
            const y = r.uintLessThan(usize, side - 1);
            const x1 = @min(x + 1 + r.uintLessThan(usize, 24), side);
            const y1 = @min(y + 1 + r.uintLessThan(usize, 24), side);
            const free = for (y -| 1..@min(y1 + 1, side)) |j| {
                if (!std.mem.allEqual(u32, at[layer][j][x -| 1..@min(x1 + 1, side)], none)) break false;
            } else true;
            if (!free) continue;
            const net: u32 = @intCast(polys.items.len);
            for (y..y1) |j| @memset(at[layer][j][x..x1], net);
            try rings.append(gpa, box(.{ 100 * @as(i64, @intCast(x)), 100 * @as(i64, @intCast(y)), 100 * @as(i64, @intCast(x1)), 100 * @as(i64, @intCast(y1)) }));
            try polys.append(gpa, .{ .layer = @intCast(layer), .net = net, .pts = &.{} });
        };
        for (polys.items, rings.items) |*p, *ring| p.pts = ring;
        const nets = polys.items.len;
        var markers: [30]Marker = undefined;
        var outlines: [markers.len][4][2]i64 = undefined;
        var inside: [markers.len][4]usize = undefined;
        for (&markers, &outlines, &inside, 0..) |*m, *ring, *in, i| {
            const x = r.uintLessThan(usize, side);
            const y = r.uintLessThan(usize, side);
            in.* = .{ x -| r.uintLessThan(usize, 12), y -| r.uintLessThan(usize, 12), @min(x + 1 + r.uintLessThan(usize, 12), side), @min(y + 1 + r.uintLessThan(usize, 12), side) };
            var pair = [2]usize{ 0, 1 };
            for (0..layers) |l| if (at[l][y][x] != none) {
                pair = .{ pair[1], l };
            };
            m.* = .{ .pts = ring, .layers = .{ @intCast(pair[1]), @intCast(pair[0]) }, .nets = .{ at[pair[1]][y][x], at[pair[0]][y][x] } };
            if (pair[0] == pair[1] or m.nets[0] == none or m.nets[1] == none) m.nets = .{ 0, 1 };
            if (i % 5 == 4) {
                // Beside the last, over the same plates: one area, once.
                m.* = markers[i - 1];
                m.pts = ring;
                in.* = inside[i - 1];
                in[2] = @min(in[2] + 3, side);
            }
            ring.* = box(.{ 100 * @as(i64, @intCast(in[0])), 100 * @as(i64, @intCast(in[1])), 100 * @as(i64, @intCast(in[2])), 100 * @as(i64, @intCast(in[3])) });
        }
        const want = try gpa.alloc(f64, nets * nets);
        defer gpa.free(want);
        @memset(want, 0.0);
        for (0..side) |j| for (0..side) |i| for (0..layers) |l| {
            if (at[l][j][i] == none) continue;
            const u = for (l + 1..layers) |u| (if (at[u][j][i] != none) break u) else continue;
            const a = at[l][j][i];
            const b = at[u][j][i];
            const own = for (markers, inside) |m, in| {
                if (i < in[0] or i >= in[2] or j < in[1] or j >= in[3]) continue;
                if (m.layers[0] == u and m.layers[1] == l and m.nets[0] == b and m.nets[1] == a) break true;
            } else false;
            taken += @intFromBool(own);
            if (!own) want[a * nets + b] += plateFf(l, u, 1e4);
        };
        for (fixture.Symmetry.all) |s| for ([_]bool{ false, true }) |path| {
            var n: ParasiticNetwork = .empty;
            defer n.deinit(gpa);
            try run(polys.items, &markers, s, fixture.offsets[1], bare, 0.0, path, &n);
            for (0..nets) |a| for (a + 1..nets) |b| {
                try testing.expectApproxEqAbs(want[a * nets + b], sum(&n, @intCast(a), @intCast(b)), 1e-9);
            };
        };
    }
    try testing.expect(taken > 1000);
}

test "a 45 degree capacitor takes its own area, less what metal between its plates hides" {
    // Oracle: by hand. Two 4 x 4 um plates on layers 0 and 3, and on layer 1
    // between them a right triangle of 2 um legs (2 um^2). A triangular
    // capacitor over the other half of its square takes 2 um^2 more off
    // the plates' 14; one mirrored in x shares a quarter of the square with
    // the metal, 1 um^2, and takes 1. Any other net's or layer's capacitor
    // there takes nothing.
    const plate = box(.{ 0, 0, 4_000, 4_000 });
    const triangle = [_][2]i64{ .{ 500, 500 }, .{ 2_500, 500 }, .{ 500, 2_500 } };
    const rest = [_][2]i64{ .{ 2_500, 500 }, .{ 2_500, 2_500 }, .{ 500, 2_500 } };
    const mirrored = [_][2]i64{ .{ 500, 500 }, .{ 2_500, 500 }, .{ 2_500, 2_500 } };
    const polys = [_]Poly{ .{ .layer = 0, .net = 0, .pts = &plate }, .{ .layer = 3, .net = 1, .pts = &plate }, .{ .layer = 1, .net = 2, .pts = &triangle } };
    const Row = struct { marker: Marker, um2: f64 };
    for ([_]Row{
        .{ .marker = .{ .pts = &rest, .layers = .{ 3, 0 }, .nets = .{ 1, 0 } }, .um2 = 12 },
        .{ .marker = .{ .pts = &mirrored, .layers = .{ 0, 3 }, .nets = .{ 0, 1 } }, .um2 = 13 },
        .{ .marker = .{ .pts = &plate, .layers = .{ 0, 3 }, .nets = .{ 0, 1 } }, .um2 = 0 },
        .{ .marker = .{ .pts = &plate, .layers = .{ 0, 3 }, .nets = .{ 1, 0 } }, .um2 = 14 },
        .{ .marker = .{ .pts = &plate, .layers = .{ 2, 0 }, .nets = .{ 1, 0 } }, .um2 = 14 },
    }) |row| for (fixture.Symmetry.all) |s| {
        var n: ParasiticNetwork = .empty;
        defer n.deinit(gpa);
        try run(&polys, &.{row.marker}, s, .{ 0, 0 }, bare, 0.0, false, &n);
        try testing.expectApproxEqAbs(plateFf(0, 3, row.um2 * 1e6), sum(&n, 0, 1), 1e-12);
        try testing.expectApproxEqRel(plateFf(0, 1, 2e6), sum(&n, 0, 2), 1e-12);
        try testing.expectApproxEqRel(plateFf(1, 3, 2e6), sum(&n, 1, 2), 1e-12);
    };
}

test "a capacitor takes its plates' fringe inside it and leaves the rest, the ground's and a third net's" {
    // Oracle: by hand. A 10 x 10 um plate on layer 2 over the middle of a
    // 40 um one on layer 0: outside the top plate each of its sides gives the
    // lower one a fringe of which the fraction 2/pi atan(x/d) lands within x
    // (d the gap, 700 nm), up to the reach of 4 thicknesses, 1.6 um. A
    // capacitor drawn as the top plate takes the plates' C alone; one 0.5 um
    // larger takes the fringe within 0.5 um too, sides only, as the engine
    // prices no corner; one past the reach takes all of it. The ground's
    // share, and what a wire of a third net on layer 2 couples to the lower
    // plate, stay as they were.
    const low = box(.{ -15_000, -15_000, 25_000, 25_000 });
    const top = box(.{ 0, 0, 10_000, 10_000 });
    const third = box(.{ 13_500, 0, 14_500, 10_000 });
    const polys = [_]Poly{ .{ .layer = 0, .net = 0, .pts = &low }, .{ .layer = 2, .net = 1, .pts = &top }, .{ .layer = 2, .net = 2, .pts = &third } };
    var whole: ParasiticNetwork = .empty;
    defer whole.deinit(gpa);
    try run(&polys, &.{}, fixture.Symmetry.all[0], .{ 0, 0 }, fringed, 4.0, false, &whole);
    const plate = plateFf(0, 2, 1e8);
    const fringe = sum(&whole, 0, 1) - plate;
    try testing.expect(fringe > 0.02 * plate);
    const lands = struct {
        fn of(x: f64) f64 {
            return std.math.atan(x / 700.0);
        }
    }.of;
    for ([_]i64{ 0, 500, 1_600, 3_000 }) |past| {
        const outline = box(.{ -past, -past, 10_000 + past, 10_000 + past });
        const within: f64 = @floatFromInt(@min(past, 1_600));
        for (fixture.Symmetry.all) |s| {
            var n: ParasiticNetwork = .empty;
            defer n.deinit(gpa);
            try run(&polys, &.{.{ .pts = &outline, .layers = .{ 2, 0 }, .nets = .{ 1, 0 } }}, s, .{ 0, 0 }, fringed, 4.0, false, &n);
            try testing.expectApproxEqAbs(fringe * (1.0 - lands(within) / lands(1_600)), sum(&n, 0, 1), 1e-9 * plate);
            for ([_][2]u32{ .{ 0, 0 }, .{ 1, 1 }, .{ 2, 2 }, .{ 0, 2 }, .{ 1, 2 } }) |pair| {
                try testing.expectApproxEqRel(sum(&whole, pair[0], pair[1]), sum(&n, pair[0], pair[1]), 1e-12);
            }
        }
    }
}

test "a capacitor under the pattern tables takes the plate's value over its area" {
    // Oracle: hand-summed from the tables' definition: an m2 square of 4 um
    // over an m1 plate couples 50 aF/um^2, so a capacitor over 2 x 4 um of it
    // takes 400 aF, and nothing else changes.
    var c = try fixture.Case.init(&.{ .{ .layer = 0, .net = 0, .r = .{ -2_000, -2_000, 6_000, 6_000 } }, .{ .layer = 2, .net = 1, .r = .{ 0, 0, 4_000, 4_000 } } }, &.{}, 3);
    defer c.deinit();
    const table: extract.pattern.Table = .{ .layer = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .width_nm = &.{ 100, 100 }, .area_af_um2 = &.{ 30, 20 }, .fringe_af_um = &.{ 40, 35 }, .end_af = &.{ 0, 0 }, .spacing_start = &.{ 0, 1, 2 }, .spacing_nm = &.{ 100, 100 }, .coupling_af_um = &.{ 80, 70 }, .shielded_af_um = &.{ 5, 6 }, .pair_upper = &.{1}, .pair_lower = &.{0}, .plate_af_um2 = &.{50}, .down_af_um = &.{12}, .up_af_um = &.{9}, .under_af_um = &.{22}, .corner_af = &.{0}, .corner_upper_af = &.{0}, .corner_lower_af = &.{0} };
    const half = box(.{ 0, 0, 2_000, 4_000 });
    var got: [2]ParasiticNetwork = @splat(.empty);
    defer for (&got) |*n| n.deinit(gpa);
    for (&got, 0..) |*n, with| {
        var m = try Marked.init((&[_]Marker{.{ .pts = &half, .layers = .{ 2, 0 }, .nets = .{ 1, 0 } }})[0..with], fixture.Symmetry.all[0], .{ 0, 0 });
        defer m.deinit();
        var refusal: extract.analytical.Refusal = .{};
        try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = fixture.params.stack(), .halo = 10.0, .grid = fixture.grid, .patterns = table, .capacitors = m.rows() }, n, &refusal);
    }
    try testing.expectApproxEqRel(0.4, sum(&got[0], 0, 1) - sum(&got[1], 0, 1), 1e-9);
    for ([_]u32{ 0, 1 }) |net| try testing.expectEqual(sum(&got[0], net, net), sum(&got[1], net, net));
}

test "a capacitor with a hole takes no area in it, and a skew one is refused by its layer" {
    // Oracle: by hand, 4 x 4 um plates under a marker with a 1 x 1 um hole
    // couple over the hole alone; a marker with an edge at another angle
    // holds no trapezoid, and the refusal names the marker's layer.
    const plate = box(.{ 0, 0, 4_000, 4_000 });
    const hole = [_][2]i64{ .{ 1_000, 1_000 }, .{ 1_000, 2_000 }, .{ 2_000, 2_000 }, .{ 2_000, 1_000 } };
    const polys = [_]Poly{ .{ .layer = 0, .net = 0, .pts = &plate }, .{ .layer = 1, .net = 1, .pts = &plate } };
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    const at: Marker = .{ .pts = &plate, .layers = .{ 1, 0 }, .nets = .{ 1, 0 } };
    var in = at;
    in.pts = &hole;
    try run(&polys, &.{ at, in }, fixture.Symmetry.all[0], .{ 0, 0 }, bare, 0.0, false, &n);
    try testing.expectApproxEqRel(plateFf(0, 1, 1e6), sum(&n, 0, 1), 1e-12);
    in.pts = &.{ .{ 0, 0 }, .{ 3_000, 0 }, .{ 3_000, 1_000 } };
    try testing.expectError(error.InvalidGeometry, run(&polys, &.{in}, fixture.Symmetry.all[0], .{ 0, 0 }, bare, 0.0, false, &n));
}

test "between two solved nets a capacitor joins the closed forms' coupling stands, and the rest is the solve's" {
    // Oracle: by hand. The closed forms couple nets 0 and 1 by 2 + 3 fF over
    // two pairs of nodes and nets 1 and 2 by 7; the solve reads 100 and 9.
    var closed: ParasiticNetwork = .empty;
    defer closed.deinit(gpa);
    var solved: ParasiticNetwork = .empty;
    defer solved.deinit(gpa);
    try closed.node_net.appendSlice(gpa, &.{ 0, 0, 1, 2 });
    try closed.node_layer.appendNTimes(gpa, conductors[0], 4);
    try closed.push(gpa, .at(0), .at(2), .coupling_cap, 2);
    try closed.push(gpa, .at(1), .at(2), .coupling_cap, 3);
    try closed.push(gpa, .at(2), .at(3), .coupling_cap, 7);
    try closed.push(gpa, .at(0), .ground, .ground_cap, 11);
    try solved.node_net.appendSlice(gpa, &.{ 0, 1, 2 });
    try solved.node_layer.appendNTimes(gpa, conductors[0], 3);
    try solved.push(gpa, .at(0), .ground, .ground_cap, 13);
    try solved.push(gpa, .at(0), .at(1), .coupling_cap, 100);
    try solved.push(gpa, .at(1), .at(2), .coupling_cap, 9);
    var m = try Marked.init(&.{.{ .pts = &box(.{ 0, 0, 10, 10 }), .layers = .{ 1, 0 }, .nets = .{ 1, 0 } }}, fixture.Symmetry.all[0], .{ 0, 0 });
    defer m.deinit();
    try extract.capacitors.keepClosedForm(gpa, m.rows(), &closed, &solved);
    try testing.expectEqualSlices(f64, &.{ 13, 5, 9 }, solved.value.items);
}
