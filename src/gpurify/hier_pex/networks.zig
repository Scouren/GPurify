//! The networks a hierarchical PEX run extracts: a store of some flat
//! polygons, the closed forms over it, and the nodes and elements one
//! side of the split keeps. In: the flat store, the polygons and their
//! nets, the extraction problem. Out: `ParasiticNetwork`s.
//!
//! A master's network is its representative's polygons, one net per
//! class (classes.zig), extracted whole; it keeps every element with an
//! internal end, each boundary class it touches a port collapsed to one
//! node. The context's is every top net's polygons (and, for the pattern
//! tables, the neighbours they read), extracted whole; it keeps the
//! elements between top nets. A net is one side's or the other's, so no
//! element is kept twice, and every element of the flat run is one
//! side's (homes.zig): the union is the flat network, a port node
//! standing for its net.
//!
//! Contents:
//! - `pub const Sub = struct`, `Sub.deinit`
//! - `pub fn subInto(gpa: Allocator, flat: *const GeometryStore, polys: []const u32, nets: []const u32, net_count: u32, out: *Sub) Allocator.Error!void`
//! - `pub const Role = enum { keep, port, drop }`
//! - `pub fn touchInto(raw: *const ParasiticNetwork, role: []const Role, touched: []bool) void`
//! - `pub fn remapInto(gpa: Allocator, raw: *const ParasiticNetwork, role: []const Role, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;
const NodeId = extract.network.NodeId;

/// A store of some flat polygons, and their nets.
pub const Sub = struct {
    store: GeometryStore = .empty,
    poly_net: std.ArrayList(u32) = .empty,
    nets: extract.NetPolys = .empty,

    pub fn deinit(s: *Sub, gpa: Allocator) void {
        s.store.deinit(gpa);
        s.poly_net.deinit(gpa);
        s.nets.deinit(gpa);
    }
};

/// What a side keeps of a net: its nodes, one node standing for it, or
/// nothing.
pub const Role = enum { keep, port, drop };

/// The flat polygons `polys` (ascending), on nets `nets` (one each, below
/// `net_count`), copied into `out` in their order. `O(polys + vertices)`.
pub fn subInto(gpa: Allocator, flat: *const GeometryStore, polys: []const u32, nets: []const u32, net_count: u32, out: *Sub) Allocator.Error!void {
    assert(polys.len == nets.len);
    assert(std.sort.isSorted(u32, polys, {}, std.sort.asc(u32)));
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (polys) |p| {
        const id: geom.PolyId = @fromBackingInt(p);
        const ring = flat.polyVerts(id);
        _ = try b.push(gpa, flat.polyLayer(id), ring.xs, ring.ys);
    }
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, @intCast(flat.layerCount()), &out.store, &perm);
    // Ascending flat rows are ascending layers: the stable sort keeps them.
    for (perm.items, 0..) |old, new| assert(old == new);
    try out.poly_net.resize(gpa, nets.len);
    @memcpy(out.poly_net.items, nets);
    try out.nets.buildInto(gpa, out.poly_net.items, net_count);
}

/// Flags `touched[net]` for every net not kept that an element with a
/// kept end reaches: the ports a master needs.
pub fn touchInto(raw: *const ParasiticNetwork, role: []const Role, touched: []bool) void {
    assert(role.len == touched.len);
    const nets = raw.node_net.items;
    for (raw.from.items, raw.to.items) |from, to| {
        const a = nets[@backingInt(from)];
        const b: ?u32 = if (to == .ground) null else nets[@backingInt(to)];
        const keep_a = role[a] == .keep;
        const keep_b = if (b) |n| role[n] == .keep else false;
        if (keep_a and b != null and !keep_b) touched[b.?] = true;
        if (keep_b and !keep_a) touched[a] = true;
    }
}

/// `raw` kept to `role` (one per net past every net `raw` holds) into
/// `out`, cleared first: a kept net's nodes, one node per port net (its
/// first's layer), none for a dropped one; every element with a kept end
/// and no dropped one, its ends mapped; canonical.
pub fn remapInto(gpa: Allocator, raw: *const ParasiticNetwork, role: []const Role, out: *ParasiticNetwork) Allocator.Error!void {
    out.clear();
    const nets = raw.node_net.items;
    const map = try gpa.alloc(NodeId, nets.len);
    defer gpa.free(map);
    for (nets, raw.node_layer.items, 0..) |net, layer, i| {
        const port_again = role[net] == .port and i > 0 and nets[i - 1] == net;
        switch (role[net]) {
            .drop => map[i] = .ground,
            .port => if (port_again) {
                map[i] = map[i - 1];
            } else {
                map[i] = NodeId.at(out.nodeCount());
                try out.node_net.append(gpa, net);
                try out.node_layer.append(gpa, layer);
            },
            .keep => {
                map[i] = NodeId.at(out.nodeCount());
                try out.node_net.append(gpa, net);
                try out.node_layer.append(gpa, layer);
            },
        }
    }
    for (raw.from.items, raw.to.items, raw.kind.items, raw.value.items) |from, to, kind, value| {
        const a = nets[@backingInt(from)];
        const keep_a = role[a] == .keep;
        const keep_b = to != .ground and role[nets[@backingInt(to)]] == .keep;
        const drops = role[a] == .drop or (to != .ground and role[nets[@backingInt(to)]] == .drop);
        if (drops or !(keep_a or keep_b)) continue;
        const far: NodeId = if (to == .ground) .ground else map[@backingInt(to)];
        try out.push(gpa, map[@backingInt(from)], far, kind, value);
    }
    try out.sortCanonical(gpa);
    assert(out.nodeCount() <= raw.nodeCount());
    assert(std.sort.isSorted(u32, out.node_net.items, {}, std.sort.asc(u32)));
}

// ---- tests ----

test "remap keeps a kept net's nodes, folds a port to one node and drops the rest" {
    // Oracle: hand count. Net 0 kept (2 nodes, a resistor between), net 1
    // a port (2 nodes), net 2 dropped. Coupling 0-1 on 1's second node
    // lands on 1's one node; 1-1 resistance and 1-2 coupling go; 0's
    // ground cap stays.
    const gpa = std.testing.allocator;
    var raw: ParasiticNetwork = .empty;
    defer raw.deinit(gpa);
    const l: geom.LayerId = @fromBackingInt(0);
    for ([_]u32{ 0, 0, 1, 1, 2 }) |n| {
        try raw.node_net.append(gpa, n);
        try raw.node_layer.append(gpa, l);
    }
    try raw.push(gpa, .at(0), .at(1), .resistance, 5);
    try raw.push(gpa, .at(1), .ground, .ground_cap, 2);
    try raw.push(gpa, .at(1), .at(3), .coupling_cap, 3);
    try raw.push(gpa, .at(2), .at(3), .resistance, 7);
    try raw.push(gpa, .at(3), .at(4), .coupling_cap, 1);
    const role = [_]Role{ .keep, .port, .drop };
    var touched = [_]bool{ false, false, false };
    touchInto(&raw, &role, &touched);
    try std.testing.expectEqualSlices(bool, &.{ false, true, false }, &touched);
    var out: ParasiticNetwork = .empty;
    defer out.deinit(gpa);
    try remapInto(gpa, &raw, &role, &out);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 1 }, out.node_net.items);
    try std.testing.expectEqual(@as(usize, 3), out.elementCount());
    try std.testing.expectEqualSlices(f64, &.{ 5, 2, 3 }, out.value.items);
    try std.testing.expectEqual(NodeId.at(2), out.to.items[2]);
}
