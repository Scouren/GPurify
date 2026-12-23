//! The deck's `report path` lines (catalog ERC-E16, report E40): for each
//! `p2p_resistance`, `esd_clamp_resistance` or `esd_bump_p2p` resistance
//! finding of a named rule, kept or waived, its least resistive path,
//! per-layer breakdown and, for `p2p_resistance` given a pitch, the heat
//! map of resistance from its first endpoint over the net. In: a run's
//! loaded layout, its extraction and its findings. Out: `Outputs.debug`.
//!
//! A p2p finding's pair is found again as the check found it: the same
//! per-net networks (`erc.power_nets.extractNetsInto`), the same probe,
//! the worst pair, the earliest on a tie. A clamp or bump finding's network
//! is the check's stress network rebuilt on the finding's net
//! (`erc.power_extract.extractStressInto`): a clamp's from the pad to the
//! clamp's marker, a bump pair's with every bump of the net tapped; the
//! path runs between the finding's two shapes' nodes. A bump rule's
//! current findings are counted in one refusal. `esd_pin_pair` and
//! `esd_path` are refused: their stress spans every net the pins' clamps
//! reach through the intent, joined by the clamps and held at every pin
//! of the sink net, and the finding names its source and one held pin,
//! not those nets and clamps. Any other rule kind, a layout the networks
//! cannot be built from, or a heat map over `max_heat_points` (or on an
//! ESD rule) is a refusal row naming the rule and why, never a silent
//! omission.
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

/// The rule kinds whose resistance findings `report path` explains.
const Explained = enum {
    p2p_resistance,
    esd_clamp_resistance,
    esd_bump_p2p,

    fn of(k: Explained) erc.Kind {
        return switch (k) {
            inline else => |t| @field(erc.Kind, @tagName(t)),
        };
    }
};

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
    stress: erc.power_extract.StressGrid = .{},
    pins: std.ArrayList(PolyId) = .empty,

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
        return .{ .grid = s.loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity, .bridged = s.extracted.bridged.items };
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

    /// One `esd_clamp_resistance` or `esd_bump_p2p` resistance finding,
    /// over the stress network its check built on the finding's net: a
    /// clamp's from the pad (`shape_a`) to the clamp's marker (`shape_b`)
    /// held; a bump pair's with every bump of the net on the finding's
    /// layer tapped on its own shape, between `shape_a` and `shape_b`.
    fn explainStress(s: *State, table: *const Violations, row: u32, pitch: Dbu, bump: bool) Allocator.Error!void {
        const rule = table.rule.items[row];
        const name = s.loaded.strings.resolve(rule);
        if (pitch > 0) return s.refuse(rule, "{s}: a heat map is drawn over a p2p_resistance net; state no pitch for an ESD rule", .{name});
        const ends = [2]PolyId{ table.shape_a.items[row], table.shape_b.items[row] };
        const nets = &s.extracted.nets;
        const net = nets.netOf(ends[0]);
        s.pins.clearRetainingCapacity();
        if (bump) {
            for (nets.polysOf(net)) |q| if (s.loaded.store.polyLayer(q) == table.layer.items[row] and !nets.holes.isHole(q)) try s.pins.append(s.arena, q);
        } else try s.pins.appendSlice(s.arena, &ends);
        const nets_one = [1]@TypeOf(net){net};
        var diag: erc.power_grid.PowerDiag = .{};
        erc.power_extract.extractStressInto(s.arena, &s.loaded.store, nets, &s.extracted.devices, s.process(), .{ .nets = &nets_one, .source = s.pins.items[0], .current = .{ .raw = 1e6 }, .sink = net, .pins = s.pins.items[1..], .devices = &.{}, .device_resistance = .{ .raw = 1.0 }, .tap_own = bump }, &s.stress, &diag) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the stress network could not be built again ({t})", .{ name, e }),
        };
        if (s.stress.pin_node.items.len + 1 != s.pins.items.len) return s.refuse(rule, "{s}: a pin has no node of its own on the net", .{name});
        var node: [2]u32 = undefined;
        for (ends, &node) |end, *n| {
            const k = std.mem.indexOfScalar(PolyId, s.pins.items, end) orelse return s.refuse(rule, "{s}: the finding's shape is no pin of its net", .{name});
            n.* = if (k == 0) s.stress.entry else s.stress.pin_node.items[k - 1];
        }
        if (node[0] == node[1]) return s.refuse(rule, "{s}: the finding's two shapes tap one node", .{name});
        const g = &s.stress.grid;
        const view: Network = .{ .at = g.node_at.items, .poly = g.node_poly.items, .from = g.edge_from.items, .to = g.edge_to.items, .ohms = g.edge_resistance.items, .layer = g.edge_layer.items };
        const reported = table.get(row).measured.float();
        debug.path.pairInto(s.arena, view, node, .{ .rule = rule, .reported = .{ .raw = reported }, .pitch = 0 }, &s.work, s.out) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return s.refuse(rule, "{s}: the path solve failed ({t})", .{ name, e }),
        };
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
    const rules = &loaded.deck.erc;
    for (wanted) |want| {
        const rule = loaded.strings.get(want.rule).?;
        const kind: Explained = for (std.enums.values(Explained)) |k| {
            if (std.mem.indexOfScalar(StrId, rules.head(k.of()).rule.items, rule) != null) break k;
        } else {
            for ([_]erc.Kind{ .esd_pin_pair, .esd_path }) |k| {
                if (std.mem.indexOfScalar(StrId, rules.head(k).rule.items, rule) == null) continue;
                try s.refuse(rule, "{s} is an {t} rule: its stress spans every net the pins' clamps reach, joined by the clamps and held at every pin of the sink net, and its finding names the source and one held pin, not those nets and clamps; report path explains p2p_resistance, esd_clamp_resistance and esd_bump_p2p findings", .{ want.rule, k });
                break;
            } else try s.refuse(rule, "{s} is no p2p_resistance, esd_clamp_resistance or esd_bump_p2p rule, and report path explains their findings alone", .{want.rule});
            continue;
        };
        // A stress network is built per finding; it needs the flat layout
        // as the per-net networks do.
        const flat = !loaded.netlist_only and loaded.hierarchy == null;
        if (if (kind == .p2p_resistance) !try s.built() else !flat) {
            try s.refuse(rule, "{s}: {s}", .{ want.rule, if (kind == .p2p_resistance) s.why else "the stress network needs the flat layout, and this run has none" });
            continue;
        }
        var currents: u32 = 0;
        for ([_]*const Violations{ &out.violations, &out.waived }) |table| {
            for (table.rule.items, 0..) |r, row| if (r == rule) {
                if (table.get(@intCast(row)).measured.kind != .resistance) {
                    currents += 1;
                    continue;
                }
                switch (kind) {
                    .p2p_resistance => try s.explain(table, @intCast(row), want.pitch),
                    .esd_clamp_resistance, .esd_bump_p2p => try s.explainStress(table, @intCast(row), want.pitch, kind == .esd_bump_p2p),
                }
            };
        }
        if (currents > 0) try s.refuse(rule, "{s}: {d} current findings measure no resistance, and are not explained", .{ want.rule, currents });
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
