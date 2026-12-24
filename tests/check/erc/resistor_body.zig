//! A resistor's third terminal is its body, the well or the substrate under
//! it, and carries no current: a rule that follows resistors from net to net
//! ends at its two pins. Each test draws a resistor whose body stands on the
//! one net that would change the rule's answer; the last runs every ERC kind
//! over random circuits.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const TerminalSpec = @import("testgen").netlist.TerminalSpec;
const common = @import("common.zig");
const circuit = @import("circuit.zig");
const fixture = @import("fixture.zig");
const board = @import("board/root.zig");
const every_kind_deck = @import("dispatch/root.zig").every_kind_deck;
const mos = circuit.mos;
const erc = check.erc;
const deinitTable = erc.rule_set.deinitTable;
const gpa = common.gpa;

/// The process `randomCircuit` draws on, under the layer names
/// `every_kind_deck`'s rules read: a net is a track of `b`, and each terminal
/// a stub of `a` (a channel or resistor end), `g` (a gate) or `w` (a bulk or
/// a body) down to its net's track.
const process =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer c = gds(3, 0)
    \\layer m = gds(4, 0)
    \\layer g = gds(5, 0)
    \\layer w = gds(6, 0)
    \\layer r = gds(7, 0)
    \\layer t = gds(2, 1)
    \\connect conductors [a, b, g, w]
    \\connect touch_within_layer
    \\connect via c [a, b]
    \\connect via c [g, b]
    \\connect via c [w, b]
    \\connect label t names b
    \\device mos m model "nfet" terminals [g, a, a, w]
    \\lvs lde "nfet" od a max 5um
    \\pex a thickness 100nm height 100nm sheet 10ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex b thickness 100nm height 300nm sheet 0.1ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex c thickness 100nm height 200nm sheet 1ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex g thickness 100nm height 120nm sheet 10ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex w thickness 100nm height 10nm sheet 1000ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\
;

/// `randomCircuit`'s nets: two domains' supplies, then signals.
const net_names = [_][]const u8{ "VDD1", "VSS1", "VDD2", "VSS2", "S1", "S2", "S3", "S4", "S5" };

/// A drawn device and its terminals' nets: a transistor's end, gate, end and
/// bulk, or a resistor's two ends and body.
const Column = struct { mos: bool, nets: [4]usize };

// ---- private ----

/// An `rs` resistor from net `a` to net `b` in the well `body`.
fn resistor(arena: std.mem.Allocator, a: u32, b: u32, body: u32) !circuit.DeviceSpec {
    return .{ .kind = .resistor, .model = "rs", .terminals = try arena.dupe(TerminalSpec, &.{ .{ .role = .{ .pin = 0 }, .net = a }, .{ .role = .{ .pin = 1 }, .net = b }, .{ .role = .bulk, .net = body } }) };
}

/// Two 1.8 V domains, their supplies `net_names`' first four.
fn twoDomains(arena: std.mem.Allocator) ![]const u8 {
    return board.intentText(arena, &.{ .{ .name = "d1", .mv = 1800.0 }, .{ .name = "d2", .mv = 1800.0 } }, &.{ .{ "VDD1", "d1", "power" }, .{ "VSS1", "d1", "ground" }, .{ "VDD2", "d2", "power" }, .{ "VSS2", "d2", "ground" } }, &.{});
}

/// Deck text over `process`: `resistor`, then every rule of
/// `every_kind_deck`, whose clamps and series resistors take in the model
/// `rs`, except where a clamp states a value of its own.
fn everyKind(arena: std.mem.Allocator, resistor_row: []const u8) ![]const u8 {
    var rules: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, every_kind_deck[std.mem.indexOf(u8, every_kind_deck, "\nrule ").? + 1 ..], '\n');
    while (lines.next()) |line| {
        var text = try std.mem.replaceOwned(u8, arena, line, "resistors: none", "resistors: [\"rs\"]");
        if (std.mem.indexOf(u8, line, "holding: ") == null) text = try std.mem.replaceOwned(u8, arena, text, "clamps: [\"nfet\"]", "clamps: [\"nfet\", \"rs\"]");
        if (std.mem.indexOf(u8, line, "resistors: ") != null) text = try std.mem.replaceOwned(u8, arena, text, "min_series: none", "min_series: 150ohm");
        try rules.print(arena, "{s}\n", .{text});
    }
    return std.mem.concat(arena, u8, &.{ process, resistor_row, "\n", rules.items });
}

/// `columns` over `net_names`' tracks, each net labelled.
fn drawn(arena: std.mem.Allocator, columns: []const Column) !fixture.Layout {
    var l: fixture.Layout = .{};
    const top: i64 = net_names.len * 1000;
    for (net_names, 0..) |name, n| {
        const y: i64 = @intCast(n * 1000);
        try l.rect(arena, "b", 0, y, @intCast(columns.len * 4000 + 1000), y + 400);
        try l.label(arena, "t", 200, y + 200, name);
    }
    for (columns, 0..) |column, d| {
        const x0: i64 = @intCast(d * 4000 + 1000);
        const Stub = struct { []const u8, i64 };
        const stubs: []const Stub = if (column.mos) &.{ .{ "a", 0 }, .{ "g", 450 }, .{ "a", 1300 }, .{ "w", 850 } } else &.{ .{ "a", 0 }, .{ "a", 1300 }, .{ "w", 850 } };
        for (stubs, column.nets[0..stubs.len]) |s, net| {
            const x = x0 + s[1];
            const y: i64 = @intCast(net * 1000);
            try l.rect(arena, s[0], x, y, x + 300, top + 1000);
            try l.rect(arena, "c", x + 50, y + 100, x + 250, y + 300);
        }
        try l.rect(arena, if (column.mos) "m" else "r", x0 + 300, top, x0 + 1300, top + 1000);
    }
    return l;
}

/// Six to ten columns on random nets, a resistor's body on a random one too.
fn randomCircuit(arena: std.mem.Allocator, random: std.Random) !fixture.Layout {
    const columns = try arena.alloc(Column, random.intRangeAtMost(usize, 6, 10));
    for (columns) |*c| {
        c.mos = random.boolean();
        for (&c.nets) |*n| n.* = random.uintLessThan(usize, net_names.len);
    }
    return drawn(arena, columns);
}

test "a pad reaches a resistor's far pin, not the net its body stands on" {
    // Oracle: by hand. PAD (the net with the emitter) goes through the
    // resistor to net 3 alone; net 4, a gate and the resistor's well, is
    // reached by no current, so no gate is exposed. With the gate on net 3
    // it is, and it has no clamp: 0 rails of 2.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]u32{ 4, 3 }) |gate| {
        var c = try circuit.build(5, &.{
            .{ .kind = .bjt, .model = "npn", .terminals = &.{ .{ .role = .base, .net = 2 }, .{ .role = .emitter, .net = 2 }, .{ .role = .collector, .net = 2 } } },
            try resistor(a, 2, 3, 4),
            try mos(a, "nfet", gate, 1, 1, 1),
            try circuit.twoPin(a, .diode, "dio", 1, 0),
        });
        defer c.deinit();
        var intent = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 1, .mv = 1_800 }, .{ .net = 1, .role = .ground, .domain = 1, .mv = 1_800 } });
        defer intent.deinit(gpa);
        var t: erc.esd.tables.EsdExposedTable = .{};
        defer deinitTable(gpa, &t);
        try t.head.push(gpa, common.rule(17), .@"error");
        try t.pad.append(gpa, c.case.layers.layerOf(.emitter));
        try t.clamp_start.appendSlice(gpa, &.{ 0, 1 });
        try t.clamp.append(gpa, c.model("dio"));
        try t.resistor_start.appendSlice(gpa, &.{ 0, 1 });
        try t.resistor.append(gpa, c.model("rs"));
        try t.rated_start.appendSlice(gpa, &.{ 0, 0 });
        try t.min_series.append(gpa, null);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try erc.esd.checkEsdExposed(sink.record(), c.design(), &intent, &t);
        try testing.expectEqual(@as(u32, @intFromBool(gate == 3)), sink.out.len());
    }
}

test "a resistor with a body still ties a source to its well" {
    // Oracle: by hand. The transistor's source (net 1) is joined to its well
    // (net 3) by the resistor, whose own body is on net 4; a resistor from
    // the source to net 4 standing in the well joins nothing to it.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]u32{ .{ 3, 4 }, .{ 4, 3 } }) |nets| {
        var c = try circuit.build(5, &.{ try mos(a, "pfet", 0, 1, 2, 3), try resistor(a, 1, nets[0], nets[1]) });
        defer c.deinit();
        var t: erc.domain.tables.WellSharingTable = .{};
        defer deinitTable(gpa, &t);
        try t.head.push(gpa, common.rule(3), .@"error");
        try t.model_start.appendSlice(gpa, &.{ 0, 1 });
        try t.model.append(gpa, c.model("pfet"));
        try t.resistors.append(gpa, true);
        var sink: common.Sink = .{};
        defer sink.deinit();
        try erc.domain.checkWellSharing(sink.record(), c.design(), &t);
        try testing.expectEqual(@as(u32, @intFromBool(nets[0] == 4)), sink.out.len());
    }
}

test "a pad's series resistance is a crossing's own, whatever well the resistor stands in" {
    // Oracle: by hand. The first domain's transistors drive S1, the resistor
    // (100 ohm a square, one square) carries it to the gate of the second's,
    // S2, and its body is on S3, a gate: 100 ohm, under the 150 asked for,
    // so each receiver is flagged once more than for its uncoupled grounds.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // S4 is the receivers' output, S5 the drivers' gate.
    const layout = try drawn(a, &.{
        .{ .mos = true, .nets = .{ 0, 8, 4, 0 } },  .{ .mos = true, .nets = .{ 1, 8, 4, 1 } },
        .{ .mos = true, .nets = .{ 2, 5, 7, 2 } },  .{ .mos = true, .nets = .{ 3, 5, 7, 3 } },
        .{ .mos = false, .nets = .{ 4, 5, 6, 0 } }, .{ .mos = true, .nets = .{ 1, 6, 1, 1 } },
    });
    const f: fixture.Fixture = .{
        .name = "erc/resistor_body/cross_domain",
        .deck = process ++
            \\device resistor r model "rs" terminals [a, a, w] sheet 100ohm
            \\rule xd esd_cross_domain(; diodes: ["nfet"], local: none, resistors: ["rs"], min_series: 150ohm, max_ground_resistance: none, coupling_resistance: none)
            \\
        ,
        .layout = layout,
        .intent = try twoDomains(a),
    };
    const ran = try fixture.run(a, &f);
    try testing.expectEqual(@as(usize, 1), ran.rows.len);
    try testing.expectEqual(check.report.Outcome.ran, ran.rows[0].outcome);
    var grounds: usize = 0;
    var series: usize = 0;
    for (ran.findings) |fd| switch (fd.measured.kind) {
        .count => grounds += 1,
        .resistance => {
            series += 1;
            try testing.expectApproxEqRel(100.0, fd.measured.float(), 1e-9);
        },
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqual([2]usize{ 2, 2 }, .{ grounds, series });
}

test "a voltage crosses a resistor and stops at its body" {
    // Oracle: by hand. VDD through the resistor holds net 2 at 1.8 V, and
    // the net of the well it stands in is reached by nothing.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var c = try circuit.build(4, &.{ try resistor(a, 0, 2, 3), try circuit.twoPin(a, .diode, "dio", 1, 0) });
    defer c.deinit();
    var intent = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 1, .mv = 1_800 }, .{ .net = 1, .role = .ground, .domain = 1, .mv = 1_800 } });
    defer intent.deinit(gpa);
    var v = try c.voltage(&intent);
    defer v.deinit(gpa);
    try testing.expect(v.known(c.net(2)));
    try testing.expectEqual(1_800.0, v.hi.items[@backingInt(c.net(2))]);
    try testing.expect(!v.known(c.net(3)));
}

test "a simulated bench writes a resistor's body as its third node, and it drives no gate" {
    // Oracle: by hand, SPICE's card order: `XR a b body model`, on the nodes
    // the bench gives the nets. The gate's net, on the well of one resistor
    // alone, is driven by nothing and probed; on its end it is not.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ true, false }) |on_body| {
        const gate: u32 = 4;
        var c = try circuit.build(5, &.{ try mos(a, "nfet", gate, 1, 2, 1), if (on_body) try resistor(a, 0, 3, gate) else try resistor(a, 0, gate, 3) });
        defer c.deinit();
        var intent = try c.intent(&.{ .{ .net = 0, .role = .power, .domain = 1, .mv = 1_800 }, .{ .net = 1, .role = .ground, .domain = 1, .mv = 1_800 } });
        defer intent.deinit(gpa);
        var floating: erc.sim.tables.SimFloatingGateTable = .{};
        defer deinitTable(gpa, &floating);
        try floating.head.push(gpa, c.model("nfet"), .@"error");
        try floating.start.append(gpa, .{ .raw = 900 });
        try floating.time_ns.append(gpa, 1000);
        try floating.max_drift.append(gpa, .{ .raw = 100 });
        try floating.shunt.append(gpa, .{ .raw = 1e12 });
        var operating: erc.sim.tables.SimOperatingTable = .{};
        defer deinitTable(gpa, &operating);
        try operating.head.push(gpa, c.model("nfet"), .@"error");
        try operating.model_start.appendSlice(gpa, &.{ 0, 1 });
        try operating.model.append(gpa, c.model("nfet"));
        try operating.max_vgs.append(gpa, .{ .raw = 2_000 });
        try operating.max_vds.append(gpa, null);
        try operating.shunt.append(gpa, .{ .raw = 1e12 });
        var plan: erc.sim.bench.Plan = .{};
        defer plan.deinit(gpa);
        try erc.sim.bench.planInto(gpa, c.design(), &intent, &.{}, .{ .dc_path = &.{}, .floating_gate = &floating, .operating = &operating }, .{ .strings = &c.strings, .recognition = &.{}, .dbu_per_unit = 1e9 }, &plan);
        var floats: usize = 0;
        for (plan.kind.items) |kind| floats += @intFromBool(kind == .floating_gate);
        try testing.expectEqual(@as(usize, @intFromBool(on_body)), floats);
        const third = if (on_body) gate else 3;
        const second = if (on_body) 3 else gate;
        const nodes = try std.fmt.allocPrint(a, " n{d} n{d} n{d} rs", .{ @backingInt(c.net(0)), @backingInt(c.net(second)), @backingInt(c.net(third)) });
        const turned = try std.fmt.allocPrint(a, " n{d} n{d} n{d} rs", .{ @backingInt(c.net(second)), @backingInt(c.net(0)), @backingInt(c.net(third)) });
        const text = plan.textOf(plan.len() - 1);
        try testing.expect(std.mem.indexOf(u8, text, nodes) != null or std.mem.indexOf(u8, text, turned) != null);
    }
}

test "no ERC kind takes a resistor's body for an end" {
    // Oracle: metamorphic. Random circuits, each run twice under one rule of
    // every ERC kind: once its resistors have two terminals, once a third on
    // the well each stands in, drawn in both. A body carries no current, so
    // the findings are the same. `hv_domain` alone reads a body as a
    // terminal: it holds the voltage between any two of a device's nets, and
    // a low-voltage resistor in a high-voltage well spans one.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var prng = std.Random.DefaultPrng.init(0x0b0d);
    var found: usize = 0;
    var differ: usize = 0;
    for (0..24) |round| {
        _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        const layout = try randomCircuit(arena, prng.random());
        const intent = try twoDomains(arena);
        var ran: [2]fixture.Ran = undefined;
        for (&ran, [_][]const u8{ "[a, a]", "[a, a, w]" }) |*one, terminals| {
            const row = try std.fmt.allocPrint(arena, "device resistor r model \"rs\" terminals {s} sheet 100ohm", .{terminals});
            one.* = try fixture.run(arena, &.{ .name = "erc/resistor_body/random", .deck = try everyKind(arena, row), .layout = layout, .intent = intent });
        }
        found += ran[0].findings.len;
        for (ran[0].rows, ran[1].rows) |two, three| {
            if (std.mem.eql(u8, two.id, "hv_domain")) continue;
            var counts: [2]usize = .{ 0, 0 };
            for (&counts, &ran) |*count, one| for (one.findings) |fd| {
                count.* += @intFromBool(std.mem.eql(u8, fd.id, two.id));
            };
            if (std.meta.activeTag(two.outcome) == std.meta.activeTag(three.outcome) and counts[0] == counts[1]) continue;
            std.debug.print("round {d}: {s}: {t} with {d}, {t} with {d} under a body\n", .{ round, two.id, two.outcome, counts[0], three.outcome, counts[1] });
            differ += 1;
        }
        for (&ran) |*one| {
            var kept: std.ArrayList(fixture.Found) = .empty;
            for (one.findings) |fd| if (!std.mem.eql(u8, fd.id, "hv_domain")) try kept.append(arena, fd);
            one.findings = kept.items;
        }
        if (differ == 0) try testing.expectEqualDeep(ran[0].findings, ran[1].findings);
    }
    try testing.expect(found > 100);
    try testing.expectEqual(@as(usize, 0), differ);
}
