//! Point-to-point resistance and net-to-net coupling between nets a user
//! names (catalog PEX-016): what a PEX run's text report prints for the
//! deck's `report p2p` and `report coupling` lines. Ported from
//! src/engine/p2p.rs.
//!
//! Point to point: between points on one net, the effective resistance of
//! the net's resistor network between each pair (every conducting shape a
//! chain of `sheet · ∫ ds / w(s)`, each via cut its layer's resistance per
//! cut, the points tapped where they lie: ERC's `p2p_resistance` model,
//! `erc.power_nets.extractPointsInto`), as Calibre PERC's P2P and Voltus
//! report it; a parallel strap can only lower it. Net to net: the sum of
//! every coupling element between a node of one net and a node of the other.
//!
//! Under the deck's `resistance path` or `resistance mesh` the net is
//! instead its regions solved between their terminals, each point a
//! contact of the deck's `cell` (`extract.resist.points`): current spreads
//! through a wide plate rather than along a chain. Transfer resistances
//! (`report p2p .. transfer`) follow from the pairs either way:
//! `Z_ij = (R_0i + R_0j − R_ij) / 2` is the voltage at point `i` per unit
//! current into point `j`, both returning through point 0.
//!
//! Contents:
//! - `pub const Pair = struct { i: u32, j: u32, ohms: f64 }`, `pub const Error`
//! - `pub fn transferInto(arena: Allocator, pairs: []const Pair, count: u32, out: *std.ArrayList(Pair)) Allocator.Error!void`
//! - `pub fn resistanceInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, name: []const u8, points: []const [2]Dbu, out: *std.ArrayList(Pair), why: *[]const u8) Error!void`
//! - `pub fn coupling(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, network: *const ParasiticNetwork, a: []const u8, b: []const u8, why: *[]const u8) Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const check = @import("check");
const erc = check.erc;
const NetId = check.topology.NetId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const extract = @import("extract");
const pex_resistance = @import("pex_resistance.zig");
const pexRefusal = @import("checks_pex.zig").pexRefusal;
const unplaced = @import("unplaced.zig");
const pex_unstated = @import("pex_unstated.zig");

/// The resistance between points `i < j`, in the order given.
pub const Pair = struct { i: u32, j: u32, ohms: f64 };

/// `Refused`, with `why` in the arena: no net or several of the name, a
/// point on none of its conducting shapes, a layer with no resistance, or a
/// net only a layer with none stated joins.
pub const Error = error{Refused} || Allocator.Error;

/// The resistance between every two of `points` on the net `name`, into
/// `out` (appended); a pair the net does not join is absent.
pub fn resistanceInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, name: []const u8, points: []const [2]Dbu, out: *std.ArrayList(Pair), why: *[]const u8) Error!void {
    const net = try netNamed(arena, loaded, extracted, name, why);
    for (extracted.bridged.items) |b| if (b.net == net) {
        why.* = try pex_unstated.netRefusal(arena, loaded, extracted, b);
        return error.Refused;
    };
    const options = try pex_resistance.optionsOf(arena, loaded, extracted, why) orelse return error.Refused;
    if (options.model != .region) return solvedInto(scratch, arena, loaded, extracted, net, name, points, options, out, why);
    const at = try scratch.alloc(Point, points.len);
    for (points, at) |p, *a| a.* = .{ .x = p[0], .y = p[1] };
    const deck = &loaded.deck.deck;
    const process: erc.power_grid.Process = .{ .grid = loaded.grid, .stack = &deck.stack, .connectivity = &deck.connectivity, .bridged = extracted.bridged.items };
    var networks: erc.power_grid.NetNetworks = .{};
    var nodes: std.ArrayList(u32) = .empty;
    var diag: erc.power_grid.PowerDiag = .{};
    erc.power_nets.extractPointsInto(scratch, &loaded.store, &extracted.nets, process, net, at, &networks, &nodes, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotOnNet => {
            const per_um: f64 = @floatFromInt(loaded.grid.dbu_per_um);
            const p = points[diag.at];
            why.* = try std.fmt.allocPrint(arena, "point ({d}, {d}) µm lies on no conducting shape of {s}", .{ @as(f64, @floatFromInt(p[0])) / per_um, @as(f64, @floatFromInt(p[1])) / per_um, name });
            return error.Refused;
        },
        else => |e| return refuse(arena, why, e, diag),
    };
    var probes: std.ArrayList(erc.power_probe.Probe) = .empty;
    var probe_scratch: erc.power_probe.ProbeScratch = .{};
    erc.power_probe.effectiveResistanceInto(scratch, &networks, 0, &probe_scratch, &probes, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| return refuse(arena, why, e, diag),
    };
    const n = nodes.items;
    for (0..n.len) |i| for (i + 1..n.len) |j| {
        const a = @min(n[i], n[j]);
        const b = @max(n[i], n[j]);
        if (a == b) {
            try out.append(arena, .{ .i = @intCast(i), .j = @intCast(j), .ohms = 0 });
            continue;
        }
        for (probes.items) |pr| if (pr.a == a and pr.b == b) {
            try out.append(arena, .{ .i = @intCast(i), .j = @intCast(j), .ohms = pr.ohms.raw });
            break;
        };
    };
}

/// The transfer resistances of `count` points from their `pairs` (as
/// `resistanceInto` gives them) into `out` (appended): `Z_ij`, `1 ≤ i ≤ j`,
/// both currents returning through point 0, ascending by `(i, j)`; absent
/// where a pair it needs is.
pub fn transferInto(arena: Allocator, pairs: []const Pair, count: u32, out: *std.ArrayList(Pair)) Allocator.Error!void {
    const r = try arena.alloc(f64, @as(usize, count) * count);
    @memset(r, std.math.nan(f64));
    for (0..count) |i| r[i * count + i] = 0.0;
    for (pairs) |p| {
        std.debug.assert(p.i < p.j and p.j < count);
        r[p.i * count + p.j] = p.ohms;
        r[p.j * count + p.i] = p.ohms;
    }
    for (1..count) |i| for (i..count) |j| {
        const z = (r[i] + r[j] - r[i * count + j]) / 2.0;
        if (!std.math.isNan(z)) try out.append(arena, .{ .i = @intCast(i), .j = @intCast(j), .ohms = z });
    };
}

/// The total coupling capacitance in fF between the nets `a` and `b`.
pub fn coupling(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, network: *const ParasiticNetwork, a: []const u8, b: []const u8, why: *[]const u8) Error!f64 {
    const na = @backingInt(try netNamed(arena, loaded, extracted, a, why));
    const nb = @backingInt(try netNamed(arena, loaded, extracted, b, why));
    // From +0.0: an uncoupled pair must not print as "-0.000000".
    var total: f64 = 0.0;
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, k, q| {
        if (k != .coupling_cap or to == .ground) continue;
        const p = .{ network.node_net.items[@backingInt(from)], network.node_net.items[@backingInt(to)] };
        if ((p[0] == na and p[1] == nb) or (p[0] == nb and p[1] == na)) total += q;
    }
    return total;
}

// ---- private ----

/// The one net `name` labels, or `Refused` saying why there is none.
fn netNamed(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, name: []const u8, why: *[]const u8) Error!NetId {
    const pieces = if (loaded.strings.get(name)) |id| extracted.ports.netsOf(id) else &.{};
    switch (pieces.len) {
        1 => return pieces[0],
        0 => why.* = try std.fmt.allocPrint(arena, "no net is named {s}{s}", .{ name, try unplaced.clause(arena, loaded, name) }),
        else => why.* = try std.fmt.allocPrint(arena, "{s} labels {d} disconnected nets, an open", .{ name, pieces.len }),
    }
    return error.Refused;
}

/// `resistanceInto` with the net's regions solved between terminals.
fn solvedInto(scratch: Allocator, arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: NetId, name: []const u8, points: []const [2]Dbu, options: extract.resist.spine.Options, out: *std.ArrayList(Pair), why: *[]const u8) Error!void {
    const deck = &loaded.deck.deck;
    const conn = &deck.connectivity;
    const s = &deck.stack;
    var nets: extract.NetPolys = .empty;
    try nets.buildInto(scratch, extracted.nets.netColumn(), extracted.nets.netCount());
    const problem: extract.analytical.Problem = .{
        .store = &loaded.store,
        .nets = &nets,
        .conductors = conn.conductors,
        .global = conn.bare,
        .vias = .{ .cut = conn.via_cut, .connects = conn.via_connects },
        .stack = .{ .thickness_nm = s.thickness_nm, .height_nm = s.height_nm, .sheet_res_ohm_sq = s.sheet_res_ohm_sq, .area_cap_af_um2 = s.area_cap_af_um2, .fringe_cap_af_um = s.fringe_cap_af_um, .dielectric_k = s.dielectric_k },
        .halo = 0,
        .grid = loaded.grid,
        .resistance = options,
    };
    const k = points.len;
    const r = try scratch.alloc(f64, k * k);
    var refusal: extract.analytical.Refusal = .{};
    const off = extract.resist.points.resistanceInto(scratch, problem, @backingInt(net), points, r, &refusal) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |e| {
            why.* = try pexRefusal(arena, loaded, e, refusal.layer);
            return error.Refused;
        },
    };
    if (off) |at| {
        const per_um: f64 = @floatFromInt(loaded.grid.dbu_per_um);
        const p = points[at];
        why.* = try std.fmt.allocPrint(arena, "point ({d}, {d}) µm lies on no conducting shape of {s}", .{ @as(f64, @floatFromInt(p[0])) / per_um, @as(f64, @floatFromInt(p[1])) / per_um, name });
        return error.Refused;
    }
    for (0..k) |i| for (i + 1..k) |j| {
        const ohms = r[i * k + j];
        if (!std.math.isNan(ohms)) try out.append(arena, .{ .i = @intCast(i), .j = @intCast(j), .ohms = ohms });
    };
}

fn refuse(arena: Allocator, why: *[]const u8, err: erc.power_grid.PowerError, diag: erc.power_grid.PowerDiag) Error {
    why.* = try std.fmt.allocPrint(arena, "{t} at {d}", .{ err, diag.at });
    return error.Refused;
}

// ---- tests ----

test "transfer resistances of a star are its shared branches" {
    // Oracle: circuit analysis by hand. Points 0, 1 and 2 hang off one
    // centre through 1, 2 and 3 Ω. With 1 A into point j returning through
    // point 0, the current crosses only the 1 Ω branch and j's own, so
    // point i ≠ j floats at the centre: Z_12 = 1 Ω, Z_11 = 3 Ω, Z_22 = 4 Ω.
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var out: std.ArrayList(Pair) = .empty;
    try transferInto(arena.allocator(), &.{ .{ .i = 0, .j = 1, .ohms = 3 }, .{ .i = 0, .j = 2, .ohms = 4 }, .{ .i = 1, .j = 2, .ohms = 5 } }, 3, &out);
    try std.testing.expectEqualSlices(Pair, &.{ .{ .i = 1, .j = 1, .ohms = 3 }, .{ .i = 1, .j = 2, .ohms = 1 }, .{ .i = 2, .j = 2, .ohms = 4 } }, out.items);
    // A pair the net does not join leaves out what needs it.
    out.clearRetainingCapacity();
    try transferInto(arena.allocator(), &.{.{ .i = 0, .j = 1, .ohms = 3 }}, 3, &out);
    try std.testing.expectEqualSlices(Pair, &.{.{ .i = 1, .j = 1, .ohms = 3 }}, out.items);
}
