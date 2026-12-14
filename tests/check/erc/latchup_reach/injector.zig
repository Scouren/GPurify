//! Off-chip over- and undershoot as a modelled injector (report E19,
//! catalog ERC-D5): a pad's diffusion, driven from off-chip `overshoot`
//! above its highest rail or `undershoot` below its lowest, injects when
//! that voltage passes the well or tie it lies in, and its victims are
//! then held to the tap distance. Each placed three ways.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("../fixture.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const pc = @import("../ported_circuit.zig");
const gpa = testing.allocator;

/// A P+ (or N+) diffusion `pdiff` joined through `padv` to a `pad` square,
/// in an `nw` well; a `victim` region and its `tap`; a diode marker `mkd`
/// from the diffusion to the well.
const process =
    \\grid 1nm
    \\layer pdiff = gds(1, 0)
    \\layer nw = gds(2, 0)
    \\layer victim = gds(3, 0)
    \\layer tap = gds(4, 0)
    \\layer pad = gds(5, 0)
    \\layer padv = gds(6, 0)
    \\layer mkd = gds(7, 0)
    \\layer pdtxt = gds(1, 1)
    \\layer nwtxt = gds(2, 1)
    \\connect conductors [pdiff, nw, pad]
    \\connect via padv [pad, pdiff]
    \\connect label pdtxt names pdiff
    \\connect label nwtxt names nw
    \\device diode mkd model "esd" terminals [pdiff, nw]
    \\
;

// ---- private ----

fn deck(arena: Allocator, forward: []const u8, shoot: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}rule lv latchup_victim(pdiff, victim, tap; within: 2um, max_distance: 500nm, pad: pad, bias: nw, forward: {s}{s})\n", .{ process, forward, shoot });
}

/// The well (labelled `well`) round a 500 nm diffusion (labelled `pad`
/// when stated, with a diode marker over it when `diode`) joined to a pad
/// square left of the well; the victim 1.2 µm right of the diffusion, its
/// tap on its far edge: its worst point 1 µm from the tap.
fn board(arena: Allocator, well: []const u8, pad: ?[]const u8, diode: bool) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "nw", 0, 0, 2000, 2000);
    try l.label(arena, "nwtxt", 100, 100, well);
    try l.rect(arena, "pdiff", 500, 500, 1000, 1000);
    if (pad) |name| try l.label(arena, "pdtxt", 600, 600, name);
    try l.rect(arena, "padv", 700, 700, 800, 800);
    try l.rect(arena, "pad", 650, 650, 850, 850);
    if (diode) try l.rect(arena, "mkd", 500, 500, 1000, 1000);
    try l.rect(arena, "victim", 2200, 0, 3200, 1000);
    try l.rect(arena, "tap", 3200, 0, 3300, 1000);
    return l;
}

// ---- tests ----

test "a pad's overshoot past its own well injects; within its rails it does not" {
    // Oracle: hand-worked voltages. The pad diffusion sits in a well on
    // VDD (1.8 V). On a pad labelled VDD its rails are 1.8 V: it rises
    // above its well only with an overshoot (1.8 + 0.5 > 1.8), not with
    // 0 V or none. Unlabelled but for a diode marker from it to the well,
    // the diode carries VDD's 1.8 V to it: the same. With no diode and no
    // label no supply reaches it: no rails bound it, so with an overshoot
    // it injects, and without one it cannot be judged (the row's old
    // reading). An undershoot on an N+ pad on VSS in a p-well on VSS:
    // 0 - 0.3 < 0. The victim, 1.2 µm right of the pad's diffusion with
    // its tap on its far edge, measures 1 µm against 500 nm when flagged.
    // An overshoot with no pad, or with no bias, is a malformed row.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const supplies = try pc.intentText(arena, &.{.{ .name = "a", .mv = 1800 }}, &.{ .{ "VDD", "a", "power" }, .{ "VSS", "a", "ground" } });
    const Case = struct { name: []const u8, forward: []const u8, well: []const u8, pad: ?[]const u8, diode: bool, shoot: []const u8, flagged: bool };
    const cases = [_]Case{
        .{ .name = "over", .forward = "above", .well = "VDD", .pad = "VDD", .diode = false, .shoot = ", overshoot: 500mV", .flagged = true },
        .{ .name = "over_zero", .forward = "above", .well = "VDD", .pad = "VDD", .diode = false, .shoot = ", overshoot: 0V", .flagged = false },
        .{ .name = "no_shoot", .forward = "above", .well = "VDD", .pad = "VDD", .diode = false, .shoot = "", .flagged = false },
        .{ .name = "under_only", .forward = "above", .well = "VDD", .pad = "VDD", .diode = false, .shoot = ", undershoot: 500mV", .flagged = false },
        .{ .name = "diode_rails", .forward = "above", .well = "VDD", .pad = null, .diode = true, .shoot = ", overshoot: 500mV", .flagged = true },
        .{ .name = "diode_no_shoot", .forward = "above", .well = "VDD", .pad = null, .diode = true, .shoot = "", .flagged = false },
        .{ .name = "unbounded", .forward = "above", .well = "VDD", .pad = null, .diode = false, .shoot = ", overshoot: 500mV", .flagged = true },
        .{ .name = "unbounded_no_shoot", .forward = "above", .well = "VDD", .pad = null, .diode = false, .shoot = "", .flagged = false },
        .{ .name = "under", .forward = "below", .well = "VSS", .pad = "VSS", .diode = false, .shoot = ", undershoot: 300mV", .flagged = true },
        .{ .name = "under_none", .forward = "below", .well = "VSS", .pad = "VSS", .diode = false, .shoot = ", overshoot: 300mV", .flagged = false },
    };
    var fixtures: std.ArrayList(Fixture) = .empty;
    for (cases) |cs| try pc.everyPlacement(arena, &fixtures, .{
        .name = try std.fmt.allocPrint(arena, "erc/latchup_victim/shoot/{s}", .{cs.name}),
        .deck = try deck(arena, cs.forward, cs.shoot),
        .layout = try board(arena, cs.well, cs.pad, cs.diode),
        .intent = supplies,
        .expect = try arena.dupe(Expect, &.{.{ .id = "lv", .findings = if (cs.flagged) &.{pc.length(1000)} else &.{}, .examined = if (cs.flagged) 1 else 0 }}),
    });
    try fixture.checkAll(fixtures.items);
    for ([_][]const u8{ "pad: none, bias: nw, forward: above, overshoot: 1V", "pad: pad, bias: none, forward: none, undershoot: 1V" }) |row| {
        var b: fixture.Built = .{};
        defer b.deinit();
        const text = try std.fmt.allocPrint(arena, "{s}rule lv latchup_victim(pdiff, victim, tap; within: 2um, max_distance: 500nm, {s})\n", .{ process, row });
        try testing.expectError(error.MissingParam, fixture.build(arena, &.{ .name = "malformed", .deck = text }, &b));
    }
}
