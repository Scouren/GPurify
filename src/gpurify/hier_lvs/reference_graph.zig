//! A compared pair's reference side: its subcircuit's own cards projected
//! as the flat comparison projects one subcircuit (`lvs.fromReferenceInto`),
//! each inlined instance's subcircuit the same way on the nets its ports
//! land on, and each kept instance one cell device whose terminal `k`, on
//! the caller's net, is port `k` (role `pin = k`, or its `lvs swappable`
//! class's lowest port), as `lvs blackbox` keeps
//! a cell whole (catalog LVS-033).
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn referenceInto(arena: Allocator, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, swap: []const []const u16, own_used: []const bool, marks: []const []bool, out: *CellGraph) Error!void`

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
const CellGraph = cellgraph.CellGraph;
const Builder = cellgraph.Builder;
const none = cellgraph.none;

pub const Error = Allocator.Error || error{
    /// A kept subcircuit, or a layout cell, with more pins than
    /// `max_cell_pins`, what a pin role holds.
    TooManyPins,
};

/// Pair `p`'s reference graph into `out`; `cache` holds each subcircuit's
/// projection once. A kept instance of pair `q` is a cell device of model
/// `models[q]`, port `k`'s role `swap[q][k]` (`lvs swappable`);
/// `marks[q][k]` is set for each port `k` it keeps. Its ports
/// are those `own_used` flags, the top's all.
pub fn referenceInto(arena: Allocator, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, swap: []const []const u16, own_used: []const bool, marks: []const []bool, out: *CellGraph) Error!void {
    const n = pl.netlist;
    const s = pl.pairs.reference.items[p];
    const rows = pl.netsOf(s);
    var b: Builder = .{};
    const rank_net = try arena.alloc(u32, rows.len);
    for (rank_net, rows, 0..) |*net, row, rank| net.* = try b.freshNet(arena, @intCast(rank), n.net_name.items[row]);
    try emit(arena, &b, pl, cache, p, models, swap, s, rank_net);
    var ports: std.ArrayList(u32) = .empty;
    const stated = n.portsOf(s);
    if (p != 0) assert(own_used.len == stated.len);
    for (stated, 0..) |port, k| {
        if (p == 0 or own_used[k]) try ports.append(arena, rank_net[pl.rank[@backingInt(port)]]);
    }
    out.* = try b.finish(arena, ports.items, marks, if (p == 0) null else models[p]);
}

// ---- private ----

/// Subcircuit `s`'s content into `b`, its net of rank `r` on graph net
/// `rank_net[r]`.
fn emit(arena: Allocator, b: *Builder, pl: *const Plan, cache: []?Graph, p: u32, models: []const StrId, swap: []const []const u16, s: SubcktId, rank_net: []const u32) Error!void {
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
            if (ports.len > ingest.netlist.max_cell_pins) return error.TooManyPins;
            nets.clearRetainingCapacity();
            pins.clearRetainingCapacity();
            roles.clearRetainingCapacity();
            for (on, 0..) |row, k| {
                try nets.append(arena, rank_net[pl.rank[@backingInt(row)]]);
                try pins.append(arena, @intCast(k));
                try roles.append(arena, swap[q][k]);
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
        try emit(arena, b, pl, cache, p, models, swap, callee, inner);
    }
}
