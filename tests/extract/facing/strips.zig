//! A sidewall's fringe shared with its neighbour and the metal over and
//! under it (PEX-003): what the analytical extraction gives on random
//! layouts of three layers against a walk outward from every unit of
//! sidewall, on wires against numbers worked from the forms elsewhere,
//! and on a side alone against the deck's own fringe.
//!
//! Contents: `stack`, `Lattice`; helpers `couplings`, `within`, `on`, `ringOf`,
//! `lands`, `one`, `two`, `walk`; then the tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const Poly = fixture.Poly;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

const none = std.math.maxInt(u32);
const layers = 3;
const height = [layers]f64{ 1_376.1, 2_006.1, 2_786.1 };
const thickness = [layers]f64{ 360, 360, 810 };
const k = [layers]f64{ 4.5, 4.2, 4.1 };
const area = [layers]f64{ 25.78, 17.5, 12.37 };
const fringe = [layers]f64{ 40.57, 37.76, 40.99 };
const stack: extract.Stack = .{ .thickness_nm = &thickness, .height_nm = &height, .sheet_res_ohm_sq = &.{ 0.1, 0.1, 0.1 }, .area_cap_af_um2 = &area, .fringe_cap_af_um = &fringe, .dielectric_k = &k };
const halo = 4.0;
const e0 = 8.8541878128;

/// The nets on each unit square, `at[line][layer][x]`.
const Lattice = struct {
    side: usize,
    unit_um: f64,
    at: []const [layers][]const u32,

    fn net(l: Lattice, layer: usize, i: usize, line: usize, column: bool) u32 {
        return if (column) l.at[i][layer][line] else l.at[line][layer][i];
    }
};

// ---- private ----

/// Per pair of nets the coupling and per net the ground C of `polys`, fF:
/// `out[a * nets + b]`, `a < b`, and `out[a * nets + a]`.
fn couplings(polys: []const Poly, s: fixture.Symmetry, d: [2]i64, nets: usize, out: []f64) !void {
    try within(halo, polys, s, d, nets, out);
}

/// `couplings` under a `coupling_halo` of `far`.
fn within(far: f64, polys: []const Poly, s: fixture.Symmetry, d: [2]i64, nets: usize, out: []f64) !void {
    try on(stack, far, polys, s, d, nets, out);
}

/// `within` on the layers of `process`.
fn on(process: extract.Stack, far: f64, polys: []const Poly, s: fixture.Symmetry, d: [2]i64, nets: usize, out: []f64) !void {
    var c = try fixture.placed(polys, s, d);
    defer c.deinit();
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    var refusal: extract.analytical.Refusal = .{};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = &.{ @fromBackingInt(0), @fromBackingInt(1), @fromBackingInt(2) }, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = process, .halo = far, .grid = fixture.grid }, &n, &refusal);
    @memset(out, 0.0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap and kind != .ground_cap) continue;
        const a = n.node_net.items[@backingInt(from)];
        const b = if (kind == .ground_cap) a else n.node_net.items[@backingInt(to)];
        out[@min(a, b) * nets + @max(a, b)] += v;
    }
}

/// The rectangle of lattice corners `r`, counter-clockwise, nm.
fn ringOf(unit: i64, r: [4]usize) [4][2]i64 {
    var at: [4]i64 = undefined;
    for (&at, r) |*v, c| v.* = unit * @as(i64, @intCast(c));
    return .{ .{ at[0], at[1] }, .{ at[2], at[1] }, .{ at[2], at[3] }, .{ at[0], at[3] } };
}

/// `2/π atan`, and wire_fringe.zig's forms over ε for one side, `up` the plane
/// above when there is one: `{ to the plane at h, whole coupling }`.
fn lands(x: f64, h: f64) f64 {
    return 2.0 / std.math.pi * std.math.atan(x / h);
}

fn one(s: f64, h: f64, t: f64, w: f64) [2]f64 {
    const p = std.math.pow;
    const x = s / h;
    const ground = 0.593 / @exp(2.45 / x) + 1.29 * p(f64, 1.0 + 27.6 / x, -0.219) * p(f64, h / t, -0.0927);
    const side = t / s / @exp(0.0546 * x) + 1.3 / (1.0 + 5.33 * s / w) + 0.868 * p(f64, 1.0 + s / w, -0.235) / @exp(0.644 * x);
    return .{ ground, side };
}

fn two(s: f64, h: f64, t: f64, w: f64) [2]f64 {
    const p = std.math.pow;
    const ground = 1.04 * p(f64, 1.0 + 2.1 * h / s, -0.694) * p(f64, h / t, -0.153);
    const across = 1.02 * s / (2.0 * h + t);
    const side = t / s / @exp(across * across) + 1.54 * p(f64, 1.0 + s / w, -0.364) / @exp(1.38 * s / h);
    return .{ ground, side };
}

/// Adds, for every unit of sidewall seen along `line`, what it couples to
/// and leaves the ground, aF, by walking outward a unit at a time.
fn walk(l: Lattice, line: usize, column: bool, width: []const f64, nets: usize, out: []f64) void {
    const u = l.unit_um;
    for (0..layers) |m| {
        const h = height[m] / 1e3;
        const t = thickness[m] / 1e3;
        const scale = e0 * k[m] * u;
        const ratio = fringe[m] / (e0 * k[m] * 1.4 * std.math.pow(f64, t / h, 0.222));
        const reach: usize = @trunc(halo * t / u + 1e-9);
        for (0..l.side) |i| for ([2]bool{ false, true }) |down| {
            const own = l.net(m, i, line, column);
            if (own == none) continue;
            const last: usize = if (down) i else l.side - 1 - i;
            if (last > 0 and l.net(m, if (down) i - 1 else i + 1, line, column) != none) continue;
            // How far to the neighbour, in units; the walk stops there.
            var gap: usize = 1;
            while (gap <= last and gap <= reach and l.net(m, if (down) i - gap else i + gap, line, column) == none) gap += 1;
            const other = if (gap <= last and gap <= reach + 1) l.net(m, if (down) i - gap else i + gap, line, column) else none;
            const s = @as(f64, @floatFromInt(gap - 1)) * u;
            // In the last tenth of the reach a neighbour counts less, linearly to nothing.
            const far = halo * t;
            const near = if (other == none) 0.0 else if (s < 0.9 * far) 1.0 else 10.0 - 10.0 * s / far;
            const to_ground = &out[own * nets + own];
            for (1..reach + 1) |x| {
                if (other != none and x >= gap) break;
                const cell = if (x > last) null else if (down) i - x else i + x;
                var low: u32 = none;
                var d = h;
                var high: u32 = none;
                var over: f64 = 0.0;
                if (cell) |c| {
                    for (0..m) |b| if (l.net(b, c, line, column) != none) {
                        low = l.net(b, c, line, column);
                        d = h - (height[b] + thickness[b]) / 1e3;
                    };
                    var b: usize = layers;
                    while (b > m + 1) {
                        b -= 1;
                        if (l.net(b, c, line, column) == none) continue;
                        high = l.net(b, c, line, column);
                        over = height[b] / 1e3 - h - t;
                    }
                }
                const from = @as(f64, @floatFromInt(x - 1)) * u;
                const planes = [2]f64{ d, over };
                for (planes, [2]u32{ low, high }, 0..) |plane, taker, q| {
                    if (q == 1 and high == none) continue;
                    const cap = ratio * 1.4 * std.math.pow(f64, t / plane, 0.222);
                    const open = if (high != none) two(1e12, plane, t, 1.0)[0] else cap;
                    const faced = if (high != none) two(s, plane, t, 1.0)[0] else one(s, plane, t, 1.0)[0];
                    const mean = (1.0 - near) * @min(cap, open) + if (near == 0.0) 0.0 else near * @min(cap, faced) / lands(s, plane);
                    const share = scale * mean * (lands(from + u, plane) - lands(from, plane));
                    if (taker == none) to_ground.* += share else if (taker != own) out[@min(own, taker) * nets + @max(own, taker)] += share;
                }
                if (other != none and other != own) {
                    const w = @min(width[own], halo * t);
                    const c = if (high == none) one(s, d, t, w)[1] else (two(s, d, t, w)[1] + two(s, over, t, w)[1]) / 2.0;
                    out[@min(own, other) * nets + @max(own, other)] += near * scale * c / 2.0 * u / s;
                }
            }
            const walked = if (other == none) @as(f64, @floatFromInt(reach)) * u else s;
            to_ground.* += (1.0 - near) * fringe[m] * u * (1.0 - lands(walked, h));
        };
    }
}

test "a sidewall's fringe is shared as the forms say, on random layouts of three layers" {
    // Oracle: the definition walked outward from every unit of sidewall,
    // with the forms written out again here, plus the plates
    // counted square by square. Every box is a net of its own and none
    // touch on a layer, so a region is its rectangle.
    const side = 40;
    const unit: i64 = 90; // nm: every halo below ends on the lattice
    const unit_um = 0.09;
    for (0..3) |seed| {
        var prng: std.Random.DefaultPrng = .init(0x6672_696e + seed);
        const r = prng.random();
        var cells: [side][layers][side]u32 = @splat(@splat(@splat(none)));
        var polys: std.ArrayList(Poly) = .empty;
        defer polys.deinit(gpa);
        var rings: std.ArrayList([4][2]i64) = .empty;
        defer rings.deinit(gpa);
        var width: std.ArrayList(f64) = .empty;
        defer width.deinit(gpa);
        for (0..180) |i| {
            const m = i % layers;
            const long = 1 + r.uintLessThan(usize, 16);
            const wide = 1 + r.uintLessThan(usize, 3);
            const flip = r.boolean();
            const x = r.uintLessThan(usize, side - 1);
            const y = r.uintLessThan(usize, side - 1);
            const x1: usize = @min(x + if (flip) long else wide, side);
            const y1: usize = @min(y + if (flip) wide else long, side);
            const free = for (y -| 1..@min(y1 + 1, side)) |j| {
                if (!std.mem.allEqual(u32, cells[j][m][x -| 1..@min(x1 + 1, side)], none)) break false;
            } else true;
            if (!free) continue;
            for (y..y1) |j| @memset(cells[j][m][x..x1], @intCast(polys.items.len));
            try rings.append(gpa, ringOf(unit, .{ x, y, x1, y1 }));
            try polys.append(gpa, .{ .layer = @intCast(m), .net = @intCast(polys.items.len), .pts = &.{} });
            try width.append(gpa, @as(f64, @floatFromInt(@min(x1 - x, y1 - y))) * unit_um);
        }
        for (polys.items, rings.items) |*p, *ring| p.pts = ring;
        const nets = polys.items.len;
        try testing.expect(nets > 40);
        const want = try gpa.alloc(f64, 2 * nets * nets);
        defer gpa.free(want);
        const got = want[nets * nets ..];
        @memset(want, 0.0);
        var at: [side][layers][]const u32 = undefined;
        for (&at, &cells) |*row, *c| for (row, c) |*slice, *line| {
            slice.* = line;
        };
        const lattice: Lattice = .{ .side = side, .unit_um = unit_um, .at = &at };
        for (0..side) |line| for ([2]bool{ false, true }) |column| walk(lattice, line, column, width.items, nets, want);
        const square = unit_um * unit_um;
        for (cells) |line| for (0..side) |x| {
            var below: ?usize = null;
            for (0..layers) |m| {
                const a = line[m][x];
                if (a == none) continue;
                defer below = m;
                const b = below orelse {
                    want[a * nets + a] += area[m] * square;
                    continue;
                };
                const o = line[b][x];
                want[@min(a, o) * nets + @max(a, o)] += e0 * k[b] * square / ((height[m] - height[b] - thickness[b]) / 1e3);
            }
        };
        for (fixture.Symmetry.all) |s| {
            try couplings(polys.items, s, fixture.offsets[1], nets, got);
            for (want[0 .. nets * nets], got) |w, g| try testing.expectApproxEqAbs(w / 1e3, g, 1e-9);
        }
    }
}

test "ten wires over the substrate read the forms' numbers" {
    // Oracle: worked outside this code (Python): met1 of sky130 0.14 um wide at a 0.14 um gap,
    // k 4.5, the middle wire's nearest coupling and ground C per um of a
    // 100 um run.
    var polys: [10]Poly = undefined;
    var rings: [10][4][2]i64 = undefined;
    for (&polys, &rings, 0..) |*p, *ring, i| {
        const x = @as(i64, @intCast(i)) * 280;
        ring.* = .{ .{ x, 0 }, .{ x + 140, 0 }, .{ x + 140, 100_000 }, .{ x, 100_000 } };
        p.* = .{ .layer = 0, .net = @intCast(i), .pts = ring };
    }
    var got: [100]f64 = undefined;
    try couplings(&polys, fixture.Symmetry.all[0], .{ 0, 0 }, 10, &got);
    // A run's two ends are a wire's own: 0.14 um of each at the full fringe.
    const ends = 2 * 0.14 * 40.57;
    try testing.expectApproxEqAbs(137.593, got[5 * 10 + 6] * 1e3 / 100, 0.05);
    try testing.expectApproxEqAbs(30.200, (got[5 * 10 + 5] * 1e3 - ends) / 100, 0.05);
    try testing.expectEqual(@as(f64, 0.0), got[5 * 10 + 7]);
}

test "a shape with nothing near it keeps the deck's own ground C" {
    // Oracle: `area_cap · A + fringe_cap · P` by hand, on each layer.
    for (0..layers) |m| {
        const ring = [_][2]i64{ .{ 0, 0 }, .{ 3_000, 0 }, .{ 3_000, 700 }, .{ 0, 700 } };
        var got: [1]f64 = undefined;
        try couplings(&.{.{ .layer = @intCast(m), .net = 0, .pts = &ring }}, fixture.Symmetry.all[0], .{ 0, 0 }, 1, &got);
        try testing.expectApproxEqAbs((area[m] * 2.1 + fringe[m] * 7.4) / 1e3, got[0], 1e-12);
    }
}

test "nothing jumps as a neighbour leaves the reach" {
    // Oracle: continuity. A met1 wire, bare or under a met2 plate, and a
    // neighbour that moves out past its reach, 1.44 um, by 1 nm at a time:
    // no step changes the wire's total by more than 0.1 %, the coupling
    // falls to nothing, and past the reach the total is the lone wire's.
    const wire = [_][2]i64{ .{ 0, 0 }, .{ 10_000, 0 }, .{ 10_000, 140 }, .{ 0, 140 } };
    const plate = [_][2]i64{ .{ -4_000, -4_000 }, .{ 14_000, -4_000 }, .{ 14_000, 6_000 }, .{ -4_000, 6_000 } };
    for ([_]usize{ 2, 3 }) |shapes| {
        var before: ?f64 = null;
        var gap: i64 = 1_400;
        while (gap <= 1_445) : (gap += 1) {
            const y = 140 + gap;
            const beside = [_][2]i64{ .{ 0, y }, .{ 10_000, y }, .{ 10_000, y + 140 }, .{ 0, y + 140 } };
            const polys = [_]Poly{ .{ .layer = 0, .net = 0, .pts = &wire }, .{ .layer = 0, .net = 1, .pts = &beside }, .{ .layer = 1, .net = 2, .pts = &plate } };
            var got: [9]f64 = undefined;
            try couplings(polys[0..shapes], fixture.Symmetry.all[0], .{ 0, 0 }, 3, &got);
            const total = got[0] + got[1] + got[2];
            if (before) |was| try testing.expect(@abs(total / was - 1.0) < 1e-3);
            before = total;
            if (gap == 1_400) try testing.expect(got[1] > 0.0);
            if (gap < 1_440) continue;
            try testing.expectApproxEqAbs(0.0, got[1], 1e-12);
            var alone: [9]f64 = undefined;
            try couplings(&.{ polys[0], .{ .layer = 1, .net = if (shapes == 3) 2 else 1, .pts = if (shapes == 3) &plate else &.{ .{ 90_000, 0 }, .{ 91_000, 0 }, .{ 91_000, 500 }, .{ 90_000, 500 } } } }, fixture.Symmetry.all[0], .{ 0, 0 }, 3, &alone);
            try testing.expectApproxEqAbs(alone[0] + alone[2], total, 1e-12);
        }
    }
}

test "the fade moves a wire's total by less than a twentieth" {
    // Oracle: the same wire under four times the reach, where the neighbour
    // counts whole. The middle of three wires on each of sky130's lower
    // metals under the shipped decks' `coupling_halo` of ten thicknesses: up
    // to nine tenths of that nothing changes, coupling or ground, and at the
    // end of it the total by 4.6 % at most (met1), as far as the deck's
    // fringe of a lone wire stands from that of a wire with far neighbours.
    var most: f64 = 0;
    for (0..layers) |layer| for (3..11) |tenth| {
        const reach: i64 = @round(10 * thickness[layer]);
        const width: i64 = if (layer == 2) 300 else 140;
        const pitch = width + @divFloor(reach * @as(i64, @intCast(tenth)), 10);
        var rings: [3][4][2]i64 = undefined;
        var polys: [3]Poly = undefined;
        for (&rings, &polys, 0..) |*r, *p, i| {
            const y = pitch * @as(i64, @intCast(i));
            r.* = .{ .{ 0, y }, .{ 50_000, y }, .{ 50_000, y + width }, .{ 0, y + width } };
            p.* = .{ .layer = @intCast(layer), .net = @intCast(i), .pts = r };
        }
        var total: [2]f64 = undefined;
        var facing: [2]f64 = undefined;
        for (&total, &facing, [2]f64{ 10, 40 }) |*t, *f, far| {
            var got: [9]f64 = undefined;
            try within(far, &polys, fixture.Symmetry.all[0], .{ 0, 0 }, 3, &got);
            t.* = got[4] + got[1] + got[5];
            f.* = got[1];
        }
        const off = @abs(total[0] / total[1] - 1.0);
        if (tenth <= 9) {
            try testing.expect(off < 1e-12);
            try testing.expectApproxEqRel(facing[1], facing[0], 1e-12);
        }
        most = @max(most, off);
    };
    try testing.expect(most > 0.03 and most < 0.05);
}

test "two wires alone couple as their field at every gap inside the reach" {
    // Oracle: the exact two-dimensional field of two wires over a plane
    // (tools/wire_fringe_fit.py pair, which gives the coupling over eps; the
    // same to 1e-4 on twice the panels). Met1 of sky130 and
    // Metal1 of gf180mcu, 0.5 um wide and 50 um long, at the gaps of JKU's
    // bench, 0.2 to 3.2 um, of a reach of 3.6 and 5.5 um. Within the
    // largest error the forms state, 12 %.
    var gf180: extract.Stack = stack;
    gf180.thickness_nm = &.{ 550, 1, 1 };
    gf180.height_nm = &.{ 1_230, 90_000, 95_000 };
    gf180.area_cap_af_um2 = &.{ 29.304, 1, 1 };
    gf180.fringe_cap_af_um = &.{ 39.431, 1, 1 };
    gf180.dielectric_k = &.{ 4.0, 4.0, 4.0 };
    const gaps = [_]i64{ 200, 400, 800, 1_600, 3_200 };
    const field = [2][gaps.len]f64{ .{ 3.2728, 1.9786, 1.1626, 0.6168, 0.2677 }, .{ 4.2153, 2.4429, 1.3847, 0.7149, 0.3047 } };
    for ([_]extract.Stack{ stack, gf180 }, field) |process, want| for (gaps, want) |gap, over_eps| {
        const a = [_][2]i64{ .{ 0, 0 }, .{ 50_000, 0 }, .{ 50_000, 500 }, .{ 0, 500 } };
        const b = [_][2]i64{ .{ 0, 500 + gap }, .{ 50_000, 500 + gap }, .{ 50_000, 1_000 + gap }, .{ 0, 1_000 + gap } };
        var got: [4]f64 = undefined;
        try on(process, 10, &.{ .{ .layer = 0, .net = 0, .pts = &a }, .{ .layer = 0, .net = 1, .pts = &b } }, fixture.Symmetry.all[0], .{ 0, 0 }, 2, &got);
        const exact = over_eps * e0 * process.dielectric_k[0] * 50.0 / 1e3;
        errdefer std.debug.print("gap {d}: {d:.4} fF, the field's {d:.4}\n", .{ gap, got[1], exact });
        try testing.expectApproxEqRel(exact, got[1], 0.12);
    };
}

test "a coupling is the same seen from either wire" {
    // Oracle: symmetry of a capacitance matrix. A narrow and a wide wire
    // under half a plate, with the nets' numbers exchanged and the drawing
    // mirrored: the same coupling, and each wire its own ground C.
    const narrow = [_][2]i64{ .{ 0, 0 }, .{ 5_000, 0 }, .{ 5_000, 140 }, .{ 0, 140 } };
    const wide = [_][2]i64{ .{ 1_000, 440 }, .{ 7_000, 440 }, .{ 7_000, 1_640 }, .{ 1_000, 1_640 } };
    const plate = [_][2]i64{ .{ 2_000, -1_000 }, .{ 4_000, -1_000 }, .{ 4_000, 3_000 }, .{ 2_000, 3_000 } };
    var want: [9]f64 = undefined;
    try couplings(&.{ .{ .layer = 0, .net = 0, .pts = &narrow }, .{ .layer = 0, .net = 1, .pts = &wide }, .{ .layer = 1, .net = 2, .pts = &plate } }, fixture.Symmetry.all[0], .{ 0, 0 }, 3, &want);
    try testing.expect(want[1] > 0.0);
    for (fixture.Symmetry.all) |s| {
        var got: [9]f64 = undefined;
        try couplings(&.{ .{ .layer = 0, .net = 0, .pts = &wide }, .{ .layer = 0, .net = 1, .pts = &narrow }, .{ .layer = 1, .net = 2, .pts = &plate } }, s, .{ 0, 0 }, 3, &got);
        for ([_][2]usize{ .{ 1, 1 }, .{ 0, 4 }, .{ 4, 0 }, .{ 2, 5 }, .{ 5, 2 } }) |at| try testing.expectApproxEqAbs(want[at[0]], got[at[1]], 1e-12);
    }
}
