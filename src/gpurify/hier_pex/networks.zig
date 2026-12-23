//! The networks a hierarchical PEX run extracts: a store of some flat
//! polygons, the closed forms over it, and the nodes and elements one
//! side of the split keeps. In: the flat store, the polygons and their
//! nets, the extraction problem. Out: `ParasiticNetwork`s.
//!
//! A master's network is its representative's polygons, one net per
//! class (classes.zig), extracted whole; it keeps every element with an
//! internal end, each boundary region it touches a port of one node
//! (ports.zig). The context's is every top net's polygons (and the shapes
//! that can stand between two of them; for the pattern tables, the
//! neighbours they read), extracted whole; it keeps the
//! elements between top nets. A net is one side's or the other's, so no
//! element is kept twice, and every element of the flat run is one
//! side's (homes.zig): the union is the flat network.
//!
//! Contents:
//! - `pub const Sub = struct`, `Sub.deinit`
//! - `pub fn subInto(gpa: Allocator, flat: *const GeometryStore, polys: []const u32, nets: []const u32, net_count: u32, out: *Sub) Allocator.Error!void`
//! - `pub const Role = enum { keep, port, drop }`, `pub const no_class: u32`
//! - `pub fn touchInto(raw: *const ParasiticNetwork, role: []const Role, touched: []bool) void`
//! - `pub fn remapInto(gpa: Allocator, raw: *const ParasiticNetwork, role: []const Role, class_of: []const u32, out: *ParasiticNetwork) Allocator.Error!void`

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

/// What a side keeps of a class: its nodes and elements, one node that
/// elements of other classes end on, or nothing.
pub const Role = enum { keep, port, drop };

/// A raw node no class keeps.
pub const no_class: u32 = std.math.maxInt(u32);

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
    try out.store.skipAs(gpa, flat);
    // Ascending flat rows are ascending layers: the stable sort keeps them.
    for (perm.items, 0..) |old, new| assert(old == new);
    try out.poly_net.resize(gpa, nets.len);
    @memcpy(out.poly_net.items, nets);
    try out.nets.buildInto(gpa, out.poly_net.items, net_count);
}

/// Flags `touched[node]` for every node of a net not kept that an element
/// with a kept end reaches: the ports a master needs.
pub fn touchInto(raw: *const ParasiticNetwork, role: []const Role, touched: []bool) void {
    assert(touched.len == raw.nodeCount());
    const nets = raw.node_net.items;
    for (raw.from.items, raw.to.items) |from, to| {
        const a = nets[@backingInt(from)];
        const b: ?u32 = if (to == .ground) null else nets[@backingInt(to)];
        const keep_a = role[a] == .keep;
        const keep_b = if (b) |n| role[n] == .keep else false;
        if (keep_a and b != null and !keep_b) touched[@backingInt(to)] = true;
        if (keep_b and !keep_a) touched[@backingInt(from)] = true;
    }
}

/// `raw` kept to `class_of` (per raw node its class, `no_class` to drop
/// it) into `out`, cleared first: each class's nodes, ascending by class;
/// every element with both ends kept and one of them on a class whose
/// role is `keep`; canonical. A class past every raw net follows them all.
pub fn remapInto(gpa: Allocator, raw: *const ParasiticNetwork, role: []const Role, class_of: []const u32, out: *ParasiticNetwork) Allocator.Error!void {
    out.clear();
    const nets = raw.node_net.items;
    assert(class_of.len == nets.len);
    const map = try gpa.alloc(NodeId, nets.len);
    defer gpa.free(map);
    @memset(map, .ground);
    // A class numbered as a raw net has its place in that net's run; the
    // others come last, in node order, which is theirs (ports.zig).
    for ([_]bool{ true, false }) |own| for (nets, raw.node_layer.items, class_of, 0..) |net, layer, c, i| {
        if (c == no_class or (c == net) != own) continue;
        const folds = role[c] == .port and i > 0 and class_of[i - 1] == c;
        if (!folds) {
            try out.node_net.append(gpa, c);
            try out.node_layer.append(gpa, layer);
        }
        map[i] = NodeId.at(out.nodeCount() - 1);
    };
    for (raw.from.items, raw.to.items, raw.kind.items, raw.value.items) |from, to, kind, value| {
        const a = class_of[@backingInt(from)];
        const b = if (to == .ground) no_class else class_of[@backingInt(to)];
        if (a == no_class or (to != .ground and b == no_class)) continue;
        if (role[a] != .keep and (to == .ground or role[b] != .keep)) continue;
        try out.push(gpa, map[@backingInt(from)], if (to == .ground) .ground else map[@backingInt(to)], kind, value);
    }
    try out.sortCanonical(gpa);
    assert(out.nodeCount() <= raw.nodeCount());
    assert(std.sort.isSorted(u32, out.node_net.items, {}, std.sort.asc(u32)));
}

// ---- tests ----

test "remap keeps a kept net's nodes, a port's touched node, a split port last, and drops the rest" {
    // Oracle: hand count. Net 0 kept (2 nodes, a resistor between), net 1
    // a boundary (2 nodes), net 2 dropped. Coupling 0-1 is on 1's second
    // node alone, so that node is the port; 1-1 resistance and 1-2
    // coupling go; 0's ground cap stays. With net 1's second node its own
    // class 3, net 2's place in the order is before it.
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
    var touched: [5]bool = @splat(false);
    touchInto(&raw, &.{ .keep, .drop, .drop }, &touched);
    try std.testing.expectEqualSlices(bool, &.{ false, false, false, true, false }, &touched);
    const role = [_]Role{ .keep, .port, .drop, .port };
    var out: ParasiticNetwork = .empty;
    defer out.deinit(gpa);
    try remapInto(gpa, &raw, &role, &.{ 0, 0, no_class, 1, no_class }, &out);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 1 }, out.node_net.items);
    try std.testing.expectEqual(@as(usize, 3), out.elementCount());
    try std.testing.expectEqualSlices(f64, &.{ 5, 2, 3 }, out.value.items);
    try std.testing.expectEqual(NodeId.at(2), out.to.items[2]);
    try remapInto(gpa, &raw, &role, &.{ 0, 0, 1, 3, no_class }, &out);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 1, 3 }, out.node_net.items);
    try std.testing.expectEqual(NodeId.at(3), out.to.items[2]);
}
