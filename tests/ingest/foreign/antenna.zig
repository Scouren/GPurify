//! The foreign-deck front end on SVRF `NET AREA RATIO`: a sum of
//! collector areas over a gate area, at nets that are one GPurify etch
//! stage, translated to an `antenna` row (`stage:` when the stage is not
//! its one collector), the FreePDK45 forms among them, and every other
//! form refused with the reason by name.
const std = @import("std");
const svrf = @import("svrf.zig");

test "NET AREA RATIO over collectors at one etch stage translates to an antenna row" {
    // Oracle: spec example, written by hand from the Antenna ratios
    // section of docs/src/reference/deck/svrf.md and ERC-A1 and `stage:`
    // of docs/src/reference/erc/antenna.md. Under `DRC INCREMENTAL CONNECT
    // YES` the ratio on poly reads the CONNECTs above it, gate and poly:
    // GPurify's poly etch stage, as the stack the CONNECTs make is
    // [gate, poly, metal1], so the row needs no `stage:`. Without it a
    // ratio reads every CONNECT: the top conductor's stage (metal1 in
    // [gate, poly, diode, metal1]), which the poly row names with
    // `stage: metal1`; `!AREA(diode)` is the row's `diode`. Second oracle,
    // a round trip; tests/check/erc/svrf_antenna.zig runs the first deck.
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
        \\rule Ant.poly antenna(gate, poly; max_ratio: 100, sidewall: none, diode: none, diode_area: none, diode_min: none, stage: metal1)
        \\rule Ant.m1 antenna(gate, metal1; max_ratio: 400.5, sidewall: none, diode: diode, diode_area: none, diode_min: none)
        \\
    , u.text.?);
    try std.testing.expectEqualStrings("", try svrf.noteLines(a, u.notes));
    _ = try svrf.roundTrip(a, u.text.?, 1000);
}

test "the FreePDK45 NET AREA RATIO statements translate to antenna rows at their incremental stage" {
    // Oracle: spec example. The deck is the FreePDK45 Calibre deck's
    // (mflowgen freepdk-45nm calibre-drc-block.rule lines 36-46 and
    // 996-1023, tabs written as spaces). Worked by hand: the stack is
    // [poly, gate, metal1, diode, metal2]; the poly and metal1 ratios read
    // the first three CONNECTs, whose conductors are the stack up to
    // diode, so both are measured at `stage: diode`; the metal2 ratio
    // reads the fourth too, `stage: metal2`. Each bracket's summed
    // `AREA` terms are the row's collectors in order, `!AREA(diode)` its
    // `diode`. Second oracle, a round trip.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\layer active 1
        \\layer poly 9
        \\layer contact 10
        \\layer metal1 11
        \\layer via1 12
        \\layer metal2 13
        \\DRC Incremental Connect Yes
        \\gate = poly AND active
        \\diode = contact AND active
        \\CONNECT poly gate
        \\CONNECT metal1 poly BY contact
        \\CONNECT metal1 diode
        \\Antenna.poly{
        \\@Maximum allowed field poly area to antenna area is 100:1. Connect diode to relax constraint.
        \\NET AREA RATIO poly gate diode > 100
        \\    [(AREA(poly) * !AREA(diode))  / AREA(gate)]
        \\}
        \\Antenna.metal1 {
        \\@Maximum allowed (poly + metal 1) antenna area to gate area is 300:1. Connect diode to relax constraint.
        \\NET AREA RATIO metal1 poly gate diode > 300
        \\    [((AREA(metal1)+ AREA(poly)) * !AREA(diode))  / AREA(gate)]
        \\}
        \\CONNECT metal2 metal1 BY via1
        \\Antenna.metal2 {
        \\@[Area(poly)+Area(Metal 1)]:Area(Gate) should be < 300:1 to prevent plasma induced damage.
        \\NET AREA RATIO metal2 metal1 poly gate diode > 300
        \\    [((AREA(metal1)+ AREA(poly)) * !AREA(diode))  / AREA(gate)]
        \\
        \\}
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer active = gds(1, 0)
        \\layer poly = gds(9, 0)
        \\layer contact = gds(10, 0)
        \\layer metal1 = gds(11, 0)
        \\layer via1 = gds(12, 0)
        \\layer metal2 = gds(13, 0)
        \\layer gate = poly and active
        \\layer diode = contact and active
        \\connect conductors [poly, gate]
        \\connect conductors [metal1]
        \\connect conductors [diode]
        \\connect conductors [metal2]
        \\connect touch_within_layer
        \\layer poly_gate_overlap = poly and gate
        \\connect via poly_gate_overlap [poly, gate]
        \\connect via contact [metal1, poly]
        \\layer metal1_diode_overlap = metal1 and diode
        \\connect via metal1_diode_overlap [metal1, diode]
        \\connect via via1 [metal2, metal1]
        \\# Maximum allowed field poly area to antenna area is 100:1. Connect diode to relax constraint.
        \\rule Antenna.poly antenna(gate, poly; max_ratio: 100, sidewall: none, diode: diode, diode_area: none, diode_min: none, stage: diode)
        \\# Maximum allowed (poly + metal 1) antenna area to gate area is 300:1. Connect diode to relax constraint.
        \\rule Antenna.metal1 antenna(gate, metal1, poly; max_ratio: 300, sidewall: none, diode: diode, diode_area: none, diode_min: none, stage: diode)
        \\# [Area(poly)+Area(Metal 1)]:Area(Gate) should be < 300:1 to prevent plasma induced damage.
        \\rule Antenna.metal2 antenna(gate, metal1, poly; max_ratio: 300, sidewall: none, diode: diode, diode_area: none, diode_min: none, stage: metal2)
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\8 N3851 DRC INCREMENTAL CONNECT
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}

test "every other NET AREA RATIO form is refused by name with its line" {
    // Oracle: spec example. Each statement is one form docs/src/reference/
    // deck/svrf.md (Antenna ratios) lists as refused: an accumulated
    // ratio as a layer, another constraint, no bracket, a bracket that is
    // no sum over a gate, a layer summed twice (GPurify's row collects it
    // once), a bracket layer the statement does not list, an option, a
    // collector or a gate on none of the nets it reads, and a later CONNECT
    // joining two of them. Second oracle, a round trip.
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
        \\ac0 =NET AREA RATIO poly gate >=0 ACCUMULATE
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
        \\NET AREA RATIO metal1 gate > 300 [(AREA(metal1) + AREA(metal1)) / AREA(gate)]
        \\}
        \\Ant.g {
        \\NET AREA RATIO metal1 gate > 300 [AREA(poly) / AREA(gate)]
        \\}
        \\Ant.h {
        \\NET AREA RATIO metal1 poly gate diode > 300 [(AREA(metal1) * !AREA(diode) + AREA(poly)) / AREA(gate)]
        \\}
        \\Ant.i {
        \\NET AREA RATIO metal1 gate > 300 RDB only [AREA(metal1) / AREA(gate)]
        \\}
        \\CONNECT metal2 metal1 BY via1
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\9 N3851 DRC INCREMENTAL CONNECT
        \\14 E3803 NET AREA RATIO (as a layer)
        \\16 E3804 NET AREA RATIO (a constraint other than > r)
        \\19 E3804 NET AREA RATIO (no bracketed ratio)
        \\22 E3804 NET AREA RATIO (a ratio other than a sum of AREA(c), times !AREA(d), over AREA(g))
        \\25 E3804 NET AREA RATIO metal2 (collector metal2 is on none of its nets)
        \\28 E3804 NET AREA RATIO (AREA(metal1) summed twice)
        \\31 E3802 NET AREA RATIO (AREA(poly) of a layer it does not list)
        \\34 E3804 NET AREA RATIO (a ratio other than a sum of AREA(c), times !AREA(d), over AREA(g))
        \\37 E3804 NET AREA RATIO ... RDB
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

    const gateless =
        \\PRECISION 1000
        \\LAYER gate 1
        \\LAYER poly 2
        \\LAYER sub 3
        \\CONNECT gate poly
        \\Ant.k {
        \\NET AREA RATIO poly sub > 100 [AREA(poly) / AREA(sub)]
        \\}
        \\
    ;
    const v = try svrf.one(a, .svrf, gateless, .{});
    try std.testing.expectEqualStrings(
        \\7 E3804 NET AREA RATIO poly (gate layer sub is on none of its nets)
        \\
    , try svrf.noteLines(a, v.notes));
}
