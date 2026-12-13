//! A compared pair's layout side: its cell's extraction projected as the
//! flat comparison projects the whole layout (`lvs.fromLayoutInto`), each
//! inlined child's projected the same way on the nets its joins land on,
//! and each kept placement one cell device on the parent nets its pins
//! were joined to (cells.zig's `Join`s). A cell's nets are its circuit's
//! net classes (`Circuit.find`): joins made inside it unite several.
//!
//! Contents:
//! - `pub const Cache = struct`, `Cache.init(arena: Allocator, cells: u32) Allocator.Error!Cache`
//! - `pub fn layoutInto(arena: Allocator, pl: *const Plan, circuits: []const Circuit, cache: *Cache, p: u32, models: []const StrId, strings: *const StrTable, grid: ?Grid, own_used: []const bool, marks: []const []bool, out: *CellGraph) Allocator.Error!void`
//! - `pub fn pinClassesInto(arena: Allocator, c: *const Circuit, out: *std.ArrayList(u32)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const CellId = geom.hier.CellId;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const cells_ = @import("cells.zig");
const Circuit = cells_.Circuit;
const Join = cells_.Join;
const Plan = @import("plan.zig").Plan;
const cellgraph = @import("cellgraph.zig");
const CellGraph = cellgraph.CellGraph;
const Builder = cellgraph.Builder;
const none = cellgraph.none;

/// Each layout cell's projection and its joins ordered by element, made
/// once per stage on first use.
pub const Cache = struct {
    graph: []?Graph,
    joins: []?[]const Join,

    pub fn init(arena: Allocator, cells: u32) Allocator.Error!Cache {
        const c: Cache = .{ .graph = try arena.alloc(?Graph, cells), .joins = try arena.alloc(?[]const Join, cells) };
        @memset(c.graph, null);
        @memset(c.joins, null);
        return c;
    }
};

/// Pair `p`'s layout graph into `out`: a kept placement of pair `q` is a
/// cell device of model `models[q]`, and `marks[q][class]` is set for each
/// pin it keeps. Its ports are the classes `own_used` flags (the pins its
/// parents use), the top's its labelled nets.
pub fn layoutInto(arena: Allocator, pl: *const Plan, circuits: []const Circuit, cache: *Cache, p: u32, models: []const StrId, strings: *const StrTable, grid: ?Grid, own_used: []const bool, marks: []const []bool, out: *CellGraph) Allocator.Error!void {
    const cell = pl.pairs.layout.items[p];
    const c = &circuits[@backingInt(cell)];
    assert(c.done);
    const g = try projected(arena, cache, c, cell, strings, grid);
    // Each class its own graph net, named by its label.
    var name: std.ArrayList(?StrId) = .empty;
    try name.appendNTimes(arena, null, c.netCount());
    for (g.net_name.items, 0..) |n, at| if (n) |id| {
        name.items[c.find(@intCast(at))] = id;
    };
    var b: Builder = .{};
    const class_net = try arena.alloc(u32, c.netCount());
    @memset(class_net, none);
    for (0..c.netCount()) |n| {
        if (c.find(@intCast(n)) != n) continue;
        class_net[n] = try b.freshNet(arena, @intCast(n), name.items[n]);
    }
    try emit(arena, &b, pl, circuits, cache, p, models, strings, grid, cell, class_net);
    var ports: std.ArrayList(u32) = .empty;
    if (p == 0) {
        for (name.items, class_net) |n, net| if (n != null and net != none) try ports.append(arena, net);
    } else {
        assert(own_used.len == c.netCount());
        for (own_used, 0..) |u, class| if (u) try ports.append(arena, class_net[class]);
    }
    out.* = try b.finish(arena, ports.items, marks, if (p == 0) null else models[p]);
}

/// The net classes of `c` some parent joined from outside, ascending.
pub fn pinClassesInto(arena: Allocator, c: *const Circuit, out: *std.ArrayList(u32)) Allocator.Error!void {
    const pin = try arena.alloc(bool, c.netCount());
    @memset(pin, false);
    for (c.pin.items, 0..) |is, n| if (is) {
        pin[c.find(@intCast(n))] = true;
    };
    for (pin, 0..) |is, n| if (is) try out.append(arena, @intCast(n));
}

// ---- private ----

/// `cell`'s content into `b`: its devices on `class_net` (one graph net
/// per class root), then each placement, kept or inlined.
fn emit(arena: Allocator, b: *Builder, pl: *const Plan, circuits: []const Circuit, cache: *Cache, p: u32, models: []const StrId, strings: *const StrTable, grid: ?Grid, cell: CellId, class_net: []const u32) Allocator.Error!void {
    const c = &circuits[@backingInt(cell)];
    const g = try projected(arena, cache, c, cell, strings, grid);
    const map = try arena.alloc(u32, g.netCount());
    for (map, 0..) |*m, n| m.* = class_net[c.find(@intCast(n))];
    try b.appendDevices(arena, g, map, @backingInt(cell));
    const joins = try sortedJoins(arena, cache, c, cell);
    var at: usize = 0;
    var nets: std.ArrayList(u32) = .empty;
    var pins: std.ArrayList(u32) = .empty;
    var roles: std.ArrayList(u16) = .empty;
    for (pl.work.cells[@backingInt(cell)].refs.items, 0..) |r, k| {
        const q = pl.pairs.of_cell[@backingInt(r.child)];
        const kept = pl.keeps(p, q);
        const child = &circuits[@backingInt(r.child)];
        for (0..r.count()) |e| {
            const from = at;
            while (at < joins.len and joins[at].ref == k and joins[at].elem == e) at += 1;
            const here = joins[from..at];
            if (kept) {
                nets.clearRetainingCapacity();
                pins.clearRetainingCapacity();
                roles.clearRetainingCapacity();
                for (here) |j| {
                    try nets.append(arena, class_net[c.find(j.net)]);
                    try pins.append(arena, child.find(j.child_net));
                    try roles.append(arena, 0);
                }
                try b.addCell(arena, q, models[q], nets.items, pins.items, roles.items);
                continue;
            }
            const child_net = try arena.alloc(u32, child.netCount());
            @memset(child_net, none);
            for (here) |j| child_net[child.find(j.child_net)] = class_net[c.find(j.net)];
            for (child_net, 0..) |*n, at_| {
                if (n.* == none and child.find(@intCast(at_)) == at_) n.* = try b.freshNet(arena, none, null);
            }
            try emit(arena, b, pl, circuits, cache, p, models, strings, grid, r.child, child_net);
        }
    }
    assert(at == joins.len);
}

/// `c`'s extraction as the flat comparison projects it, made once.
fn projected(arena: Allocator, cache: *Cache, c: *const Circuit, cell: CellId, strings: *const StrTable, grid: ?Grid) Allocator.Error!*const Graph {
    const slot = &cache.graph[@backingInt(cell)];
    if (slot.* == null) {
        var g: Graph = .{};
        const x = &c.extracted;
        try lvs.fromLayoutInto(arena, &x.nets, &x.devices, &x.ports, strings, grid, &g);
        slot.* = g;
    }
    return &slot.*.?;
}

/// `c`'s joins ordered by placement row, then element, made once.
fn sortedJoins(arena: Allocator, cache: *Cache, c: *const Circuit, cell: CellId) Allocator.Error![]const Join {
    const slot = &cache.joins[@backingInt(cell)];
    if (slot.*) |done| return done;
    const joins = try arena.dupe(Join, c.joins.items);
    std.mem.sortUnstable(Join, joins, {}, struct {
        fn less(_: void, a: Join, b_: Join) bool {
            if (a.ref != b_.ref) return a.ref < b_.ref;
            if (a.elem != b_.elem) return a.elem < b_.elem;
            return a.child_net < b_.child_net;
        }
    }.less);
    slot.* = joins;
    return joins;
}
