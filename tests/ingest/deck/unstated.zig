//! `pex <layer> sheet unstated`: what it lowers to, every line it refuses
//! beside it (docs/src/reference/deck/extraction.md, A layer with no
//! stated resistance), and its round trip through the printer.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const deck = @import("ingest").deck;
const fx = @import("fixture.zig");
const gpa = testing.allocator;

const nets = "connect conductors [diff, poly, li, met1]\nconnect global met2\n";
const row = " thickness 100nm height 0nm sheet 1ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um\n";
const met1 = "pex met1 thickness 100nm height 900nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um\n";
const substrate = "pex_substrate ports [li] backside grounded profile [(2um, 1), (5um, 10)]\n";

test "an unstated layer is a conductor the extraction leaves out, beside the global ones" {
    // Oracle: hand-derived from the statement's definition: two lines, in
    // any order, are the two layers ascending; `bare` adds the global layer.
    var o = try fx.ok(nets ++ met1 ++ "pex poly sheet unstated\npex diff sheet unstated\n");
    defer o.deinit();
    const c = &o.d().connectivity;
    const diff = o.layer("diff");
    const poly = o.layer("poly");
    try testing.expectEqualSlices(geom.LayerId, &.{ diff, poly }, c.unstated);
    try testing.expectEqualSlices(geom.LayerId, &.{ o.layer("met2"), diff, poly }, c.bare);
    try testing.expectEqualSlices(geom.LayerId, &.{ diff, poly, o.layer("li"), o.layer("met1") }, c.conductors);
    var none = try fx.ok(nets ++ met1);
    defer none.deinit();
    try testing.expectEqual(0, none.d().connectivity.unstated.len);
    try testing.expectEqualSlices(geom.LayerId, none.d().connectivity.global, none.d().connectivity.bare);
}

test "a line that states or needs a value of an unstated layer is refused by name" {
    // Oracle: the statement's definition, a case per refusal it lists.
    try fx.oneError(nets ++ "pex diff sheet unstated\npex diff" ++ row, "`diff` already has a pex row, `sheet unstated`");
    try fx.oneError(nets ++ "pex diff" ++ row ++ "pex diff sheet unstated\n", "`diff` already has a pex row");
    try fx.oneError(nets ++ "pex diff sheet unstated thickness 100nm\n", "stands alone: the layer has no other value");
    try fx.oneError(nets ++ "pex diff thickness 100nm sheet unstated\n", "`sheet unstated` stands alone");
    const one = nets ++ met1 ++ "pex diff sheet unstated\n";
    const cases = [_][2][]const u8{
        .{ nets ++ "pex licon sheet unstated\n", "pex licon sheet unstated: not a `connect conductors` layer" },
        .{ one ++ "corner slow diff sheet 2ohm\n", "a `corner` varies it" },
        .{ one ++ "corner wide bias diff 20nm\n", "a `corner` edits it" },
        .{ one ++ "corner off shift diff 10nm 0nm\n", "a `corner` edits it" },
        .{ one ++ "sensitivity diff width step 10nm\n", "a `sensitivity` varies it" },
        .{ one ++ "pex_fill diff grounded\n", "a `pex_fill` line treats it" },
        .{ one ++ "pex_field layers [diff]\n", "a `pex_field` line picks its nets" },
        .{ one ++ "pex_substrate ports [diff] backside grounded profile [(2um, 1), (5um, 10)]\n", "it is a `pex_substrate` port" },
        .{ one ++ "layer body = diff and met3\ndevice resistor body model \"rw\" terminals [met1, met1]\n", "device \"rw\" is a resistor whose body is that layer" },
        .{ one ++ "rule em em_current_density(diff; max_density: 1uA/um, max_current_per_cut: 1uA, narrow: none)\n", "rule em (em_current_density) limits or states what that layer carries" },
        .{ one ++ "rule lm latchup_margin(met1, diff, li; within: 15um, injection: 1uA/um, decay: 10um, sheet: 1kohm, trigger: 600mV)\n", "rule lm (latchup_margin)" },
        .{ one ++ substrate ++ "pex_doping diff depth 1um resistivity 0.05\n", "a `pex_doping` or `pex_trench` line models it" },
        .{ one ++ substrate ++ "pex_junction diff depth 1um area 90aF/um2 sidewall 10aF/um grading 0.5 potential 700mV bias 0mV\n", "a `pex_junction` line models it" },
        .{ one ++ "rule th thermal_map(diff; cell: 5um, conductivity: [1.4], tcr: [0.0039], substrate_thickness: 10um, substrate_conductivity: 148W/mK, sink_temperature: 85C, ambient_temperature: 25C, film: 10, device_resistance: 2000, max_temperature: 125C, tolerance: 0.001, max_iterations: 40)\n", "rule th (thermal_map) limits or states what that layer carries" },
    };
    for (cases) |c| try fx.malformed(c[0], c[1]);
}

test "an unstated line prints and reads back" {
    // Oracle: law (round trip): `print` is the parser's inverse.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ nets ++ met1 ++ "pex poly sheet unstated\npex diff sheet unstated\n", try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.find(u8, printed, "pex poly sheet unstated\npex diff sheet unstated\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(2, again.connectivity.unstated.items.len);
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
}
