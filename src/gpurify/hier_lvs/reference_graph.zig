//! A compared pair's reference side: its subcircuit's own cards projected
//! as the flat comparison projects one subcircuit (`lvs.fromReferenceInto`),
//! each inlined instance's subcircuit the same way on the nets its ports
//! land on, and each kept instance one cell device whose terminal `k`, on
//! the caller's net, is port `k` (role `pin = k`), as `lvs blackbox` keeps
//! a cell whole (catalog LVS-033).
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn referenceInto(arena: Allocator, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, joined: []const u32, out: *Builder) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const ingest = @import("ingest");
const SubcktId = ingest.netlist.SubcktId;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const Plan = @import("plan.zig").Plan;
const cellgraph = @import("cellgraph.zig");
const Builder = cellgraph.Builder;
const none = cellgraph.none;

pub const Error = Allocator.Error || error{
    /// A kept subcircuit with as many ports as a pin role holds
    /// (`context.wild`, the role of an unpaired pin, the last).
    TooManyPins,
};

/// Pair `p`'s reference graph into `out`; `cache` holds each subcircuit's
/// projection once. A kept instance of pair `q` is a cell device of model
/// `models[q]`. Its ports
/// are its pins' nets (`Builder.pin_net`, per port), the top's all; port
/// `k` is on the net of port `joined[k]` (`context.joinedInto`; empty for
/// the top). `Builder.finish` makes the graph.
pub fn referenceInto(arena: Allocator, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, joined: []const u32, out: *Builder) Error!void {
    const n = pl.netlist;
    const s = pl.pairs.reference.items[p];
    const rows = pl.netsOf(s);
    out.* = .{};
    const rank_net = try arena.alloc(u32, rows.len);
    // A port its parents always join to an earlier one shares its net.
    const alias = try arena.alloc(u32, rows.len);
    @memset(alias, none);
    if (joined.len != 0) for (joined, n.portsOf(s)) |r, port| {
        assert(joined[r] == r);
        const own = pl.rank[@backingInt(port)];
        const to = pl.rank[@backingInt(n.portsOf(s)[r])];
        if (own != to) alias[own] = to;
    };
    for (rank_net, rows, alias, 0..) |*net, row, to, rank| {
        if (to == none) net.* = try out.freshNet(arena, @intCast(rank), n.net_name.items[row]);
    }
    for (rank_net, alias) |*net, to| if (to != none) {
        assert(alias[to] == none);
        net.* = rank_net[to];
    };
    try emit(arena, out, pl, cache, p, models, s, rank_net);
    const pin_net = try arena.alloc(u32, n.portsOf(s).len);
    for (pin_net, n.portsOf(s)) |*net, port| net.* = rank_net[pl.rank[@backingInt(port)]];
    out.pin_net = pin_net;
    if (p == 0) out.top_ports = pin_net;
}

// ---- private ----

/// Subcircuit `s`'s content into `b`, its net of rank `r` on graph net
/// `rank_net[r]`.
fn emit(arena: Allocator, b: *Builder, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, s: SubcktId, rank_net: []const u32) Error!void {
    const n = pl.netlist;
    const slot = &cache[@backingInt(s)];
    if (slot.* == null) {
        var g: Graph = .{};
        try lvs.fromReferenceInto(arena, n, s, &g);
        slot.* = g;
    }
    try b.appendDevices(arena, &slot.*.?, rank_net, @backingInt(s));
    var nets: std.ArrayList(u32) = .empty;
    var pins: std.ArrayList(u32) = .empty;
    var roles: std.ArrayList(u16) = .empty;
    for (pl.instancesOf(s)) |i| {
        const callee = n.instance_of.items[i];
        const q = pl.pairs.of_subckt[@backingInt(callee)];
        const on = n.instance_net.items[n.instance_net_start.items[i]..n.instance_net_start.items[i + 1]];
        const ports = n.portsOf(callee);
        assert(on.len == ports.len);
        if (pl.keeps(p, q)) {
            if (ports.len >= std.math.maxInt(u16)) return error.TooManyPins;
            nets.clearRetainingCapacity();
            pins.clearRetainingCapacity();
            roles.clearRetainingCapacity();
            for (on, 0..) |row, k| {
                try nets.append(arena, rank_net[pl.rank[@backingInt(row)]]);
                try pins.append(arena, @intCast(k));
                try roles.append(arena, @intCast(k));
            }
            try b.addCell(arena, q, models[q], nets.items, pins.items, roles.items);
            continue;
        }
        const inner = try arena.alloc(u32, pl.netsOf(callee).len);
        @memset(inner, none);
        for (ports, on) |port, row| inner[pl.rank[@backingInt(port)]] = rank_net[pl.rank[@backingInt(row)]];
        for (inner) |*net| if (net.* == none) {
            net.* = try b.freshNet(arena, none, null);
        };
        try emit(arena, b, pl, cache, p, models, callee, inner);
    }
}
