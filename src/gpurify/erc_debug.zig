//! The deck's `report path` lines (catalog ERC-C16, report E40): for each
//! `p2p_resistance` finding of a named rule, kept or waived, its least
//! resistive path, per-layer breakdown and, given a pitch, the heat map of
//! resistance from its first endpoint over the net. In: a run's loaded
//! layout, its extraction and its findings. Out: `Outputs.debug`.
//!
//! The finding's pair is found again as the check found it: the same
//! per-net networks (`erc.power_nets.extractNetsInto`), the same probe,
//! the worst pair, the earliest on a tie. Any other rule kind, a layout the
//! networks cannot be built from, or a heat map over `max_heat_points` is
//! a refusal row naming the rule and why, never a silent omission.
//!
//! Contents:
//! - `pub const max_heat_points: u32`
//! - `pub fn explainInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const check = @import("check");
const erc = check.erc;
const debug = erc.debug;
const Debug = debug.Debug;
const Network = debug.Network;
const NetNetworks = erc.power_grid.NetNetworks;
const Violations = check.report.Violations;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Outputs = @import("run.zig").Outputs;

/// The most grid points one heat map solves for; a finer pitch is refused.
pub const max_heat_points: u32 = 4096;

/// What one `explainInto` call builds once and reuses.
const State = struct {
    arena: Allocator,
    loaded: *const Loaded,
    extracted: *const Extracted,
    out: *Debug,
    nets: NetNetworks = .{},
    /// null until the networks are first needed; false: they could not be
    /// built, `why` saying so.
    ready: ?bool = null,
    why: []const u8 = "",
    work: debug.path.Work = .{},
    probe: erc.power_probe.ProbeScratch = .{},
    probes: std.ArrayList(erc.power_probe.Probe) = .empty,
    points: std.ArrayList(Point) = .empty,
    tapped: NetNetworks = .{},
    nodes: std.ArrayList(u32) = .empty,

    fn refuse(s: *State, rule: StrId, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try s.out.refuse(s.arena, rule, try std.fmt.allocPrint(s.arena, fmt, args));
    }

    /// Builds the per-net networks on first use, as the ERC check does.
    fn built(s: *State) Allocator.Error!bool {
        if (s.ready) |r| return r;
        const l = s.loaded;
        if (l.netlist_only or l.hierarchy != null) {
            s.why = "the networks need the flat layout, and this run has none";
            s.ready = false;
            return false;
        }
        var diag: erc.power_grid.PowerDiag = .{};
        erc.power_nets.extractNetsInto(s.arena, &l.store, &s.extracted.nets, &s.extracted.devices, s.process(), &s.nets, &diag) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                s.why = try std.fmt.allocPrint(s.arena, "the per-net networks could not be built ({t})", .{e});
                s.ready = false;
                return false;
            },
        };
        s.ready = true;
        return true;
    }

    fn process(s: *const State) erc.power_grid.Process {
        const deck = &s.loaded.deck.deck;
        return .{ .grid = s.loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity };
    }

    /// One finding: its row of the networks, its pair, its entry.
    fn explain(s: *State, table: *const Violations, row: u32, pitch: Dbu) Allocator.Error!void {
        const rule = table.rule.items[row];
        const name = s.loaded.strings.resolve(rule);
        const at = table.at.items[row];
        const shape = table.shape_a.items[row];
        const net_row = for (0..s.nets.len()) |k| {
            const r: u32 = @intCast(k);
            if (nodeAt(&s.nets, r, shape, at) != null) break r;
        } else return s.refuse(rule, "{s}: no network node lies at the finding's point", .{name});
        var diag: erc.power_grid.PowerDiag = .{};
        erc.power_probe.effectiveResistanceInto(s.arena, &s.nets, net_row, &s.probe, &s.probes, &diag) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the probe failed again ({t})", .{ name, e }),
        };
        if (s.probes.items.len == 0) return s.refuse(rule, "{s}: the net's network has no pair", .{name});
        var worst = s.probes.items[0];
        for (s.probes.items[1..]) |p| if (p.ohms.raw > worst.ohms.raw) {
            worst = p;
        };
        const net = Network.ofRow(&s.nets, net_row);
        // The finding is the worst pair's; anything else is another run's.
        if (net.poly[worst.a] != shape or net.poly[worst.b] != table.shape_b.items[row] or !net.at[worst.a].eql(at))
            return s.refuse(rule, "{s}: the finding's pair is not the net's worst pair", .{name});
        const reported = table.get(row).measured.float();
        debug.path.pairInto(s.arena, net, .{ worst.a, worst.b }, .{ .rule = rule, .reported = .{ .raw = reported }, .pitch = pitch }, &s.work, s.out) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the path solve failed ({t})", .{ name, e }),
        };
        if (pitch > 0) try s.heat(rule, name, net_row, at, pitch);
    }

    /// The heat map: every grid point of `pitch` from `origin` that lies on
    /// a shape of the row, the origin itself included (it reads zero),
    /// tapped with the origin into one network.
    fn heat(s: *State, rule: StrId, name: []const u8, net_row: u32, origin: Point, pitch: Dbu) Allocator.Error!void {
        const store = &s.loaded.store;
        const polys = s.nets.nodesOf(net_row);
        var box = store.polyBbox(polys[0]);
        for (polys[1..]) |p| box = box.merge(store.polyBbox(p));
        const lo_x = std.math.divCeil(Dbu, box.xlo - origin.x, pitch) catch unreachable;
        const hi_x = @divFloor(box.xhi - origin.x, pitch);
        const lo_y = std.math.divCeil(Dbu, box.ylo - origin.y, pitch) catch unreachable;
        const hi_y = @divFloor(box.yhi - origin.y, pitch);
        const count = @as(i128, hi_x - lo_x + 1) * @as(i128, hi_y - lo_y + 1);
        if (count > max_heat_points)
            return s.refuse(rule, "{s}: a heat map at this pitch has {d} grid points over the net, above {d}; state a coarser pitch", .{ name, count, max_heat_points });
        s.points.clearRetainingCapacity();
        try s.points.append(s.arena, origin);
        var j = lo_y;
        while (j <= hi_y) : (j += 1) {
            var i = lo_x;
            while (i <= hi_x) : (i += 1) {
                const p: Point = .{ .x = origin.x + i * pitch, .y = origin.y + j * pitch };
                const on = for (polys) |q| {
                    if (store.polyContainsPoint(q, p)) break true;
                } else false;
                if (on) try s.points.append(s.arena, p);
            }
        }
        var diag: erc.power_grid.PowerDiag = .{};
        const net = s.nets.net.items[net_row];
        erc.power_nets.extractPointsInto(s.arena, store, &s.extracted.nets, s.process(), net, s.points.items, &s.tapped, &s.nodes, &diag) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the heat map's network could not be built ({t})", .{ name, e }),
        };
        const nodes = s.nodes.items;
        debug.path.heatInto(s.arena, Network.ofRow(&s.tapped, 0), nodes[0], nodes[1..], &s.work, s.out) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the heat map solve failed ({t})", .{ name, e }),
        };
    }
};

/// Explains every finding the deck's `report path` lines name into
/// `out.debug`, in deck order, kept findings before waived ones, each in
/// its table's order. Asserts the deck was lowered (each named rule is one
/// of its rules).
pub fn explainInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!void {
    const wanted = loaded.deck.deck.reports.path.items;
    if (wanted.len == 0) return;
    var s: State = .{ .arena = arena, .loaded = loaded, .extracted = extracted, .out = &out.debug };
    const p2p = loaded.deck.erc.head(.p2p_resistance).rule.items;
    for (wanted) |want| {
        const rule = loaded.strings.get(want.rule).?;
        if (std.mem.indexOfScalar(StrId, p2p, rule) == null) {
            try s.refuse(rule, "{s} is no p2p_resistance rule, and report path explains p2p_resistance findings alone", .{want.rule});
            continue;
        }
        if (!try s.built()) {
            try s.refuse(rule, "{s}: {s}", .{ want.rule, s.why });
            continue;
        }
        for ([_]*const Violations{ &out.violations, &out.waived }) |table| {
            for (table.rule.items, 0..) |r, row| if (r == rule) try s.explain(table, @intCast(row), want.pitch);
        }
    }
    assert(out.debug.refused_rule.items.len == out.debug.refused_why.items.len);
}

// ---- private ----

/// The node of row `row` on `poly` at `at`, if any.
fn nodeAt(nets: *const NetNetworks, row: u32, poly: PolyId, at: Point) ?u32 {
    for (nets.nodesOf(row), nets.atOf(row), 0..) |p, q, k| {
        if (p == poly and q.eql(at)) return @intCast(k);
    }
    return null;
}
