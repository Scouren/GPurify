//! Sideways coupling with shapes in the gap (PEX-003): what the analytical
//! extraction gives each pair of nets against a walk along every lattice
//! line, and hand values where a neighbour covers part of the length.
//!
//! Contents: `thickness_nm`, `k`; helpers `lateral`, `perRun`; then the
//! tests.

const std = @import("std");
const testing = std.testing;
const extract = @import("extract");
const fixture = @import("../fixture.zig");
const Poly = fixture.Poly;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const gpa = testing.allocator;

const none = std.math.maxInt(u32);
const thickness_nm = 400.0;
const k = 3.9;

// ---- private ----

/// Every coupling of `polys` on layer 0, placed by `s` and `d`, into
/// `out[a * nets + b]`, `a < b`, fF; nothing couples past `reach` nm.
fn lateral(polys: []const Poly, s: fixture.Symmetry, d: [2]i64, reach: f64, nets: usize, out: []f64) !void {
    var c = try fixture.placed(polys, s, d);
    defer c.deinit();
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    var refusal: extract.analytical.Refusal = .{};
    const one = [1]f64{thickness_nm};
    try extract.analytical.extractInto(gpa, .{ .store = &c.store, .nets = &c.nets, .conductors = &.{@fromBackingInt(0)}, .global = &.{}, .vias = .{ .cut = &.{}, .connects = &.{} }, .stack = .{ .thickness_nm = &one, .height_nm = &.{1_000}, .sheet_res_ohm_sq = &.{0.1}, .area_cap_af_um2 = &.{0}, .fringe_cap_af_um = &.{0}, .dielectric_k = &.{k} }, .halo = reach / thickness_nm, .grid = fixture.grid }, &n, &refusal);
    @memset(out, 0.0);
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, v| {
        if (kind != .coupling_cap) continue;
        const a = n.node_net.items[@backingInt(from)];
        const b = n.node_net.items[@backingInt(to)];
        out[@min(a, b) * nets + @max(a, b)] += v;
    }
}

/// `ε₀ εr t · L / S`, fF.
fn perRun(run: f64, gap: f64) f64 {
    return 8.8541878128 * k * thickness_nm / 1e3 * run / gap / 1e3;
}

test "a sidewall couples to the first shape along every line, on random layouts" {
    // Oracle: the definition, walked along every row and column of the
    // lattice the boxes stand on: from a square with an empty one beside
    // it, the next occupied square is the shape faced, over one lattice
    // step of run, when it is another net's and within reach. Boxes touch
    // only within a net (abutting ones are one region); every fifth joins
    // the net before, so a net's own metal hides too.
    const side = 72;
    const reach = 12;
    for (0..4) |seed| {
        var prng: std.Random.DefaultPrng = .init(0x6661_6365 + seed);
        const r = prng.random();
        var at: [side][side]u32 = @splat(@splat(none));
        var polys: std.ArrayList(Poly) = .empty;
        defer polys.deinit(gpa);
        var rings: std.ArrayList([4][2]i64) = .empty;
        defer rings.deinit(gpa);
        var nets: u32 = 0;
        for (0..400) |_| {
            const x = r.uintLessThan(usize, side - 1);
            const y = r.uintLessThan(usize, side - 1);
            const long = 1 + r.uintLessThan(usize, 20);
            const wide = 1 + r.uintLessThan(usize, 3);
            const flip = r.boolean();
            const x1: usize = @min(x + if (flip) long else wide, side);
            const y1: usize = @min(y + if (flip) wide else long, side);
            const free = for (y -| 1..@min(y1 + 1, side)) |j| {
                if (!std.mem.allEqual(u32, at[j][x -| 1..@min(x1 + 1, side)], none)) break false;
            } else true;
            if (!free) continue;
            const net = if (nets % 5 == 4) polys.items[polys.items.len - 1].net else nets;
            nets += 1;
            for (y..y1) |j| @memset(at[j][x..x1], net);
            try rings.append(gpa, .{ .{ @intCast(100 * x), @intCast(100 * y) }, .{ @intCast(100 * x1), @intCast(100 * y) }, .{ @intCast(100 * x1), @intCast(100 * y1) }, .{ @intCast(100 * x), @intCast(100 * y1) } });
            try polys.append(gpa, .{ .layer = 0, .net = net, .pts = &.{} });
        }
        for (polys.items, rings.items) |*p, *ring| p.pts = ring;
        try testing.expect(polys.items.len > 60);
        const want = try gpa.alloc(f64, 2 * nets * nets);
        defer gpa.free(want);
        const got = want[nets * nets ..];
        @memset(want, 0.0);
        for (0..side) |line| for ([2]bool{ false, true }) |column| {
            var last: u32 = none;
            var end: usize = 0;
            for (0..side) |i| {
                const net = if (column) at[i][line] else at[line][i];
                if (net == none) continue;
                if (last != none and net != last and i > end and i - end <= reach) {
                    want[@min(net, last) * nets + @max(net, last)] += perRun(100, @floatFromInt(100 * (i - end)));
                }
                last = net;
                end = i + 1;
            }
        };
        for (fixture.Symmetry.all) |s| {
            try lateral(polys.items, s, fixture.offsets[1], reach * 100, nets, got);
            for (want[0 .. nets * nets], got) |w, g| try testing.expectApproxEqAbs(w, g, 1e-9);
        }
    }
}

test "a neighbour covering part of the length lets the rest through to the next" {
    // Oracle: by hand. Wire 0 is 10 um by 0.2; wire 1, 0.2 um above it,
    // spans x from 2 to 5 um; wire 2, 0.6 um above wire 0 and 10 um long,
    // sees wire 0 over the 7 um that 1 leaves and wire 1 over its 3.
    // Moving 1 onto net 0, or onto 2, leaves 0 to 2 the same 7 um plus, for
    // 2's own piece, its 3 um at 0.2.
    const low = [_][2]i64{ .{ 0, 0 }, .{ 10_000, 0 }, .{ 10_000, 200 }, .{ 0, 200 } };
    const mid = [_][2]i64{ .{ 2_000, 400 }, .{ 5_000, 400 }, .{ 5_000, 600 }, .{ 2_000, 600 } };
    const top = [_][2]i64{ .{ 0, 800 }, .{ 10_000, 800 }, .{ 10_000, 1_000 }, .{ 0, 1_000 } };
    const past = perRun(7_000, 600);
    const near = perRun(3_000, 200);
    const cases = [_]struct { u32, [3]f64 }{ .{ 1, .{ near, past, near } }, .{ 0, .{ 0, past + near, 0 } }, .{ 2, .{ 0, past + near, 0 } } };
    for (cases) |case| for (fixture.Symmetry.all) |s| {
        var got: [9]f64 = undefined;
        try lateral(&.{ .{ .layer = 0, .net = 0, .pts = &low }, .{ .layer = 0, .net = case[0], .pts = &mid }, .{ .layer = 0, .net = 2, .pts = &top } }, s, .{ 0, 0 }, 4_000, 3, &got);
        for ([3]usize{ 1, 2, 5 }, case[1]) |i, want| try testing.expectApproxEqAbs(want, got[i], 1e-12);
    };
}
