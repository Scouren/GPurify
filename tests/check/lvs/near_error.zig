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
const blocks = @import("blocks.zig");
const Block = blocks.Block;
const Edit = blocks.Edit;
const Touched = blocks.Touched;

/// How many of the devices no edit touched have their own partner.
const Seen = struct { rows: usize, paired: usize, devices: usize };

/// The edits a comparison reads whether or not names count.
const wiring = std.enums.values(Edit)[0..@backingInt(Edit.swap_names)];

// ---- private ----

fn has(all: []const u32, x: u32) bool {
    return std.mem.findScalar(u32, all, x) != null;
}

/// Compares `edited` as the layout with `plain`, and holds the rows to the
/// edits: each has a row that names a net or device it changed, or a device
/// on such a net, and all together have no more than the edits explain.
fn expectNear(a: Allocator, rng: *Rng, plain: *const Block, edited: *const Block, touched: []const Touched, controls: *const LvsControls) !Seen {
    var was: [2]std.ArrayList(u32) = @splat(.empty);
    var net: [2]std.ArrayList(u32) = @splat(.empty);
    var layout = try blocks.written(a, edited, rng, &was[0], &net[0]);
    defer layout.deinit(testing.allocator);
    var reference = try blocks.written(a, plain, rng, &was[1], &net[1]);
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
    var plain = try blocks.blockOf(a, &rng);
    if (named) blocks.label(&plain);
    var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
    var touched: std.ArrayList(Touched) = .empty;
    const first: u32 = 40 + @as(u32, @intCast(rng.below(60)));
    for (edits, 0..) |edit, e| {
        try touched.append(a, .{});
        const n = @as(u32, @intCast(e)) * apart;
        const k = blocks.read(&plain, first, n);
        const other = for (n + 2..n + 9) |at| {
            const o = blocks.read(&plain, first, @intCast(at));
            if (!blocks.entwined(&plain, k, o)) break o;
        } else unreachable;
        try blocks.make(a, &edited, edit, k, other, &touched.items[e]);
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

test "a name on a net that looks otherwise pairs nothing" {
    // Oracle: by hand. Two chains of 4 inverters and two of 6, each driven
    // from a named net, and a lone transistor the reference lacks. One name
    // of each length is traded in the reference. Names are a hint here, so
    // the lone one and its two nets are the only difference, and every
    // chain has its own for a partner: the names not traded say which.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sides: [2]Block = undefined;
    for (&sides, [_][4]u32{ .{ 1, 2, 3, 4 }, .{ 3, 2, 1, 4 } }, [_]u32{ 0, std.math.maxInt(u32) }) |*b, names, lone_was| {
        b.* = .{ .nets = 4 };
        try b.name.appendNTimes(a, null, 4);
        try b.devices.append(a, .{ .p = false, .gate = 2, .ends = .{ blocks.vss, 3 }, .w = 1e-6, .was = lone_was });
        for ([_]u32{ 4, 4, 6, 6 }, names) |length, name| {
            for (0..length) |_| {
                for ([_]bool{ false, true }) |p| try b.devices.append(a, .{ .p = p, .gate = b.nets, .ends = .{ if (p) blocks.vdd else blocks.vss, b.nets + 1 }, .w = 1e-6, .was = @intCast(b.devices.items.len) });
                b.nets += 1;
            }
            b.nets += 1;
            try b.name.append(a, name);
            try b.name.appendNTimes(a, null, length);
        }
    }
    var lone: Touched = .{ .rows = 3 };
    try lone.devices.append(a, 0);
    try lone.nets.appendSlice(a, &.{ 2, 3 });
    for (0..8) |seed| {
        var rng: Rng = .init(seed);
        const seen = try expectNear(a, &rng, &sides[1], &sides[0], &.{lone}, &.{});
        try testing.expectEqual(seen.devices, seen.paired);
    }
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
            _ = try b.device(.mos, if (p) common.pch else common.nch, &.{ .{ .gate, in }, .{ .source, if (p) blocks.vdd else blocks.vss }, .{ .drain, in + 1 } });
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
    const plain = try blocks.blockOf(a, &rng);
    var edited: Block = .{ .devices = try plain.devices.clone(a), .gate = plain.gate, .nets = plain.nets, .name = try plain.name.clone(a) };
    var touched: Touched = .{};
    try blocks.make(a, &edited, .swap_outputs, blocks.read(&plain, 80, 0), blocks.read(&plain, 80, 10), &touched);
    var maps: [4]std.ArrayList(u32) = @splat(.empty);
    var layout = try blocks.written(a, &edited, &rng, &maps[0], &maps[1]);
    defer layout.deinit(testing.allocator);
    var reference = try blocks.written(a, &plain, &rng, &maps[2], &maps[3]);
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
