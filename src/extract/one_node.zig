//! Nets a network gives one node and no resistance. In: the network the
//! closed forms extracted, the nets it leaves in pieces (only a layer with
//! no stated resistance joins them) and the nets drawn on such layers
//! alone, which it has no node for. Out: the same network with one node on
//! each of both, in canonical order, every other net's elements untouched.
//!
//! A net of the first kind keeps the capacitance of its layers the process
//! describes, summed: to ground into one element and to each other node
//! into one, as `extraction c` lumps every net (reduce.zig). Which piece a
//! charge sits on is what the missing resistance would say.
//!
//! Contents:
//! - `pub const Bare = struct { net: u32, layer: LayerId }`
//! - `pub fn settle(gpa: Allocator, network: *ParasiticNetwork, lumped: []const u32, bare: []const Bare) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const geom = @import("geom");
const LayerId = geom.LayerId;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const Kind = network_mod.Kind;
const ParasiticNetwork = network_mod.ParasiticNetwork;

/// A net with no shape on a described layer, and the layer it is drawn on.
pub const Bare = struct { net: u32, layer: LayerId };

/// Merges each net of `lumped` into its first node and adds one node per
/// row of `bare` (module doc). Both ascend by net and no net is in both;
/// asserts that a bare net has no node and that the network holds only
/// resistances, ground and coupling capacitances and no device's node.
pub fn settle(gpa: Allocator, network: *ParasiticNetwork, lumped: []const u32, bare: []const Bare) Allocator.Error!void {
    assert(network.inner_node.items.len == 0);
    if (lumped.len == 0 and bare.len == 0) return;
    const old = network.nodeCount();
    const moved = try gpa.alloc(NodeId, old);
    defer gpa.free(moved);
    var node_net: std.ArrayList(u32) = .empty;
    errdefer node_net.deinit(gpa);
    var node_layer: std.ArrayList(LayerId) = .empty;
    errdefer node_layer.deinit(gpa);
    // Whether each new node stands for a whole net.
    var whole: std.ArrayList(bool) = .empty;
    defer whole.deinit(gpa);
    var added: usize = 0;
    for (network.node_net.items, network.node_layer.items, moved, 0..) |net, layer, *to, row| {
        while (added < bare.len and bare[added].net <= net) : (added += 1) {
            assert(bare[added].net != net);
            try pushNode(gpa, &node_net, &node_layer, &whole, bare[added].net, bare[added].layer, true);
        }
        const one = std.sort.binarySearch(u32, lumped, net, orderU32) != null;
        const first = row == 0 or network.node_net.items[row - 1] != net;
        if (first or !one) try pushNode(gpa, &node_net, &node_layer, &whole, net, layer, one);
        to.* = .at(node_net.items.len - 1);
    }
    for (bare[added..]) |b| try pushNode(gpa, &node_net, &node_layer, &whole, b.net, b.layer, true);
    assert(std.sort.isSorted(u32, node_net.items, {}, std.sort.asc(u32)));

    const count = network.elementCount();
    var kept: usize = 0;
    for (0..count) |e| {
        const kind = network.kind.items[e];
        assert(kind == .resistance or kind == .ground_cap or kind == .coupling_cap);
        const from = moved[@backingInt(network.from.items[e])];
        const to: NodeId = if (network.to.items[e] == .ground) .ground else moved[@backingInt(network.to.items[e])];
        // A resistance or a coupling inside one node shorts out.
        if (from == to) continue;
        set(network, kept, from, to, kind, network.value.items[e]);
        kept += 1;
    }
    shrink(network, kept);
    network.node_net.deinit(gpa);
    network.node_layer.deinit(gpa);
    network.node_net = node_net;
    network.node_layer = node_layer;
    try network.sortCanonical(gpa);

    // One element per pair of nodes where a whole net is an end: a left
    // fold in canonical order.
    var out: usize = 0;
    for (0..kept) |e| {
        const from = network.from.items[e];
        const to = network.to.items[e];
        const kind = network.kind.items[e];
        const value = network.value.items[e];
        const sums = whole.items[@backingInt(from)] or (to != .ground and whole.items[@backingInt(to)]);
        if (sums and out > 0 and network.from.items[out - 1] == from and network.to.items[out - 1] == to and network.kind.items[out - 1] == kind) {
            network.value.items[out - 1] += value;
            continue;
        }
        set(network, out, from, to, kind, value);
        out += 1;
    }
    shrink(network, out);
    assert(network.elementCount() <= count);
}

// ---- private ----

fn pushNode(gpa: Allocator, node_net: *std.ArrayList(u32), node_layer: *std.ArrayList(LayerId), whole: *std.ArrayList(bool), net: u32, layer: LayerId, one: bool) Allocator.Error!void {
    try node_net.append(gpa, net);
    try node_layer.append(gpa, layer);
    try whole.append(gpa, one);
}

fn set(n: *ParasiticNetwork, at: usize, from: NodeId, to: NodeId, kind: Kind, value: f64) void {
    n.from.items[at] = from;
    n.to.items[at] = to;
    n.kind.items[at] = kind;
    n.value.items[at] = value;
}

fn shrink(n: *ParasiticNetwork, count: usize) void {
    n.from.shrinkRetainingCapacity(count);
    n.to.shrinkRetainingCapacity(count);
    n.kind.shrinkRetainingCapacity(count);
    n.value.shrinkRetainingCapacity(count);
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

// ---- tests ----

test "a net in pieces becomes one node with its capacitance summed, a bare one gets a node, the rest is untouched" {
    // Oracle: by hand. Net 1 (nodes 0, 1, 2) is lumped, nets 0 and 4 are
    // drawn on layer 9 alone, net 2 (nodes 3 and 4)
    // stays. Net 1's 7 ohm goes, its ground capacitance is 1 + 2 fF, its
    // coupling to node 3 is 0.25 + 0.5 fF and the one between two of its
    // own nodes goes; net 2 keeps 3 ohm and two ground capacitances.
    const gpa = testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 1, 1, 1, 2, 2 });
    try n.node_layer.appendSlice(gpa, &.{ @fromBackingInt(3), @fromBackingInt(4), @fromBackingInt(3), @fromBackingInt(5), @fromBackingInt(6) });
    try n.push(gpa, .at(0), .ground, .ground_cap, 1.0);
    try n.push(gpa, .at(0), .at(1), .resistance, 7.0);
    try n.push(gpa, .at(0), .at(3), .coupling_cap, 0.25);
    try n.push(gpa, .at(1), .at(2), .coupling_cap, 9.0);
    try n.push(gpa, .at(2), .ground, .ground_cap, 2.0);
    try n.push(gpa, .at(2), .at(3), .coupling_cap, 0.5);
    try n.push(gpa, .at(3), .ground, .ground_cap, 0.125);
    try n.push(gpa, .at(3), .at(4), .resistance, 3.0);
    try n.push(gpa, .at(4), .ground, .ground_cap, 0.0625);
    try settle(gpa, &n, &.{1}, &.{ .{ .net = 0, .layer = @fromBackingInt(9) }, .{ .net = 4, .layer = @fromBackingInt(9) } });
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 2, 4 }, n.node_net.items);
    const layers = [_]LayerId{ @fromBackingInt(9), @fromBackingInt(3), @fromBackingInt(5), @fromBackingInt(6), @fromBackingInt(9) };
    try testing.expectEqualSlices(LayerId, &layers, n.node_layer.items);
    try testing.expectEqualSlices(NodeId, &.{ .at(1), .at(1), .at(2), .at(2), .at(3) }, n.from.items);
    try testing.expectEqualSlices(NodeId, &.{ .ground, .at(2), .ground, .at(3), .ground }, n.to.items);
    try testing.expectEqualSlices(Kind, &.{ .ground_cap, .coupling_cap, .ground_cap, .resistance, .ground_cap }, n.kind.items);
    try testing.expectEqualSlices(f64, &.{ 3.0, 0.75, 0.125, 3.0, 0.0625 }, n.value.items);
}
