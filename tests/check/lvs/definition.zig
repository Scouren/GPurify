//! A match by definition: two netlists written from circuits the test drew,
//! what LVS says of them, and a checker of a match's pairs that shares no
//! code with the comparison.
//!
//! Contents:
//! - `pub const By = enum { hint, ports, points, stated }`, `pub fn controlsOf(a: Allocator, by: By, b: *const blocks.Block) !LvsControls`
//! - `pub const Compared = struct`, `deinit`, `pub fn compared(a: Allocator, rng: *Rng, layout: *const blocks.Block, reference: *const blocks.Block, controls: *const LvsControls) !Compared`
//! - `pub fn expectOne(c: *const Compared, controls: *const LvsControls) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpa = testing.allocator;
const geom = @import("geom");
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const deck = @import("ingest").deck;
const LvsControls = deck.LvsControls;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const blocks = @import("blocks.zig");

/// How names count: as a hint, or under each control that seeds by them.
pub const By = enum { hint, ports, points, stated };

/// Two netlists and what LVS says of them.
pub const Compared = struct {
    layout: Graph,
    reference: Graph,
    r: common.Result,

    pub fn deinit(c: *Compared) void {
        c.layout.deinit(gpa);
        c.reference.deinit(gpa);
        c.r.deinit(gpa);
    }
};

const none = std.math.maxInt(u32);

/// `layout` and `reference` written in `rng`'s order and compared.
pub fn compared(a: Allocator, rng: *Rng, layout: *const blocks.Block, reference: *const blocks.Block, controls: *const LvsControls) !Compared {
    var maps: [4]std.ArrayList(u32) = @splat(.empty);
    var mine = try blocks.written(a, layout, rng, &maps[0], &maps[1]);
    errdefer mine.deinit(gpa);
    var theirs = try blocks.written(a, reference, rng, &maps[2], &maps[3]);
    errdefer theirs.deinit(gpa);
    var options = common.decisive();
    options.params.width = common.width;
    options.params.length = common.length;
    return .{ .layout = mine, .reference = theirs, .r = try common.compareWith(&mine, &theirs, options, controls) };
}

/// The definition of a match, held to the netlists as they were given and
/// to nothing the comparison says but who is whose partner: transistors in
/// groups that stand for one (parallel, so of the same nets) go one to one,
/// so do nets, every transistor's nets are its partner's nets' partners
/// with source and drain either way round, models are equal and so are each
/// group's lengths and its widths' sum; and nets that must be partners by
/// name are.
pub fn expectOne(c: *const Compared, controls: *const LvsControls) !void {
    const l = &c.layout;
    const r = &c.reference;
    const mate = c.r.reference_mate.items;
    try testing.expectEqualSlices(u32, mate, c.r.foundMate());
    try testing.expectEqual(0, c.r.found.items.len);
    try testing.expect(!c.r.spread and !c.r.unproven);
    const pairs = c.r.reference_row_start.items.len - 1;
    const layout_pairs = c.r.layout_row_start.items.len - 1;
    // Reference net to layout net.
    const to = try gpa.alloc(u32, r.netCount());
    defer gpa.free(to);
    @memset(to, none);
    const taken = try gpa.alloc(bool, l.netCount());
    defer gpa.free(taken);
    @memset(taken, false);
    for (mate[pairs..], c.r.reference_net_origin.items) |m, given| {
        if (m == none) continue;
        const net = c.r.layout_net_origin.items[m - layout_pairs];
        try testing.expect(!taken[net] and to[given] == none);
        taken[net] = true;
        to[given] = net;
    }
    for (to, 0..) |m, n| try testing.expect(m != none or left(r, @intCast(n)));
    for (taken, 0..) |t, n| try testing.expect(t or (l.terminalsOn(@intCast(n)).devices.len == 0 and l.net_name.items[n] == null));

    const seen = [2][]bool{ try gpa.alloc(bool, l.deviceCount()), try gpa.alloc(bool, r.deviceCount()) };
    defer for (seen) |s| gpa.free(s);
    for (seen) |s| @memset(s, false);
    for (mate[0..pairs], 0..) |m, d| {
        try testing.expect(m != none);
        const theirs = c.r.referenceRowsOf(@intCast(d));
        const mine = c.r.layoutRowsOf(m);
        const nets = netsOf(r, theirs[0], to);
        var sum: [2]f64 = .{ 0, 0 };
        for ([_]*const Graph{ l, r }, [_][]const u32{ mine, theirs }, seen, &sum, [_]?[]const u32{ null, to }) |g, rows, s, *w, map| for (rows) |row| {
            try testing.expect(!s[row]);
            s[row] = true;
            try testing.expectEqual(r.device_kind.items[theirs[0]], g.device_kind.items[row]);
            try testing.expectEqual(r.device_model.items[theirs[0]], g.device_model.items[row]);
            try testing.expectEqual(nets, netsOf(g, row, map));
            try testing.expectApproxEqRel(valueOf(r, theirs[0], common.length), valueOf(g, row, common.length), 1e-6);
            w.* += valueOf(g, row, common.width);
        };
        try testing.expectApproxEqRel(sum[1], sum[0], 1e-6);
    }
    for (seen) |s| try testing.expect(std.mem.findScalar(bool, s, false) == null);

    for (r.net_name.items, to, 0..) |name, m, n| {
        const x = name orelse continue;
        const is_port = controls.ports_by_name and std.mem.findScalar(u32, r.port_net.items, @intCast(n)) != null;
        for (l.net_name.items, 0..) |label, net| {
            const y = label orelse continue;
            const by_name = x == y and (is_port or controls.equivalence_points);
            const stated = for (controls.same_nets) |s| (if (s.layout == y and s.reference == x) break true) else false;
            if (by_name or stated) try testing.expectEqual(net, m);
        }
    }
}

/// The controls for `by`; `b`'s names, when they are stated one by one.
pub fn controlsOf(a: Allocator, by: By, b: *const blocks.Block) !LvsControls {
    var rows: std.ArrayList(deck.SameNets) = .empty;
    if (by == .stated) for (b.name.items) |name| if (name) |x| {
        const n = common.id(blocks.first_name + x);
        try rows.append(a, .{ .layout = n, .reference = n });
    };
    return .{ .ports_by_name = by == .ports, .equivalence_points = by == .points, .same_nets = rows.items };
}

// ---- private ----

fn valueOf(g: *const Graph, device: u32, name: geom.StrId) f64 {
    for (g.paramsOf(device)) |p| if (p.name == name) return p.value;
    return std.math.nan(f64);
}

/// Whether reference net `net` may have no partner: nothing is on it and it
/// has no name, or it is no port and only resistors' bodies are on it, which
/// no layout here draws.
fn left(r: *const Graph, net: u32) bool {
    const on = r.terminalsOn(net);
    if (on.devices.len == 0) return r.net_name.items[net] == null;
    if (std.mem.findScalar(u32, r.port_net.items, net) != null) return false;
    for (on.devices) |d| if (r.device_kind.items[d] != .resistor or std.mem.findScalar(u32, r.terminalsOf(d).nets[0..2], net) != null) return false;
    return true;
}

/// The nets of device `d`: a transistor's gate, two ends lowest first and
/// bulk, a resistor's ends and body, each through `to` when there is one.
fn netsOf(g: *const Graph, d: u32, to: ?[]const u32) [4]u32 {
    const t = g.terminalsOf(d);
    var out: [4]u32 = @splat(none);
    for (t.nets, t.roles) |n, role| {
        const net = if (to) |m| m[n] else n;
        switch (role) {
            .gate => out[0] = net,
            .source => out[1] = net,
            .drain => out[2] = net,
            .pin => |k| out[1 + k] = net,
            .bulk => out[3] = net,
            else => unreachable,
        }
    }
    if (out[1] > out[2]) std.mem.swap(u32, &out[1], &out[2]);
    return out;
}
