//! The circuits the LVS comparison tests draw: a random block of NAND gates
//! and inverters on two supplies, edits made at a known place of it, and the
//! block as a netlist in any order.
//!
//! Contents:
//! - `gates`, `inputs`, `vss`, `vdd`, `first_name`, `body_name`; `Device`, `Block`, `Resistor`, `Edit`, `Touched`
//! - `pub fn blockOf(a: Allocator, rng: *Rng) !Block`, `pub fn label(b: *Block) void`
//! - `pub fn ringsOf(a: Allocator, rings: []const u32) !Block`, `pub fn tangleOf(a: Allocator, rng: *Rng, n: u32) !Block`
//! - `pub fn read(b: *const Block, k: u32, n: u32) u32`, `pub fn entwined(b: *const Block, k: u32, o: u32) bool`
//! - `pub fn make(a: Allocator, b: *Block, edit: Edit, k: u32, other: u32, t: *Touched) !void`
//! - `pub fn written(a: Allocator, b: *const Block, rng: *Rng, was: *std.ArrayList(u32), net: *std.ArrayList(u32)) !Graph`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Graph = @import("check").lvs.Graph;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const id = common.id;

pub const gates = 300;
pub const inputs = 24;
pub const vss = 0;
pub const vdd = 1;

/// A transistor and its place in the block as first written, which an edit
/// and a shuffle leave it.
pub const Device = struct { p: bool, gate: u32, ends: [2]u32, w: f64, was: u32, other_model: bool = false };

/// A block's transistors, each gate's in a row, and what each gate drives.
pub const Block = struct {
    devices: std.ArrayList(Device) = .empty,
    /// First device, device count and output net a gate.
    gate: std.ArrayList([3]u32) = .empty,
    nets: u32 = 2 + inputs,
    /// The names a net has: `id(first_name + n)` for net `n`, or another's.
    name: std.ArrayList(?u32) = .empty,
    resistor: ?Resistor = null,
    /// How many such resistors, no two alike, and on how many of them the
    /// card names a body, each a net of its own.
    resistors: u32 = 1,
    bodies: u32 = 1,
    /// Nets with nothing on them and no name.
    idle: u32 = 0,
};

/// A resistor between the two supplies, and what its card says of its body.
pub const Resistor = enum {
    /// Nothing, as a layout that extracts no body has it.
    no_body,
    /// A named net that nothing else is on.
    inner_body,
    /// The same net, a port.
    port_body,
};

pub const Edit = enum { swap_outputs, drop_device, short_nets, open_net, wrong_size, wrong_model, swap_names, all_sizes, all_models };

/// What an edit changed: device places and nets, as first written; and the
/// most rows it explains.
pub const Touched = struct {
    devices: std.ArrayList(u32) = .empty,
    nets: std.ArrayList(u32) = .empty,
    rows: usize = 0,
};

pub const first_name = 1000;
pub const body_name = id(10);

/// Gate `k` reads two nets of the inputs and the forty gates about it, so
/// some feed back.
pub fn blockOf(a: Allocator, rng: *Rng) !Block {
    var b: Block = .{};
    // Outputs first, inner nets after them.
    b.nets += gates;
    const output = 2 + inputs;
    for (0..gates) |k| {
        const out: u32 = @intCast(output + k);
        var in: [2]u32 = undefined;
        for (&in) |*x| {
            const pick: i64 = @as(i64, @intCast(k)) - 20 + @as(i64, @intCast(rng.below(40)));
            x.* = if (pick < 0 or pick >= gates or pick == k or rng.below(8) == 0) 2 + @as(u32, @intCast(rng.below(inputs))) else @intCast(output + pick);
        }
        const from: u32 = @intCast(b.devices.items.len);
        if (in[0] == in[1] or rng.below(3) == 0) {
            try add(a, &b, .{ .p = false, .gate = in[0], .ends = .{ vss, out }, .w = 0.65e-6, .was = 0 });
            try add(a, &b, .{ .p = true, .gate = in[0], .ends = .{ vdd, out }, .w = 1.0e-6, .was = 0 });
        } else {
            const inner = b.nets;
            b.nets += 1;
            try add(a, &b, .{ .p = false, .gate = in[0], .ends = .{ inner, out }, .w = 0.65e-6, .was = 0 });
            try add(a, &b, .{ .p = false, .gate = in[1], .ends = .{ vss, inner }, .w = 0.65e-6, .was = 0 });
            try add(a, &b, .{ .p = true, .gate = in[0], .ends = .{ vdd, out }, .w = 1.0e-6, .was = 0 });
            try add(a, &b, .{ .p = true, .gate = in[1], .ends = .{ vdd, out }, .w = 1.0e-6, .was = 0 });
        }
        try b.gate.append(a, .{ from, @as(u32, @intCast(b.devices.items.len)) - from, out });
    }
    try b.name.appendNTimes(a, null, b.nets);
    return b;
}

/// Rings of inverters, one of each length of `rings`; a net is named by its
/// ring's length and its place there, whichever ring comes first. Nothing
/// near an inverter tells which ring it is in.
pub fn ringsOf(a: Allocator, rings: []const u32) !Block {
    var b: Block = .{ .nets = 2 };
    try b.name.appendNTimes(a, null, 2);
    for (rings) |n| {
        for (0..n) |i| {
            const in = b.nets + @as(u32, @intCast(i));
            const out = b.nets + @as(u32, @intCast((i + 1) % n));
            try b.gate.append(a, .{ @intCast(b.devices.items.len), 2, out });
            try add(a, &b, .{ .p = false, .gate = in, .ends = .{ vss, out }, .w = 0.65e-6, .was = 0 });
            try add(a, &b, .{ .p = true, .gate = in, .ends = .{ vdd, out }, .w = 1.0e-6, .was = 0 });
            try b.name.append(a, 100 * n + @as(u32, @intCast(i)));
        }
        b.nets += n;
    }
    return b;
}

/// `n` nets, each driven by two p transistors and the gate of two, at
/// random and in one piece: every net and every transistor looks like every
/// other, however far one looks, and hardly any two can be exchanged.
pub fn tangleOf(a: Allocator, rng: *Rng, n: u32) !Block {
    const drives = try a.alloc(u32, 2 * n);
    const whole = try a.alloc(bool, n);
    while (true) {
        for (drives, 0..) |*d, i| d.* = @intCast(i % n);
        rng.shuffle(u32, drives[0..n]);
        rng.shuffle(u32, drives[n..]);
        const plain = for (drives[0..n], drives[n..], 0..) |x, y, k| {
            if (x == y or x == k or y == k) break false;
        } else true;
        if (!plain) continue;
        @memset(whole, false);
        whole[0] = true;
        for (0..n) |_| for (drives, 0..) |d, i| {
            if (whole[i % n]) whole[d] = true;
        };
        if (std.mem.findScalar(bool, whole, false) == null) break;
    }
    var b: Block = .{ .nets = 2 + n };
    try b.name.appendNTimes(a, null, 2);
    for (0..n) |k| {
        const out: u32 = @intCast(2 + k);
        try b.gate.append(a, .{ @intCast(b.devices.items.len), 2, out });
        for (drives, 0..) |d, i| if (d == k) try add(a, &b, .{ .p = true, .gate = @intCast(2 + i % n), .ends = .{ vdd, out }, .w = 1.0e-6, .was = 0 });
        try b.name.append(a, out);
    }
    return b;
}

/// Names the supplies, the inputs and the last outputs.
pub fn label(b: *Block) void {
    for (0..2 + inputs) |n| b.name.items[n] = @intCast(n);
    for (b.gate.items[gates - inputs ..]) |g| b.name.items[g[2]] = g[2];
}

/// The gate `n` past the first from `k` on, of those an edit of leaves
/// another circuit whichever way it is read: another gate reads its output,
/// and none reads what it reads.
pub fn read(b: *const Block, k: u32, n: u32) u32 {
    var left = n;
    return for (k..gates) |at| {
        const mine = b.gate.items[at];
        var out_read = false;
        var twin = false;
        for (b.gate.items, 0..) |g, other| {
            if (other == at) continue;
            const of = b.devices.items[g[0]..][0..g[1]];
            for (of) |d| out_read = out_read or d.gate == mine[2];
            // Its last two devices read all a gate does.
            var both: u32 = 0;
            for (b.devices.items[mine[0] + mine[1] - 2 ..][0..2]) |m| for (of) |d| {
                both += @intFromBool(d.p and m.p and d.gate == m.gate);
            };
            twin = twin or both == mine[1] / 2;
        }
        const fit = out_read and !twin;
        if (fit and left == 0) return @intCast(at);
        left -= @intFromBool(fit);
    } else unreachable;
}

/// Whether one gate reads the outputs of both `k` and `o`, or both read one
/// net: with their outputs in one net two pull-up transistors are one of
/// twice the width, which no count of terminals expects.
pub fn entwined(b: *const Block, k: u32, o: u32) bool {
    var reads: [2][gates]bool = @splat(@splat(false));
    var read_by: [2]std.StaticBitSet(2 + inputs + 2 * gates) = @splat(.empty);
    for ([_]u32{ k, o }, &reads, &read_by) |x, *readers, *nets| {
        const mine = b.gate.items[x];
        for (b.devices.items[mine[0]..][0..mine[1]]) |d| nets.set(d.gate);
        for (b.gate.items, readers) |g, *r| {
            for (b.devices.items[g[0]..][0..g[1]]) |d| r.* = r.* or d.gate == mine[2];
        }
    }
    for (reads[0], reads[1]) |one, other| if (one and other) return true;
    return read_by[0].intersectWith(read_by[1]).count() != 0;
}

/// `edit` at gate `k` of `b`, whose neighbour for a second net is gate
/// `other`. Devices keep their rows; one dropped has `was` past the rest.
pub fn make(a: Allocator, b: *Block, edit: Edit, k: u32, other: u32, t: *Touched) !void {
    const mine = b.gate.items[k];
    const theirs = b.gate.items[other];
    const of = b.devices.items[mine[0]..][0..mine[1]];
    // Counted from the drawing: a terminal on the wrong net is two rows, the
    // net it is on and the one it should be on; a net or device without a
    // partner is one. A net in two pieces, or two in one, may be taken for
    // either.
    var driving: [2]usize = .{ 0, 0 };
    for ([_][3]u32{ mine, theirs }, &driving) |g, *n| {
        for (b.devices.items[g[0]..][0..g[1]]) |d| n.* += @intFromBool(has(&d.ends, g[2]));
    }
    const on_both = [2]usize{ terminalsOn(b.devices.items, mine[2]), terminalsOn(b.devices.items, theirs[2]) };
    t.rows = switch (edit) {
        .swap_outputs => 2 * (driving[0] + driving[1]),
        .drop_device, .wrong_size, .wrong_model => 1,
        .short_nets => 1 + 2 * @max(on_both[0], on_both[1]),
        .open_net => 1 + 2 * @max(driving[0], on_both[0] - driving[0]),
        .all_sizes, .all_models => all: {
            var n: usize = 0;
            for (b.devices.items) |d| n += @intFromBool(d.p);
            break :all n;
        },
        .swap_names => 4 + 2 * (terminalsOn(b.devices.items, nameAt(b, k)) + terminalsOn(b.devices.items, nameAt(b, k) + 1)),
    };
    switch (edit) {
        .swap_outputs => {
            for ([_][3]u32{ mine, theirs }, [_][3]u32{ theirs, mine }) |g, to| for (b.devices.items[g[0]..][0..g[1]]) |*d| {
                for (&d.ends) |*n| if (n.* == g[2]) {
                    n.* = to[2];
                };
            };
            try t.nets.appendSlice(a, &.{ mine[2], theirs[2] });
        },
        .drop_device => {
            try t.devices.append(a, of[0].was);
            of[0].was = std.math.maxInt(u32);
        },
        .short_nets => {
            for (b.devices.items) |*d| for ([_]*u32{ &d.gate, &d.ends[0], &d.ends[1] }) |n| if (n.* == theirs[2]) {
                n.* = mine[2];
            };
            try t.nets.appendSlice(a, &.{ mine[2], theirs[2] });
        },
        .open_net => {
            // The gate's output comes off everything it drives.
            const cut = b.nets;
            b.nets += 1;
            try b.name.append(a, null);
            for (of) |*d| for (&d.ends) |*n| if (n.* == mine[2]) {
                n.* = cut;
            };
            try t.nets.appendSlice(a, &.{ mine[2], cut });
        },
        .wrong_size => {
            of[0].w *= 1.5;
            try t.devices.append(a, of[0].was);
        },
        .wrong_model => {
            of[0].other_model = true;
            try t.devices.append(a, of[0].was);
        },
        // Two inputs' names, wherever the gate is.
        .swap_names => {
            const at = nameAt(b, k);
            std.mem.swap(?u32, &b.name.items[at], &b.name.items[at + 1]);
            try t.nets.appendSlice(a, &.{ at, at + 1 });
        },
        // Every p transistor's: its row is due, and its partner.
        .all_sizes, .all_models => {
            for (b.devices.items) |*d| if (d.p) {
                if (edit == .all_sizes) d.w *= 1.5 else d.other_model = true;
            };
            try t.devices.append(a, b.gate.items[k][0] + b.gate.items[k][1] - 1);
        },
    }
}

/// The block as a netlist, its rows and nets in `rng`'s order. `was` maps a
/// row to its place, `net` a place's net to its row.
pub fn written(a: Allocator, b: *const Block, rng: *Rng, was: *std.ArrayList(u32), net: *std.ArrayList(u32)) !Graph {
    const rows = try b.devices.clone(a);
    rng.shuffle(Device, rows.items);
    try net.resize(a, b.nets);
    for (net.items, 0..) |*n, i| n.* = @intCast(i);
    rng.shuffle(u32, net.items);
    const bodies = if (b.resistor != null and b.resistor != .no_body) b.bodies else 0;
    var g = common.GraphBuilder.init(b.nets + bodies + b.idle);
    defer g.deinit();
    if (b.resistor) |r| for (0..b.resistors) |k| {
        const body: u32 = b.nets + @as(u32, @intCast(k));
        const all = [_]common.T{ .{ .{ .pin = 0 }, net.items[vss] }, .{ .{ .pin = 1 }, net.items[vdd] }, .{ .bulk, body } };
        const long = 5e-6 * @as(f64, @floatFromInt(k + 1));
        _ = try g.deviceWithParams(.resistor, common.res, all[0..if (k < bodies) 3 else 2], &.{ .{ common.width, 1e-6 }, .{ common.length, long } });
        try was.append(a, std.math.maxInt(u32));
        if (k >= bodies) continue;
        try g.nameNet(body, if (k == 0) body_name else id(900 + @as(u32, @intCast(k))));
        if (r == .port_body) try g.port(body);
    };
    for (rows.items) |d| {
        if (d.was == std.math.maxInt(u32)) continue;
        const ends: [2]u32 = if (rng.below(2) == 0) d.ends else .{ d.ends[1], d.ends[0] };
        _ = try g.deviceWithParams(.mos, if (d.other_model) id(9) else if (d.p) common.pch else common.nch, &.{ .{ .gate, net.items[d.gate] }, .{ .source, net.items[ends[0]] }, .{ .drain, net.items[ends[1]] }, .{ .bulk, net.items[if (d.p) vdd else vss] } }, &.{ .{ common.width, d.w }, .{ common.length, 0.15e-6 } });
        try was.append(a, d.was);
    }
    for (b.name.items, 0..) |name, n| if (name) |x| {
        try g.nameNet(net.items[n], id(first_name + x));
        try g.port(net.items[n]);
    };
    return g.finish();
}

// ---- private ----

fn has(all: []const u32, x: u32) bool {
    return std.mem.findScalar(u32, all, x) != null;
}

fn add(a: Allocator, b: *Block, d: Device) !void {
    try b.devices.append(a, d);
    b.devices.items[b.devices.items.len - 1].was = @intCast(b.devices.items.len - 1);
}

/// The first of the two inputs whose names an edit at gate `k` trades: each
/// is read, or its name is all it has.
fn nameAt(b: *const Block, k: u32) u32 {
    return for (0..inputs) |past| {
        const at: u32 = @intCast(2 + (k + past) % (inputs - 1));
        if (terminalsOn(b.devices.items, at) != 0 and terminalsOn(b.devices.items, at + 1) != 0) return at;
    } else unreachable;
}

/// How many terminals of `devices` but bulks are on `net`.
fn terminalsOn(devices: []const Device, net: u32) usize {
    var n: usize = 0;
    for (devices) |d| for ([_]u32{ d.gate, d.ends[0], d.ends[1] }) |on| {
        n += @intFromBool(on == net);
    };
    return n;
}
