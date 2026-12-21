//! Same-layer shapes that touch along a run carry current side by side
//! (report E40 round 2, the met1 bar): a met1 bar drawn on a met1 rail
//! widens the rail's cross-section, so the point-to-point resistance
//! between two loads falls, as it does when the same metal is drawn as one
//! polygon. Before the fix a touch was one link at the contact's centre,
//! and the bar hung off the rail as a dead end that changed nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const Symmetry = harness.Symmetry;

/// path_debug.zig's process without the via: met1 at 0.125 Ω/sq, resistor
/// loads on `mk` with poly far ends, a p2p limit every rail breaks.
const deck =
    \\grid 1nm
    \\layer met1 = gds(1, 0)
    \\layer poly = gds(4, 0)
    \\layer mk   = gds(5, 0)
    \\connect conductors [met1, poly]
    \\connect touch_within_layer
    \\device resistor mk model "load" terminals [met1, poly]
    \\pex met1 thickness 100nm height 100nm sheet 0.125ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\pex poly thickness 100nm height 50nm sheet 8ohm dielectric 3.9 area_cap 1aF/um2 fringe_cap 1aF/um
    \\rule p2p p2p_resistance(; max: 0.01ohm)
    \\
;

/// How the met1 is drawn: the rail alone; the rail and a bar on it, two
/// rectangles touching along 8 µm; the same metal as one polygon.
const Drawn = enum { rail, rail_and_bar, one_polygon };

// ---- private ----

/// A 20 µm × 1 µm met1 rail, loads at 4 and 16 µm; a bar 1 µm tall over
/// 6..14 µm on its top edge, as `drawn` says; then `s` applied.
fn layout(a: Allocator, drawn: Drawn, s: Symmetry) !Layout {
    var l: Layout = .{};
    switch (drawn) {
        .rail => try l.rect(a, "met1", 0, 0, 20_000, 1000),
        .rail_and_bar => {
            try l.rect(a, "met1", 0, 0, 20_000, 1000);
            try l.rect(a, "met1", 6000, 1000, 14_000, 2000);
        },
        .one_polygon => try l.polygon(a, "met1", &.{ .{ 0, 0 }, .{ 20_000, 0 }, .{ 20_000, 1000 }, .{ 14_000, 1000 }, .{ 14_000, 2000 }, .{ 6000, 2000 }, .{ 6000, 1000 }, .{ 0, 1000 } }),
    }
    for ([_]i64{ 4000, 16_000 }) |x| {
        try l.rect(a, "mk", x - 100, -100, x + 100, 100);
        try l.rect(a, "poly", x - 100, -400, x + 100, -50);
    }
    return l.transformed(a, s, 0, 0);
}

/// The one p2p finding's resistance, in ohms.
fn ohms(a: Allocator, drawn: Drawn, s: Symmetry) !f64 {
    var f: Fixture = .init("erc/touch", &.{"ERC-C6"}, deck, .{ .erc = true });
    f.layout = try layout(a, drawn, s);
    const r = try harness.run(a, &f);
    try testing.expectEqual(@as(u32, 1), r.outputs.violations.len());
    return r.outputs.violations.get(0).measured.float();
}

test "a same-layer bar touching a rail along a run lowers the p2p resistance as one polygon does" {
    // Oracle: closed form of the slab model (chain.zig: squares are
    // ∫ ds / w(s)): between the loads at 4 and 16 µm the rail is 1 µm wide
    // over 4..6 and 14..16 and 2 µm wide over 6..14 under the bar, so 2 +
    // 4 + 2 = 8 squares, 1.0 Ω at 0.125 Ω/sq; the bare rail is 12 squares,
    // 1.5 Ω. Metamorphic: the bar drawn as a second rectangle and the
    // metal drawn as one polygon are the same conductor, and every quarter
    // turn and mirror of the layout gives the same value. Tolerance: the
    // two contact links' floor, 1 dbu at the bar's width each (2.5e-4 Ω
    // in series with the bar), far below the 0.5 Ω the bar is worth.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (Symmetry.all) |s| {
        try testing.expectApproxEqRel(1.5, try ohms(a, .rail, s), 1e-9);
        try testing.expectApproxEqRel(1.0, try ohms(a, .one_polygon, s), 1e-9);
        const two = try ohms(a, .rail_and_bar, s);
        testing.expectApproxEqAbs(1.0, two, 2.5e-4) catch |e| {
            std.debug.print("{s}: rail and bar {d} ohm, wanted 1.0\n", .{ try s.name(a), two });
            return e;
        };
    }
}
