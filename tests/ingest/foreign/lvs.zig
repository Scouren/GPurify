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

test "EXTENT and PVL extent translate to extent(), so a device on the well derived from it is kept" {
    // Oracle: spec example. The SVRF lines are the FreePDK45 Calibre LVS
    // deck's (calibre-lvs.rule lines 116-117 and 131, its pmos on `nsub`),
    // the PVL ones the PROBE3.0 deck's (lvs.pvl lines 184-185); the
    // expected decks are written by hand from docs/src/reference/deck/
    // svrf.md's `EXTENT` rows and the `extent()` row of
    // docs/src/reference/deck/layers.md. `EXTENT` with a layer stays
    // refused. Second oracle, a round trip.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\layer nwell 3
        \\layer pwell 2
        \\layer active 1
        \\layer poly 9
        \\bulk = extent
        \\nsub = (bulk not pwell) and nwell
        \\pgate = poly and active
        \\psd = active not pgate
        \\device mp (PMOS_VTL) pgate poly (G) psd (S) psd (D) nsub
        \\box = EXTENT poly
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer nwell = gds(3, 0)
        \\layer pwell = gds(2, 0)
        \\layer active = gds(1, 0)
        \\layer poly = gds(9, 0)
        \\layer bulk = extent()
        \\layer nsub = (bulk not pwell) and nwell
        \\layer pgate = poly and active
        \\layer psd = active not pgate
        \\device mos pgate model "PMOS_VTL" terminals [poly, psd, psd, nsub]
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\11 E3803 EXTENT (as a layer)
        \\
    , try svrf.noteLines(a, t.notes));
    const first = try svrf.roundTrip(a, t.text.?, 1000);
    try std.testing.expectEqual(1, first.devices.items.len);

    const pvl =
        \\input_scale 1000;
        \\layer_def well 3;
        \\extent bulk;
        \\and bulk well nsub;
        \\extent -cell top;
        \\
    ;
    const u = try svrf.one(a, .pvl, pvl, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer well = gds(3, 0)
        \\layer bulk = extent()
        \\layer nsub = bulk and well
        \\
    , u.text.?);
    try std.testing.expectEqualStrings(
        \\5 E3804 extent (other than one output)
        \\
    , try svrf.noteLines(a, u.notes));
    _ = try svrf.roundTrip(a, u.text.?, 1000);
}

test "PVL lvs_check_property and lvs_reduce_device in the PROBE3.0 forms translate to lvs trace, reduce and merge" {
    // Oracle: spec example. The statements are the PROBE3.0 Pegasus deck's
    // (lvs.pvl lines 216-219, with its `if` program step) and the CFET
    // SMTCell deck's (`[tolerance L 0 effective L L = min(L) ]`); the
    // expected lines are written by hand from the Comparison controls of
    // docs/src/reference/deck/lvs-controls.md and the comparison rows of
    // docs/src/reference/deck/svrf.md: a tolerance of 0 is equality, a
    // program step GPurify has no statement for is refused by name with
    // the rest, the reduction and the merges before it kept. Second
    // oracle, a round trip through GPurify's own deck parser.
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
        \\device MP (pmos_rvt) P_GATE poly (G) P_src_drn (S) P_src_drn (D) nwell (B) (S D) -model "pmos_rvt"
        \\device MN (nmos_rvt) P_GATE poly (G) P_src_drn (S) P_src_drn (D) nwell (B) (S D) -model "nmos_rvt"
        \\lvs_check_property MP(pmos_rvt) L L -tolerance 0
        \\lvs_check_property MP(pmos_rvt) nfin nfin -tolerance 0
        \\lvs_reduce_device MP (pmos_rvt) -parallel yes [tolerance L 0 W 0
        \\ effective L,W,nfin
        \\ W = sum(W)
        \\ L = min(L)
        \\ checkForZero = sum(nfin)
        \\ if (checkForZero == 0)
        \\ nfin = 1
        \\ else
        \\ nfin = sum(nfin)
        \\ ];
        \\lvs_reduce_device MN (nmos_rvt) -parallel yes [tolerance L 0 effective L L = min(L) ];
        \\lvs_reduce_device MN (nmos_rvt) -series no
        \\lvs_check_property MN(nmos_rvt) W W -tolerance 0.05
        \\lvs_check_property MN(nmos_rvt) W W
        \\lvs_check_property MN W W -tolerance 0
        \\lvs_reduce_device MP (pmos_rvt) -series yes [tolerance W 0.1 ];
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
        \\device mos p_gate model "nmos_rvt" terminals [poly, p_src_drn, p_src_drn, nwell]
        \\lvs trace "pmos_rvt" l l relative 0
        \\lvs trace "pmos_rvt" nfin nfin relative 0
        \\lvs reduce "pmos_rvt" parallel tolerance l 0 w 0
        \\lvs merge "pmos_rvt" parallel w = sum(w)
        \\lvs merge "pmos_rvt" parallel l = min(l)
        \\lvs reduce "nmos_rvt" parallel tolerance l 0
        \\lvs merge "nmos_rvt" parallel l = min(l)
        \\lvs reduce "nmos_rvt" series off
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\11 E3804 lvs_reduce_device ... [checkForZero]
        \\23 E3804 lvs_check_property -tolerance (other than 0)
        \\24 E3804 lvs_check_property (no -tolerance)
        \\25 E3804 lvs_check_property (no model)
        \\26 E3804 lvs_reduce_device ... [tolerance W] (other than 0)
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}

test "SVRF LVS COMPONENT TYPE and SUBTYPE PROPERTY in the FreePDK45 forms are noted as GPurify's own reading" {
    // Oracle: spec example. FreePDK45 calibre-lvs.rule lines 10-11 name
    // the netlist's element and model as the device's type and subtype,
    // which is how GPurify reads a SPICE netlist with no option; any other
    // property is refused by name (docs/src/reference/deck/svrf.md, LVS
    // options).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\PRECISION 1000
        \\LVS COMPONENT TYPE PROPERTY element
        \\LVS COMPONENT SUBTYPE PROPERTY model
        \\LVS COMPONENT SUBTYPE PROPERTY flavor
        \\LVS COMPONENT TYPE PROPERTY element extra
        \\
    ;
    const t = try svrf.one(a, .svrf, src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\2 N3855 LVS COMPONENT TYPE PROPERTY element
        \\3 N3855 LVS COMPONENT SUBTYPE PROPERTY model
        \\4 E3804 LVS COMPONENT SUBTYPE PROPERTY flavor
        \\5 E3802 LVS COMPONENT TYPE PROPERTY
        \\
    , try svrf.noteLines(a, t.notes));
}

test "SVRF LAYOUT and SOURCE CASE and PVL port, text_depth and lvs_device_type in the public decks' forms translate or are noted" {
    // Oracle: spec example, written by hand from docs/src/reference/deck/
    // svrf.md (LVS options, PVL) and docs/src/reference/deck/layout.md
    // (Text depth: a deck without the line reads the top cell's texts).
    // The forms are FreePDK45 calibre-lvs.rule lines 22-23 and PROBE3.0
    // lvs.pvl lines 9, 73 and 214: case kept is how GPurify compares names,
    // `-primary` is its default depth, a PMOS `MP` is a transistor as
    // `device` reads it, and `port -text_layer` is SVRF's `PORT LAYER
    // TEXT`. Every other value is refused by name. Second oracle, a round
    // trip.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const svrf_src =
        \\PRECISION 1000
        \\SOURCE CASE YES
        \\LAYOUT CASE yes
        \\LAYOUT CASE NO
        \\SOURCE CASE YES please
        \\
    ;
    const s = try svrf.one(a, .svrf, svrf_src, .{});
    try std.testing.expectEqualStrings(
        \\2 N3855 SOURCE CASE YES
        \\3 N3855 LAYOUT CASE YES
        \\4 E3804 LAYOUT CASE NO
        \\5 E3802 SOURCE CASE
        \\
    , try svrf.noteLines(a, s.notes));
    const pvl_src =
        \\input_scale 1000;
        \\layer_def M1 19;
        \\layer_def V1 20;
        \\layer_def M2 21;
        \\connect M1 M2 -by V1;
        \\text_layer M1;
        \\port -text_layer M1;
        \\text_depth -primary;
        \\lvs_device_type PMOS MP
        \\port -cell M1;
        \\text_depth -all;
        \\lvs_device_type RES R
        \\
    ;
    const t = try svrf.one(a, .pvl, pvl_src, .{});
    try std.testing.expectEqualStrings(
        \\grid 0.001um
        \\layer m1 = gds(19, 0)
        \\layer v1 = gds(20, 0)
        \\layer m2 = gds(21, 0)
        \\connect conductors [m1, m2]
        \\connect touch_within_layer
        \\connect via v1 [m1, m2]
        \\connect label m1 names m1
        \\lvs port_text m1
        \\
    , t.text.?);
    try std.testing.expectEqualStrings(
        \\8 N3855 text_depth -primary
        \\9 N3854 lvs_device_type PMOS MP
        \\10 E3804 port (other than -text_layer)
        \\11 E3804 text_depth (other than -primary)
        \\12 E3804 lvs_device_type RES R
        \\
    , try svrf.noteLines(a, t.notes));
    _ = try svrf.roundTrip(a, t.text.?, 1000);
}
