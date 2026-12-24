//! Which nodes of two graphs that do not match still correspond, so that a
//! mismatch names the error and not everything near it. Refinement tells
//! nodes apart by their whole surroundings: one wrong device gives its
//! supply another signature on each side, and a round later every device on
//! that supply. In: the two graphs of a mismatch. Out: a partner a node.
//!
//! anchors.zig pairs the nodes nothing else resembles. `Growth` goes on from
//! them: a node that alone, on both sides, hangs on the same paired nodes by
//! the same terminals is a pair. Where nothing is alone, `steps` says what
//! may be told apart next. The error itself goes to the vote: a wrong size,
//! a wrong model, a net on a wrong device pair with the node that hangs on
//! most of the same pairs. A name makes a pair only of nets that look the
//! same. Last, `Growth.drop` takes back the pairs in conflict and what hung
//! on them, and the same steps grow them again from the rest, which by then
//! says more: kept while that leaves fewer in conflict.
//!
//! These pairs are a proposal: a caller reads what they leave unpaired or in
//! conflict. Nothing here says that they are right. Where they leave
//! nothing, compare.zig ends a mismatch refinement was wrong about, once
//! certificate.zig has checked every one.
//!
//! Contents:
//! - `pub const unpaired: u32`, `pub const max_sweeps: u32`
//! - `pub fn matesInto(gpa: Allocator, sides: Sides, tolerance: f64, sweeps: u32, out: *std.ArrayList(u32)) Allocator.Error!bool`
//! - private `PairCtx`, `PartCtx`, `LookCtx`, `CountCtx`, `HookCtx`: `visit` is `pub` only because `Sides.forEachNeighbour` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const TerminalRole = @import("../../topology/device.zig").TerminalRole;
const graph = @import("../graph.zig");
const partition = @import("../refine/partition.zig");
const Sides = partition.Sides;
const mix = partition.mix;
const anchors = @import("anchors.zig");

/// A node without a partner.
pub const unpaired = anchors.unpaired;

/// The most times the unpaired nodes are gone through. Each step that pairs
/// something starts them over, so a few dozen serve an error or two.
pub const max_sweeps: u32 = 1000;

/// A supply's terminals say nothing about which of its many unpaired
/// devices is which: `vote` reads no node with more than this left.
const max_crowd = 64;

/// How often pairs in conflict are taken back and grown again.
const max_drops = 8;

/// The votes of one terminal, split among the nodes that could have it.
const whole_vote = 720720;

/// What a sweep holds two nodes to, beyond the paired nodes they hang on.
const Step = struct {
    by: enum { exact, label, votes },
    /// Nets of one name only.
    named: bool = false,
    /// Several alike on a side are paired in their order, one at a time.
    ties: bool = false,
    /// Also nodes that hang on nothing paired, by how many terminals.
    alone: bool = false,
};

/// Tried in this order, from the first again after each that paired
/// something.
const steps = [_]Step{
    .{ .by = .exact },
    .{ .by = .label, .named = true, .alone = true },
    .{ .by = .label, .ties = true },
    .{ .by = .votes },
    .{ .by = .label, .ties = true, .alone = true },
};

const Keyed = struct {
    key: u64,
    node: u32,

    fn less(_: void, a: Keyed, b: Keyed) bool {
        return if (a.key != b.key) a.key < b.key else a.node < b.node;
    }
};

/// An unpaired node on a paired one, by the terminal between them.
const Hook = struct {
    /// The paired node's layout side, and the role.
    on: u64,
    node: u32,
    weight: u32,

    fn less(_: void, a: Hook, b: Hook) bool {
        return if (a.on != b.on) a.on < b.on else a.node < b.node;
    }
};

/// Two unpaired nodes, how many hooks they share, and what those weigh: a
/// paired node with few terminals still open says more about each.
const Vote = struct {
    pair: [2]u32,
    shared: u32,
    weight: u64,
    /// Shared hooks in thousandths of the more hooked of the two.
    share: u32 = 0,

    fn byPair(_: void, a: Vote, b: Vote) bool {
        return if (a.pair[0] != b.pair[0]) a.pair[0] < b.pair[0] else a.pair[1] < b.pair[1];
    }

    fn first(_: void, a: Vote, b: Vote) bool {
        if (a.share != b.share) return a.share > b.share;
        if (a.weight != b.weight) return a.weight > b.weight;
        return byPair({}, a, b);
    }
};

const PairCtx = struct {
    g: *Growth,
    label: u32,

    pub fn visit(c: *PairCtx, role: TerminalRole, next: u32) void {
        c.g.hung.items[next] +%= partition.edge(role, c.label);
        c.g.open.items[next] -= 1;
    }
};

const PartCtx = struct {
    g: *Growth,
    label: u32,

    pub fn visit(c: *PartCtx, role: TerminalRole, next: u32) void {
        c.g.hung.items[next] -%= partition.edge(role, c.label);
        c.g.open.items[next] += 1;
    }
};

const LookCtx = struct {
    g: *Growth,

    pub fn visit(c: *LookCtx, _: TerminalRole, next: u32) void {
        if (c.g.mate.items[next] != unpaired) return;
        c.g.near.appendAssumeCapacity(.{ .key = c.g.keyOf(next), .node = next });
    }
};

const CountCtx = struct {
    n: u32 = 0,

    pub fn visit(c: *CountCtx, _: TerminalRole, _: u32) void {
        c.n += 1;
    }
};

const HookCtx = struct {
    g: *Growth,
    node: u32,
    out: *std.ArrayList(Hook),
    failed: bool = false,

    pub fn visit(c: *HookCtx, role: TerminalRole, next: u32) void {
        const g = c.g;
        const mate = g.mate.items[next];
        if (mate == unpaired or g.open.items[next] > max_crowd or g.open.items[mate] > max_crowd) return;
        c.out.append(g.gpa, .{ .on = partition.edge(role, @min(next, mate)), .node = c.node, .weight = whole_vote / @max(g.open.items[next], g.open.items[mate]) }) catch {
            c.failed = true;
        };
    }
};

/// The pairs so far and what hangs on them. One row a node: its partner,
/// the sum over its paired neighbours, how many are not, how many it has.
const Growth = struct {
    gpa: Allocator,
    sides: Sides,
    mate: std.ArrayList(u32) = .empty,
    hung: std.ArrayList(u64) = .empty,
    open: std.ArrayList(u32) = .empty,
    degree: std.ArrayList(u32) = .empty,
    exact: std.ArrayList(u64) = .empty,
    kind: std.ArrayList(u64) = .empty,
    label: std.ArrayList(u32) = .empty,
    /// Pairs to be, first in first out.
    queue: std.ArrayList([2]u32) = .empty,
    near: std.ArrayList(Keyed) = .empty,
    keyed: std.ArrayList(Keyed) = .empty,

    fn deinit(g: *Growth) void {
        inline for (.{ "mate", "hung", "open", "degree", "exact", "kind", "label", "near", "keyed", "queue" }) |f| @field(g, f).deinit(g.gpa);
    }

    fn onLayout(g: *const Growth, node: u32) bool {
        return node < g.sides.split;
    }

    /// Makes `a` of the layout and `b` a pair for what hangs on them.
    fn pair(g: *Growth, a: u32, b: u32) void {
        assert(g.onLayout(a) and !g.onLayout(b));
        g.mate.items[a] = b;
        g.mate.items[b] = a;
        for ([_]u32{ a, b }) |node| {
            var ctx: PairCtx = .{ .g = g, .label = a };
            g.sides.forEachNeighbour(node, &ctx);
        }
    }

    /// Undoes `pair(a, b)`.
    fn part(g: *Growth, a: u32, b: u32) void {
        assert(g.onLayout(a) and g.mate.items[a] == b);
        g.mate.items[a] = unpaired;
        g.mate.items[b] = unpaired;
        for ([_]u32{ a, b }) |node| {
            var ctx: PartCtx = .{ .g = g, .label = a };
            g.sides.forEachNeighbour(node, &ctx);
        }
    }

    /// Whether the pair `a`, `b` hangs on nodes that are no pairs.
    fn conflicts(g: *const Growth, a: u32, b: u32) bool {
        return g.hung.items[a] != g.hung.items[b] or g.open.items[a] != g.open.items[b];
    }

    /// Nodes without a partner and pairs of devices in conflict.
    fn wrong(g: *const Growth) usize {
        var n: usize = 0;
        for (g.mate.items, 0..) |mate, node| {
            const a: u32 = @intCast(node);
            n += @intFromBool(mate == unpaired or (g.onLayout(a) and g.isDevice(a) and g.conflicts(a, mate)));
        }
        return n;
    }

    /// Takes back the pairs of devices in conflict, then those of nets left
    /// with half their terminals or fewer. True when there was any.
    fn drop(g: *Growth) Allocator.Error!bool {
        const devices = g.sides.layout.deviceCount();
        g.keyed.clearRetainingCapacity();
        for (g.mate.items[0..devices], 0..) |mate, node| {
            if (mate != unpaired and g.conflicts(@intCast(node), mate)) try g.keyed.append(g.gpa, .{ .key = mate, .node = @intCast(node) });
        }
        for (g.keyed.items) |k| g.part(k.node, @intCast(k.key));
        for (devices..g.sides.split) |node| {
            const a: u32 = @intCast(node);
            const b = g.mate.items[a];
            if (b != unpaired and (2 * g.open.items[a] >= g.degree.items[a] or 2 * g.open.items[b] >= g.degree.items[b])) g.part(a, b);
        }
        return g.keyed.items.len != 0;
    }

    /// Runs `steps` until none pairs anything. False when `left` runs out.
    fn settle(g: *Growth, left: *u32) Allocator.Error!bool {
        try g.grow();
        var at: usize = 0;
        while (at < steps.len) : (left.* -= 1) {
            if (left.* == 0) return false;
            const any = if (steps[at].by == .votes) try g.vote() else try g.sweep(steps[at]);
            at = if (any) 0 else at + 1;
        }
        return true;
    }

    /// What tells `node` apart: what it is, and the paired nodes it hangs on.
    fn keyOf(g: *const Growth, node: u32) u64 {
        return mix(g.exact.items[node] ^ mix(g.hung.items[node]));
    }

    /// Queues the unpaired neighbours of the pair `a`, `b` that are alone
    /// of their key on each side.
    fn look(g: *Growth, a: u32, b: u32) Allocator.Error!void {
        g.near.clearRetainingCapacity();
        try g.near.ensureTotalCapacity(g.gpa, @as(usize, g.open.items[a]) + g.open.items[b]);
        for ([_]u32{ a, b }) |node| {
            var ctx: LookCtx = .{ .g = g };
            g.sides.forEachNeighbour(node, &ctx);
        }
        std.mem.sortUnstable(Keyed, g.near.items, {}, Keyed.less);
        var it: Runs = .{ .all = g.near.items };
        while (it.next()) |run| {
            // One node by several terminals is there several times.
            const first, const last = .{ run[0].node, run[run.len - 1].node };
            if (!g.onLayout(first) or g.onLayout(last)) continue;
            for (run) |k| {
                if (k.node != first and k.node != last) break;
            } else try g.queue.append(g.gpa, .{ first, last });
        }
    }

    /// Pairs what is queued and what that brings. One no longer alike, a
    /// neighbour having paired on one side only, is let go.
    fn grow(g: *Growth) Allocator.Error!void {
        var at: usize = 0;
        while (at < g.queue.items.len) : (at += 1) {
            const a, const b = g.queue.items[at];
            if (g.mate.items[a] != unpaired or g.mate.items[b] != unpaired) continue;
            if (g.hung.items[a] != g.hung.items[b]) continue;
            g.pair(a, b);
            try g.look(a, b);
        }
        g.queue.clearRetainingCapacity();
    }

    /// Goes through the unpaired nodes once as `step` says. True when it
    /// paired any.
    fn sweep(g: *Growth, step: Step) Allocator.Error!bool {
        g.keyed.clearRetainingCapacity();
        for (g.mate.items, 0..) |mate, node| {
            if (mate != unpaired) continue;
            const key = g.stepKey(step, @intCast(node)) orelse continue;
            try g.keyed.append(g.gpa, .{ .key = key, .node = @intCast(node) });
        }
        std.mem.sortUnstable(Keyed, g.keyed.items, {}, Keyed.less);
        var any = false;
        var it: Runs = .{ .all = g.keyed.items };
        while (it.next()) |run| {
            const layout = std.sort.partitionPoint(Keyed, run, g.sides.split, struct {
                fn before(split: u32, k: Keyed) bool {
                    return k.node < split;
                }
            }.before);
            const mine, const theirs = .{ run[0..layout], run[layout..] };
            if (mine.len == 0 or theirs.len == 0) continue;
            if (!step.ties and run.len != 2) continue;
            var from: usize = 0;
            for (mine) |m| {
                // A pair made in this run may have told the rest apart.
                if (!g.still(step, m)) continue;
                while (from < theirs.len and !g.still(step, theirs[from])) from += 1;
                if (from == theirs.len) break;
                g.pair(m.node, theirs[from].node);
                try g.look(m.node, theirs[from].node);
                try g.grow();
                any = true;
            }
        }
        return any;
    }

    fn still(g: *const Growth, step: Step, k: Keyed) bool {
        return g.mate.items[k.node] == unpaired and g.stepKey(step, k.node) == k.key;
    }

    /// Null for a node `step` does not look at.
    fn stepKey(g: *const Growth, step: Step, node: u32) ?u64 {
        const alone = g.open.items[node] == g.degree.items[node];
        if (alone and !step.alone) return null;
        const told = switch (step.by) {
            .exact => g.keyOf(node),
            .label => mix(g.keyOf(node) ^ g.label.items[node]),
            .votes => unreachable,
        };
        const key = if (alone) mix(told ^ g.degree.items[node]) else told;
        if (!step.named) return key;
        const side, const local = if (g.onLayout(node)) .{ g.sides.layout, node } else .{ g.sides.reference, node - g.sides.split };
        if (local < side.deviceCount()) return null;
        return mix(key ^ @backingInt(side.net_name.items[local - side.deviceCount()] orelse return null));
    }

    /// Pairs the nodes left that share most of the paired nodes they hang
    /// on: a net whatever the share, a device where it is more than half.
    /// True when it paired any.
    fn vote(g: *Growth) Allocator.Error!bool {
        var hooks: std.ArrayList(Hook) = .empty;
        defer hooks.deinit(g.gpa);
        for (g.mate.items, 0..) |mate, node| {
            if (mate != unpaired) continue;
            var ctx: HookCtx = .{ .g = g, .node = @intCast(node), .out = &hooks };
            g.sides.forEachNeighbour(@intCast(node), &ctx);
            if (ctx.failed) return error.OutOfMemory;
        }
        std.mem.sortUnstable(Hook, hooks.items, {}, Hook.less);
        var votes: std.ArrayList(Vote) = .empty;
        defer votes.deinit(g.gpa);
        var from: usize = 0;
        while (from < hooks.items.len) {
            var to = from;
            while (to < hooks.items.len and hooks.items[to].on == hooks.items[from].on) to += 1;
            const run = hooks.items[from..to];
            from = to;
            for (run) |a| for (run) |b| {
                if (!g.onLayout(a.node) or g.onLayout(b.node) or g.kind.items[a.node] != g.kind.items[b.node]) continue;
                try votes.append(g.gpa, .{ .pair = .{ a.node, b.node }, .shared = 1, .weight = a.weight });
            };
        }
        std.mem.sortUnstable(Vote, votes.items, {}, Vote.byPair);
        var kept: usize = 0;
        for (votes.items) |v| {
            if (kept > 0 and std.meta.eql(votes.items[kept - 1].pair, v.pair)) {
                votes.items[kept - 1].shared += 1;
                votes.items[kept - 1].weight += v.weight;
                continue;
            }
            votes.items[kept] = v;
            kept += 1;
        }
        votes.shrinkRetainingCapacity(kept);
        for (votes.items) |*v| {
            var most: u32 = 1;
            for (v.pair) |node| most = @max(most, g.degree.items[node] - g.open.items[node]);
            v.share = @intCast(@as(u64, v.shared) * 1000 / most);
        }
        std.mem.sortUnstable(Vote, votes.items, {}, Vote.first);
        var any = false;
        for (votes.items) |v| {
            const a, const b = v.pair;
            if (g.mate.items[a] != unpaired or g.mate.items[b] != unpaired) continue;
            if (g.isDevice(a) and v.share <= 500) continue;
            g.pair(a, b);
            try g.look(a, b);
            any = true;
        }
        try g.grow();
        return any;
    }

    fn isDevice(g: *const Growth, layout: u32) bool {
        assert(g.onLayout(layout));
        return layout < g.sides.layout.deviceCount();
    }
};

/// Runs of one key in a sorted list.
const Runs = struct {
    all: []const Keyed,
    at: usize = 0,

    fn next(r: *Runs) ?[]const Keyed {
        if (r.at == r.all.len) return null;
        const from = r.at;
        while (r.at < r.all.len and r.all[r.at].key == r.all[from].key) r.at += 1;
        return r.all[from..r.at];
    }
};

/// Fills `out`, one row a node numbered as in `Sides`, with its partner or
/// `unpaired`; a device's is a device of its kind, a net's a net of its
/// seed. Whatever `sides` holds, the same pairs every time. False, with
/// `out` empty, when `sweeps` do not finish it.
pub fn matesInto(gpa: Allocator, sides: Sides, tolerance: f64, sweeps: u32, out: *std.ArrayList(u32)) Allocator.Error!bool {
    out.clearRetainingCapacity();
    const nodes = @as(usize, sides.split) + sides.reference.deviceCount() + sides.reference.netCount();
    assert(sides.split == sides.layout.deviceCount() + sides.layout.netCount());
    var g: Growth = .{ .gpa = gpa, .sides = sides };
    defer g.deinit();
    inline for (.{ "mate", "hung", "open", "degree", "exact", "kind", "label" }) |f| try @field(g, f).resize(gpa, nodes);
    try anchors.basesInto(gpa, sides, tolerance, .{ .exact = g.exact.items, .kind = g.kind.items });
    const found = try gpa.alloc(u32, nodes);
    defer gpa.free(found);
    try anchors.labelsInto(gpa, sides, g.exact.items, g.label.items, found);

    @memset(g.mate.items, unpaired);
    @memset(g.hung.items, 0);
    for (g.degree.items, g.open.items, 0..) |*degree, *open, node| {
        var ctx: CountCtx = .{};
        sides.forEachNeighbour(@intCast(node), &ctx);
        degree.* = ctx.n;
        open.* = ctx.n;
    }
    for (found[0..sides.split], 0..) |mate, node| if (mate != unpaired) g.pair(@intCast(node), mate);
    for (found[0..sides.split], 0..) |mate, node| if (mate != unpaired) try g.look(@intCast(node), mate);
    var left = sweeps;
    if (!try g.settle(&left)) return false;
    try out.appendSlice(gpa, g.mate.items);
    var fewest = g.wrong();
    for (0..max_drops) |_| {
        // Out of sweeps here, the pairs of the last whole pass stand.
        if (!try g.drop() or !try g.settle(&left)) break;
        const now = g.wrong();
        if (now >= fewest) break;
        fewest = now;
        @memcpy(out.items, g.mate.items);
    }
    return true;
}
