//! Hierarchical net tracing for ERC: the nets that cross a cell boundary,
//! joined through every placement into flat nets, without the flat
//! extraction. In: the layout extracted cell by cell (`hier_lvs`), each
//! cell's classes (part.zig) and the polygons' flat ids (ids.zig). Out:
//! `Traced`, the open nets as one design over a store of their own
//! polygons placed, in flat id order, with each row's flat id (nets ranked
//! by least flat polygon, as the flat extraction ranks them; the devices
//! with a terminal on one, in walk order, no marker; the top's labels on
//! them), and how many times each cell is placed.
//!
//! The walk visits every placement from the top, children first within a
//! parent, as the flattener does. An instance of a cell takes one node per
//! open class of the cell; each of the cell's joins unites a node of its
//! own with one of the child instance it names; every polygon of an open
//! class is named by its flat id at the instance's placement. Two
//! instances' copies of one shape (a child's shape the parent's store
//! brought in) name one flat id, so a net's polygons are each listed once;
//! under path ids a brought-in or derived polygon has none and is left
//! out (the child names the first; the second is never a net's least).
//!
//! Six questions:
//! 1. In/out: per-cell circuits → one design (`part.Part`) over its own
//!    store, the flat id per row, and a count per cell.
//! 2. How many: nodes Σ instances × open classes; polygon records
//!    Σ instances × open polygons; devices Σ instances × devices with an
//!    open terminal.
//! 3. How wide: nodes and flat rows `u32` (asserted below 2^32), counts `u64`.
//! 4. Access: the walk appends; a sort by node root then by flat row.
//! 5. Lifetime: one ERC stage, its scratch arena.
//! 6. Parallel: none; the walk is in placement order.
//!
//! Contents:
//! - `pub const Traced = struct`, `pub const Inputs = struct`, `pub const Error`
//! - `pub fn traceInto(arena: Allocator, in: Inputs, out: *Traced) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const hier = geom.hier;
const CellId = hier.CellId;
const Place = hier.Place;
const topology = @import("check").topology;
const NetId = topology.net.NetId;
const hier_lvs = @import("../hier_lvs/root.zig");
const Extraction = hier_lvs.Extraction;
const Join = hier_lvs.Join;
const part = @import("part.zig");
const Classes = part.Classes;
const Part = part.Part;
const no_slot = part.no_slot;
const no_shape = @import("check").report.no_shape;
const ids_ = @import("ids.zig");
const Ids = ids_.Ids;

/// The traced open nets and the placement counts. Lives in the arena.
pub const Traced = struct {
    /// The open nets over `store` (module doc).
    part: Part = .{},
    /// Their polygons placed, by flat id; `flat[row]` is row's flat id.
    store: geom.GeometryStore = .empty,
    flat: []const u32 = &.{},
    /// Per cell (`CellId` order), how many instances the top places.
    count: []u64 = &.{},
    /// Instances visited, the top's included.
    instances: u64 = 0,
};

/// What the walk reads.
pub const Inputs = struct {
    ext: *const Extraction,
    /// Per cell (`CellId` order), its classes; set for every cell of
    /// `ext.order`.
    classes: []const ?Classes,
    ids: Ids,
    /// The deck's layer count, every layer's range in `Traced.store`.
    layer_count: u16,
};

/// ids.zig's (no flat id, `Overflow`); `Phantom`: part.zig.
/// `Inconsistent`: the cell-by-cell extraction and the flat ids disagree
/// (one flat polygon on two traced nets, a net with no polygon, a label
/// on a polygon with no flat id).
pub const Error = ids_.Error || error{ Phantom, Inconsistent, TooLarge };

/// A polygon of an open class at one instance: its node, flat id, and
/// where it is drawn (its cell's store row, placed).
const PolyRec = struct { node: u32, flat: u32, cell: u32, row: u32, place: Place };

/// A device with an open terminal at one instance, in walk order.
const DevRec = struct { cell: u32, device: u32, base: u32 };

/// A top label on an open class.
const PortRec = struct { node: u32, name: StrId, flat: u32 };

const Walk = struct {
    arena: Allocator,
    in: Inputs,
    count: []u64,
    /// Per cell, its joins sorted by `(ref, elem)`, made on first visit.
    joins: []?[]const Join,
    parent: std.ArrayList(u32) = .empty,
    polys: std.ArrayList(PolyRec) = .empty,
    devs: std.ArrayList(DevRec) = .empty,
    ports: std.ArrayList(PortRec) = .empty,

    /// Instance of `cell` at `place`: its nodes, polygons, devices, then
    /// each child instance and the joins to it. Returns its first node.
    fn visit(w: *Walk, cell: CellId, place: Place, depth: u32, frame: u32) Error!u32 {
        const ext = w.in.ext;
        assert(depth <= ext.circuits.len);
        const k = @backingInt(cell);
        const c = &ext.circuits[k];
        const cls = &(w.in.classes[k] orelse unreachable); // every cell of `order` is classified
        w.count[k] += 1;
        const base: u32 = @intCast(w.parent.items.len);
        if (@as(u64, base) + cls.open_count >= std.math.maxInt(u32)) return error.TooLarge;
        for (0..cls.open_count) |i| try w.parent.append(w.arena, base + @as(u32, @intCast(i)));
        if (cls.open_count != 0) try w.own(c, cls, cell, place, base, frame);
        const joins = try w.sortedJoins(cell);
        var at: usize = 0;
        for (ext.work.cells[k].refs.items, 0..) |ref, r| for (0..ref.count()) |e| {
            const child_place = place.compose(ref.element(@intCast(e))) orelse return error.Overflow;
            const child_frame = try w.in.ids.enter(frame, cell, @intCast(r), @intCast(e));
            const child_base = try w.visit(ref.child, child_place, depth + 1, child_frame);
            w.in.ids.leave(child_frame);
            const child_cls = &(w.in.classes[@backingInt(ref.child)] orelse unreachable);
            while (at < joins.len and joins[at].ref == r and joins[at].elem == e) : (at += 1) {
                const mine = cls.slot[joins[at].net];
                const theirs = child_cls.slot[joins[at].child_net];
                if (mine == no_slot or theirs == no_slot) return error.Inconsistent;
                w.unite(base + mine, child_base + theirs);
            }
        };
        if (at != joins.len) return error.Inconsistent;
        return base;
    }

    /// The instance's polygons and devices on its open classes, and the
    /// top's labels on them.
    fn own(w: *Walk, c: *const hier_lvs.Circuit, cls: *const Classes, cell: CellId, place: Place, base: u32, frame: u32) Error!void {
        const store = &c.store;
        const nets = &c.extracted.nets;
        for (nets.poly_net.items, 0..) |net, p| {
            if (net == .none) continue;
            const slot = cls.slot[@backingInt(net)];
            if (slot == no_slot) continue;
            const flat = try w.in.ids.of(frame, cell, store, @intCast(p), place) orelse continue;
            try w.polys.append(w.arena, .{ .node = base + slot, .flat = flat, .cell = @backingInt(cell), .row = @intCast(p), .place = place });
        }
        const devices = &c.extracted.devices;
        for (0..devices.len()) |d| {
            const term = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
            var open = false;
            for (term.nets) |net| {
                if (net == .none) continue;
                if (cls.class[@backingInt(net)] == .phantom) return error.Phantom;
                open = open or cls.slot[@backingInt(net)] != no_slot;
            }
            if (!open) continue;
            try w.devs.append(w.arena, .{ .cell = @backingInt(cell), .device = @intCast(d), .base = base });
        }
        if (cell != w.in.ext.top) return;
        const ports = &c.extracted.ports;
        for (ports.net.items, ports.name.items, ports.poly.items) |net, name, poly| {
            const slot = cls.slot[@backingInt(net)];
            if (slot == no_slot) continue;
            const flat = try w.in.ids.of(frame, cell, store, @backingInt(poly), place) orelse return error.Inconsistent;
            try w.ports.append(w.arena, .{ .node = base + slot, .name = name, .flat = flat });
        }
    }

    fn sortedJoins(w: *Walk, cell: CellId) Allocator.Error![]const Join {
        const k = @backingInt(cell);
        if (w.joins[k]) |j| return j;
        const joins = try w.arena.dupe(Join, w.in.ext.circuits[k].joins.items);
        std.mem.sortUnstable(Join, joins, {}, lessJoin);
        w.joins[k] = joins;
        return joins;
    }

    fn find(w: *Walk, node: u32) u32 {
        const p = w.parent.items;
        var at = node;
        var steps: usize = 0;
        while (p[at] != at) : (steps += 1) {
            assert(steps < p.len);
            p[at] = p[p[at]];
            at = p[at];
        }
        return at;
    }

    fn unite(w: *Walk, a: u32, b: u32) void {
        const x = w.find(a);
        const y = w.find(b);
        if (x != y) w.parent.items[@max(x, y)] = @min(x, y);
    }

    /// The traced design from the records: its store, nets by least flat
    /// polygon, devices in walk order, labels by `(net, name)`.
    fn finish(w: *Walk, out: *Traced) Error!void {
        const arena = w.arena;
        for (w.polys.items) |*r| r.node = w.find(r.node);
        std.mem.sortUnstable(PolyRec, w.polys.items, {}, lessByFlat);
        // One flat polygon on one traced net; copies collapse.
        var kept: usize = 0;
        for (w.polys.items) |r| {
            if (kept != 0 and w.polys.items[kept - 1].flat == r.flat) {
                if (w.polys.items[kept - 1].node != r.node) return error.Inconsistent;
                continue;
            }
            w.polys.items[kept] = r;
            kept += 1;
        }
        const polys = w.polys.items[0..kept];
        // The store: each polygon placed, in flat id order, which is layer
        // order, so the builder keeps it.
        var builder: geom.GeometryStoreBuilder = .empty;
        const flat = try arena.alloc(u32, polys.len);
        for (polys, flat) |r, *f| {
            f.* = r.flat;
            try pushPlaced(arena, &w.in.ext.circuits[r.cell].store, r.row, r.place, &builder);
        }
        var perm: std.ArrayList(u32) = .empty;
        try builder.finish(arena, w.in.layer_count, &out.store, &perm);
        for (perm.items, 0..) |old, row| if (old != row) return error.Inconsistent;
        out.flat = flat;
        // Each root's net: ranked by its least flat polygon, which is the
        // first of its records in flat order.
        const net_of = try arena.alloc(u32, w.parent.items.len);
        @memset(net_of, no_slot);
        var nets: u32 = 0;
        for (polys) |r| if (net_of[r.node] == no_slot) {
            net_of[r.node] = nets;
            nets += 1;
        };
        const t = &out.part.nets;
        try t.poly_net.appendNTimes(arena, .none, polys.len);
        const start = try arena.alloc(u32, @as(usize, nets) + 1);
        @memset(start, 0);
        for (polys) |r| start[net_of[r.node] + 1] += 1;
        for (1..start.len) |i| start[i] += start[i - 1];
        try t.polys.resize(arena, polys.len);
        const fill = try arena.dupe(u32, start[0..nets]);
        // Flat order within each net: ascending, as the extraction lists.
        for (polys, 0..) |r, row| {
            const n = net_of[r.node];
            t.polys.items[fill[n]] = @fromBackingInt(@as(u32, @intCast(row)));
            fill[n] += 1;
            t.poly_net.items[row] = @fromBackingInt(n);
        }
        try t.net_start.appendSlice(arena, start);
        try t.global_only.appendNTimes(arena, false, nets);
        assert(t.netCount() == nets);
        try w.devicesInto(net_of, &out.part);
        try w.portsInto(net_of, flat, &out.part);
    }

    fn netOf(w: *Walk, net_of: []const u32, node: u32) Error!NetId {
        const n = net_of[w.find(node)];
        if (n == no_slot) return error.Inconsistent;
        return @fromBackingInt(n);
    }

    fn devicesInto(w: *Walk, net_of: []const u32, out: *Part) Error!void {
        const arena = w.arena;
        const t = &out.devices;
        try t.terminal_start.append(arena, 0);
        try t.param_start.append(arena, 0);
        var attach: std.ArrayList([2]u32) = .empty;
        for (w.devs.items, 0..) |r, row| {
            const c = &w.in.ext.circuits[r.cell];
            const cls = &(w.in.classes[r.cell] orelse unreachable);
            const src = &c.extracted.devices;
            const term = src.terminalsOf(@fromBackingInt(r.device));
            for (term.nets, term.roles) |net, role| {
                const slot = if (net == .none) no_slot else cls.slot[@backingInt(net)];
                const to: NetId = if (slot == no_slot) .none else try w.netOf(net_of, r.base + slot);
                try t.terminal_net.append(arena, to);
                try t.terminal_role.append(arena, role);
                if (to != .none) try attach.append(arena, .{ @backingInt(to), @intCast(row) });
            }
            try part.copyRow(arena, src, r.device, t);
            t.marker.items[row] = no_shape;
        }
        try part.reverseIndex(arena, out.nets.netCount(), attach.items, t);
    }

    fn portsInto(w: *Walk, net_of: []const u32, flat: []const u32, out: *Part) Error!void {
        const arena = w.arena;
        const Row = struct { net: u32, name: StrId, flat: u32 };
        var rows: std.ArrayList(Row) = .empty;
        for (w.ports.items) |p| try rows.append(arena, .{ .net = @backingInt(try w.netOf(net_of, p.node)), .name = p.name, .flat = p.flat });
        std.mem.sortUnstable(Row, rows.items, {}, struct {
            fn less(_: void, a: Row, b: Row) bool {
                if (a.net != b.net) return a.net < b.net;
                if (a.name != b.name) return @backingInt(a.name) < @backingInt(b.name);
                return a.flat < b.flat;
            }
        }.less);
        const t = &out.ports;
        for (rows.items, 0..) |r, i| {
            if (i != 0 and rows.items[i - 1].net == r.net and rows.items[i - 1].name == r.name) continue;
            try t.net.append(arena, @fromBackingInt(r.net));
            try t.name.append(arena, r.name);
            const row = std.sort.binarySearch(u32, flat, r.flat, orderU32) orelse return error.Inconsistent;
            try t.poly.append(arena, @fromBackingInt(@as(u32, @intCast(row))));
        }
        const order = try arena.alloc(u32, t.net.items.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sortUnstable(u32, order, t, struct {
            fn less(p: *const topology.port.PortTable, a: u32, b: u32) bool {
                if (p.name.items[a] != p.name.items[b]) return @backingInt(p.name.items[a]) < @backingInt(p.name.items[b]);
                return @backingInt(p.net.items[a]) < @backingInt(p.net.items[b]);
            }
        }.less);
        for (order) |i| {
            try t.by_name.append(arena, t.name.items[i]);
            try t.by_name_net.append(arena, t.net.items[i]);
        }
        assert(t.by_name.items.len == t.net.items.len);
    }
};

/// Traces the open nets of `in.ext` into `out` (module doc).
pub fn traceInto(arena: Allocator, in: Inputs, out: *Traced) Error!void {
    const cells = in.ext.circuits.len;
    var w: Walk = .{ .arena = arena, .in = in, .count = try arena.alloc(u64, cells), .joins = try arena.alloc(?[]const Join, cells) };
    @memset(w.count, 0);
    @memset(w.joins, null);
    const frame = try in.ids.root(in.ext.top);
    _ = try w.visit(in.ext.top, .identity, 0, frame);
    in.ids.leave(frame);
    out.count = w.count;
    out.instances = 0;
    for (w.count) |c| out.instances += c;
    assert(w.count[@backingInt(in.ext.top)] == 1);
    try w.finish(out);
}

// ---- private ----

fn lessJoin(_: void, a: Join, b: Join) bool {
    if (a.ref != b.ref) return a.ref < b.ref;
    return a.elem < b.elem;
}

fn lessByFlat(_: void, a: PolyRec, b: PolyRec) bool {
    if (a.flat != b.flat) return a.flat < b.flat;
    return a.node < b.node;
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// `store`'s row `row` placed by `place` into `builder`: every vertex
/// moved, a reflection's ring reversed after its first vertex (as the
/// flattener writes it).
fn pushPlaced(arena: Allocator, store: *const geom.GeometryStore, row: u32, place: Place, builder: *geom.GeometryStoreBuilder) Error!void {
    const v = store.polyVerts(@fromBackingInt(row));
    const xs = try arena.alloc(geom.Dbu, v.xs.len);
    const ys = try arena.alloc(geom.Dbu, v.ys.len);
    for (v.xs, v.ys, xs, ys) |x, y, *ox, *oy| {
        const q = place.apply(x, y) orelse return error.Overflow;
        ox.* = q[0];
        oy.* = q[1];
    }
    if (place.flip) {
        std.mem.reverse(geom.Dbu, xs[1..]);
        std.mem.reverse(geom.Dbu, ys[1..]);
    }
    _ = try builder.push(arena, store.polyLayer(@fromBackingInt(row)), xs, ys);
}
