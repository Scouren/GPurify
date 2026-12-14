//! Selected-net output (P34): a parasitic network kept to some of its
//! nets. In: a canonical network and a keep flag per net. Out: the kept
//! nets' nodes, in their order, and their elements; canonical. New.
//!
//! A kept net keeps every node, resistance, inductance and capacitance to
//! ground. A coupling to a dropped net becomes that much capacitance to
//! ground on the kept end, as StarRC writes a selected net beside one it
//! does not write, so a kept net keeps its total capacitance. A mutual
//! inductance or substrate resistance to a dropped net is left out: it
//! names a node the network no longer holds, and grounding it would draw
//! a path that does not exist. An element wholly on dropped nets goes. A
//! node inside a device keeps its row in the device table when its net is
//! kept.
//!
//! Contents:
//! - `pub fn keepNetsInto(gpa: Allocator, n: *const ParasiticNetwork, keep: []const bool, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network = @import("network.zig");
const NodeId = network.NodeId;
const ParasiticNetwork = network.ParasiticNetwork;

/// `n` kept to the nets `keep` flags (one flag per net past every net `n`
/// holds) into `out`, cleared first (module doc). `n` must be canonical.
pub fn keepNetsInto(gpa: Allocator, n: *const ParasiticNetwork, keep: []const bool, out: *ParasiticNetwork) Allocator.Error!void {
    out.clear();
    const nets = n.node_net.items;
    // Each node's row in `out`; `.ground` for a dropped one.
    const row = try gpa.alloc(NodeId, nets.len);
    defer gpa.free(row);
    for (nets, n.node_layer.items, row) |net, layer, *r| {
        assert(net < keep.len);
        r.* = .ground;
        if (!keep[net]) continue;
        r.* = .at(out.nodeCount());
        try out.node_net.append(gpa, net);
        try out.node_layer.append(gpa, layer);
    }
    for (n.from.items, n.to.items, n.kind.items, n.value.items) |from, to, kind, value| {
        assert(from != .ground);
        const near = row[@backingInt(from)];
        const far: NodeId = if (to == .ground) .ground else row[@backingInt(to)];
        const far_dropped = to != .ground and far == .ground;
        if (near != .ground and !far_dropped) {
            try out.push(gpa, near, far, kind, value);
        } else if (kind == .coupling_cap and (near != .ground or far != .ground)) {
            // One end kept, the other dropped: ground on the kept end.
            try out.push(gpa, if (near != .ground) near else far, .ground, .ground_cap, value);
        }
    }
    for (n.inner_device.items, n.inner_terminal.items, n.inner_node.items) |device, terminal, node| {
        const kept = row[@backingInt(node)];
        if (kept == .ground) continue;
        try out.inner_device.append(gpa, device);
        try out.inner_terminal.append(gpa, terminal);
        try out.inner_node.append(gpa, kept);
    }
    try out.sortCanonical(gpa);
    assert(out.nodeCount() <= n.nodeCount());
    assert(out.elementCount() <= n.elementCount());
}

// ---- tests ----

const testing = std.testing;
const LayerId = @import("geom").LayerId;

test "keepNetsInto keeps a net's total capacitance and drops what names a dropped node" {
    // Oracle: a hand count. Net 0 (nodes 0, 1): R 5 between them, C 2 to
    // ground, coupling 3 to net 1 and 4 to net 2, a substrate resistance 7
    // to net 1; net 1 (node 2) and net 2 (node 3). Keeping nets 0 and 2:
    // net 0 holds R 5, C 2, a ground C 3 (its coupling to net 1) and the
    // coupling 4 to net 2, renumbered node 3 → 2; total 2 + 3 + 4 = 9, as
    // before. Planted fault: dropping a coupling instead of grounding it
    // leaves net 0's total at 6 (red).
    const gpa = testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    const l0: LayerId = @fromBackingInt(0);
    try n.node_net.appendSlice(gpa, &.{ 0, 0, 1, 2 });
    try n.node_layer.appendNTimes(gpa, l0, 4);
    try n.push(gpa, .at(0), .at(1), .resistance, 5);
    try n.push(gpa, .at(0), .ground, .ground_cap, 2);
    try n.push(gpa, .at(1), .at(2), .coupling_cap, 3);
    try n.push(gpa, .at(1), .at(3), .coupling_cap, 4);
    try n.push(gpa, .at(0), .at(2), .substrate_resistance, 7);
    try n.sortCanonical(gpa);
    var out: ParasiticNetwork = .empty;
    defer out.deinit(gpa);
    try keepNetsInto(gpa, &n, &.{ true, false, true }, &out);
    try testing.expectEqualSlices(u32, &.{ 0, 0, 2 }, out.node_net.items);
    try testing.expectEqualSlices(NodeId, &.{ .at(0), .at(0), .at(1), .at(1) }, out.from.items);
    try testing.expectEqualSlices(NodeId, &.{ .ground, .at(1), .ground, .at(2) }, out.to.items);
    try testing.expectEqualSlices(network.Kind, &.{ .ground_cap, .resistance, .ground_cap, .coupling_cap }, out.kind.items);
    try testing.expectEqualSlices(f64, &.{ 2, 5, 3, 4 }, out.value.items);
    var totals: std.ArrayList(f64) = .empty;
    defer totals.deinit(gpa);
    try out.capacitancePerNetInto(gpa, &totals);
    try testing.expectEqual(@as(f64, 9), totals.items[0]);
}
