//! Bump-to-bump point-to-point resistance and current density
//! (`esd_bump_p2p`, report E15, catalog ERC-C7): on each net a row names,
//! every bump (a polygon of the row's bump layer on the net) to every other
//! bump. The net's resistor network (power/extract.zig's stress chains,
//! every bump tapped) is factorised once with the first bump grounded
//! (power/ldl.zig), then solved once per other bump for a unit current
//! into it: `K − 1` solves give the transfer resistances `Z` of all
//! `K (K − 1) / 2` pairs and, by superposition, every segment's current for
//! every pair. In: the design, the named nets, the process, the table.
//! Out: violations and one `RuleRun` per row (`examined` counts bump pairs).
//!
//! The laws it rests on: the pair resistance `R(a, b) = Z_aa + Z_bb − Z_ab
//! − Z_ba`; a unit current from `a` to `b` is the injection at `a` minus
//! the one at `b`, so a segment's current is `y_a − y_b` (`y_k` its current
//! under the injection at `k`, `y_0 = 0`) and the worst over all pairs is
//! `max_k y_k − min_k y_k`, found in `O(K)` per segment. Bakhali 2020 (a
//! P2P resistance for every from-to combination); Siemens, "Simplify the
//! creation of customized P2P/CD ESD reliability verification".
//!
//! Reuse: a net whose network is a translated copy of one the row already
//! solved (the same node offsets, layers and edges, in the same order,
//! with the same bumps), as an I/O or bump cell's local net is in every
//! placement, takes that solve's results instead of factorising again.
//! The results are a function of the network alone, so reuse changes no
//! byte of the report.
//!
//! Contents:
//! - `pub const EsdBumpP2pTable`
//! - `pub fn checkEsdBumpP2p(r: Record, design: Design, ports: *const PortTable, process: Process, t: *const EsdBumpP2pTable) Allocator.Error!void`
//! - `pub const Analysis = struct`, `deinit`, `resistance(a, i: u32, j: u32) f64`
//! - `pub fn solveNet(gpa: Allocator, design: Design, process: Process, net: NetId, bumps: []const PolyId, current: Microamps, work: *Work, reuse: *Reuse) Allocator.Error!?*const Analysis`
//! - `pub fn analyseInto(gpa: Allocator, nodes: u32, from: []const u32, to: []const u32, ohms: []const Ohms, bump_node: []const u32, work: *Work, out: *Analysis) Allocator.Error!bool`
//! - `pub const Work = struct`, `deinit`
//! - `pub const Reuse = struct`, `deinit`, `find(c, grid: *const PowerGrid, bump_node: []const u32) ?*const Analysis`,
//!   `keep(c, gpa, grid, bump_node, analysis: *const Analysis) Allocator.Error!*const Analysis`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Point = geom.Point;
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Outcome = report.Outcome;
const Severity = report.Severity;
const Microamps = report.Microamps;
const Ohms = report.Ohms;
const NetId = @import("../../topology/net.zig").NetId;
const PortTable = @import("../../topology/port.zig").PortTable;
const head_ = @import("../head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const power = @import("../power/root.zig");
const Process = power.grid.Process;
const PowerGrid = power.grid.PowerGrid;
const PowerDiag = power.grid.PowerDiag;
const StressGrid = power.extract.StressGrid;
const ElimGraph = power.elim.ElimGraph;
const Factor = power.ldl.Factor;
const allowedCurrent = @import("../em_allowed.zig").allowedCurrent;
const CurrentDensity = @import("../electrical/root.zig").tables.CurrentDensity;

/// `esd_bump_p2p` rows: the bump layer, the net names (CSR), the current
/// forced between two bumps, and the optional limits.
pub const EsdBumpP2pTable = struct {
    head: RuleHead = .{},
    bump: std.ArrayList(LayerId) = .empty,
    net_start: std.ArrayList(u32) = .empty,
    net: std.ArrayList(StrId) = .empty,
    current: std.ArrayList(Microamps) = .empty,
    max_resistance: std.ArrayList(?Ohms) = .empty,
    max_density: std.ArrayList(?CurrentDensity) = .empty,
    max_current_per_cut: std.ArrayList(?Microamps) = .empty,
};

/// One net's bump-to-bump solution. Invariant: `transfer` is `bumps²`
/// long (row `k`: the voltage at each bump per ampere into bump `k`, bump
/// 0 grounded, so row 0 and column 0 are zero); the four edge columns are
/// parallel, one row per network edge.
pub const Analysis = struct {
    bumps: u32 = 0,
    transfer: std.ArrayList(f64) = .empty,
    /// Per edge, the highest and lowest current per ampere over the bump
    /// injections (bump 0's is zero), and which bump gave each.
    edge_high: std.ArrayList(f64) = .empty,
    edge_low: std.ArrayList(f64) = .empty,
    edge_high_bump: std.ArrayList(u32) = .empty,
    edge_low_bump: std.ArrayList(u32) = .empty,

    pub fn deinit(a: *Analysis, gpa: Allocator) void {
        a.transfer.deinit(gpa);
        a.edge_high.deinit(gpa);
        a.edge_low.deinit(gpa);
        a.edge_high_bump.deinit(gpa);
        a.edge_low_bump.deinit(gpa);
    }

    /// The resistance between bumps `i` and `j`, Ω. Asserts both are bumps.
    pub fn resistance(a: *const Analysis, i: u32, j: u32) f64 {
        assert(i < a.bumps);
        assert(j < a.bumps);
        const k = a.bumps;
        const z = a.transfer.items;
        return z[i * k + i] + z[j * k + j] - z[i * k + j] - z[j * k + i];
    }
};

/// The factorisation's workspace, reused net after net.
pub const Work = struct {
    stress: StressGrid = .{},
    /// Bump `i`'s node in `stress`.
    bump_node: std.ArrayList(u32) = .empty,
    analysis: Analysis = .{},
    elim: ElimGraph = .{},
    factor: Factor = .{},
    conductance: std.ArrayList(f64) = .empty,
    x: std.ArrayList(f64) = .empty,

    pub fn deinit(w: *Work, gpa: Allocator) void {
        w.stress.deinit(gpa);
        w.bump_node.deinit(gpa);
        w.analysis.deinit(gpa);
        w.elim.deinit(gpa);
        w.factor.deinit(gpa);
        w.conductance.deinit(gpa);
        w.x.deinit(gpa);
    }
};

/// The networks one row has solved, each with its analysis: a net whose
/// network matches one (`find`) reuses it.
pub const Reuse = struct {
    entries: std.ArrayList(Entry) = .empty,

    const Entry = struct {
        /// Each node's offset from node 0, and its layer.
        offset: []const Point,
        layer: []const LayerId,
        from: []const u32,
        to: []const u32,
        ohms: []const Ohms,
        width: []const geom.Dbu,
        edge_layer: []const LayerId,
        kind: []const power.grid.EdgeKind,
        bump_node: []const u32,
        analysis: Analysis,
    };

    pub fn deinit(c: *Reuse, gpa: Allocator) void {
        for (c.entries.items) |*e| {
            gpa.free(e.offset);
            gpa.free(e.layer);
            gpa.free(e.from);
            gpa.free(e.to);
            gpa.free(e.ohms);
            gpa.free(e.width);
            gpa.free(e.edge_layer);
            gpa.free(e.kind);
            gpa.free(e.bump_node);
            e.analysis.deinit(gpa);
        }
        c.entries.deinit(gpa);
    }

    /// The analysis of a kept network equal to `grid` up to a translation,
    /// with the same bump nodes; null when there is none. `R` compares by
    /// bits: equal networks give equal results.
    pub fn find(c: *const Reuse, grid: *const PowerGrid, bump_node: []const u32) ?*const Analysis {
        const g = grid;
        if (g.nodeCount() == 0) return null;
        const o = g.node_at.items[0];
        next: for (c.entries.items) |*e| {
            if (e.offset.len != g.nodeCount() or e.from.len != g.edgeCount()) continue;
            if (!std.mem.eql(u32, e.bump_node, bump_node)) continue;
            for (e.offset, g.node_at.items) |off, at| if (off.x != at.x - o.x or off.y != at.y - o.y) continue :next;
            if (!std.mem.eql(LayerId, e.layer, g.node_layer.items)) continue;
            if (!std.mem.eql(u32, e.from, g.edge_from.items) or !std.mem.eql(u32, e.to, g.edge_to.items)) continue;
            for (e.ohms, g.edge_resistance.items) |a, b| if (@as(u64, @bitCast(a.raw)) != @as(u64, @bitCast(b.raw))) continue :next;
            if (!std.mem.eql(geom.Dbu, e.width, g.edge_width.items) or !std.mem.eql(LayerId, e.edge_layer, g.edge_layer.items)) continue;
            if (!std.mem.eql(power.grid.EdgeKind, e.kind, g.edge_kind.items)) continue;
            assert(e.analysis.edge_high.items.len == g.edgeCount());
            return &e.analysis;
        }
        return null;
    }

    /// Keeps a copy of `grid`'s key and of `analysis` for later nets and
    /// returns the kept analysis (valid until the next `keep`).
    pub fn keep(c: *Reuse, gpa: Allocator, grid: *const PowerGrid, bump_node: []const u32, analysis: *const Analysis) Allocator.Error!*const Analysis {
        const g = grid;
        assert(analysis.edge_high.items.len == g.edgeCount());
        assert(g.nodeCount() > 0);
        // The entry joins the list empty, so `deinit` frees whatever a
        // failed copy leaves behind.
        const e = try c.entries.addOne(gpa);
        e.* = .{ .offset = &.{}, .layer = &.{}, .from = &.{}, .to = &.{}, .ohms = &.{}, .width = &.{}, .edge_layer = &.{}, .kind = &.{}, .bump_node = &.{}, .analysis = .{ .bumps = analysis.bumps } };
        const offset = try gpa.alloc(Point, g.nodeCount());
        for (offset, g.node_at.items) |*off, at| off.* = .{ .x = at.x - g.node_at.items[0].x, .y = at.y - g.node_at.items[0].y };
        e.offset = offset;
        e.layer = try gpa.dupe(LayerId, g.node_layer.items);
        e.from = try gpa.dupe(u32, g.edge_from.items);
        e.to = try gpa.dupe(u32, g.edge_to.items);
        e.ohms = try gpa.dupe(Ohms, g.edge_resistance.items);
        e.width = try gpa.dupe(geom.Dbu, g.edge_width.items);
        e.edge_layer = try gpa.dupe(LayerId, g.edge_layer.items);
        e.kind = try gpa.dupe(power.grid.EdgeKind, g.edge_kind.items);
        e.bump_node = try gpa.dupe(u32, bump_node);
        try e.analysis.transfer.appendSlice(gpa, analysis.transfer.items);
        try e.analysis.edge_high.appendSlice(gpa, analysis.edge_high.items);
        try e.analysis.edge_low.appendSlice(gpa, analysis.edge_low.items);
        try e.analysis.edge_high_bump.appendSlice(gpa, analysis.edge_high_bump.items);
        try e.analysis.edge_low_bump.appendSlice(gpa, analysis.edge_low_bump.items);
        return &e.analysis;
    }
};

const Head = struct { rule: StrId, severity: Severity };

/// Every row over every net its names label (the nets ascending, each
/// once). A net with fewer than two bumps examines nothing. A row is
/// refused at the first net whose network cannot be built or whose bumps
/// it does not join; violations found before stay.
pub fn checkEsdBumpP2p(r: Record, design: Design, ports: *const PortTable, process: Process, t: *const EsdBumpP2pTable) Allocator.Error!void {
    const gpa = r.gpa;
    var nets: std.ArrayList(NetId) = .empty;
    defer nets.deinit(gpa);
    var bumps: std.ArrayList(PolyId) = .empty;
    defer bumps.deinit(gpa);
    var work: Work = .{};
    defer work.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        var reuse: Reuse = .{};
        defer reuse.deinit(gpa);
        nets.clearRetainingCapacity();
        for (t.net.items[t.net_start.items[row]..t.net_start.items[row + 1]]) |name| try nets.appendSlice(gpa, ports.netsOf(name));
        std.mem.sortUnstable(NetId, nets.items, {}, lessNet);
        var kept: usize = 0;
        for (nets.items) |n| if (kept == 0 or nets.items[kept - 1] != n) {
            nets.items[kept] = n;
            kept += 1;
        };
        nets.shrinkRetainingCapacity(kept);
        var examined: u64 = 0;
        var outcome: Outcome = .ran;
        for (nets.items) |net| {
            bumps.clearRetainingCapacity();
            for (design.nets.polysOf(net)) |q| if (design.store.polyLayer(q) == t.bump.items[row] and !design.nets.holes.isHole(q)) try bumps.append(gpa, q);
            if (bumps.items.len < 2) continue;
            const solved = try solveNet(gpa, design, process, net, bumps.items, t.current.items[row], &work, &reuse) orelse {
                outcome = .refused;
                break;
            };
            const k: u64 = bumps.items.len;
            examined += k * (k - 1) / 2;
            try findings(r, design, process, t, row, .{ .rule = rule, .severity = severity }, bumps.items, &work.stress, solved);
        }
        try r.run(rule, before, outcome, examined);
    }
}

/// Builds `net`'s network with every one of `bumps` tapped (into
/// `work.stress`, bump `i` at `work.bump_node[i]`) and returns its
/// analysis: the one `reuse` keeps for an equal network, else a fresh one,
/// which `reuse` then keeps. The analysis is valid until the next call.
/// Null when the network cannot be built (a conductor without a sheet
/// resistance, a bad resistance) or some node does not reach the first
/// bump. Asserts at least two bumps, each on `net`.
pub fn solveNet(gpa: Allocator, design: Design, process: Process, net: NetId, bumps: []const PolyId, current: Microamps, work: *Work, reuse: *Reuse) Allocator.Error!?*const Analysis {
    assert(bumps.len >= 2);
    for (bumps) |b| assert(design.nets.netOf(b) == net);
    var diag: PowerDiag = .{};
    power.extract.extractStressInto(gpa, design.store, design.nets, design.devices, process, .{
        .nets = &.{net},
        .source = bumps[0],
        .current = current,
        .sink = net,
        .pins = bumps[1..],
        .devices = &.{},
        .device_resistance = .{ .raw = 1.0 },
        .tap_own = true,
    }, &work.stress, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    // A sink without a conducting shape taps no pin.
    if (work.stress.pin_node.items.len + 1 != bumps.len) return null;
    work.bump_node.clearRetainingCapacity();
    try work.bump_node.append(gpa, work.stress.entry);
    try work.bump_node.appendSlice(gpa, work.stress.pin_node.items);
    assert(work.bump_node.items.len == bumps.len);
    const g = &work.stress.grid;
    if (reuse.find(g, work.bump_node.items)) |found| return found;
    if (!try analyseInto(gpa, g.nodeCount(), g.edge_from.items, g.edge_to.items, g.edge_resistance.items, work.bump_node.items, work, &work.analysis)) return null;
    return try reuse.keep(gpa, g, work.bump_node.items, &work.analysis);
}

/// Factorises the network (edge `e` from `from[e]` to `to[e]`, `ohms[e]`)
/// grounded at `bump_node[0]` and fills `out` from one solve per other
/// bump. False when some node does not reach the first bump (its voltage is
/// not determined). Asserts at least two bumps, each a node, and parallel
/// edge columns of positive finite resistances.
pub fn analyseInto(gpa: Allocator, nodes: u32, from: []const u32, to: []const u32, ohms: []const Ohms, bump_node: []const u32, work: *Work, out: *Analysis) Allocator.Error!bool {
    assert(bump_node.len >= 2);
    assert(from.len == to.len and from.len == ohms.len);
    const k: u32 = @intCast(bump_node.len);
    work.conductance.clearRetainingCapacity();
    for (ohms) |o| try work.conductance.append(gpa, 1.0 / o.raw);
    if (!try power.ldl.factorInto(gpa, nodes, bump_node[0], from, to, work.conductance.items, &work.elim, &work.factor)) return false;
    out.bumps = k;
    out.transfer.clearRetainingCapacity();
    try out.transfer.appendNTimes(gpa, 0.0, @as(usize, k) * k);
    const edges = from.len;
    out.edge_high.clearRetainingCapacity();
    out.edge_low.clearRetainingCapacity();
    out.edge_high_bump.clearRetainingCapacity();
    out.edge_low_bump.clearRetainingCapacity();
    // Bump 0's injection returns through itself: every current zero.
    try out.edge_high.appendNTimes(gpa, 0.0, edges);
    try out.edge_low.appendNTimes(gpa, 0.0, edges);
    try out.edge_high_bump.appendNTimes(gpa, 0, edges);
    try out.edge_low_bump.appendNTimes(gpa, 0, edges);
    const x = &work.x;
    for (1..k) |b| {
        x.clearRetainingCapacity();
        try x.appendNTimes(gpa, 0.0, nodes);
        x.items[bump_node[b]] = 1.0;
        power.ldl.solveInPlace(&work.factor, x.items);
        for (bump_node, 0..) |n, j| out.transfer.items[b * k + j] = x.items[n];
        for (from, to, work.conductance.items, 0..) |a, c, g, e| {
            const y = (x.items[a] - x.items[c]) * g;
            if (y > out.edge_high.items[e]) {
                out.edge_high.items[e] = y;
                out.edge_high_bump.items[e] = @intCast(b);
            }
            if (y < out.edge_low.items[e]) {
                out.edge_low.items[e] = y;
                out.edge_low_bump.items[e] = @intCast(b);
            }
        }
    }
    assert(out.transfer.items.len == @as(usize, k) * k);
    assert(out.edge_high.items.len == edges);
    return true;
}

// ---- private ----

/// One net's violations: each bump pair over `max_resistance`, at the
/// first bump; each segment or cut whose worst pair carries more than its
/// rating, at its first node, naming its two shapes.
fn findings(r: Record, design: Design, process: Process, t: *const EsdBumpP2pTable, row: usize, head: Head, bumps: []const PolyId, stress: *const StressGrid, a: *const Analysis) Allocator.Error!void {
    assert(a.bumps == bumps.len);
    const g = &stress.grid;
    assert(a.edge_high.items.len == g.edgeCount());
    const layer = t.bump.items[row];
    if (t.max_resistance.items[row]) |lim| for (0..a.bumps) |i| for (i + 1..a.bumps) |j| {
        const ohms = Measurement.resistance(.{ .raw = a.resistance(@intCast(i), @intCast(j)) });
        const limit = Measurement.resistance(lim);
        if (!ohms.violates(limit, .maximum)) continue;
        try r.out.push(r.gpa, .{ .rule = head.rule, .layer = layer, .severity = head.severity, .at = design.store.firstVertex(bumps[i]), .measured = ohms, .limit = limit, .shape_a = bumps[i], .shape_b = bumps[j] });
    };
    const density = t.max_density.items[row];
    const per_cut = t.max_current_per_cut.items[row];
    if (density == null and per_cut == null) return;
    const forced = t.current.items[row].raw;
    for (0..g.edgeCount()) |e| {
        const kind = g.edge_kind.items[e];
        const allowed: Microamps = switch (kind) {
            .metal => if (density) |d| allowedCurrent(kind, g.edge_width.items[e], process.grid, d, .{ .raw = 0.0 }, null) else continue,
            .via => per_cut orelse continue,
            .device => continue,
        };
        const measured = Measurement.current(.{ .raw = forced * (a.edge_high.items[e] - a.edge_low.items[e]) });
        const limit = Measurement.current(allowed);
        if (!measured.violates(limit, .maximum)) continue;
        const from = g.edge_from.items[e];
        const to = g.edge_to.items[e];
        try r.out.push(r.gpa, .{ .rule = head.rule, .layer = g.edge_layer.items[e], .severity = head.severity, .at = g.node_at.items[from], .measured = measured, .limit = limit, .shape_a = g.node_poly.items[from], .shape_b = g.node_poly.items[to] });
    }
}

fn lessNet(_: void, a: NetId, b: NetId) bool {
    return @backingInt(a) < @backingInt(b);
}

// ---- tests ----

test "every pair's resistance and worst segment current match a dense solve per pair" {
    // Oracle: reference implementation: for each bump pair separately, the
    // network's Laplacian grounded at the second bump, assembled densely
    // and solved by Gaussian elimination for a unit current into the first;
    // the pair's resistance is the first bump's voltage, each edge's
    // current its voltage across times its conductance. The engine's
    // single factorisation and superposition must agree to 1e-9 relative
    // on random connected networks. Reciprocity (Z_ab = Z_ba) is checked on
    // the engine's own transfer matrix, which it does not impose.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(0xb0b0_e15);
    const rand = prng.random();
    var work: Work = .{};
    defer work.deinit(gpa);
    var a: Analysis = .{};
    defer a.deinit(gpa);
    for (0..100) |_| {
        const n: u32 = rand.intRangeAtMost(u32, 3, 10);
        var from: std.ArrayList(u32) = .empty;
        defer from.deinit(gpa);
        var to: std.ArrayList(u32) = .empty;
        defer to.deinit(gpa);
        var ohms: std.ArrayList(Ohms) = .empty;
        defer ohms.deinit(gpa);
        for (1..n) |v| {
            try from.append(gpa, @intCast(v));
            try to.append(gpa, rand.uintLessThan(u32, @intCast(v)));
            try ohms.append(gpa, .{ .raw = 0.05 + rand.float(f64) * 5.0 });
        }
        for (0..rand.uintAtMost(u32, n)) |_| {
            const u = rand.uintLessThan(u32, n);
            const v = rand.uintLessThan(u32, n);
            if (u == v) continue;
            try from.append(gpa, u);
            try to.append(gpa, v);
            try ohms.append(gpa, .{ .raw = 0.05 + rand.float(f64) * 5.0 });
        }
        // Two to n distinct bump nodes.
        var nodes: [10]u32 = undefined;
        for (&nodes, 0..) |*v, i| v.* = @intCast(i);
        rand.shuffle(u32, nodes[0..n]);
        const k = rand.intRangeAtMost(u32, 2, n);
        const bump = nodes[0..k];
        try std.testing.expect(try analyseInto(gpa, n, from.items, to.items, ohms.items, bump, &work, &a));
        for (0..k) |i| for (0..k) |j| {
            try std.testing.expectApproxEqRel(a.transfer.items[i * k + j], a.transfer.items[j * k + i], 1e-9);
        };
        var worst: [40]f64 = @splat(0.0);
        for (0..k) |i| for (i + 1..k) |j| {
            const v = pairVoltages(n, from.items, to.items, ohms.items, bump[i], bump[j]);
            try std.testing.expectApproxEqRel(v[bump[i]], a.resistance(@intCast(i), @intCast(j)), 1e-9);
            for (from.items, to.items, ohms.items, 0..) |p, q, o, e| worst[e] = @max(worst[e], @abs(v[p] - v[q]) / o.raw);
        };
        for (0..from.items.len) |e| try std.testing.expectApproxEqAbs(worst[e], a.edge_high.items[e] - a.edge_low.items[e], 1e-9 * @max(1.0, worst[e]));
    }
}

test "a kept network is found again only when it matches up to a translation" {
    // Oracle: hand-built: a two-node network kept, then looked up as the
    // same network moved by (5, 7), with one resistance changed by an ulp,
    // and with the other bump order; only the first is found.
    const gpa = std.testing.allocator;
    var g: PowerGrid = .{};
    defer g.deinit(gpa);
    const layer: LayerId = @fromBackingInt(1);
    const poly: PolyId = @fromBackingInt(0);
    for ([_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } }) |at| try g.pushNode(gpa, .{ .net = @fromBackingInt(0), .at = at, .poly = poly, .layer = layer, .nominal = .{ .raw = 0 }, .load = .{ .raw = 0 } });
    try g.pushEdge(gpa, .{ .from = 0, .to = 1, .ohms = 2.0, .width = 100, .length = 10, .layer = layer, .kind = .metal });
    var a: Analysis = .{ .bumps = 2 };
    defer a.deinit(gpa);
    try a.transfer.appendSlice(gpa, &.{ 0, 0, 0, 2 });
    try a.edge_high.append(gpa, 1);
    try a.edge_low.append(gpa, 0);
    try a.edge_high_bump.append(gpa, 1);
    try a.edge_low_bump.append(gpa, 0);
    var reuse: Reuse = .{};
    defer reuse.deinit(gpa);
    _ = try reuse.keep(gpa, &g, &.{ 0, 1 }, &a);
    // The kept analysis is a copy: emptying the original changes nothing.
    a.transfer.clearRetainingCapacity();
    for (g.node_at.items) |*at| at.* = .{ .x = at.x + 5, .y = at.y + 7 };
    const found = reuse.find(&g, &.{ 0, 1 }) orelse return error.TestNotFound;
    try std.testing.expectEqual(@as(f64, 2), found.resistance(0, 1));
    try std.testing.expect(reuse.find(&g, &.{ 1, 0 }) == null);
    g.edge_resistance.items[0].raw = std.math.nextAfter(f64, 2.0, 3.0);
    try std.testing.expect(reuse.find(&g, &.{ 0, 1 }) == null);
}

/// Each node's voltage, a unit current into `into` leaving by `out`
/// (grounded), by dense Gaussian elimination with partial pivoting.
fn pairVoltages(n: u32, from: []const u32, to: []const u32, ohms: []const Ohms, into: u32, out: u32) [10]f64 {
    var m: [10][11]f64 = @splat(@splat(0.0));
    for (from, to, ohms) |u, v, o| {
        const g = 1.0 / o.raw;
        m[u][u] += g;
        m[v][v] += g;
        m[u][v] -= g;
        m[v][u] -= g;
    }
    m[into][n] = 1.0;
    for (0..n + 1) |j| m[out][j] = 0.0;
    m[out][out] = 1.0;
    for (0..n) |i| if (i != out) {
        m[i][out] = 0.0;
    };
    for (0..n) |c| {
        var best = c;
        for (c + 1..n) |row| if (@abs(m[row][c]) > @abs(m[best][c])) {
            best = row;
        };
        std.mem.swap([11]f64, &m[c], &m[best]);
        for (c + 1..n) |row| {
            const f = m[row][c] / m[c][c];
            for (c..n + 1) |j| m[row][j] -= f * m[c][j];
        }
    }
    var x: [10]f64 = @splat(0.0);
    var i = n;
    while (i > 0) {
        i -= 1;
        var s = m[i][n];
        for (i + 1..n) |j| s -= m[i][j] * x[j];
        x[i] = s / m[i][i];
    }
    return x;
}
