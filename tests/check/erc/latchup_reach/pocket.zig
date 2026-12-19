//! Pocket-to-pocket spacing (`pocket_spacing`, catalog ERC-D6, GF180MCU
//! §14.3.4): isolated pockets at different voltages held the deck's space
//! apart unless a double guard ring stands between them. Worked by hand,
//! each placed three ways.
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
const Want = fixture.Want;
const pc = @import("../ported_circuit.zig");
const gpa = testing.allocator;

/// Which guard rings `board` draws round pocket P.
const Rings = enum { none, double, inner_only, swapped };

const process =
    \\grid 1nm
    \\layer nw = gds(1, 0)
    \\layer nwtxt = gds(1, 1)
    \\layer pring = gds(2, 0)
    \\layer nring = gds(3, 0)
    \\connect conductors [nw]
    \\connect label nwtxt names nw
    \\
;

// ---- private ----

/// Pocket P (on VDD1) at 0..5 µm square and pocket Q (labelled `q` when
/// stated) from `qx` 5 µm wide; the rings asked for round P.
fn board(arena: Allocator, q: ?[]const u8, qx: i64, rings: Rings) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "nw", 0, 0, 5000, 5000);
    try l.label(arena, "nwtxt", 100, 100, "VDD1");
    try l.rect(arena, "nw", qx, 0, qx + 5000, 5000);
    if (q) |name| try l.label(arena, "nwtxt", qx + 100, 100, name);
    const small: [4]i64 = .{ -500, -500, 5500, 5500 };
    const large: [4]i64 = .{ -1500, -1500, 7000, 6500 };
    switch (rings) {
        .none => {},
        .double => {
            try ring(&l, arena, "pring", small);
            try ring(&l, arena, "nring", large);
        },
        .inner_only => try ring(&l, arena, "pring", small),
        .swapped => {
            try ring(&l, arena, "nring", small);
            try ring(&l, arena, "pring", large);
        },
    }
    return l;
}

/// A ring 500 nm wide round the hole `h` (`xlo, ylo, xhi, yhi`), drawn as
/// four overlapping bars.
fn ring(l: *Layout, arena: Allocator, layer: []const u8, h: [4]i64) !void {
    const w = 500;
    try l.rect(arena, layer, h[0] - w, h[1] - w, h[2] + w, h[1]);
    try l.rect(arena, layer, h[0] - w, h[3], h[2] + w, h[3] + w);
    try l.rect(arena, layer, h[0] - w, h[1] - w, h[0], h[3] + w);
    try l.rect(arena, layer, h[2], h[1] - w, h[2] + w, h[3] + w);
}

// ---- tests ----

test "pockets at different voltages closer than the space are flagged unless double-ringed" {
    // Oracle: hand-worked geometry and voltages. Pocket P is 0..5 µm
    // square; pocket Q 9..14 µm by 0..5 µm: 4 µm apart, the gap's middle at
    // (7, 2.5) µm. On VDD1 (1.8 V) and VSS1 (0 V) they differ by 1.8 V,
    // past a min_delta of 0 but not of 2 V; VDD1 against VDD2 (both 1.8 V)
    // differ by nothing. Q moved to 16 µm is 11 µm away, past 10 µm. An
    // unlabelled Q has no voltage: it counts as differing. A ring (inner
    // layer) with hole -0.5..5.5 µm round P, inside a ring (outer layer)
    // with hole -1.5..7 µm that Q lies outside, is the double ring that
    // excuses the pair; the inner ring alone does not, nor the two rings
    // drawn on each other's layers (the inner layer's figure is then not in
    // an outer layer's hole). Without intent the row is skipped.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const supplies = try pc.domainIntent(arena);
    const Case = struct { name: []const u8, q: ?[]const u8 = "VSS1", qx: i64 = 9000, rings: Rings = .none, delta: []const u8 = "", intent: bool = true, flagged: bool, outcome: Want = .ran };
    const cases = [_]Case{
        .{ .name = "differ", .flagged = true },
        .{ .name = "same_voltage", .q = "VDD2", .flagged = false },
        .{ .name = "within_delta", .delta = ", min_delta: 2V", .flagged = false },
        .{ .name = "far", .qx = 16_000, .flagged = false },
        .{ .name = "unlabelled", .q = null, .flagged = true },
        .{ .name = "double_ring", .rings = .double, .flagged = false },
        .{ .name = "inner_only", .rings = .inner_only, .flagged = true },
        .{ .name = "swapped", .rings = .swapped, .flagged = true },
        .{ .name = "no_intent", .intent = false, .flagged = false, .outcome = .skipped },
    };
    var fixtures: std.ArrayList(Fixture) = .empty;
    for (cases) |cs| {
        const rings = if (cs.rings == .none) "" else ", inner: pring, outer: nring";
        const finding: Finding = .{ .measured = .length(4000), .at = .{ 7000, 2500 } };
        try pc.everyPlacement(arena, &fixtures, .{
            .name = try std.fmt.allocPrint(arena, "erc/pocket_spacing/{s}", .{cs.name}),
            .deck = try std.fmt.allocPrint(arena, "{s}rule ps pocket_spacing(nw; space: 10um{s}{s})\n", .{ process, rings, cs.delta }),
            .layout = try board(arena, cs.q, cs.qx, cs.rings),
            .intent = if (cs.intent) supplies else null,
            .expect = try arena.dupe(Expect, &.{.{
                .id = "ps",
                .outcome = cs.outcome,
                .findings = if (cs.flagged) try arena.dupe(Finding, &.{finding}) else &.{},
                .examined = if (cs.outcome == .ran) 2 else 0,
            }}),
        });
    }
    try fixture.checkAll(fixtures.items);
}

test "a ring layer that will not validate rectilinear refuses the row" {
    // Oracle: the kind's contract. A 45-degree edge on the inner ring
    // layer: the double-ring test cannot run, so the row is refused, not
    // run without it.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l = try board(arena, "VSS1", 9000, .none);
    try l.polygon(arena, "pring", &.{ .{ 20_000, 0 }, .{ 21_000, 0 }, .{ 20_000, 1000 } });
    var fixtures: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &fixtures, .{
        .name = "erc/pocket_spacing/diagonal_ring",
        .deck = try std.fmt.allocPrint(arena, "{s}rule ps pocket_spacing(nw; space: 10um, inner: pring, outer: nring)\n", .{process}),
        .layout = l,
        .intent = try pc.domainIntent(arena),
        .expect = &.{.{ .id = "ps", .outcome = .refused }},
    });
    try fixture.checkAll(fixtures.items);
}
