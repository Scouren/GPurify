//! The simulated ERC kinds (catalog ERC-H5, report E08) run live under
//! ngspice, found on PATH (a missing one fails by name; comparison suite,
//! `nix develop .#comparison`): hand-built circuits whose DC currents,
//! operating points and leakage decay are known in closed form, each
//! rule's finding list compared by name with the closed form's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const sim = @import("../erc_simulated.zig");
const Part = sim.Part;
const calling = @import("../called_models.zig").calling;

// ---- private ----

/// The run's findings against `want` (sorted), every one printed on a
/// difference; a refused or failed stage fails first, with its reason.
fn expectFindings(arena: Allocator, ran: *const gpurify.Run, parts: []const Part, want: []const []const u8) !void {
    switch (ran.summary.erc) {
        .ran => {},
        .refused => |why| {
            std.debug.print("erc refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
        else => |s| {
            std.debug.print("erc {t}\n", .{s});
            return error.TestUnexpectedResult;
        },
    }
    for (ran.outputs.runs.items) |r| if (r.outcome != .ran) {
        std.debug.print("{s}: {any}\n", .{ ran.loaded.strings.resolve(r.rule), r.outcome });
        return error.TestUnexpectedResult;
    };
    const got = try sim.findingsOf(arena, ran, parts);
    const same = got.len == want.len and for (got, want) |g, w| {
        if (!std.mem.eql(u8, g, w)) break false;
    } else true;
    if (same) return;
    std.debug.print("findings:\n", .{});
    for (got) |g| std.debug.print("  {s}\n", .{g});
    std.debug.print("wanted:\n", .{});
    for (want) |w| std.debug.print("  {s}\n", .{w});
    return error.TestUnexpectedResult;
}

// ---- tests ----

test "ngspice: a supply's DC current in each supply state against its limit" {
    // Oracle: closed form, Ohm's law. VDD feeds 1 kΩ to VSS and 1 kΩ to
    // VDD2, both 1.8 V. Every supply on: VDD sources 1.8 V / 1 kΩ =
    // 1800 µA, VDD2 none. In `sleep` VDD2 is off (0 V): VDD sources
    // 2 × 1800 = 3600 µA. Against 2 mA only sleep is past; against 1 mA
    // both are. The 1 TΩ shunt adds 1.8 pA.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const nets = [_][]const u8{ "VDD", "VSS", "VDD2" };
    const parts = [_]Part{
        .{ .marker = "mkr", .nets = &.{ 0, 1 }, .name = "R0" },
        .{ .marker = "mkr", .nets = &.{ 0, 2 }, .name = "R1" },
    };
    const intent =
        \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"a","role":"power"},
        \\ {"net":"VDD2","domain":"a","role":"power"},{"net":"VSS","domain":"a","role":"ground"}],
        \\ "states":[{"name":"sleep","off":["VDD2"]}]}
    ;
    const rules =
        \\rule dc sim_dc_path(; max_current: 2mA, shunt: 1Tohm)
        \\rule dc1 sim_dc_path(; max_current: 1mA, shunt: 1Tohm)
        \\
    ;
    const ran = try sim.runOf(arena, rules, intent, &nets, &parts, "ngspice");
    try expectFindings(arena, &ran, &parts, &.{ "dc VDD sleep 3600.0", "dc1 VDD on 1800.0", "dc1 VDD sleep 3600.0" });
}

test "ngspice: a transistor's gate and drain voltages at the operating point against their limits" {
    // Oracle: closed form, a voltage divider. 1 kΩ from VDD (1.8 V) to G
    // and 2 kΩ from G to VSS put G at 1.8 × 2 / 3 = 1.2 V (no gate draws
    // DC). N0 (nfet) and P0 (pfet) have their gates on G and their ends on
    // VSS and VDD: the gate's larger voltage to an end is 1.2 V, the
    // drain-source voltage 1.8 V. `op` lists nfet alone: 1.2 V past 1 V,
    // 1.8 V within 2 V; `op2` lists both against 1.5 V of Vds alone.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const nets = [_][]const u8{ "VDD", "VSS", "G" };
    const parts = [_]Part{
        .{ .marker = "mkr", .nets = &.{ 0, 2 }, .name = "R0" },
        .{ .marker = "mkb", .nets = &.{ 2, 1 }, .name = "R1" },
        .{ .marker = "mkn", .nets = &.{ 2, 1, 0 }, .name = "N0" },
        .{ .marker = "mkp", .nets = &.{ 2, 0, 1 }, .name = "P0" },
    };
    const intent =
        \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"a","role":"power"},
        \\ {"net":"VSS","domain":"a","role":"ground"}]}
    ;
    const rules =
        \\rule op sim_operating(; models: ["nfet"], max_vgs: 1V, max_vds: 2V, shunt: 1Tohm)
        \\rule op2 sim_operating(; models: ["nfet", "pfet"], max_vgs: none, max_vds: 1.5V, shunt: 1Tohm)
        \\
    ;
    const ran = try sim.runOf(arena, rules, intent, &nets, &parts, "ngspice");
    try expectFindings(arena, &ran, &parts, &.{ "op N0 on 1200.0", "op2 N0 on 1800.0", "op2 P0 on 1800.0" });

    // The same circuit where each model is a subcircuit, as a PDK's is,
    // which only an `X` card calls: the same findings.
    var head: []const u8 = sim.deck;
    for ([_][]const u8{ "mos", "resistor", "capacitor" }) |kind| head = try calling(arena, head, kind);
    const wrapped = sim.models ++
        \\.subckt rsx a b w=1 l=1
        \\R1 a b rs w={w} l={l}
        \\.ends
        \\.subckt rbx a b w=1 l=1
        \\R1 a b rb w={w} l={l}
        \\.ends
        \\.subckt nfetx d g s b w=1 l=1
        \\M1 d g s b nfet w={w} l={l}
        \\.ends
        \\.subckt pfetx d g s b w=1 l=1
        \\M1 d g s b pfet w={w} l={l}
        \\.ends
        \\
    ;
    for ([_][]const u8{ "rs", "rb", "nfet", "pfet" }) |model| {
        const quoted = try arena.print("model \"{s}\"", .{model});
        head = try std.mem.replaceOwned(u8, arena, head, quoted, try arena.print("model \"{s}x\"", .{model}));
    }
    const named = try std.mem.replaceOwned(u8, arena, try std.mem.replaceOwned(u8, arena, rules, "\"nfet\"", "\"nfetx\""), "\"pfet\"", "\"pfetx\"");
    const called = try sim.runWith(arena, head, wrapped, named, intent, &nets, &parts, "ngspice");
    try expectFindings(arena, &called, &parts, &.{ "op N0 on 1200.0", "op2 N0 on 1800.0", "op2 P0 on 1800.0" });
}

test "ngspice: a floating gate's drift under leakage over the stated time" {
    // Oracle: closed form, an RC decay. FG holds an nfet's gate and a
    // 1.6 fF capacitor to VSS (cj 0.01 F/m² over (0.4 µm)²) and nothing
    // that conducts; the 1 TΩ shunt drains it with τ = 1.6 ms. From
    // 1.8 V it drifts 1.8 (1 − e^(−t/τ)) V: 836.5 mV after 1 ms, past
    // 500 mV; 109.1 mV after 100 µs, within it. VSS, VDD are supplies and
    // never floating.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const nets = [_][]const u8{ "VSS", "FG", "VDD" };
    const parts = [_]Part{
        .{ .marker = "mkn", .nets = &.{ 1, 0, 0 }, .name = "N0" },
        .{ .marker = "mkc", .nets = &.{ 1, 0 }, .name = "C0" },
        .{ .marker = "mkr", .nets = &.{ 2, 0 }, .name = "R0" },
    };
    const intent =
        \\{"domains":{"a":{"voltage_mv":1800}},"supplies":[{"net":"VDD","domain":"a","role":"power"},
        \\ {"net":"VSS","domain":"a","role":"ground"}]}
    ;
    const rules =
        \\rule fg sim_floating_gate(; start: 1.8V, time: 1ms, max_drift: 500mV, shunt: 1Tohm)
        \\rule fg2 sim_floating_gate(; start: 1.8V, time: 100us, max_drift: 500mV, shunt: 1Tohm)
        \\
    ;
    const ran = try sim.runOf(arena, rules, intent, &nets, &parts, "ngspice");
    const tau = 1e12 * 0.01 * 0.4e-6 * 0.4e-6;
    const drift = 1800.0 * (1.0 - @exp(-1e-3 / tau));
    const want = try std.fmt.allocPrint(arena, "fg FG on {d:.1}", .{drift});
    try expectFindings(arena, &ran, &parts, &.{want});
}
