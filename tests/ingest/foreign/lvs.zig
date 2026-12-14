//! The foreign-deck front end on LVS decks: `DEVICE` and the LVS option
//! statements in the forms the public FreePDK45, OpenRAM and PROBE3.0
//! decks write, translated, held to a GPurify deck written by hand and
//! read back through GPurify's own printer.
const std = @import("std");
const ingest = @import("ingest");
const foreign = ingest.foreign;
const svrf = @import("svrf.zig");

test "SVRF devices and LVS options in the FreePDK45 forms translate to the GPurify deck written by hand" {
    // Oracle: spec example. The expected deck is written by hand from
    // docs/src/reference/deck/svrf.md's Devices and LVS options tables
    // and docs/src/reference/deck/lvs-controls.md, which names the Calibre
    // statement each control follows; the source lines are the FreePDK45
    // Calibre LVS deck's own (mflowgen freepdk-45nm calibre-lvs.rule,
    // lines 3-12, 25-26 and 132). Second oracle, a round trip: the text
    // parsed, printed and parsed again gives equal tables.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\LVS POWER NAME VDD
        \\LVS GROUND NAME VSS GROUND
        \\LVS REDUCE PARALLEL MOS yes
        \\LVS REDUCE SERIES MOS yes
        \\LVS REDUCE SEMI SERIES MOS yes
        \\LVS FILTER UNUSED MOS no
        \\LVS RECOGNIZE GATES all
        \\LVS IGNORE PORTS no
        \\layer pwell 2
        \\layer active 1
        \\layer nimplant 4
        \\layer poly 9
        \\layer contact 10
        \\layer metal1 11
        \\TEXT LAYER metal1
        \\PORT LAYER TEXT metal1
        \\connect metal1 poly by contact
        \\ndif = active and nimplant
        \\ngate = poly and ndif
        \\nsrcdrn = ndif not ngate
        \\device mn (NMOS_VTL) ngate poly (G) nsrcdrn (S) nsrcdrn (D) pwell  CMACRO FET_PROPERTIES ngate pwell
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer pwell = gds(2, 0)
        \\layer active = gds(1, 0)
        \\layer nimplant = gds(4, 0)
        \\layer poly = gds(9, 0)
        \\layer contact = gds(10, 0)
        \\layer metal1 = gds(11, 0)
        \\layer ndif = active and nimplant
        \\layer ngate = poly and ndif
        \\layer nsrcdrn = ndif not ngate
        \\device mos ngate model "NMOS_VTL" terminals [poly, nsrcdrn, nsrcdrn, pwell]
        \\connect conductors [metal1, poly]
        \\connect touch_within_layer
        \\connect via contact [metal1, poly]
        \\connect label metal1 names metal1
        \\lvs power "VDD"
        \\lvs ground "VSS" "GROUND"
        \\lvs reduce mos parallel
        \\lvs reduce mos series
        \\lvs reduce mos semi_series
        \\lvs recognize_gates
        \\lvs port_text metal1
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\7 N3855 LVS FILTER UNUSED MOS NO
        \\9 N3855 LVS IGNORE PORTS NO
        \\22 E3804 DEVICE ... CMACRO FET_PROPERTIES
        \\
    , try svrf.noteLines(a, t.notes));
    const first = try svrf.roundTrip(a, t.text.?, 1000);
    try std.testing.expectEqual(1, first.devices.items.len);
}

test "every device and LVS option form GPurify has no statement for is refused by name with its line" {
    // Oracle: spec example. Each line is a form docs/src/reference/deck/
    // svrf.md lists as refused, with the code it gives: an element that is
    // no transistor, no model, a missing pin, five pins, an undeclared
    // bulk, an option value GPurify has no control for, a supply pattern;
    // an option at GPurify's default is noted. The deck parser accepting
    // what is left is the second oracle.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\layer poly 9
        \\layer active 1
        \\layer pwell 2
        \\gate = poly AND active
        \\sd = active NOT gate
        \\DEVICE R rpoly poly poly
        \\DEVICE MN gate poly sd sd
        \\DEVICE MN(n) gate poly (G) sd (S)
        \\DEVICE MN(n) gate poly sd sd pwell poly
        \\DEVICE MN(n) gate poly (G) sd (S) sd (D) nsub
        \\LVS FILTER UNUSED MOS yes
        \\LVS RECOGNIZE GATES simple
        \\LVS POWER NAME "VDD?"
        \\LVS REDUCE SEMI SERIES MOS no
        \\LVS ABORT ON SUPPLY ERROR maybe
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\7 E3804 DEVICE R (not a transistor)
        \\8 E3804 DEVICE (no model name)
        \\9 E3802 DEVICE (no D pin)
        \\10 E3804 DEVICE (more than four pins)
        \\11 E3807 DEVICE gate: layer nsub
        \\12 E3804 LVS FILTER UNUSED MOS yes
        \\13 E3804 LVS RECOGNIZE GATES simple
        \\14 E3804 LVS POWER NAME VDD? (a pattern)
        \\15 N3855 LVS REDUCE SEMI SERIES MOS NO
        \\16 E3802 LVS ABORT ON SUPPLY ERROR
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}

test "a PVL device and LVS options in the PROBE3.0 forms translate to the GPurify deck written by hand" {
    // Oracle: spec example, as above, from the PROBE3.0 Pegasus deck's own
    // forms (ABKGroup PROBE3.0 lvs.pvl, lines 15, 23, 25 and 208-213): the
    // named pins in any order, the `(S D)` swap GPurify's transistors make
    // anyway, `-model` naming the model; the property program is refused
    // on its own and the device kept. Second oracle, a round trip.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\input_scale 1000;
        \\layer_def poly 9;
        \\layer_def active 1;
        \\layer_def nwell 3;
        \\and poly active P_GATE;
        \\not active P_GATE P_src_drn;
        \\lvs_ground_name vss! VSS!
        \\lvs_ignore_ports no
        \\lvs_recognize_gates -none
        \\device MP (pmos_rvt) P_GATE poly (G) P_src_drn (S) P_src_drn (D) nwell (B) (S D) -model "pmos_rvt"
        \\[property W, L
        \\    W = perim_co(P_GATE,S)
        \\];
        \\
    ;
    const t = try svrf.one(a, .pvl, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer poly = gds(9, 0)
        \\layer active = gds(1, 0)
        \\layer nwell = gds(3, 0)
        \\layer p_gate = poly and active
        \\layer p_src_drn = active not p_gate
        \\device mos p_gate model "pmos_rvt" terminals [poly, p_src_drn, p_src_drn, nwell]
        \\lvs ground "vss!" "VSS!"
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\8 N3855 lvs_ignore_ports no
        \\9 N3855 lvs_recognize_gates -none
        \\10 E3804 device ... [property program]
        \\
    , try svrf.noteLines(a, t.notes));
    const first = try svrf.roundTrip(a, t.text.?, 1000);
    try std.testing.expectEqual(1, first.devices.items.len);
}
