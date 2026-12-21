//! The path debug (report E40) on hand-solved networks and on random ones
//! held to the laws a resistance's explanation must obey: the path's
//! shares sum to the effective resistance a different solver (the probe's
//! Kron elimination and Cholesky inverse) reports, the layer rows do too,
//! the path is a connected chain between the endpoints, and it is the
//! shortest one a brute-force all-pairs search finds.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const common = @import("common.zig");
const gpa = common.gpa;
const erc = check.erc;
const debug = erc.debug;
const Debug = debug.Debug;
const Network = debug.Network;
const Ohms = check.report.Ohms;

/// A hand network: node `i` at `(1000 i, 7 i^2)` (distinct points) on
/// polygon `i`; edges `(from, to, ohms, layer)`.
const Hand = struct {
    at: []geom.Point,
    poly: []geom.PolyId,
    from: []u32,
    to: []u32,
    ohms: []Ohms,
    layer: []geom.LayerId,

    fn init(nodes: u32, edges: []const [4]f64) !Hand {
        const h: Hand = .{
            .at = try gpa.alloc(geom.Point, nodes),
            .poly = try gpa.alloc(geom.PolyId, nodes),
            .from = try gpa.alloc(u32, edges.len),
            .to = try gpa.alloc(u32, edges.len),
            .ohms = try gpa.alloc(Ohms, edges.len),
            .layer = try gpa.alloc(geom.LayerId, edges.len),
        };
        for (h.at, h.poly, 0..) |*p, *q, i| {
            const v: i64 = @intCast(i);
            p.* = .{ .x = 1000 * v, .y = 7 * v * v };
            q.* = @fromBackingInt(@as(u32, @intCast(i)));
        }
        for (edges, 0..) |e, i| {
            h.from[i] = @intFromFloat(e[0]);
            h.to[i] = @intFromFloat(e[1]);
            h.ohms[i] = .{ .raw = e[2] };
            h.layer[i] = @fromBackingInt(@as(u16, @intFromFloat(e[3])));
        }
        return h;
    }

    fn deinit(h: *Hand) void {
        gpa.free(h.at);
        gpa.free(h.poly);
        gpa.free(h.from);
        gpa.free(h.to);
        gpa.free(h.ohms);
        gpa.free(h.layer);
    }

    fn view(h: *const Hand) Network {
        return .{ .at = h.at, .poly = h.poly, .from = h.from, .to = h.to, .ohms = h.ohms, .layer = h.layer };
    }

    /// The edges as `oneRowNetwork` takes them; the caller frees them.
    fn triples(h: *const Hand) ![]const [3]f64 {
        const t = try gpa.alloc([3]f64, h.from.len);
        for (t, h.from, h.to, h.ohms) |*e, p, q, r| e.* = .{ @floatFromInt(p), @floatFromInt(q), r.raw };
        return t;
    }

    /// Floyd-Warshall's least series resistance from `a` to `b`.
    fn shortest(h: *const Hand, a: u32, b: u32) !f64 {
        const n = h.at.len;
        const d = try gpa.alloc(f64, n * n);
        defer gpa.free(d);
        @memset(d, std.math.inf(f64));
        for (0..n) |i| d[i * n + i] = 0.0;
        for (h.from, h.to, h.ohms) |p, q, r| {
            d[p * n + q] = @min(d[p * n + q], r.raw);
            d[q * n + p] = @min(d[q * n + p], r.raw);
        }
        for (0..n) |m| for (0..n) |i| for (0..n) |j| {
            d[i * n + j] = @min(d[i * n + j], d[i * n + m] + d[m * n + j]);
        };
        return d[a * n + b];
    }
};

// ---- private ----

/// A finding head reporting `ohms`, no heat map.
fn head(ohms: f64) debug.path.Head {
    return .{ .rule = common.rule(1), .reported = .{ .raw = ohms }, .pitch = 0 };
}

/// Rust's in-file xorshift, a draw in `lo ..= hi`.
fn draw(state: *u64, lo: i64, hi: i64) u32 {
    state.* ^= state.* << 13;
    state.* ^= state.* >> 7;
    state.* ^= state.* << 17;
    return @intCast(lo + @as(i64, @intCast(state.* % @as(u64, @intCast(hi - lo + 1)))));
}

test "a series chain's path is the chain and each layer is its own resistor" {
    // Oracle: closed form. Three resistors in series, 1, 2 and 3 ohms on
    // three layers: the only path, each step on its own resistor's layer
    // sharing its own resistance, and each layer's row its resistor, 6
    // ohms in all.
    var n = try Hand.init(4, &.{ .{ 0, 1, 1.0, 10 }, .{ 1, 2, 2.0, 11 }, .{ 2, 3, 3.0, 12 } });
    defer n.deinit();
    var out: Debug = .{};
    defer out.deinit(gpa);
    var work: debug.path.Work = .{};
    defer work.deinit(gpa);
    try debug.path.pairInto(gpa, n.view(), .{ 0, 3 }, head(6.0), &work, &out);
    try testing.expectEqual(1, out.len());
    try testing.expectApproxEqAbs(6.0, out.solved.items[0].raw, 1e-12);
    const segs = out.segmentsOf(0);
    try testing.expectEqual(3, segs.end - segs.start);
    for ([_]f64{ 1, 2, 3 }, [_]u16{ 10, 11, 12 }, segs.start..segs.end) |want, layer, s| {
        try testing.expectEqual(layer, @backingInt(out.seg_layer.items[s]));
        try testing.expectApproxEqAbs(want, out.seg_ohms.items[s].raw, 1e-12);
        try testing.expectApproxEqAbs(want, out.seg_share.items[s].raw, 1e-12);
    }
    const rows = out.layersOf(0);
    try testing.expectEqual(3, rows.end - rows.start);
    for ([_]u16{ 10, 11, 12 }, [_]f64{ 1, 2, 3 }, rows.start..rows.end) |layer, want, r| {
        try testing.expectEqual(layer, @backingInt(out.row_layer.items[r]));
        try testing.expectApproxEqAbs(want, out.row_ohms.items[r].raw, 1e-12);
    }
}

test "a bridged ladder takes its cheaper rail and splits by power" {
    // Oracle: hand-solved nodal equations. Rails a-1-b (1 + 1 ohm, layer 1)
    // and a-2-b (2 + 2 ohm, layer 2), rung 1-2 (1 ohm, layer 3), 1 A in at
    // a, b grounded: v1 = v2 = v(a)/2 and 1.5 v(a) - v1 - v2/2 = 1, so
    // v(a) = 4/3 ohm and the rung carries nothing. The least resistive path
    // is the 2-ohm rail, sharing 2/3 and 2/3; layer 1 dissipates
    // 2 (2/3)^2 = 8/9, layer 2 2 (1/3)^2 2 = 4/9, the rung 0.
    var n = try Hand.init(4, &.{ .{ 0, 1, 1.0, 1 }, .{ 1, 3, 1.0, 1 }, .{ 0, 2, 2.0, 2 }, .{ 2, 3, 2.0, 2 }, .{ 1, 2, 1.0, 3 } });
    defer n.deinit();
    var out: Debug = .{};
    defer out.deinit(gpa);
    var work: debug.path.Work = .{};
    defer work.deinit(gpa);
    try debug.path.pairInto(gpa, n.view(), .{ 0, 3 }, head(4.0 / 3.0), &work, &out);
    try testing.expectApproxEqAbs(4.0 / 3.0, out.solved.items[0].raw, 1e-12);
    const segs = out.segmentsOf(0);
    try testing.expectEqual(2, segs.end - segs.start);
    try testing.expectEqual(n.at[0], out.seg_from.items[segs.start]);
    try testing.expectEqual(n.at[1], out.seg_to.items[segs.start]);
    try testing.expectEqual(n.at[3], out.seg_to.items[segs.start + 1]);
    for (segs.start..segs.end) |s| try testing.expectApproxEqAbs(2.0 / 3.0, out.seg_share.items[s].raw, 1e-12);
    const rows = out.layersOf(0);
    try testing.expectEqual(3, rows.end - rows.start);
    for ([_]f64{ 8.0 / 9.0, 4.0 / 9.0, 0.0 }, rows.start..rows.end) |want, r| try testing.expectApproxEqAbs(want, out.row_ohms.items[r].raw, 1e-12);
}

test "the heat map along a chain is the series resistance and zero at the origin" {
    // Oracle: closed form; a node outside the origin's component (6) is
    // left out. Chain 0-1-2-3 of 1, 2, 3 ohms: 0, 1, 3, 6 from node 0; the
    // second arm 0-4-5 of 5 and 5 ohms: 5 and 10.
    var n = try Hand.init(7, &.{ .{ 0, 1, 1.0, 1 }, .{ 1, 2, 2.0, 1 }, .{ 2, 3, 3.0, 1 }, .{ 0, 4, 5.0, 1 }, .{ 4, 5, 5.0, 1 } });
    defer n.deinit();
    var out: Debug = .{};
    defer out.deinit(gpa);
    var work: debug.path.Work = .{};
    defer work.deinit(gpa);
    try debug.path.pairInto(gpa, n.view(), .{ 0, 3 }, head(6.0), &work, &out);
    try debug.path.heatInto(gpa, n.view(), 0, &.{ 0, 1, 2, 3, 6 }, &work, &out);
    const heat = out.heatOf(0);
    try testing.expectEqual(4, heat.end - heat.start);
    for ([_]f64{ 0, 1, 3, 6 }, heat.start..heat.end) |want, h| try testing.expectApproxEqAbs(want, out.heat_ohms.items[h].raw, 1e-12);
    try debug.path.heatInto(gpa, n.view(), 0, &.{ 4, 5 }, &work, &out);
    const more = out.heatOf(0);
    try testing.expectApproxEqAbs(5.0, out.heat_ohms.items[more.end - 2].raw, 1e-12);
    try testing.expectApproxEqAbs(10.0, out.heat_ohms.items[more.end - 1].raw, 1e-12);
}

test "two ends in different components are refused, not explained" {
    // Oracle: spec. A finding names two connected points; a pair with no
    // conducting route has no path and no resistance to explain.
    var n = try Hand.init(4, &.{ .{ 0, 1, 1.0, 1 }, .{ 2, 3, 1.0, 1 } });
    defer n.deinit();
    var out: Debug = .{};
    defer out.deinit(gpa);
    var work: debug.path.Work = .{};
    defer work.deinit(gpa);
    try testing.expectError(error.Disconnected, debug.path.pairInto(gpa, n.view(), .{ 0, 3 }, head(1.0), &work, &out));
    try testing.expectEqual(0, out.len());
}

test "on random networks the shares and the layers sum to the probe's resistance and the path is the shortest chain" {
    // Oracle: laws against two independent computations. The probe
    // (power/probe.zig: Kron elimination to the terminals, then a dense
    // Cholesky inverse) gives the effective resistance; the shares telescope
    // to it (KVL) and the layer rows sum to it (Tellegen), within 1e-9
    // relative. Floyd-Warshall over the resistances gives the least series
    // resistance, which the path's own resistances must equal, and which is
    // never below the effective resistance (Rayleigh). The chain is checked
    // geometrically: each step starts where the last ended, from one
    // endpoint to the other.
    var state: u64 = 0x9E37_79B9_7F4A_7C15;
    var out: Debug = .{};
    defer out.deinit(gpa);
    var work: debug.path.Work = .{};
    defer work.deinit(gpa);
    var probe_scratch: erc.power_probe.ProbeScratch = .{};
    defer probe_scratch.deinit(gpa);
    var probes: std.ArrayList(erc.power_probe.Probe) = .empty;
    defer probes.deinit(gpa);
    for (0..60) |trial| {
        const nodes: u32 = @intCast(3 + draw(&state, 0, 9));
        var edges: std.ArrayList([4]f64) = .empty;
        defer edges.deinit(gpa);
        // A spanning chain keeps every node connected, then random chords.
        for (1..nodes) |v| try edges.append(gpa, .{ @floatFromInt(draw(&state, 0, @intCast(v - 1))), @floatFromInt(v), @floatFromInt(1 + draw(&state, 0, 19)), @floatFromInt(draw(&state, 0, 3)) });
        for (0..draw(&state, 0, 2 * nodes)) |_| {
            const p = draw(&state, 0, nodes - 1);
            const q = draw(&state, 0, nodes - 1);
            if (p == q) continue;
            try edges.append(gpa, .{ @floatFromInt(p), @floatFromInt(q), @as(f64, @floatFromInt(1 + draw(&state, 0, 39))) / 4.0, @floatFromInt(draw(&state, 0, 3)) });
        }
        var n = try Hand.init(nodes, edges.items);
        defer n.deinit();
        const a: u32 = @intCast(draw(&state, 0, nodes - 1));
        const b: u32 = (a + 1 + @as(u32, @intCast(draw(&state, 0, nodes - 2)))) % nodes;
        const tri = try n.triples();
        defer gpa.free(tri);
        var row = try common.oneRowNetwork(nodes, if (a < b) &.{ a, b } else &.{ b, a }, tri);
        defer row.deinit(gpa);
        var diag: erc.power_grid.PowerDiag = .{};
        try erc.power_probe.effectiveResistanceInto(gpa, &row, 0, &probe_scratch, &probes, &diag);
        const reff = try common.probeOf(probes.items, a, b);
        try debug.path.pairInto(gpa, n.view(), .{ a, b }, head(reff), &work, &out);
        const k: u32 = @intCast(trial);
        try testing.expectApproxEqRel(reff, out.solved.items[k].raw, 1e-9);
        const segs = out.segmentsOf(k);
        var shares: f64 = 0.0;
        var own: f64 = 0.0;
        var at = n.at[a];
        for (segs.start..segs.end) |s| {
            try testing.expectEqual(at, out.seg_from.items[s]);
            at = out.seg_to.items[s];
            shares += out.seg_share.items[s].raw;
            own += out.seg_ohms.items[s].raw;
        }
        try testing.expectEqual(n.at[b], at);
        try testing.expectApproxEqRel(reff, shares, 1e-9);
        try testing.expectApproxEqRel(try n.shortest(a, b), own, 1e-12);
        try testing.expect(own >= reff * (1.0 - 1e-12));
        var layers: f64 = 0.0;
        const rows = out.layersOf(k);
        for (rows.start..rows.end) |r| layers += out.row_ohms.items[r].raw;
        try testing.expectApproxEqRel(reff, layers, 1e-9);
    }
}
