//! A master's ports, one per region its internal elements reach, and the
//! node each meets at every instance. In: a master's raw network and its
//! polygons; every instance's classes. Out: `Split` per master, `Joined`
//! for the run.
//!
//! An internal wire couples to a boundary net at one place on it, and that
//! net's resistance is a chain over its regions, so the port must land on
//! the region it was extracted at. A boundary class is therefore as many
//! ports as it has regions touched: the first keeps the class's number, the
//! others are new classes after the last, on the same net. The place is
//! the region's largest rectangle; moved to an instance it lies inside one
//! region of the flat net, whose node the port meets
//! (`extract.analytical.siteNodesInto`, the lookup the device terminals
//! use). An extraction of one node per net (`c`, `cc`) has one port each.
//!
//! Contents:
//! - `pub const Split = struct { role, base, class_of, box, layer }`
//! - `pub const Request = struct { store, nets, global, owners, splits, inst_first, net }`
//! - `pub const Joined = struct { inst_first, class_net, class_at }`
//! - `pub fn splitInto(arena: Allocator, raw: *const ParasiticNetwork, touched: []const bool, internal: []const bool, lumps: bool, out: *Split) Allocator.Error!void`
//! - `pub fn boxesInto(arena: Allocator, sub: *const networks.Sub, global: []const LayerId, raw: *const ParasiticNetwork, split: *Split) Allocator.Error!void`
//! - `pub fn joinInto(arena: Allocator, scratch: Allocator, req: Request, out: *Joined) extract.analytical.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const extract = @import("extract");
const analytical = extract.analytical;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const networks = @import("networks.zig");
const Role = networks.Role;
const owners = @import("owners.zig");

/// A master's classes with its ports split by region.
pub const Split = struct {
    /// Per class, the new ones after the old.
    role: []Role = &.{},
    /// Per class the class whose net it is on: itself below the old count.
    base: []u32 = &.{},
    /// Per raw node its class, `networks.no_class` for a node dropped.
    class_of: []u32 = &.{},
    /// Per class, a port's place on the representative; undefined for any
    /// other class.
    box: []Bbox = &.{},
    layer: []LayerId = &.{},
};

/// What `joinInto` reads: the flat store and nets, and the instances.
pub const Request = struct {
    store: *const geom.GeometryStore,
    nets: *const extract.NetPolys,
    global: []const LayerId,
    owners: *const owners.Owners,
    splits: []const Split,
    /// Instance `i`'s old classes' nets.
    inst_first: []const u32,
    net: []const u32,
};

/// Every instance's classes, the split ones too.
pub const Joined = struct {
    /// Instance `i`'s classes at `[inst_first[i]..inst_first[i + 1]]`.
    inst_first: []u32 = &.{},
    class_net: []u32 = &.{},
    /// The node a port meets, as its index among its net's nodes; 0 for
    /// any other class.
    class_at: []u32 = &.{},
};

/// `raw`'s classes split into `out` (module doc), `touched` per raw node,
/// `internal` per class; `lumps`: one port per class. The boxes are not
/// set (`boxesInto`).
pub fn splitInto(arena: Allocator, raw: *const ParasiticNetwork, touched: []const bool, internal: []const bool, lumps: bool, out: *Split) Allocator.Error!void {
    assert(touched.len == raw.nodeCount());
    const n = internal.len;
    var role: std.ArrayList(Role) = .empty;
    var base: std.ArrayList(u32) = .empty;
    for (internal, 0..) |in, c| {
        try role.append(arena, if (in) .keep else .drop);
        try base.append(arena, @intCast(c));
    }
    const class_of = try arena.alloc(u32, raw.nodeCount());
    for (raw.node_net.items, touched, class_of) |c, t, *of| {
        of.* = if (internal[c]) c else networks.no_class;
        if (!t) continue;
        assert(!internal[c]);
        of.* = c;
        if (role.items[c] == .port and !lumps) {
            of.* = @intCast(role.items.len);
            try role.append(arena, .port);
            try base.append(arena, c);
        }
        role.items[c] = .port;
    }
    assert(role.items.len >= n and role.items.len == base.items.len);
    out.* = .{ .role = role.items, .base = base.items, .class_of = class_of };
}

/// Each port's place in `sub` (the representative's polygons, one net per
/// old class) into `split`: the largest rectangle of its node's region.
pub fn boxesInto(arena: Allocator, sub: *const networks.Sub, global: []const LayerId, raw: *const ParasiticNetwork, split: *Split) Allocator.Error!void {
    split.box = try arena.alloc(Bbox, split.role.len);
    split.layer = try arena.alloc(LayerId, split.role.len);
    const conducts = try arena.alloc(bool, sub.store.layerCount());
    for (conducts, 0..) |*k, l| k.* = !extract.isGlobal(global, @fromBackingInt(@intCast(l)));
    var regions: extract.conductor.Regions = .empty;
    var at: usize = 0;
    var first: usize = 0;
    for (raw.node_net.items, split.class_of, 0..) |c, of, node| {
        if (node == 0 or raw.node_net.items[node - 1] != c) at = node;
        if (of == networks.no_class or split.role[of] != .port) continue;
        // One class's regions at a time, pushed when its first port is met.
        const have = regions.len() > first and regions.net.items[first] == c;
        if (!have) {
            first = regions.len();
            // The extraction read the same rings: they are valid.
            const refused = try regions.pushNet(arena, &sub.store, sub.nets.polysOf(c), c, conducts, .octilinear);
            assert(refused == null);
        }
        const region: u32 = @intCast(first + node - at);
        assert(region < regions.len());
        const rects = regions.rectsOf(region);
        var best = rects[0];
        for (rects[1..]) |r| if (r.area() > best.area()) {
            best = r;
        };
        split.box[of] = best;
        split.layer[of] = regions.layer.items[region];
    }
}

/// The run's `Joined` (module doc) into `out`, in `arena`.
pub fn joinInto(arena: Allocator, scratch: Allocator, req: Request, out: *Joined) analytical.Error!void {
    const o = req.owners;
    out.inst_first = try arena.alloc(u32, o.inst_master.len + 1);
    var total: usize = 0;
    for (o.inst_master, out.inst_first[0..o.inst_master.len]) |m, *f| {
        f.* = @intCast(total);
        total += req.splits[m].role.len;
    }
    assert(total <= std.math.maxInt(u32));
    out.inst_first[o.inst_master.len] = @intCast(total);
    out.class_net = try arena.alloc(u32, total);
    out.class_at = try arena.alloc(u32, total);
    @memset(out.class_at, 0);
    var row: std.ArrayList(u32) = .empty;
    var net: std.ArrayList(u32) = .empty;
    var box: std.ArrayList(Bbox) = .empty;
    var layer: std.ArrayList(LayerId) = .empty;
    for (o.inst_master, 0..) |m, i| {
        const s = &req.splits[m];
        const rep = o.master_rep[m];
        const dx = o.inst_dx[i] - o.inst_dx[rep];
        const dy = o.inst_dy[i] - o.inst_dy[rep];
        for (s.role, s.base, 0..) |role, base, c| {
            const at = out.inst_first[i] + c;
            out.class_net[at] = req.net[req.inst_first[i] + base];
            if (role != .port) continue;
            const b = s.box[c];
            try row.append(scratch, @intCast(at));
            try net.append(scratch, out.class_net[at]);
            try box.append(scratch, .{ .xlo = b.xlo + dx, .ylo = b.ylo + dy, .xhi = b.xhi + dx, .yhi = b.yhi + dy });
            try layer.append(scratch, s.layer[c]);
        }
    }
    const starts = try scratch.alloc(u32, row.items.len + 1);
    for (starts, 0..) |*s, k| s.* = @intCast(k);
    const node = try scratch.alloc(u32, row.items.len);
    var refusal: analytical.Refusal = .{};
    try analytical.siteNodesInto(scratch, req.store, req.nets, req.global, .{ .net = net.items, .box = box.items, .layer_start = starts, .layer = layer.items }, node, &refusal);
    for (row.items, node) |at, k| {
        // The instance's rings are the representative's moved, all of them
        // on this net.
        assert(k != analytical.no_site);
        out.class_at[at] = k;
    }
}
