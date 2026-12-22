//! The flat network of a hierarchical run: every master's network copied
//! at each of its instances, each internal class onto its flat net, each
//! port onto the node of the flat net it meets there (ports.zig), and the
//! context's network beside them. In: a `HierPex` and a stack. Out: a
//! canonical `ParasiticNetwork` over flat nets, which every flat reader
//! (the report, the flat writers, the database) takes as the flat run's.
//!
//! Contents:
//! - `pub fn flatInto(arena: Allocator, scratch: Allocator, hp: *const HierPex, stack: usize, net_count: u32, out: *ParasiticNetwork) Allocator.Error!void`
//! - `pub fn topPinsInto(hp: *const HierPex, flat: *const ParasiticNetwork, flat_pin: []const NodeId, out: []NodeId) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;
const root = @import("root.zig");
const HierPex = root.HierPex;

const none: u32 = std.math.maxInt(u32);

/// `hp` on stack `stack` (0 the nominal) flattened into `out`, cleared
/// first, its lists in `arena` (module doc). `O(flat nodes + elements)`.
pub fn flatInto(arena: Allocator, scratch: Allocator, hp: *const HierPex, stack: usize, net_count: u32, out: *ParasiticNetwork) Allocator.Error!void {
    out.clear();
    const top = &hp.top[stack];
    // Where each flat net's nodes come from: the context's run, or an
    // instance's internal class.
    const top_first = try runsInto(scratch, top.node_net.items, net_count);
    const owner = try scratch.alloc(u32, net_count);
    const owner_class = try scratch.alloc(u32, net_count);
    @memset(owner, none);
    for (hp.inst_master, 0..) |m, i| {
        const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
        for (hp.masters[m].role, nets, 0..) |r, net, c| if (r == .keep) {
            assert(owner[net] == none);
            owner[net] = @intCast(i);
            owner_class[net] = @intCast(c);
        };
    }
    // Per master and class, its run of nodes.
    const class_first = try scratch.alloc([]const u32, hp.masters.len);
    for (hp.masters, class_first) |*m, *f| f.* = try runsInto(scratch, m.networks[stack].node_net.items, @intCast(m.role.len));
    // Nodes, net by net; each instance's master nodes mapped as they land.
    const inst_base = try scratch.alloc(u32, hp.inst_master.len + 1);
    var at: u32 = 0;
    for (hp.inst_master, 0..) |m, i| {
        inst_base[i] = at;
        at += @intCast(hp.masters[m].networks[stack].nodeCount());
    }
    inst_base[hp.inst_master.len] = at;
    const inst_map = try scratch.alloc(NodeId, at);
    @memset(inst_map, .ground);
    const top_map = try scratch.alloc(NodeId, top.nodeCount());
    const net_first = try scratch.alloc(NodeId, net_count);
    @memset(net_first, .ground);
    for (0..net_count) |net_| {
        const net: u32 = @intCast(net_);
        if (owner[net] == none) {
            for (top_first[net]..top_first[net + 1]) |k| {
                top_map[k] = try copyNode(arena, out, net, top, k);
                if (k == top_first[net]) net_first[net] = top_map[k];
            }
            continue;
        }
        const i = owner[net];
        const m = hp.inst_master[i];
        const mine = &hp.masters[m].networks[stack];
        const c = owner_class[net];
        for (class_first[m][c]..class_first[m][c + 1]) |k| {
            inst_map[inst_base[i] + k] = try copyNode(arena, out, net, mine, k);
            if (k == class_first[m][c]) net_first[net] = inst_map[inst_base[i] + k];
        }
    }
    // Ports: the node met at each instance.
    for (hp.inst_master, 0..) |m, i| {
        const nets = hp.class_net[hp.inst_first[i]..hp.inst_first[i + 1]];
        const mine = &hp.masters[m].networks[stack];
        for (mine.node_net.items, 0..) |c, k| if (hp.masters[m].role[c] == .port) {
            const met = @backingInt(net_first[nets[c]]) + hp.class_at[hp.inst_first[i] + c];
            assert(out.node_net.items[met] == nets[c]);
            inst_map[inst_base[i] + k] = NodeId.at(met);
        };
    }
    try copyElements(arena, out, top, top_map);
    for (hp.inst_master, 0..) |m, i| try copyElements(arena, out, &hp.masters[m].networks[stack], inst_map[inst_base[i]..inst_base[i + 1]]);
    try out.sortCanonical(arena);
    assert(std.sort.isSorted(u32, out.node_net.items, {}, std.sort.asc(u32)));
}

/// Each flat net's pin node in the nominal context network into `out`
/// (one per flat net): `flat_pin`'s, a node of the nominal flat network
/// (`flatInto`), at the same place in its net's run; `.ground` for a net
/// the context does not hold or with no pin.
pub fn topPinsInto(hp: *const HierPex, flat: *const ParasiticNetwork, flat_pin: []const NodeId, out: []NodeId) void {
    assert(out.len == flat_pin.len);
    const top = &hp.top[0];
    for (out, flat_pin, 0..) |*o, pin, n| {
        o.* = .ground;
        if (pin == .ground) continue;
        const at = top.firstNode(@intCast(n)) orelse continue;
        const first = flat.firstNode(@intCast(n)) orelse continue;
        const index = @backingInt(pin) - @backingInt(first);
        assert(@backingInt(at) + index < top.nodeCount() and top.node_net.items[@backingInt(at) + index] == n);
        o.* = NodeId.at(@backingInt(at) + index);
    }
}

// ---- private ----

/// Per net (below `count`) the first of its run in `node_net` (ascending),
/// one more entry at the end.
fn runsInto(scratch: Allocator, node_net: []const u32, count: u32) Allocator.Error![]u32 {
    const first = try scratch.alloc(u32, @as(usize, count) + 1);
    var k: u32 = 0;
    for (0..count + 1) |net| {
        while (k < node_net.len and node_net[k] < net) k += 1;
        first[net] = k;
    }
    assert(first[count] == node_net.len);
    return first;
}

fn copyNode(arena: Allocator, out: *ParasiticNetwork, net: u32, from: *const ParasiticNetwork, k: usize) Allocator.Error!NodeId {
    const id = NodeId.at(out.nodeCount());
    try out.node_net.append(arena, net);
    try out.node_layer.append(arena, from.node_layer.items[k]);
    return id;
}

fn copyElements(arena: Allocator, out: *ParasiticNetwork, from: *const ParasiticNetwork, map: []const NodeId) Allocator.Error!void {
    assert(map.len == from.nodeCount());
    for (from.from.items, from.to.items, from.kind.items, from.value.items) |a, b, kind, value| {
        const far: NodeId = if (b == .ground) .ground else map[@backingInt(b)];
        assert(map[@backingInt(a)] != .ground);
        try out.push(arena, map[@backingInt(a)], far, kind, value);
    }
}
