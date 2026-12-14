//! What a compared pair learns from the pairs around it (catalog LVS-010,
//! LVS-017). From its parents, built first: which of its pins every kept
//! placement joins outside, which the flat comparison sees as one net, so
//! the pair's own graphs join them too. From its own comparison, read by
//! its parents: each pin's role, the position of the reference port its
//! net paired with; a pin that paired with no port, on either side, takes
//! the one role `wild`, so a parent compares a failing child as a black
//! box by its pins, its unpaired pins interchangeable.
//!
//! Six questions:
//! 1. In/out: the parents' graphs, or the pair's comparison → per pin a
//!    representative pin, or a role.
//! 2. How many: one entry per pin of the pair (a layout net class, a
//!    reference port).
//! 3. How wide: pins `u32`; roles `u16` (`wild` the last, so a kept
//!    cell has fewer than `wild` ports).
//! 4. Access: by pin.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const wild: u16`, `pub const Roles = struct`, `pub const Joined = struct`
//! - `pub fn joinedInto(arena: Allocator, built: []const Builder, q: u32, pins: usize) Allocator.Error![]u32`
//! - `pub fn rolesOf(arena: Allocator, netlist: *const Netlist, pl: *const Plan, p: u32, lg: *const CellGraph, rg: *const CellGraph, t: *const lvs.Traced, joined: Joined) Error!Roles`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const lvs = @import("check").lvs;
const Plan = @import("plan.zig").Plan;
const cellgraph = @import("cellgraph.zig");
const CellGraph = cellgraph.CellGraph;
const Builder = cellgraph.Builder;
const none = cellgraph.none;
const Error = @import("reference_graph.zig").Error;

/// The role of a pin that paired with no port: past every port position.
pub const wild: u16 = std.math.maxInt(u16);

/// A compared child's pin roles: per layout net class, per reference port.
pub const Roles = struct { layout: []u16, reference: []u16 };

/// Per side, each pin's representative (`joinedInto`).
pub const Joined = struct { layout: []const u32, reference: []const u32 };

/// Per pin of pair `q` on one side (`pins` of them), the least pin that
/// every placement of `q` kept in `built` (builders before `finish`)
/// joins it to outside; the pin
/// itself where one placement keeps them apart or none keeps `q`.
pub fn joinedInto(arena: Allocator, built: []const Builder, q: u32, pins: usize) Allocator.Error![]u32 {
    const class = try arena.alloc(u32, pins);
    @memset(class, 0);
    const label = try arena.alloc(u64, pins);
    var next: std.AutoHashMapUnmanaged(struct { u32, u64 }, u32) = .empty;
    var placements: u64 = 0;
    for (built) |*b| {
        for (b.cells.items, 0..) |cell, k| {
            if (cell.pair != q) continue;
            placements += 1;
            // Every pin as placed, kept or dropped: a parent net joining
            // two pins and nothing else still joins them.
            for (label, 0..) |*l, pin| l.* = (@as(u64, 1) << 63) | pin;
            for (b.cell_term.items[b.cell_term_start.items[k]..b.cell_term_start.items[k + 1]]) |t| label[t.pin] = t.net;
            next.clearRetainingCapacity();
            for (class, label) |*c, l| {
                const got = try next.getOrPut(arena, .{ c.*, l });
                if (!got.found_existing) got.value_ptr.* = next.count() - 1;
                c.* = got.value_ptr.*;
            }
        }
    }
    const rep = try arena.alloc(u32, pins);
    const first_of = try arena.alloc(u32, pins);
    @memset(first_of, none);
    for (rep, class, 0..) |*r, c, pin| {
        if (placements == 0) {
            r.* = @intCast(pin);
            continue;
        }
        if (first_of[c] == none) first_of[c] = @intCast(pin);
        r.* = first_of[c];
        assert(r.* <= pin);
    }
    return rep;
}

/// Pair `p`'s pin roles from its comparison `t` (module doc): per layout
/// net class, the position of the reference port whose net its own paired
/// with, else `wild`; per port, its position when its net paired, else
/// `wild`. Pins `joined` (`joinedInto`, per side) share their
/// representative's role.
pub fn rolesOf(arena: Allocator, netlist: *const Netlist, pl: *const Plan, p: u32, lg: *const CellGraph, rg: *const CellGraph, t: *const lvs.Traced, joined: Joined) Error!Roles {
    const subckt = pl.pairs.reference.items[p];
    const ports = netlist.portsOf(subckt);
    if (ports.len >= wild) return error.TooManyPins;
    assert(joined.reference.len == ports.len);
    // Per net rank, the position of the first port on it.
    const port_of_rank = try arena.alloc(u32, pl.netsOf(subckt).len);
    @memset(port_of_rank, none);
    for (ports, joined.reference) |port, rep| {
        const r = pl.rank[@backingInt(port)];
        if (port_of_rank[r] == none) port_of_rank[r] = rep;
    }
    const paired = try arena.alloc(bool, port_of_rank.len);
    @memset(paired, false);
    const out: Roles = .{ .layout = try arena.alloc(u16, joined.layout.len), .reference = try arena.alloc(u16, ports.len) };
    @memset(out.layout, wild);
    if (t.reference_mate.items.len > 0) {
        const ref_devices: u32 = @intCast(t.reference_row_start.items.len - 1);
        const layout_devices: u32 = @intCast(t.layout_row_start.items.len - 1);
        for (t.reference_net_origin.items, 0..) |given, reduced| {
            const rank = rg.net_of.items[given];
            if (rank == none or port_of_rank[rank] == none) continue;
            const mate = t.reference_mate.items[ref_devices + reduced];
            if (mate == lvs.compare.unpaired) continue;
            assert(mate >= layout_devices);
            const class = lg.net_of.items[t.layout_net_origin.items[mate - layout_devices]];
            if (class == none) continue;
            out.layout[class] = @intCast(port_of_rank[rank]);
            paired[rank] = true;
        }
    }
    for (out.layout, joined.layout) |*r, rep| r.* = out.layout[rep];
    for (out.reference, joined.reference) |*r, rep| {
        const rank = pl.rank[@backingInt(ports[rep])];
        r.* = if (paired[rank]) @intCast(port_of_rank[rank]) else wild;
    }
    return out;
}

// ---- tests ----

test "pins every placement joins share a representative; one placement apart keeps them apart" {
    // Oracle: hand-worked. Pair 1 placed twice in one parent: pins 0 and 2
    // on one net both times, pin 1 with them once.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b: cellgraph.Builder = .{};
    var nets: [3]u32 = undefined;
    for (&nets) |*n| n.* = try b.freshNet(arena, none, null);
    try b.addCell(arena, 1, @fromBackingInt(0), &.{ nets[0], nets[0], nets[0] }, &.{ 0, 1, 2 }, &.{ 0, 1, 2 });
    try b.addCell(arena, 1, @fromBackingInt(0), &.{ nets[1], nets[2], nets[1] }, &.{ 0, 1, 2 }, &.{ 0, 1, 2 });
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 0 }, try joinedInto(arena, &.{b}, 1, 3));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, try joinedInto(arena, &.{b}, 0, 3));
}
