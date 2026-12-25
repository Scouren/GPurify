//! A match LVS states from the pairs near an error (compare.zig,
//! certificate.zig): circuits refinement gives up on although they are the
//! same, their pairs checked by definition, and wrong circuits that may
//! never become a match.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpa = testing.allocator;
const lvs = @import("check").lvs;
const Graph = lvs.Graph;
const Rng = @import("testgen").Rng;
const common = @import("common.zig");
const blocks = @import("blocks.zig");
const Block = blocks.Block;
const definition = @import("definition.zig");
const By = definition.By;
const compared = definition.compared;
const controlsOf = definition.controlsOf;
const expectOne = definition.expectOne;

const none = std.math.maxInt(u32);

// ---- private ----

fn copyOf(a: Allocator, b: *const Block) !Block {
    return .{ .devices = try b.devices.clone(a), .gate = b.gate, .nets = b.nets, .name = try b.name.clone(a) };
}

// ---- tests ----

test "circuits whose parts all look alike match by their names, whatever order they are written in" {
    // Oracle: construct-from-answer, a circuit against itself in another
    // order; each match's pairs are checked by definition (`expectOne`).
    // Refinement tries eight partners of up to forty here, and none of them
    // need be the right one; the names say which is.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..12) |seed| {
        var rng: Rng = .init(seed);
        var cases = [_]Block{ try blocks.ringsOf(a, &.{ 3, 12 }), try blocks.ringsOf(a, &.{ 12, 3, 9 }), try blocks.tangleOf(a, &rng, 20), try blocks.tangleOf(a, &rng, 20) };
        // Names on eight nets of twenty, with which the others follow.
        for (cases[3].name.items[2 + 8 ..]) |*name| name.* = null;
        for (&cases, 0..) |*b, i| for (std.enums.values(By)) |by| {
            errdefer std.debug.print("seed {d}, circuit {d}, names {t}\n", .{ seed, i, by });
            const controls = try controlsOf(a, by, b);
            var c = try compared(a, &rng, b, b, &controls);
            defer c.deinit();
            try common.expectMatch(&c.r);
            try expectOne(&c, &controls);
        };
    }
}

test "a net only a resistor's body names is no difference, unless it is a port" {
    // Oracle: by hand, and `expectOne` for the pairs. The layout draws no
    // body, so it is not compared, and nothing is left on the net the
    // reference's card gives it: the circuits are the ones above, whether
    // refinement pairs them (unnamed rings) or the names near the end do
    // (tangles). As a port that net is one the layout has to have.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..12) |seed| {
        var rng: Rng = .init(seed);
        var cases = [_]Block{ try blocks.ringsOf(a, &.{ 3, 12 }), try blocks.ringsOf(a, &.{ 3, 12 }), try blocks.tangleOf(a, &rng, 20) };
        for (cases[0].name.items) |*name| name.* = null;
        for (&cases, 0..) |*b, i| for ([_]blocks.Resistor{ .inner_body, .port_body }) |body| {
            errdefer std.debug.print("seed {d}, circuit {d}, {t}\n", .{ seed, i, body });
            b.resistor = .no_body;
            var reference = b.*;
            reference.resistor = body;
            var c = try compared(a, &rng, b, &reference, &.{});
            defer c.deinit();
            if (body == .inner_body) {
                try common.expectMatch(&c.r);
                try expectOne(&c, &.{});
                continue;
            }
            try testing.expect(c.r.verdict == .mismatch and !c.r.unproven);
            const named = for (c.r.found.items) |d| {
                if (d == .unpaired_net and d.unpaired_net.name == blocks.body_name) break true;
            } else false;
            try testing.expect(named);
        };
        _ = arena.reset(.retain_capacity);
    }
}

test "every match of a random block pairs it with itself, by definition" {
    // Oracle: as above, on blocks of 300 gates, with names and without.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..24) |seed| for ([_]bool{ true, false }) |named| {
        var rng: Rng = .init(seed);
        var b = try blocks.blockOf(a, &rng);
        if (named) blocks.label(&b);
        for (std.enums.values(By)) |by| {
            if (!named and by != .hint) continue;
            errdefer std.debug.print("seed {d}, named {}, {t}\n", .{ seed, named, by });
            const controls = try controlsOf(a, by, &b);
            var c = try compared(a, &rng, &b, &b, &controls);
            defer c.deinit();
            try common.expectMatch(&c.r);
            try expectOne(&c, &controls);
        }
    };
}

test "no edit of two rings is a match, wherever it is made and whatever the names say" {
    // Oracle: by hand. Rings of 3 and 12 inverters: a size, a model, a
    // device less, a net in two or two in one is another circuit; two
    // outputs traded cut a ring in two or join the two; gate and drain of a
    // transistor traded leave a net no other drives. Two names traded, where
    // names bind, ask for a turn of the ring that moves two nets only.
    var kept: std.heap.ArenaAllocator = .init(gpa);
    defer kept.deinit();
    const plain = try blocks.ringsOf(kept.allocator(), &.{ 3, 12 });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: Rng = .init(7);
    const edits = [_]blocks.Edit{ .swap_outputs, .drop_device, .short_nets, .open_net, .wrong_size, .wrong_model };
    const n = plain.gate.items.len;
    var bound: usize = 0;
    for (0..n) |k| for (0..n) |other| {
        // Every pair where two places matter, else once a place.
        if (k == other) continue;
        for (0..edits.len + 2) |e| {
            const one_place = e < edits.len and edits[e] != .swap_outputs and edits[e] != .short_nets;
            if ((one_place or e == edits.len) and other != (k + 1) % n) continue;
            if (k > other and !one_place and e != edits.len) continue;
            var edited = try copyOf(a, &plain);
            var touched: blocks.Touched = .{};
            if (e < edits.len) {
                try blocks.make(a, &edited, edits[e], @intCast(k), @intCast(other), &touched);
            } else if (e == edits.len) {
                const d = &edited.devices.items[plain.gate.items[k][0]];
                std.mem.swap(u32, &d.gate, &d.ends[1]);
            } else std.mem.swap(?u32, &edited.name.items[2 + k], &edited.name.items[2 + other]);
            for (std.enums.values(By)) |by| {
                if (e == edits.len + 1 and by == .hint) continue;
                errdefer std.debug.print("edit {d} at {d} and {d}, names {t}\n", .{ e, k, other, by });
                const controls = try controlsOf(a, by, &plain);
                var c = try compared(a, &rng, &edited, &plain, &controls);
                defer c.deinit();
                try testing.expectEqual(.mismatch, @as(std.meta.Tag(lvs.Verdict), c.r.verdict));
                try testing.expect(c.r.found.items.len > 0);
                bound += 1;
            }
        }
        _ = arena.reset(.retain_capacity);
    };
    try testing.expect(bound > 1000);
}

test "a pairing that is not whole, not one to one or against a seed does not hold" {
    // Oracle: by hand: two transistors in a chain on four nets, a fifth net
    // with nothing on it, against itself; then each statement of `holds`
    // broken alone.
    var side: [2]Graph = undefined;
    for (&side) |*g| {
        var b = common.GraphBuilder.init(5);
        defer b.deinit();
        _ = try b.device(.mos, common.nch, &.{ .{ .gate, 0 }, .{ .source, 1 }, .{ .drain, 2 } });
        _ = try b.device(.mos, common.nch, &.{ .{ .gate, 2 }, .{ .source, 1 }, .{ .drain, 3 } });
        g.* = try b.finish();
    }
    defer for (&side) |*g| g.deinit(gpa);
    const nodes = 2 + 5;
    const whole = [nodes]u32{ 0, 1, 2, 3, 4, 5, none };
    const holds = lvs.certificate.holds;
    var seeds: [2 * nodes]u32 = @splat(lvs.graph.no_net);
    try testing.expect(holds(&side[0], &side[1], &whole, &whole, &.{}));
    try testing.expect(holds(&side[0], &side[1], &whole, &whole, &seeds));

    // A net, then a device, without a partner on either side.
    for ([_]usize{ 0, 3 }) |node| {
        var less = whole;
        less[node] = none;
        try testing.expect(!holds(&side[0], &side[1], &less, &whole, &seeds));
        try testing.expect(!holds(&side[0], &side[1], &whole, &less, &seeds));
        try testing.expect(!holds(&side[0], &side[1], &less, &less, &seeds));
    }
    // Two devices with one partner.
    var twice = whole;
    twice[1] = 0;
    try testing.expect(!holds(&side[0], &side[1], &twice, &whole, &seeds));
    try testing.expect(!holds(&side[0], &side[1], &whole, &twice, &seeds));
    // A device with a net, each naming the other back.
    var mixed = whole;
    mixed[1] = 2;
    mixed[2] = 1;
    try testing.expect(!holds(&side[0], &side[1], &mixed, &mixed, &seeds));
    // Too few nodes.
    try testing.expect(!holds(&side[0], &side[1], whole[0 .. nodes - 1], whole[0 .. nodes - 1], &seeds));
    // A seed on one side only, two seeds, and one the pair shares.
    seeds[3] = 0;
    try testing.expect(!holds(&side[0], &side[1], &whole, &whole, &seeds));
    seeds[nodes + 3] = 1;
    try testing.expect(!holds(&side[0], &side[1], &whole, &whole, &seeds));
    seeds[nodes + 3] = 0;
    try testing.expect(holds(&side[0], &side[1], &whole, &whole, &seeds));
    // A net with nothing on it is a node to pair when a label of the layout
    // names it, or a port of the reference; a name inside the reference is
    // nothing to connect.
    side[0].net_name.items[4] = common.vdd;
    try testing.expect(!holds(&side[0], &side[1], &whole, &whole, &seeds));
    side[0].net_name.items[4] = null;
    side[1].net_name.items[4] = common.vdd;
    try testing.expect(holds(&side[0], &side[1], &whole, &whole, &seeds));
    try side[1].port_net.append(gpa, 4);
    try testing.expect(!holds(&side[0], &side[1], &whole, &whole, &seeds));
}
