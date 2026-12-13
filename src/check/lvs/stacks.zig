//! Complex-gate stack order (catalog LVS-047, report id L24): under `lvs
//! recognize_gates`, the series stacks of a CMOS gate compare in any input
//! order and with mixed sizes, nested to any depth (AOI, OAI). In: a reduced
//! `Graph`, after gates.zig has made identical stacks single devices. Out:
//! the same graph, every device and net kept, with the channel ends of each
//! recognised gate network rewired into one canonical order.
//!
//! The definition is GPurify's own; Calibre's `LVS RECOGNIZE GATES` is
//! unpublished beyond its name. A network is the series-parallel
//! decomposition of MOS channels: devices on one source/drain pair are in
//! parallel; two networks meeting at a net that carries nothing else (no
//! gate, bulk or other device, not a port) are in series. A network holding
//! a series stack is recognised when another network shares one of its ends
//! and is driven by the same multiset of gate nets: the complementary half
//! of a gate (a pull-up beside its pull-down). Each recognised network is
//! rebuilt from its end with fewer terminals (then the lower name id), each
//! series stack's members in order of a structural key (shape, model, gate
//! count, parameters), then the names of their gate nets, then where they
//! sit now; its internal nets are reused in ascending order. Both sides
//! share the string table, so equal names order equally.
//!
//! Reordering a stack is the documented semantics of gate recognition (the
//! inputs of a stack are interchangeable), and it never renames a device or
//! a net, so it cannot make two different networks equal: siblings it
//! cannot tell apart (equal key, unnamed gates) may come out in different
//! orders on the two sides, a false mismatch, never a false match.
//!
//! Contents:
//! - `pub fn orderStacks(gpa: Allocator, g: *Graph) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const no_net = graph.no_net;
const law = @import("reduce/law.zig");
const isGate = @import("gates.zig").isGate;

/// The sentinel node or net.
const none: u32 = std.math.maxInt(u32);
/// `Forest.parent` of a node flattened into its parent's shape.
const dead: u32 = none - 1;

const Shape = enum(u8) { leaf, series, parallel };

/// The series-parallel forest, one row per node. A node's children are a
/// linked list (`first_child`, `next_sibling`); a series node's internal
/// nets another (`first_net`, `next_net`, one row per net). Children are
/// made before their parents, so ascending id is bottom-up.
const Forest = struct {
    shape: std.ArrayList(Shape) = .empty,
    /// A leaf's device; `none` otherwise.
    device: std.ArrayList(u32) = .empty,
    end: std.ArrayList([2]u32) = .empty,
    /// `none` for a top node, `dead` for one flattened away.
    parent: std.ArrayList(u32) = .empty,
    first_child: std.ArrayList(u32) = .empty,
    last_child: std.ArrayList(u32) = .empty,
    next_sibling: std.ArrayList(u32) = .empty,
    first_net: std.ArrayList(u32) = .empty,
    last_net: std.ArrayList(u32) = .empty,
    next_net: std.ArrayList(u32) = .empty,

    fn deinit(f: *Forest, gpa: Allocator) void {
        inline for (@typeInfo(Forest).@"struct".field_names) |name| @field(f, name).deinit(gpa);
    }

    fn count(f: *const Forest) u32 {
        return @intCast(f.shape.items.len);
    }

    fn add(f: *Forest, gpa: Allocator, shape: Shape, device: u32, end: [2]u32) Allocator.Error!u32 {
        assert((shape == .leaf) == (device != none));
        assert(end[0] != end[1]);
        const id = f.count();
        try f.shape.append(gpa, shape);
        try f.device.append(gpa, device);
        try f.end.append(gpa, end);
        inline for (.{ "parent", "first_child", "last_child", "next_sibling", "first_net", "last_net" }) |name| {
            try @field(f, name).append(gpa, none);
        }
        return id;
    }

    /// Makes `child` one of `node`'s children, or, of the same shape, moves
    /// its children and nets to `node`.
    fn adopt(f: *Forest, node: u32, child: u32) void {
        assert(f.parent.items[child] == none and node != child);
        assert(f.shape.items[node] != .leaf);
        if (f.shape.items[child] != f.shape.items[node]) {
            f.parent.items[child] = node;
            f.appendChild(node, child);
            return;
        }
        var c = f.first_child.items[child];
        while (c != none) : (c = f.next_sibling.items[c]) f.parent.items[c] = node;
        if (f.first_child.items[child] != none) {
            if (f.last_child.items[node] == none) f.first_child.items[node] = f.first_child.items[child] else f.next_sibling.items[f.last_child.items[node]] = f.first_child.items[child];
            f.last_child.items[node] = f.last_child.items[child];
        }
        var n = f.first_net.items[child];
        while (n != none) {
            const next = f.next_net.items[n];
            f.appendNet(node, n);
            n = next;
        }
        f.parent.items[child] = dead;
    }

    fn appendChild(f: *Forest, node: u32, child: u32) void {
        assert(f.next_sibling.items[child] == none);
        if (f.last_child.items[node] == none) f.first_child.items[node] = child else f.next_sibling.items[f.last_child.items[node]] = child;
        f.last_child.items[node] = child;
        assert(f.first_child.items[node] != none);
    }

    fn appendNet(f: *Forest, node: u32, net: u32) void {
        assert(f.shape.items[node] == .series);
        f.next_net.items[net] = none;
        if (f.last_net.items[node] == none) f.first_net.items[node] = net else f.next_net.items[f.last_net.items[node]] = net;
        f.last_net.items[node] = net;
        assert(f.first_net.items[node] != none);
    }
};

/// Per node, bottom-up: the structural key, the gate names' key, the gate
/// nets' multiset hash, and whether a series stack is inside; `place`, a
/// stack member's position as drawn, is `rewrite`'s.
const Keys = struct {
    key: []u64,
    names: []u64,
    place: []u32,
    gates: []u64,
    stacked: []bool,
};

/// `SortCtx` for a series stack's members.
const MemberCtx = struct {
    k: *const Keys,

    fn less(c: MemberCtx, a: u32, b: u32) bool {
        if (c.k.key[a] != c.k.key[b]) return c.k.key[a] < c.k.key[b];
        if (c.k.names[a] != c.k.names[b]) return c.k.names[a] < c.k.names[b];
        return c.k.place[a] < c.k.place[b];
    }
};

/// Rewires every recognised gate network of `g` into its canonical order,
/// in place: true when one was. Devices, nets, names and parameters stay
/// where they are; only the channel ends of the networks' devices move.
pub fn orderStacks(gpa: Allocator, g: *Graph) Allocator.Error!bool {
    const devices = g.deviceCount();
    const nets = g.netCount();
    var f: Forest = .{};
    defer f.deinit(gpa);
    try f.next_net.appendNTimes(gpa, none, nets);
    // A net any other terminal or a port touches pins its networks apart.
    const pinned = try gpa.alloc(bool, nets);
    defer gpa.free(pinned);
    @memset(pinned, false);
    for (g.port_net.items) |n| pinned[n] = true;
    for (0..devices) |di| {
        const d: u32 = @intCast(di);
        const ends = leafEnds(g, d);
        if (ends) |e| _ = try f.add(gpa, .leaf, d, e);
        const t = g.terminalsOf(d);
        for (t.nets, t.roles) |n, role| {
            if (n != no_net and !(ends != null and law.isChannel(role))) pinned[n] = true;
        }
    }
    if (f.count() < 2) return false;
    // Each round that changes anything makes a node from two or more top
    // nodes, so there are fewer rounds than leaves.
    var round: usize = 0;
    while (round < devices) : (round += 1) {
        const joined = try parallelRound(gpa, &f);
        if (!(try seriesRound(gpa, &f, pinned)) and !joined) break;
    }
    assert(f.count() < 2 * @as(usize, devices) + 1);
    const k = try keysInto(gpa, g, &f);
    defer for ([_][]u64{ k.key, k.names, k.gates }) |s| gpa.free(s);
    defer gpa.free(k.place);
    defer gpa.free(k.stacked);
    return rewrite(gpa, g, &f, &k);
}

// ---- private ----

/// `device`'s source and drain, when it is a MOS whose every terminal is on
/// a net: gates, one source, one drain on another net, at most one bulk.
fn leafEnds(g: *const Graph, device: u32) ?[2]u32 {
    if (g.device_kind.items[device] != .mos) return null;
    const t = g.terminalsOf(device);
    var ends: [2]u32 = .{ no_net, no_net };
    var gates: usize = 0;
    var bulks: usize = 0;
    for (t.nets, t.roles) |n, role| {
        if (n == no_net) return null;
        if (isGate(role)) {
            gates += 1;
            continue;
        }
        switch (role) {
            .gate => unreachable,
            .bulk => bulks += 1,
            .source, .drain => {
                const at: usize = @intFromBool(role == .drain);
                if (ends[at] != no_net) return null;
                ends[at] = n;
            },
            .base, .emitter, .collector, .pin => return null,
        }
    }
    if (gates == 0 or bulks > 1 or ends[0] == no_net or ends[1] == no_net or ends[0] == ends[1]) return null;
    return ends;
}

/// The top nodes, ascending.
fn topsInto(gpa: Allocator, f: *const Forest, out: *std.ArrayList(u32)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (f.parent.items, 0..) |p, n| if (p == none) try out.append(gpa, @intCast(n));
    assert(out.items.len <= f.count());
}

/// Joins top nodes on one end pair into parallel nodes: true when any.
fn parallelRound(gpa: Allocator, f: *Forest) Allocator.Error!bool {
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(gpa);
    try topsInto(gpa, f, &tops);
    const Ctx = struct {
        f: *const Forest,
        fn pair(c: @This(), n: u32) [2]u32 {
            const e = c.f.end.items[n];
            return .{ @min(e[0], e[1]), @max(e[0], e[1]) };
        }
        fn less(c: @This(), a: u32, b: u32) bool {
            const o = std.mem.order(u32, &c.pair(a), &c.pair(b));
            return if (o != .eq) o == .lt else a < b;
        }
    };
    const ctx: Ctx = .{ .f = f };
    std.mem.sortUnstable(u32, tops.items, ctx, Ctx.less);
    var joined = false;
    var at: usize = 0;
    while (at < tops.items.len) {
        var end = at + 1;
        while (end < tops.items.len and std.mem.eql(u32, &ctx.pair(tops.items[at]), &ctx.pair(tops.items[end]))) end += 1;
        if (end - at >= 2) {
            const node = try f.add(gpa, .parallel, none, f.end.items[tops.items[at]]);
            for (tops.items[at..end]) |member| f.adopt(node, member);
            joined = true;
        }
        at = end;
    }
    assert(at == tops.items.len);
    return joined;
}

/// Joins top nodes meeting at unpinned nets only the two of them touch into
/// series nodes: true when any.
fn seriesRound(gpa: Allocator, f: *Forest, pinned: []const bool) Allocator.Error!bool {
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(gpa);
    try topsInto(gpa, f, &tops);
    const nets = pinned.len;
    const seen = try gpa.alloc(u32, 2 * nets);
    defer gpa.free(seen);
    @memset(seen, none);
    const touches = try gpa.alloc(u8, nets);
    defer gpa.free(touches);
    @memset(touches, 0);
    for (tops.items) |t| for (f.end.items[t]) |n| {
        if (touches[n] < 2) seen[2 * n + touches[n]] = t;
        touches[n] +|= 1;
    };
    const root = try gpa.alloc(u32, f.count());
    defer gpa.free(root);
    for (root, 0..) |*r, i| r.* = @intCast(i);
    const cut = try gpa.alloc(bool, nets);
    defer gpa.free(cut);
    for (cut, 0..) |*c, n| {
        c.* = !pinned[n] and touches[n] == 2 and seen[2 * n] != seen[2 * n + 1];
        if (c.*) graph.join(root, seen[2 * n], seen[2 * n + 1]);
    }
    // Each group whose uncut ends are two distinct nets becomes a node.
    const made = try gpa.alloc(u32, f.count());
    defer gpa.free(made);
    @memset(made, none);
    const outer = try gpa.alloc([2]u32, f.count());
    defer gpa.free(outer);
    const outers = try gpa.alloc(u32, f.count());
    defer gpa.free(outers);
    @memset(outers, 0);
    for (tops.items) |t| {
        const r = graph.find(root, t);
        for (f.end.items[t]) |n| if (!cut[n]) {
            if (outers[r] < 2) outer[r][outers[r]] = n;
            outers[r] += 1;
        };
    }
    var joined = false;
    for (tops.items) |t| {
        const r = graph.find(root, t);
        if (r == t or outers[r] != 2 or outer[r][0] == outer[r][1]) continue;
        if (made[r] == none) {
            made[r] = try f.add(gpa, .series, none, outer[r]);
            f.adopt(made[r], r);
        }
        f.adopt(made[r], t);
        joined = true;
    }
    for (cut, 0..) |c, n| {
        if (!c) continue;
        const r = graph.find(root, seen[2 * n]);
        if (made[r] != none) f.appendNet(made[r], @intCast(n));
    }
    assert(!joined or f.shape.items[f.count() - 1] == .series);
    return joined;
}

/// Hashes `words` after sorting them, so the order they came in is lost.
fn bagHash(tag: u64, words: []u64) u64 {
    std.mem.sortUnstable(u64, words, {}, std.sort.asc(u64));
    var h = std.hash.Wyhash.init(tag);
    h.update(std.mem.sliceAsBytes(words));
    return h.final();
}

fn keysInto(gpa: Allocator, g: *const Graph, f: *const Forest) Allocator.Error!Keys {
    const n = f.count();
    const key = try gpa.alloc(u64, n);
    errdefer gpa.free(key);
    const name_key = try gpa.alloc(u64, n);
    errdefer gpa.free(name_key);
    const place = try gpa.alloc(u32, n);
    errdefer gpa.free(place);
    @memset(place, 0);
    const gate_bag = try gpa.alloc(u64, n);
    errdefer gpa.free(gate_bag);
    const k: Keys = .{ .key = key, .names = name_key, .place = place, .gates = gate_bag, .stacked = try gpa.alloc(bool, n) };
    errdefer gpa.free(k.stacked);
    var words: std.ArrayList(u64) = .empty;
    defer words.deinit(gpa);
    var names: std.ArrayList(u64) = .empty;
    defer names.deinit(gpa);
    var sig: std.ArrayList(law.Sig) = .empty;
    defer sig.deinit(gpa);
    for (0..n) |ni| {
        words.clearRetainingCapacity();
        names.clearRetainingCapacity();
        const shape = f.shape.items[ni];
        k.gates[ni] = 0;
        k.stacked[ni] = false;
        // A node flattened away lent its children to its parent: its list
        // runs on into the parent's.
        if (f.parent.items[ni] == dead) continue;
        if (shape == .leaf) {
            const d = f.device.items[ni];
            const t = g.terminalsOf(d);
            var stacked: u64 = 0;
            for (t.nets, t.roles) |net, role| if (isGate(role)) {
                stacked += @intFromBool(role != .gate);
                const name = g.net_name.items[net];
                try names.append(gpa, if (name) |s| @backingInt(s) else none);
                k.gates[ni] +%= std.hash.int(@as(u64, net) + 1);
            };
            sig.clearRetainingCapacity();
            try law.signatureInto(gpa, g.paramsOf(d), &.{}, null, &sig);
            for (sig.items) |s| try words.append(gpa, std.hash.int(@as(u64, s.name) << 32 ^ s.bits));
            try words.append(gpa, @as(u64, @backingInt(g.device_model.items[d])) << 32 | stacked << 16 | names.items.len);
            k.stacked[ni] = false;
        } else {
            k.stacked[ni] = shape == .series;
            var c = f.first_child.items[ni];
            while (c != none) : (c = f.next_sibling.items[c]) {
                assert(c < ni);
                try words.append(gpa, k.key[c]);
                try names.append(gpa, k.names[c]);
                k.gates[ni] +%= k.gates[c];
                k.stacked[ni] = k.stacked[ni] or k.stacked[c];
            }
        }
        k.key[ni] = bagHash(@backingInt(shape), words.items);
        k.names[ni] = bagHash(0, names.items);
    }
    return k;
}

/// Whether top node `t` has a partner: another top node on one of its ends
/// with the same gate nets.
fn partnered(f: *const Forest, k: *const Keys, tops: []const u32, t: u32) bool {
    assert(f.parent.items[t] == none);
    const e = f.end.items[t];
    for (tops) |o| {
        if (o == t or k.gates[o] != k.gates[t]) continue;
        const oe = f.end.items[o];
        if (oe[0] == e[0] or oe[0] == e[1] or oe[1] == e[0] or oe[1] == e[1]) return true;
    }
    return false;
}

/// The end a network is built from: fewer terminals, then lower name id.
fn firstEnd(g: *const Graph, e: [2]u32) [2]u32 {
    const rank = struct {
        fn f(gr: *const Graph, n: u32) [2]u32 {
            const name = gr.net_name.items[n];
            return .{ @intCast(gr.terminalsOn(n).devices.len), if (name) |s| @backingInt(s) else none };
        }
    }.f;
    assert(e[0] != e[1]);
    const a = rank(g, e[0]);
    const b = rank(g, e[1]);
    return if (std.mem.order(u32, &b, &a) == .lt) .{ e[1], e[0] } else e;
}

fn rewrite(gpa: Allocator, g: *Graph, f: *const Forest, k: *const Keys) Allocator.Error!bool {
    var tops: std.ArrayList(u32) = .empty;
    defer tops.deinit(gpa);
    try topsInto(gpa, f, &tops);
    // Partners share gate hashes: sorted by hash, each looks in its run.
    const GateCtx = struct {
        fn less(kk: *const Keys, a: u32, b: u32) bool {
            return if (kk.gates[a] != kk.gates[b]) kk.gates[a] < kk.gates[b] else a < b;
        }
    };
    std.mem.sortUnstable(u32, tops.items, k, GateCtx.less);
    const Item = struct { node: u32, a: u32, b: u32 };
    var stack: std.ArrayList(Item) = .empty;
    defer stack.deinit(gpa);
    var members: std.ArrayList(u32) = .empty;
    defer members.deinit(gpa);
    var inner: std.ArrayList(u32) = .empty;
    defer inner.deinit(gpa);
    var changed = false;
    var at: usize = 0;
    while (at < tops.items.len) {
        var end = at + 1;
        while (end < tops.items.len and k.gates[tops.items[end]] == k.gates[tops.items[at]]) end += 1;
        const run = tops.items[at..end];
        at = end;
        for (run) |t| {
            if (!k.stacked[t] or !partnered(f, k, run, t)) continue;
            const e = firstEnd(g, f.end.items[t]);
            try stack.append(gpa, .{ .node = t, .a = e[0], .b = e[1] });
            var steps: usize = 0;
            while (stack.pop()) |it| : (steps += 1) {
                assert(steps < f.count());
                switch (f.shape.items[it.node]) {
                    .leaf => changed = setEnds(g, f.device.items[it.node], it.a, it.b) or changed,
                    .parallel => {
                        var c = f.first_child.items[it.node];
                        while (c != none) : (c = f.next_sibling.items[c]) try stack.append(gpa, .{ .node = c, .a = it.a, .b = it.b });
                    },
                    .series => {
                        members.clearRetainingCapacity();
                        inner.clearRetainingCapacity();
                        var c = f.first_child.items[it.node];
                        while (c != none) : (c = f.next_sibling.items[c]) try members.append(gpa, c);
                        var n = f.first_net.items[it.node];
                        while (n != none) : (n = f.next_net.items[n]) try inner.append(gpa, n);
                        assert(inner.items.len + 1 == members.items.len);
                        placeMembers(f, k, members.items, it.a, it.b);
                        std.mem.sortUnstable(u32, members.items, MemberCtx{ .k = k }, MemberCtx.less);
                        std.mem.sortUnstable(u32, inner.items, {}, std.sort.asc(u32));
                        for (members.items, 0..) |m, i| try stack.append(gpa, .{
                            .node = m,
                            .a = if (i == 0) it.a else inner.items[i - 1],
                            .b = if (i == inner.items.len) it.b else inner.items[i],
                        });
                    },
                }
            }
        }
    }
    if (changed) try graph.transposeInto(gpa, g, g.netCount());
    return changed;
}

/// Numbers a stack's members by where they sit now, walking the chain from
/// whichever recorded end is to be `a`: ties of the canonical order keep
/// the drawn order, so a canonical stack is left as it is.
fn placeMembers(f: *const Forest, k: *const Keys, members: []const u32, a: u32, b: u32) void {
    assert(members.len >= 2 and a != b);
    const parent = f.parent.items[members[0]];
    const e = f.end.items[parent];
    var at = if (e[1] == a or e[0] == b) e[1] else e[0];
    for (members) |m| k.place[m] = none;
    for (0..members.len) |step| {
        const next = for (members) |m| {
            const me = f.end.items[m];
            if (k.place[m] == none and (me[0] == at or me[1] == at)) break m;
        } else break;
        k.place[next] = @intCast(step);
        const me = f.end.items[next];
        at = if (me[0] == at) me[1] else me[0];
    }
    assert(parent != none and f.shape.items[parent] == .series);
}

/// Puts `device`'s channel ends on `a` and `b`: source on `a` unless it
/// sat on `b` or the drain on `a` (source and drain are interchangeable,
/// so a device already in place keeps its bytes). True when a net moved.
fn setEnds(g: *Graph, device: u32, a: u32, b: u32) bool {
    assert(a != b and a != no_net and b != no_net);
    const from = g.device_terminal_start.items[device];
    const to = g.device_terminal_start.items[device + 1];
    var turned = false;
    for (g.terminal_role.items[from..to], g.terminal_net.items[from..to]) |role, n| {
        turned = turned or (role == .source and n == b) or (role == .drain and n == a);
    }
    var moved = false;
    for (g.terminal_role.items[from..to], g.terminal_net.items[from..to]) |role, *n| {
        const want = switch (role) {
            .source => if (turned) b else a,
            .drain => if (turned) a else b,
            else => n.*,
        };
        moved = moved or want != n.*;
        n.* = want;
    }
    assert(to > from);
    return moved;
}
