//! The ESD design window (`esd_window`, catalog ERC-C8, report E12) on the
//! three-strip pad of `ported_common.esd_process`: each protected device's
//! own terminal voltages under the stress current with every clamp held at
//! its model's voltage, a snapback clamp's trigger against the devices it
//! protects, its holding voltage against the supply, a row without values
//! refused, and a row stating half of them rejected.
//!
//! Contents (the fixture shared with ngspice.zig):
//! - `pub const window_process`
//! - `pub fn window(arena: Allocator, name: []const u8, rows: []const u8, expect: []const fixture.Expect) !Fixture`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const ingest = @import("ingest");
const check = @import("check");
const geom = @import("geom");
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Layout = fixture.Layout;
const board = @import("../board/root.zig");
const millivolts = board.expect.millivolts;
const common = @import("../ported_common.zig");
const at = common.at;
const gpa = testing.allocator;

/// `esd_process` with two protected devices: `prot` (marker `mkp`) from
/// VSS to the pad, drawn as a down diode is, and `prot_up` (`mkq`) from
/// the pad to VDD, drawn as an up diode is.
pub const window_process = common.esd_process ++
    \\layer mkp = gds(15, 0)
    \\layer mkq = gds(16, 0)
    \\device diode mkp model "prot" terminals [met1, pad]
    \\device diode mkq model "prot_up" terminals [pad, met2]
    \\
;

/// Every strip 1 µm wide.
const unit: [3]i64 = @splat(1000);

/// The stress current, mA, and every clamp's resistance, Ω.
const current_ma: f64 = 1330;
const clamp_ohms: f64 = 2;

/// `rows` after `window_process` on the pad of `layout`, with the 1.8 V
/// VDD/VSS intent of `esdIntent`.
pub fn window(arena: Allocator, name: []const u8, rows: []const u8, expect: []const fixture.Expect) !Fixture {
    return .{
        .name = name,
        .deck = try std.fmt.allocPrint(arena, "{s}{s}", .{ window_process, rows }),
        .layout = try layout(arena),
        .intent = try common.esdIntent(arena),
        .expect = expect,
    };
}

// ---- private ----

/// A down clamp at 2 µm, a rail clamp at 14 µm, `prot` and `prot_up` at
/// 6 µm.
fn layout(arena: Allocator) !Layout {
    var l = try common.esdLayout(arena, unit, &.{ .{ .down, 2000 }, .{ .rail, 14_000 } });
    // VSS's strip (below) to the pad's, as `esdLayout` draws a down diode.
    try board.rect(&l, arena, "mkp", .{ 6000 - 100, common.strip_y[1] + unit[1] - 100, 6000 + 100, common.strip_y[0] + 100 });
    // The pad's strip to VDD's (above), as an up diode.
    try board.rect(&l, arena, "mkq", .{ 6000 - 100, common.strip_y[0] + unit[0] - 100, 6000 + 100, common.strip_y[2] + 100 });
    return l;
}

test "a protected device sees the white paper sum at its own terminals, and a snapback clamp is held to the window" {
    // Oracle: hand-worked from the strips' squares (pad 0.0625, VSS 0.125,
    // VDD 0.0625 Ω/sq, 1 µm wide) and White Paper 2 §2.9.3's sum. 1.33 A
    // enters the pad at its centre (10 µm) and leaves by the down clamp at
    // 2 µm (2 Ω, holding 700 mV). `prot` at 6 µm sees the pad 4 µm from
    // the clamp (0.25 Ω), the clamp, and VSS 4 µm on (0.5 Ω): 1.33 A x
    // 2.75 Ω + 700 mV = 4357.5 mV, whichever supply takes the current
    // (into VSS at its centre, or on through the rail clamp into VDD).
    // `prot_up` at 6 µm sees the most when the current goes on to VDD: the
    // pad 0.25 Ω from its centre, then 0.5 Ω of pad, the down clamp, 12 µm
    // of VSS (1.5 Ω), the rail clamp (2 Ω, its own holding voltage) and
    // 4 µm of VDD to its centre (0.25 Ω), with VDD at 6 µm past that
    // centre at 0 V: 1.33 A x 6 Ω + 700 mV + the rail's holding. With the
    // current into VSS the rail clamp carries none and holds nothing.
    // - Row `win`: failures 4 V and 10 V: `prot` is flagged, and
    //   `prot_up` at 1.33 x 6 + 0.7 + 1.5 = 10.18 V; the rail clamp snaps
    //   back (trigger 6 V, holding 1.5 V) and holds below the 1.8 V
    //   across VSS and VDD in operation, so it is flagged too.
    // - Row `trig`: failures 4.5 V and 12 V, so both pass (`prot_up` at
    //   10.68 V with the rail holding 2 V); the down clamp triggers at
    //   5 V, past `prot`'s 4.5 V across the same two nets (`prot_up` is
    //   not across VSS), flagged at the clamp. The down clamp now snaps
    //   back too, holding 700 mV, and in operation the pad swings to
    //   1.8 V (`prot_up` passes VDD to it in the propagation): flagged at
    //   the clamp as well. The rail clamp holds 2 V, above 1.8 V.
    // - Row `bare` states no values: refused.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const across = current_ma * (0.25 + clamp_ohms + 0.5) + 700;
    try testing.expectEqual(@as(f64, 4357.5), across);
    const up = current_ma * 6 + 700 + 1500;
    try testing.expectEqual(@as(f64, 10180), up);
    const rows =
        \\rule win esd_window(pad; clamps: ["down", "rail"], current: 1330mA, clamp_resistance: 2ohm, holding: [700mV, 1500mV], trigger: [700mV, 6000mV], protected: ["prot", "prot_up"], failure: [4000mV, 10000mV])
        \\rule trig esd_window(pad; clamps: ["down", "rail"], current: 1330mA, clamp_resistance: 2ohm, holding: [700mV, 2000mV], trigger: [5000mV, 6000mV], protected: ["prot", "prot_up"], failure: [4500mV, 12000mV])
        \\rule bare esd_window(pad; clamps: ["down", "rail"], current: 1330mA, clamp_resistance: 2ohm)
        \\
    ;
    const f = try window(arena, "erc/esd_window/pad", rows, &.{
        .{ .id = "win", .examined = 2, .findings = &.{ at(millivolts(across), 5900, -2100), at(millivolts(up), 5900, 900), at(millivolts(1800), 13_900, -2100) } },
        .{ .id = "trig", .examined = 2, .findings = &.{ at(millivolts(5000), 1900, -2100), at(millivolts(1800), 1900, -2100) } },
        .{ .id = "bare", .outcome = .refused },
    });
    try fixture.checkAll(&.{f});
    // Without intent there are no supplies to discharge into: skipped.
    var bare = f;
    bare.name = "erc/esd_window/no_intent";
    bare.intent = null;
    bare.expect = &.{ .{ .id = "win", .outcome = .skipped }, .{ .id = "trig", .outcome = .skipped }, .{ .id = "bare", .outcome = .skipped } };
    try fixture.checkAll(&.{bare});
}

test "an ESD window stating half its values is a deck error naming what is missing" {
    // Oracle: the kind's contract (validate/window.zig, build_window.zig):
    // holding and trigger come per clamp, failure per protected model, and
    // the two sets together.
    const bad = [_][2][]const u8{
        .{ "rule w esd_window(pad; clamps: [\"down\"], current: 1A, clamp_resistance: 1ohm, holding: [1V])\n", "a holding and a trigger voltage per clamp" },
        .{ "rule w esd_window(pad; clamps: [\"down\", \"up\"], current: 1A, clamp_resistance: 1ohm, holding: [1V], trigger: [2V], protected: [\"prot\"], failure: [3V])\n", "one holding voltage per clamp model" },
        .{ "rule w esd_window(pad; clamps: [\"down\"], current: 1A, clamp_resistance: 1ohm, holding: [1V], trigger: [2V])\n", "together" },
        .{ "rule w esd_window(pad; clamps: [\"down\"], current: 1A, clamp_resistance: 1ohm, holding: [1V], trigger: [2V], protected: [\"prot\"], failure: [3V, 4V])\n", "one failure voltage per protected model" },
        .{ "rule w esd_window(pad; clamps: [\"down\"], current: 1A, clamp_resistance: 1ohm, holding: [3V], trigger: [2V], protected: [\"prot\"], failure: [3V])\n", "trigger voltage is at least its holding" },
    };
    for (bad) |case| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var strings: geom.StrTable = .empty;
        defer strings.deinit(gpa);
        const text = try std.mem.concat(arena.allocator(), u8, &.{ window_process, case[0] });
        var idiag: ingest.deck.Diag = .{};
        const d = try ingest.deck.parseDeck(arena.allocator(), gpa, text, @import("../common.zig").manufacturingGrid(), &strings, &idiag);
        var diag: check.drc.params.Diagnostic = .{};
        try testing.expectError(error.BadTable, check.erc.fromDeck(gpa, &d, &strings, &diag));
        try testing.expect(std.mem.indexOf(u8, diag.why, case[1]) != null);
    }
}
