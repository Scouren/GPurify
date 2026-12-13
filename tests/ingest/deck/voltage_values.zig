//! The deck's voltage-propagation values: a mos row's threshold `vth` and
//! body effect `gamma`/`phi`, and the `derived_supply` statement (a charge
//! pump's or regulator's output range), each lowered, refused when
//! malformed, and printed back (catalog ERC-F1, report E04).

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const fx = @import("fixture.zig");
const ok = fx.ok;
const oneError = fx.oneError;

test "a mos row's threshold and body effect lower in millivolts and square-root volts" {
    // Oracle: the device grammar of docs/src/reference/deck/devices.md and
    // the units by hand: 0.45 V is 450 mV, phi 0.7 V is 700 mV, gamma is a
    // bare number in sqrt(V).
    var o = try ok(
        \\device mos diff model "nfet" terminals [poly, diff, diff] on_gate_min 1V vth 0.45V gamma 0.4 phi 0.7V
        \\device mos li model "pfet" terminals [poly, li, li] on_gate_max 0.5V vth 0.6V
        \\
    );
    defer o.deinit();
    try testing.expectEqualSlices(ingest.deck.DeviceValue, &.{
        .{ .on_gate_min_mv = 1000.0, .vth_mv = 450.0, .body_gamma = 0.4, .body_phi_mv = 700.0 },
        .{ .on_gate_max_mv = 500.0, .vth_mv = 600.0 },
    }, o.d().devices.value);
    const wrong = [_][2][]const u8{
        .{ "device mos diff model \"n\" terminals [poly, diff, diff] vth 0.5V\n", "`vth` needs on_gate_min" },
        .{ "device mos diff model \"n\" terminals [poly, diff, diff] on_gate_min 1V vth 0.5V gamma 0.4\n", "state the body effect together" },
        .{ "device mos diff model \"n\" terminals [poly, diff, diff] on_gate_min 1V phi 0.7V gamma 0.4\n", "this row states none" },
        .{ "device mos diff model \"n\" terminals [poly, diff, diff] on_gate_min 1V vth -0.5V\n", "`vth` must be positive" },
        .{ "device mos diff model \"n\" terminals [poly, diff, diff] on_gate_min 1V vth 5nm\n", "a voltage" },
        .{ "device resistor poly model \"r\" terminals [li, li] vth 0.5V\n", "`vth` is a mos's value, not a resistor's" },
    };
    for (wrong) |w| try oneError(w[0], w[1]);
}

test "a derived supply lowers to its net, its range in millivolts and the supply it is made from" {
    // Oracle: the statement's grammar in docs/src/reference/erc/voltage.md
    // (ERC-F1) and the units by hand: 4.5 V is 4500 mV.
    var o = try ok(
        \\derived_supply "VPUMP" min 4.5V max 5V from "VDD"
        \\derived_supply "VREG" max 1.2V min 1.1V
        \\
    );
    defer o.deinit();
    const rows = o.d().derived_supplies;
    try testing.expectEqual(2, rows.len);
    try testing.expectEqual(o.id("VPUMP"), rows[0].net);
    try testing.expectEqual(@as(f64, 4500), rows[0].min_mv);
    try testing.expectEqual(@as(f64, 5000), rows[0].max_mv);
    try testing.expectEqual(@as(?@TypeOf(rows[0].net), o.id("VDD")), rows[0].from);
    try testing.expectEqual(o.id("VREG"), rows[1].net);
    try testing.expectEqual(@as(f64, 1100), rows[1].min_mv);
    try testing.expectEqual(@as(f64, 1200), rows[1].max_mv);
    try testing.expectEqual(null, rows[1].from);
    const wrong = [_][2][]const u8{
        .{ "derived_supply \"V\" min 1V\n", "states its range: min and max" },
        .{ "derived_supply \"V\" min 2V max 1V\n", "min is above max" },
        .{ "derived_supply \"V\" min 1V max 2V from \"V\"\n", "not made from itself" },
        .{ "derived_supply \"V\" min 1V min 1V max 2V\n", "`min` is given twice" },
        .{ "derived_supply \"V\" min 1V max 2V\nderived_supply \"V\" min 1V max 2V\n", "is already stated" },
        .{ "derived_supply \"V\" low 1V\n", "unknown derived_supply key" },
        .{ "derived_supply \"V\" min 1nm max 2V\n", "a voltage" },
    };
    for (wrong) |w| try oneError(w[0], w[1]);
}

test "the threshold, body effect and derived supply print and read back" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed deck states the same values, and its text reads back to them.
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "grid 1nm\nlayer g = gds(1, 0)\nlayer s = gds(3, 0)\n" ++
        "device mos g model \"n\" terminals [g, s, s] on_gate_min 0.5V vth 0.45V gamma 0.4 phi 0.7V\n" ++
        "derived_supply \"VPUMP\" min 4.5V max 5V from \"VDD\"\nderived_supply \"VREG\" min 1.1V max 1.2V\n";
    var diag: ingest.deck.Diag = .{};
    const src = try ingest.deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try ingest.deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "derived_supply \"VPUMP\" min ") != null);
    const again = try ingest.deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(src.devices.items[0].value, again.devices.items[0].value);
    try testing.expectEqual(2, again.derived_supplies.items.len);
    for (src.derived_supplies.items, again.derived_supplies.items) |x, y| {
        try testing.expectEqualStrings(x.net, y.net);
        try testing.expectEqual(x.min_mv, y.min_mv);
        try testing.expectEqual(x.max_mv, y.max_mv);
        try testing.expectEqualStrings(x.from orelse "", y.from orelse "");
    }
}
