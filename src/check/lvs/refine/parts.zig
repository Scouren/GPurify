//! Telling look-alikes apart by the connected part they lie in: with the
//! nodes that have their partner left out (the supplies, most of all), what
//! is left falls into parts that hang on nothing else, and two nodes can
//! only be partners when their parts hold as many nodes of every class. A
//! ring of 3 inverters and one of 12 look alike from each inverter and
//! differ at once here. In: a settled `Partition` with as many nodes of each
//! class on both sides. Out: the same with every class split by part, its
//! new classes dirty. Linear in the circuit.
//!
//! No match is hidden: one that keeps the classes keeps the partners too, so
//! it maps what is left onto what is left, and with it whole parts.
//!
//! Contents:
//! - `pub const Split = enum { none, some, apart }`
//! - `pub fn splitByPart(p: *Partition, gpa: Allocator, sides: Sides) Allocator.Error!Split`
//! - private `JoinCtx`: its `visit` is `pub` only because `Sides.forEachNeighbour` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const TerminalRole = @import("../../topology/device.zig").TerminalRole;
const graph = @import("../graph.zig");
const part = @import("partition.zig");
const Partition = part.Partition;
const Sides = part.Sides;

/// What the parts said.
pub const Split = enum {
    /// Nothing new.
    none,
    /// Some class was split.
    some,
    /// One side has a part the other has not, or a class did not have as
    /// many nodes on each side: these classes hold no match. Nothing was
    /// split.
    apart,
};

/// A node of a class at hand and how many nodes its part holds.
const Placed = struct {
    held: u32,
    node: u32,

    fn less(_: void, a: Placed, b: Placed) bool {
        return if (a.held != b.held) a.held < b.held else a.node < b.node;
    }
};

const JoinCtx = struct {
    p: *const Partition,
    root: []u32,
    node: u32,

    pub fn visit(c: *JoinCtx, _: TerminalRole, next: u32) void {
        if (!paired(c.p, c.p.class.items[next])) graph.join(c.root, c.node, next);
    }
};

/// Runs of one count in a sorted list.
const Runs = struct {
    all: []const Placed,
    at: usize = 0,

    fn next(r: *Runs) ?[]const Placed {
        if (r.at == r.all.len) return null;
        const from = r.at;
        while (r.at < r.all.len and r.all[r.at].held == r.all[from].held) r.at += 1;
        return r.all[from..r.at];
    }
};

/// Splits every class of several nodes a side by what the connected part of
/// each of them holds, a paired node being in none.
pub fn splitByPart(p: *Partition, gpa: Allocator, sides: Sides) Allocator.Error!Split {
    assert(p.dirty.items.len == 0 and !p.trial);
    const nodes: u32 = @intCast(p.class.items.len);
    for (p.size.items, p.layout_size.items, 0..) |all, layout, c| {
        if (all != 2 * layout and !idle(p, sides, @intCast(c))) return .apart;
    }
    const root = try gpa.alloc(u32, nodes);
    defer gpa.free(root);
    for (root, 0..) |*r, n| r.* = @intCast(n);
    // Every edge has a device at one end.
    for ([_][2]u32{ .{ 0, sides.layout.deviceCount() }, .{ sides.split, sides.split + sides.reference.deviceCount() } }) |devices| {
        for (devices[0]..devices[1]) |d| {
            const node: u32 = @intCast(d);
            if (paired(p, p.class.items[node])) continue;
            var ctx: JoinCtx = .{ .p = p, .root = root, .node = node };
            sides.forEachNeighbour(node, &ctx);
        }
    }
    // By root. In a settled partition every node of a class has as many
    // neighbours in each other, so two parts with a class in common hold
    // their classes in one ratio: the count of all nodes says all.
    const held = try gpa.alloc(u32, nodes);
    defer gpa.free(held);
    @memset(held, 0);
    for (0..nodes) |n| held[graph.find(root, @intCast(n))] += 1;

    // Both sides must agree on every class before any is touched.
    var members: std.ArrayList(Placed) = .empty;
    defer members.deinit(gpa);
    const classes: u32 = @intCast(p.start.items.len);
    var some = false;
    for (0..classes) |c| {
        const n = try placedInto(gpa, p, root, held, @intCast(c), &members);
        if (n < 2 or idle(p, sides, @intCast(c))) continue;
        some = true;
        var it: Runs = .{ .all = members.items };
        while (it.next()) |run| {
            var layout: usize = 0;
            for (run) |m| layout += @intFromBool(m.node < sides.split);
            if (run.len != 2 * layout) return .apart;
        }
    }
    if (!some) return .none;
    p.next_dirty.clearRetainingCapacity();
    for (0..classes) |c| {
        const class: u32 = @intCast(c);
        var left = try placedInto(gpa, p, root, held, class, &members);
        if (idle(p, sides, class)) continue;
        // The largest count keeps the class, each other goes to its tail.
        var it: Runs = .{ .all = members.items };
        while (it.next()) |run| : (left -= 1) {
            if (left <= 1) break;
            const end = p.start.items[class] + p.size.items[class];
            for (run, 1..) |m, back| try p.place(gpa, m.node, end - @as(u32, @intCast(back)));
            try p.carve(gpa, class, end - @as(u32, @intCast(run.len)), @intCast(run.len), sides.split);
        }
    }
    std.mem.swap(std.ArrayList(u32), &p.dirty, &p.next_dirty);
    p.assertValid(sides.split);
    assert(p.dirty.items.len > 0);
    return .some;
}

// ---- private ----

fn paired(p: *const Partition, class: u32) bool {
    return p.size.items[class] == 2 and p.layout_size.items[class] == 1;
}

/// A class of nets with nothing on them and no name to go by, which are
/// nobody's partner and may be more on one side.
fn idle(p: *const Partition, sides: Sides, class: u32) bool {
    const node = p.member.items[p.start.items[class]];
    const g = if (node < sides.split) sides.layout else sides.reference;
    const local = if (node < sides.split) node else node - sides.split;
    if (local < g.deviceCount()) return false;
    const seeded = node < sides.seeds.len and sides.seeds[node] != graph.no_net;
    return !seeded and g.terminalsOn(local - g.deviceCount()).devices.len == 0;
}

/// `class`'s members by what their part holds into `out`; how many counts there are.
fn placedInto(gpa: Allocator, p: *const Partition, root: []u32, held: []const u32, class: u32, out: *std.ArrayList(Placed)) Allocator.Error!usize {
    out.clearRetainingCapacity();
    for (p.member.items[p.start.items[class]..][0..p.size.items[class]]) |node| {
        try out.append(gpa, .{ .held = held[graph.find(root, node)], .node = node });
    }
    std.mem.sortUnstable(Placed, out.items, {}, Placed.less);
    var counts: usize = 0;
    var it: Runs = .{ .all = out.items };
    while (it.next()) |_| counts += 1;
    return counts;
}
