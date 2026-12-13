//! `adjacent_space(...; except_same_pg_net: L)` (DRC-062, LEF
//! `ADJACENTCUTS ... EXCEPTSAMEPGNET`) through the whole run: the power and
//! ground metal named as `met1.supply_nets()`, the nets from the deck's
//! `connect` statements and labels, under every placement.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const c = @import("drc_common.zig");
const gpa = testing.allocator;

const body =
    \\connect conductors [met1, met2]
    \\connect via via [met1, met2]
    \\connect label lbl names met1
    \\lvs supply "VDD"
    \\layer pgm = met1.supply_nets()
    \\rule adj adjacent_space(via; cuts: 1, within: 250nm, except_same_pg_net: pgm) >= 200nm
    \\rule plain adjacent_space(via; cuts: 1, within: 250nm) >= 200nm
    \\
;

// ---- tests ----

test "the cuts of a supply net are no pair; a signal net's are held" {
    // Oracle: hand-worked, LEF EXCEPTSAMEPGNET as DRC-062 reads it. Two
    // met1 straps 1 µm apart, VDD (named supply) and SIG, each under a row
    // of three 100 nm cuts 150 nm apart: with `cuts: 1` each row's two
    // 150 nm gaps break 200 nm (the row's ends are 400 apart, past
    // `within`; the rows 900 apart). The VDD row's pairs are one supply
    // net, so `adj` finds only the SIG row's two; `plain` finds all four.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: Layout = .{};
    try c.rects(a, &l, "met1", &.{ .{ -20, -20, 620, 120 }, .{ -20, 980, 620, 1120 } });
    try c.rects(a, &l, "via", &.{ .{ 0, 0, 100, 100 }, .{ 250, 0, 350, 100 }, .{ 500, 0, 600, 100 }, .{ 0, 1000, 100, 1100 }, .{ 250, 1000, 350, 1100 }, .{ 500, 1000, 600, 1100 } });
    try l.label(a, "lbl", 200, 50, "VDD");
    try l.label(a, "lbl", 200, 1050, "SIG");
    const deck = try c.newDeck(a, &.{ "met1", "via", "met2", "lbl" }, body);
    const f = try c.fixture(a, "cut_pg/supply", &.{"DRC-062"}, deck, l, &.{
        .{ "adj", try c.lengths(a, &.{ 150, 150 }) },
        .{ "plain", try c.lengths(a, &.{ 150, 150, 150, 150 }) },
    });
    var all: std.ArrayList(Fixture) = .empty;
    try c.everyPlacementInto(a, &.{f}, &all);
    try harness.checkAll(all.items);
}
