//! Where LVS points when the netlists differ: a random block of NAND gates
//! and inverters on two supplies, written twice, and an edit made at a known
//! place of the layout. The rows must name the edit and be no more than the
//! edit explains, and what it did not touch must have its own partner, with
//! the ports labelled and with no name in common.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const LvsControls = @import("ingest").deck.LvsControls;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const id = common.id;

const gates = 300;
const inputs = 24;
const vss = 0;
const vdd = 1;

/// A transistor and its place in the block as first written, which an edit
/// and a shuffle leave it.
const Device = struct { p: bool, gate: u32, ends: [2]u32, w: f64, was: u32, other_model: bool = false };

/// A block's transistors, each gate's in a row, and what each gate drives.
const Block = struct {
    devices: std.ArrayList(Device) = .empty,
    /// First device, device count and output net a gate.
    gate: std.ArrayList([3]u32) = .empty,
    nets: u32 = 2 + inputs,
    /// The names a net has: `id(first_name + n)` for net `n`, or another's.
    name: std.ArrayList(?u32) = .empty,
};

const Edit = enum { swap_outputs, drop_device, short_nets, open_net, wrong_size, wrong_model, swap_names, all_sizes, all_models };

/// What an edit changed: device places and nets, as first written; and the
/// most rows it explains.
const Touched = struct {
    devices: std.ArrayList(u32) = .empty,
    nets: std.ArrayList(u32) = .empty,
    rows: usize = 0,
};

/// How many of the devices no edit touched have their own partner.
const Seen = struct { rows: usize, paired: usize, devices: usize };

/// The edits a comparison reads whether or not names count.
const wiring = std.enums.values(Edit)[0..@backingInt(Edit.swap_names)];

const first_name = 1000;

// ---- private ----

fn has(all: []const u32, x: u32) bool {
    return std.mem.findScalar(u32, all, x) != null;
}

/// Gate `k` reads two nets of the inputs and the forty gates about it, so
/// some feed back.
fn blockOf(a: Allocator, rng: *Rng) !Block {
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

fn add(a: Allocator, b: *Block, d: Device) !void {
    try b.devices.append(a, d);
    b.devices.items[b.devices.items.len - 1].was = @intCast(b.devices.items.len - 1);
}

/// Names the supplies, the inputs and the last outputs.
fn label(b: *Block) void {
    for (0..2 + inputs) |n| b.name.items[n] = @intCast(n);
    for (b.gate.items[gates - inputs ..]) |g| b.name.items[g[2]] = g[2];
}

/// The gate `n` past the first from `k` on, of those an edit of leaves
/// another circuit whichever way it is read: another gate reads its output,
/// and none reads what it reads.
fn read(b: *const Block, k: u32, n: u32) u32 {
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
fn entwined(b: *const Block, k: u32, o: u32) bool {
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

/// `edit` at gate `k` of `b`, whose neighbour for a second net is gate
/// `other`. Devices keep their rows; one dropped has `was` past the rest.
fn make(a: Allocator, b: *Block, edit: Edit, k: u32, other: u32, t: *Touched) !void {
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
fn written(a: Allocator, b: *const Block, rng: *Rng, was: *std.ArrayList(u32), net: *std.ArrayList(u32)) !Graph {
    const rows = try b.devices.clone(a);
    rng.shuffle(Device, rows.items);
    try net.resize(a, b.nets);
    for (net.items, 0..) |*n, i| n.* = @intCast(i);
    rng.shuffle(u32, net.items);
    var g = common.GraphBuilder.init(b.nets);
    defer g.deinit();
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

/// Compares `edited` as the layout with `plain`, and holds the rows to the
/// edits: each has a row that names a net or device it changed, or a device
/// on such a net, and all together have no more than the edits explain.
fn expectNear(a: Allocator, rng: *Rng, plain: *const Block, edited: *const Block, touched: []const Touched, controls: *const LvsControls) !Seen {
    var was: [2]std.ArrayList(u32) = @splat(.empty);
    var net: [2]std.ArrayList(u32) = @splat(.empty);
    var layout = try written(a, edited, rng, &was[0], &net[0]);
    defer layout.deinit(testing.allocator);
    var reference = try written(a, plain, rng, &was[1], &net[1]);
    defer reference.deinit(testing.allocator);
    var options = common.decisive();
    options.params.width = common.width;
    options.params.length = common.length;
    var r = try common.compareWith(&layout, &reference, options, controls);
    defer r.deinit(testing.allocator);
    const found = try common.discrepancies(&r);
    errdefer {
        for (found[0..@min(found.len, 12)]) |d| std.debug.print("  {any}\n", .{d});
        std.debug.print("  {d} rows, edits {any}\n", .{ found.len, touched });
    }
    var named: std.ArrayList(bool) = .empty;
    try named.appendNTimes(a, false, touched.len);
    for (found) |d| {
        var devices: [2]?u32 = .{ null, null };
        var on: [2]?u32 = .{ null, null };
        switch (d) {
            .unpaired_device => |x| devices[@backingInt(x.side)] = x.device,
            .unpaired_net => |x| on[@backingInt(x.side)] = x.net,
            inline .terminal_mismatch, .parameter_mismatch, .undeclared_param, .model_mismatch => |x| devices = .{ x.layout_device, x.ref_device },
            .class_imbalance => return error.TestUnexpectedRow,
        }
        for (touched, named.items) |t, *own| {
            for (0..2) |side| {
                const origin = if (side == 0) &r.layout_net_origin else &r.reference_net_origin;
                if (on[side]) |n| for (t.nets.items) |x| {
                    if (x >= net[side].items.len or net[side].items[x] != origin.items[n]) continue;
                    own.* = true;
                };
                const row = (if (side == 0) r.layoutRowsOf(devices[0] orelse continue) else r.referenceRowsOf(devices[1] orelse continue))[0];
                const place = was[side].items[row];
                if (has(t.devices.items, place)) own.* = true;
                const b = if (side == 0) edited else plain;
                const it = b.devices.items[place];
                for ([_]u32{ it.gate, it.ends[0], it.ends[1] }) |n| if (has(t.nets.items, n)) {
                    own.* = true;
                };
            }
        }
    }
    var explained: usize = 0;
    for (touched) |t| explained += t.rows;
    for (named.items) |own| if (!own) return error.TestEditUnnamed;
    if (found.len > explained) return error.TestMoreThanTheEdit;
    var seen: Seen = .{ .rows = found.len, .paired = 0, .devices = 0 };
    const devices = r.reference_row_start.items.len - 1;
    for (r.foundMate()[0..devices], 0..) |mate, d| {
        const place = was[1].items[r.referenceRowsOf(@intCast(d))[0]];
        if (for (touched) |t| (if (has(t.devices.items, place)) break true) else false) continue;
        seen.devices += 1;
        if (mate == lvs.compare.unpaired) continue;
        const theirs = was[0].items[r.layoutRowsOf(mate)[0]];
        seen.paired += @intFromBool(theirs == place);
    }
    return seen;
}

/// One block a seed, `edits` made in it, `apart` gates from each other.
fn run(seed: u64, edits: []const Edit, apart: u32, named: bool, controls: *const LvsControls) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(seed);
    var plain = try blockOf(a, &rng);
    if (named) label(&plain);
    var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
    var touched: std.ArrayList(Touched) = .empty;
    const first: u32 = 40 + @as(u32, @intCast(rng.below(60)));
    for (edits, 0..) |edit, e| {
        try touched.append(a, .{});
        const n = @as(u32, @intCast(e)) * apart;
        const k = read(&plain, first, n);
        const other = for (n + 2..n + 9) |at| {
            const o = read(&plain, first, @intCast(at));
            if (!entwined(&plain, k, o)) break o;
        } else unreachable;
        try make(a, &edited, edit, k, other, &touched.items[e]);
        // A name that does not count is no difference.
        if (edit == .swap_names and !controls.ports_by_name) _ = touched.pop();
    }
    errdefer std.debug.print("seed {d}, {any} {d} apart, named {}\n", .{ seed, edits, apart, named });
    // Where two edits touch, one device more than they need may be taken for
    // another's: two rows, and in so small a block up to 2 % of the pairs.
    const touching = apart == 1 and std.mem.findScalar(Edit, edits, .swap_names) == null;
    if (touching) touched.items[0].rows += 2;
    const seen = try expectNear(a, &rng, &plain, &edited, touched.items, controls);
    errdefer std.debug.print("{any}\n", .{seen});
    try testing.expect(100 * seen.paired >= @as(usize, if (touching) 98 else 99) * seen.devices);
}

// ---- tests ----

test "one edit is what a mismatch names, and the rest of the block pairs" {
    // Oracle: construct-from-answer: the reference is the block before the
    // edit, in another order, so every other device has its own partner.
    for (wiring) |edit| for ([_]bool{ true, false }) |named| for (0..6) |seed| try run(seed, &.{edit}, 0, named, &.{});
}

test "two edits have a row each, far apart and side by side" {
    // Oracle: as above. A pairing with fewer rows must not come from one
    // edit hiding the other.
    for (wiring, 0..) |one, i| for (wiring[i..]) |other| for ([_]u32{ 1, 90 }) |apart| for ([_]bool{ true, false }) |named| {
        for (0..3) |seed| try run(seed, &.{ one, other }, apart, named, &.{});
    };
}

test "a name on the wrong net spoils no pair but its own" {
    // Oracle: as above, the names of two inputs traded in the layout and
    // one edit made elsewhere. Under `lvs ports_by_name` the names count,
    // so each edit has its row; without it a name is only a hint, and the
    // rows are the wiring edit's alone.
    for (wiring) |edit| for ([_]bool{ true, false }) |by_name| for (0..6) |seed| try run(seed, &.{ edit, .swap_names }, 1, true, &.{ .ports_by_name = by_name });
}

test "one edit among sizes or models that are all wrong costs no other pair" {
    // Oracle: as above. In the layout every p transistor is half again as
    // wide, or has a model the reference lacks: each has a row, and the edit
    // its own.
    for (wiring[0..4]) |edit| for ([_]Edit{ .all_sizes, .all_models }) |all| for ([_]bool{ true, false }) |named| {
        for (0..3) |seed| try run(seed, &.{ edit, all }, 90, named, &.{});
    };
}

test "an error far down a chain is one row" {
    // Oracle: by hand: a chain of inverters without the n transistor of one
    // in the middle. Each inverter is told from the next by its place alone,
    // a net and a device a sweep, and the middle is more sweeps from either
    // end than there may be: the pairs must run along the chain.
    const stages = lvs.locate.max_sweeps + 200;
    const middle = stages / 2;
    var side: [2]Graph = undefined;
    for (&side, [_]?u32{ middle, null }) |*g, without| {
        var b = common.GraphBuilder.init(3 + stages);
        defer b.deinit();
        for (0..stages) |i| for ([_]bool{ false, true }) |p| {
            const in: u32 = @intCast(2 + i);
            if (!p and without == @as(u32, @intCast(i))) continue;
            _ = try b.device(.mos, if (p) common.pch else common.nch, &.{ .{ .gate, in }, .{ .source, if (p) vdd else vss }, .{ .drain, in + 1 } });
        };
        g.* = try b.finish();
    }
    defer for (&side) |*g| g.deinit(testing.allocator);
    var options = common.decisive();
    options.max_rounds = 4 * stages;
    var r = try common.compare(&side[0], &side[1], options);
    defer r.deinit(testing.allocator);
    const found = try common.discrepancies(&r);
    try testing.expect(!r.spread);
    try testing.expectEqual(1, found.len);
    try testing.expectEqualSlices(u32, &.{2 * middle}, r.referenceRowsOf(found[0].unpaired_device.device));
}

test "past the bound on its sweeps a mismatch keeps the rows it had and says so" {
    // Oracle: the bound is a statement: at none, no pair can be looked for.
    // One swap then names far more than the two nets, which is what the
    // search is for, and the verdict is the same either way.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(5);
    const plain = try blockOf(a, &rng);
    var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
    var touched: Touched = .{};
    try make(a, &edited, .swap_outputs, read(&plain, 80, 0), read(&plain, 80, 10), &touched);
    var maps: [4]std.ArrayList(u32) = @splat(.empty);
    var layout = try written(a, &edited, &rng, &maps[0], &maps[1]);
    defer layout.deinit(testing.allocator);
    var reference = try written(a, &plain, &rng, &maps[2], &maps[3]);
    defer reference.deinit(testing.allocator);
    var rows: [2]usize = undefined;
    for ([_]u32{ 0, lvs.locate.max_sweeps }, &rows) |sweeps, *n| {
        var options = common.decisive();
        options.max_sweeps = sweeps;
        var r = try common.compare(&layout, &reference, options);
        defer r.deinit(testing.allocator);
        n.* = (try common.discrepancies(&r)).len;
        try testing.expectEqual(sweeps == 0, r.spread);
    }
    try testing.expect(rows[0] > 10 * rows[1]);
}

/// Rings of inverters, one of each length of `rings`; a net is named by its
/// ring's length and its place there, whichever ring comes first.
fn ringsOf(rings: []const u32) !Graph {
    var nets: u32 = 2;
    for (rings) |n| nets += n;
    var b = common.GraphBuilder.init(nets);
    defer b.deinit();
    var from: u32 = 2;
    for (rings) |n| {
        for (0..n) |i| {
            const in = from + @as(u32, @intCast(i));
            const out = from + @as(u32, @intCast((i + 1) % n));
            _ = try b.device(.mos, common.nch, &.{ .{ .gate, in }, .{ .source, vss }, .{ .drain, out } });
            _ = try b.device(.mos, common.pch, &.{ .{ .gate, in }, .{ .source, vdd }, .{ .drain, out } });
            try b.nameNet(in, common.id(1000 + 100 * n + @as(u32, @intCast(i))));
        }
        from += n;
    }
    return b.finish();
}

test "known false mismatch: rings of two lengths, the names pair every node, and the rows stay" {
    // Oracle: by hand: both sides are one ring of three and one of twelve
    // inverters, written in another order, so they are the same circuit; the
    // other way round they match. Nothing about one inverter tells the ring
    // it is in, and the tie-break tries eight of the fifteen, all of them in
    // the longer ring (refine/trial.zig, `tries`). The names then pair every
    // node with nothing left to report. A mismatch without a row would not
    // say so; when this matches, the marker goes.
    var short_first = try ringsOf(&.{ 3, 12 });
    defer short_first.deinit(testing.allocator);
    var long_first = try ringsOf(&.{ 12, 3 });
    defer long_first.deinit(testing.allocator);
    var turned = try common.compare(&long_first, &short_first, common.decisive());
    defer turned.deinit(testing.allocator);
    try common.expectMatch(&turned);
    var r = try common.compare(&short_first, &long_first, common.decisive());
    defer r.deinit(testing.allocator);
    try testing.expectEqual(.mismatch, @as(std.meta.Tag(lvs.Verdict), r.verdict));
    try testing.expect(!r.spread);
    try testing.expect(r.found.items.len > 0);
}
