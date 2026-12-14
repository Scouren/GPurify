//! The foreign-deck front end on SVRF `NET AREA RATIO`: the one form whose
//! nets are GPurify's etch stage of its collector, translated to an
//! `antenna` row, and the FreePDK45 forms and every other refused with
//! the reason by name.
const std = @import("std");
const svrf = @import("svrf.zig");

test "NET AREA RATIO over one collector at its own etch stage translates to an antenna row" {
    // Oracle: spec example, written by hand from the Antenna ratios
    // section of docs/src/reference/deck/svrf.md and ERC-A1 of
    // docs/src/reference/erc/antenna.md. Under `DRC INCREMENTAL CONNECT
    // YES` the ratio on poly reads the CONNECTs above it, gate and poly:
    // GPurify's poly etch stage, as the stack the CONNECTs make is
    // [gate, poly, metal1]. Without it a ratio reads every CONNECT, so
    // only the top conductor's stage (metal1 in [gate, poly, diode,
    // metal1]) is the same nets; `!AREA(diode)` is the row's `diode`. Second oracle, a
    // round trip; tests/check/erc/svrf_antenna.zig runs the first deck.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\LAYER gate 1
        \\LAYER poly 2
        \\LAYER metal1 3
        \\LAYER contact 4
        \\LAYER diode 5
        \\DRC INCREMENTAL CONNECT YES
        \\CONNECT gate poly
        \\Ant.poly {
        \\@poly area over gate area at most 100
        \\NET AREA RATIO poly gate > 100
        \\  [AREA(poly) / AREA(gate)]
        \\}
        \\CONNECT metal1 poly BY contact
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer gate = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer metal1 = gds(3, 0)
        \\layer contact = gds(4, 0)
        \\layer diode = gds(5, 0)
        \\connect conductors [gate, poly]
        \\connect conductors [metal1]
        \\connect touch_within_layer
        \\layer gate_poly_overlap = gate and poly
        \\connect via gate_poly_overlap [gate, poly]
        \\connect via contact [metal1, poly]
        \\# poly area over gate area at most 100
        \\rule Ant.poly antenna(gate, poly; max_ratio: 100, sidewall: none, diode: none, diode_area: none, diode_min: none)
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\7 N3851 DRC INCREMENTAL CONNECT
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);

    const all =
        \\PRECISION 1000
        \\LAYER gate 1
        \\LAYER poly 2
        \\LAYER metal1 3
        \\LAYER contact 4
        \\LAYER diode 5
        \\CONNECT gate poly
        \\CONNECT diode poly
        \\Ant.poly {
        \\NET AREA RATIO poly gate > 100 [AREA(poly) / AREA(gate)]
        \\}
        \\Ant.m1 {
        \\NET AREA RATIO metal1 gate diode > 400.5
        \\  [(AREA(metal1) * !AREA(diode)) / AREA(gate)]
        \\}
        \\CONNECT metal1 poly BY contact
        \\
    ;
    const u = try svrf.one(a, .svrf, all, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer gate = gds(1, 0)
        \\layer poly = gds(2, 0)
        \\layer metal1 = gds(3, 0)
        \\layer contact = gds(4, 0)
        \\layer diode = gds(5, 0)
        \\connect conductors [gate, poly]
        \\connect conductors [diode]
        \\connect conductors [metal1]
        \\connect touch_within_layer
        \\layer gate_poly_overlap = gate and poly
        \\connect via gate_poly_overlap [gate, poly]
        \\layer diode_poly_overlap = diode and poly
        \\connect via diode_poly_overlap [diode, poly]
        \\connect via contact [metal1, poly]
        \\rule Ant.m1 antenna(gate, metal1; max_ratio: 400.5, sidewall: none, diode: diode, diode_area: none, diode_min: none)
        \\
    , u.text.?);
    try std.testing.expectEqualStrings(
        \\10 E3804 NET AREA RATIO poly (its nets join gate poly diode metal1; GPurify's poly etch stage joins gate poly)
        \\
    , try svrf.noteLines(a, u.notes));
    _ = try svrf.roundTrip(a, u.text.?, 1000);
}

test "every other NET AREA RATIO form, the FreePDK45 ones among them, is refused by name with its line" {
    // Oracle: spec example. The first statements are the FreePDK45 Calibre
    // deck's (calibre-drc-block.rule lines 36 and 995-1014): its poly
    // ratio reads metal1 and diode through the CONNECTs above it, so its
    // nets are no GPurify etch stage, and its metal ratios sum several
    // layers' areas. The rest are one form each that docs/src/reference/
    // deck/svrf.md lists as refused. Second oracle, a round trip.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\LAYER poly 9
        \\LAYER active 1
        \\LAYER contact 10
        \\LAYER metal1 11
        \\LAYER diode 20
        \\LAYER via1 12
        \\LAYER metal2 13
        \\DRC Incremental Connect Yes
        \\gate = poly AND active
        \\CONNECT poly gate
        \\CONNECT metal1 poly BY contact
        \\CONNECT metal1 diode
        \\Antenna.poly{
        \\NET AREA RATIO poly gate diode > 100
        \\    [(AREA(poly) * !AREA(diode))  / AREA(gate)]
        \\}
        \\ac0 =NET AREA RATIO poly gate >=0 ACCUMULATE
        \\Antenna.metal1 {
        \\NET AREA RATIO metal1 poly gate diode > 300
        \\    [((AREA(metal1)+ AREA(poly)) * !AREA(diode))  / AREA(gate)]
        \\}
        \\Ant.a {
        \\NET AREA RATIO metal1 gate >= 300 [AREA(metal1) / AREA(gate)]
        \\}
        \\Ant.c {
        \\NET AREA RATIO metal1 gate > 300
        \\}
        \\Ant.d {
        \\NET AREA RATIO metal1 gate > 300 [AREA(metal1) / AREA(gate) * 2]
        \\}
        \\Ant.e {
        \\NET AREA RATIO metal2 gate > 300 [AREA(metal2) / AREA(gate)]
        \\}
        \\Ant.f {
        \\NET AREA RATIO metal1 gate > 300 [AREA(metal1) / AREA(gate)]
        \\}
        \\CONNECT metal2 metal1 BY via1
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\9 N3851 DRC INCREMENTAL CONNECT
        \\15 E3804 NET AREA RATIO poly (its nets join poly gate metal1 diode; GPurify's poly etch stage joins poly)
        \\18 E3803 NET AREA RATIO (as a layer)
        \\20 E3804 NET AREA RATIO (several layers' areas summed)
        \\24 E3804 NET AREA RATIO (a constraint other than > r)
        \\27 E3804 NET AREA RATIO (no bracketed ratio)
        \\30 E3804 NET AREA RATIO (a ratio other than [AREA(a) / AREA(g)], times !AREA(d))
        \\33 E3804 NET AREA RATIO metal2 (its nets join poly gate metal1 diode; GPurify's metal2 etch stage joins poly gate metal1 diode metal2)
        \\36 E3804 NET AREA RATIO metal1 (its nets join poly gate metal1 diode; GPurify's metal1 etch stage joins poly gate metal1)
        \\
    , try svrf.noteLines(a, t.notes));
    try std.testing.expect(std.mem.indexOf(u8, t.text.?, "antenna(") == null);
    _ = try svrf.roundTrip(a, t.text.?, 1000);

    const later =
        \\PRECISION 1000
        \\LAYER gate 1
        \\LAYER poly 2
        \\LAYER pc 3
        \\DRC INCREMENTAL CONNECT YES
        \\CONNECT gate poly
        \\Ant.g {
        \\NET AREA RATIO poly gate > 100 [AREA(poly) / AREA(gate)]
        \\}
        \\CONNECT poly gate BY pc
        \\
    ;
    const u = try svrf.one(a, .svrf, later, .{});
    try std.testing.expectEqualStrings(
        \\5 N3851 DRC INCREMENTAL CONNECT
        \\8 E3804 NET AREA RATIO poly (a later CONNECT joins poly and gate, which GPurify's poly etch stage joins too)
        \\
    , try svrf.noteLines(a, u.notes));
}
