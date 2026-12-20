//! ERC rules written in the deck (report E01), one predicate at a time, on
//! one hand-drawn netlist whose every count, rail and path is read off the
//! schematic below; each comparison is held at its boundary. Then the
//! fail-closed outcomes: a voltage with no supply stated, a rail with no
//! intent, a division by zero.
//!
//! The netlist, nets 0 VDD (power, 1800 mV), 1 VSS (ground), 2 IN, 3 OUT,
//! 4 FLOAT, 5 MID, 6 NB:
//!   d0 nch g IN s VSS d OUT b VSS      d1 pch g IN s VDD d OUT b VDD
//!   d2 nch g FLOAT s VSS d MID b VSS   d3 res MID OUT
//!   d4 pch g VDD s VDD d MID b NB      d5 res VDD VSS
//! Per net (gates, terminals, devices): VDD (1, 5, 3), VSS (0, 5, 3),
//! IN (2, 2, 2), OUT (0, 3, 3), FLOAT (1, 1, 1), MID (0, 3, 3), NB (0, 1, 1).
//! Paths through channels and resistors: OUT and MID join, and reach both
//! rails; IN, FLOAT and NB reach none.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const testgen = @import("testgen");
const report = check.report;
const nl = testgen.netlist;
const case = @import("case.zig");
const layouts = @import("../layouts.zig");
const mos = layouts.mos;

const vdd = 0;
const vss = 1;
const in = 2;
const out = 3;
const float = 4;
const mid = 5;
const nb = 6;

const devices = [_]nl.DeviceSpec{
    mos("nch", &.{ t(.gate, in), t(.source, vss), t(.drain, out), t(.bulk, vss) }),
    mos("pch", &.{ t(.gate, in), t(.source, vdd), t(.drain, out), t(.bulk, vdd) }),
    mos("nch", &.{ t(.gate, float), t(.source, vss), t(.drain, mid), t(.bulk, vss) }),
    .{ .kind = .resistor, .model = "res", .terminals = &.{ t(.{ .pin = 0 }, mid), t(.{ .pin = 1 }, out) } },
    mos("pch", &.{ t(.gate, vdd), t(.source, vdd), t(.drain, mid), t(.bulk, nb) }),
    .{ .kind = .resistor, .model = "res", .terminals = &.{ t(.{ .pin = 0 }, vdd), t(.{ .pin = 1 }, vss) } },
};

const spec: nl.NetlistSpec = .{ .nets = 7, .devices = &devices };

// ---- private ----

fn t(role: check.topology.TerminalRole, net: u32) nl.TerminalSpec {
    return .{ .role = role, .net = net };
}

fn expectItems(r: *const case.Result, id: []const u8, want: []const u32) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const got = try case.itemsOf(r, arena.allocator(), id);
    testing.expectEqualSlices(u32, want, got) catch |e| {
        std.debug.print("rule {s}\n", .{id});
        return e;
    };
}

test "net counts flag their items exactly at each boundary" {
    // Oracle: the per-net counts in this file's header, read off the
    // schematic. `terminals > gates` fails where a net holds gates and
    // nothing else (IN, FLOAT); `gates <= 1` holds at VDD's one gate and
    // fails at IN's two; `devices >= 3` holds at 3 (VDD, VSS, OUT, MID).
    var r = try case.run(.{ .spec = spec, .rules =
        \\rule FG measure(nets, where: gates > 0, require: terminals > gates)
        \\rule FAN measure(nets, require: gates <= 1)
        \\rule DEV measure(nets, where: devices >= 3, require: devices < 3)
        \\rule ONE measure(nets, where: terminals == 1, require: bulks == 0)
    });
    defer r.deinit();
    try expectItems(&r, "FG", &.{ in, float });
    try testing.expectEqual(@as(u64, 3), (try case.rowOf(&r, "FG")).examined);
    try expectItems(&r, "FAN", &.{in});
    try expectItems(&r, "DEV", &.{ vdd, vss, out, mid });
    try expectItems(&r, "ONE", &.{nb});
    try testing.expectEqual(@as(u64, 2), (try case.rowOf(&r, "ONE")).examined);
}

test "a labelled net is a port, and a port is no floating gate" {
    // Oracle: labels placed by hand on IN and OUT; IN is gate-only, so
    // only FLOAT stays flagged once ports are spared.
    var r = try case.run(.{ .spec = spec, .labelled = &.{ in, out }, .rules =
        \\rule FGP measure(nets, where: gates > 0 and not port, require: terminals > gates)
        \\rule PORTS measure(nets, require: not port)
    });
    defer r.deinit();
    try expectItems(&r, "FGP", &.{float});
    try expectItems(&r, "PORTS", &.{ in, out });
}

test "rails, paths and device terminals follow the declared supplies" {
    // Oracle: the header's rails and paths. A gate on a rail is VDD's (d4);
    // a path-less non-rail net with terminals is IN, FLOAT, NB; d4's bulk
    // is on NB, no rail; d5 alone joins power to ground.
    var r = try case.run(.{ .spec = spec, .rails = .{ vdd, vss }, .rules =
        \\rule TIE measure(nets, where: supply or ground, require: gates == 0)
        \\rule PATH measure(nets, where: not supply and not ground and terminals > 0, require: power_path or ground_path)
        \\rule BOTH measure(nets, where: not supply and not ground and terminals > 0, require: power_path and ground_path)
        \\rule RAIL measure(nets, require: not (power_path and ground_path) or supply or ground)
        \\rule WELL measure(devices("nch", "pch"), require: bulk_supply or bulk_ground)
        \\rule SHORT measure(devices("res"), require: not (power_terminals > 0 and ground_terminals > 0))
        \\rule GT measure(devices("pch"), require: not gate_supply)
        \\rule SRC measure(devices("nch"), require: source_ground and not source_supply and not drain_ground)
    });
    defer r.deinit();
    try expectItems(&r, "TIE", &.{vdd});
    try expectItems(&r, "PATH", &.{ in, float, nb });
    try expectItems(&r, "BOTH", &.{ in, float, nb });
    try expectItems(&r, "RAIL", &.{ out, mid });
    try expectItems(&r, "WELL", &.{4});
    try testing.expectEqual(@as(u64, 4), (try case.rowOf(&r, "WELL")).examined);
    try expectItems(&r, "SHORT", &.{5});
    try expectItems(&r, "GT", &.{4});
    try expectItems(&r, "SRC", &.{});
}

test "a voltage compares at its boundary and examines only what the supplies reach" {
    // Oracle: the declared supplies hold VDD at exactly 1800 mV and VSS at
    // 0 V; `vmax < 1.8V` fails at 1800 and `<= 1800mV` holds. Every other
    // net the channels and resistors reach (OUT, MID) is examined; IN,
    // FLOAT and NB, which only gates and a bulk touch, are not.
    var r = try case.run(.{ .spec = spec, .rails = .{ vdd, vss }, .rules =
        \\rule LT measure(nets, where: supply, require: vmax < 1.8V)
        \\rule LE measure(nets, where: supply, require: vmax <= 1800mV)
        \\rule GND measure(nets, where: ground, require: vmin > 0V)
        \\rule REACH measure(nets, require: vmax >= vmin)
    });
    defer r.deinit();
    try expectItems(&r, "LT", &.{vdd});
    try expectItems(&r, "LE", &.{});
    try expectItems(&r, "GND", &.{vss});
    try testing.expectEqual(@as(u64, 4), (try case.rowOf(&r, "REACH")).examined);
    for (r.found) |f| if (std.mem.eql(u8, f.rule, "LT")) try testing.expect(f.net);
}

test "a net reached by both rails reads its low end as vmin and its high end as vmax" {
    // Oracle: the header's paths: OUT and MID join through d3 and reach VDD
    // (1800 mV) through d1 and d4 and VSS (0 V) through d0 and d2, so each
    // spans 0 to 1800 mV. A limit of 900 mV lies between the ends: `vmin`
    // holds below it and `vmax` above it, and the reverse fails at both.
    var r = try case.run(.{ .spec = spec, .rails = .{ vdd, vss }, .rules =
        \\rule LO measure(nets, where: not supply and not ground, require: vmin < 900mV)
        \\rule HI measure(nets, where: not supply and not ground, require: vmax > 900mV)
        \\rule LO2 measure(nets, where: not supply and not ground, require: vmin >= 900mV)
        \\rule HI2 measure(nets, where: not supply and not ground, require: vmax <= 900mV)
    });
    defer r.deinit();
    try expectItems(&r, "LO", &.{});
    try expectItems(&r, "HI", &.{});
    try expectItems(&r, "LO2", &.{ out, mid });
    try expectItems(&r, "HI2", &.{ out, mid });
    try testing.expectEqual(@as(u64, 2), (try case.rowOf(&r, "LO")).examined);
}

test "a finding carries its properties by name" {
    // Oracle: the header's counts on FLOAT: one gate, one terminal.
    var r = try case.run(.{ .spec = spec, .rules =
        \\rule FG measure(nets, where: gates > 0, require: terminals > gates, property: g = gates, t = terminals + 1)
    });
    defer r.deinit();
    for (r.found) |f| if (f.item == float) {
        try testing.expectEqual(@as(usize, 2), f.props.len);
        try testing.expect(f.props[0].value.eql(.count(1)));
        try testing.expect(f.props[1].value.eql(.count(2)));
        return;
    };
    return error.TestExpectedEqual;
}

test "a voltage with no supply is refused, a rail with no intent skipped, a division by zero refused" {
    // Oracle: the module's stated fail-closed outcomes; none is clean.
    var r = try case.run(.{ .spec = spec, .rules =
        \\rule V measure(nets, require: vmax <= 1.8V)
        \\rule S measure(nets, require: not supply)
        \\rule Z measure(nets, require: gates / bulks >= 0)
        \\rule OK measure(nets, require: terminals >= 0)
    });
    defer r.deinit();
    try testing.expect((try case.rowOf(&r, "V")).outcome == .refused);
    const s = (try case.rowOf(&r, "S")).outcome;
    try testing.expect(s == .skipped and s.skipped == .no_design_intent);
    try testing.expect((try case.rowOf(&r, "Z")).outcome == .refused);
    try testing.expect((try case.rowOf(&r, "OK")).outcome == .ran);
    try testing.expectEqual(@as(u64, 7), (try case.rowOf(&r, "OK")).examined);
    try testing.expectEqual(@as(usize, 0), r.found.len);
}
