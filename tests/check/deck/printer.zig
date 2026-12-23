//! The printer is the parser's inverse: a deck shared as text is the deck
//! (deck-library plan §4.7, testing-plan L9b). Ported from
//! crates/check/tests/deck/printer.rs.
//!
//! Oracle: round trip. `compile(print(d))` in the same string table types
//! every rule as `d` does, rule by rule, and printing that again gives the
//! same text.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const check = @import("check");
const deck = check.deck;
const gpa = testing.allocator;
const common = @import("common.zig");
const Compiled = common.Compiled;
const compileText = common.compileText;
const assertRoundTrip = common.assertRoundTrip;

// ---- private ----

fn roundTripText(what: []const u8, text: []const u8) !Compiled {
    var c = try compileText(text, 1000);
    errdefer c.deinit();
    try assertRoundTrip(what, &c);
    return c;
}

fn printOf(c: *Compiled) ![]const u8 {
    var why: []const u8 = "";
    return deck.source.print(c.arena.allocator(), &c.cd, &c.strings, &why);
}

fn expectContains(haystack: []const u8, needles: []const []const u8) !void {
    for (needles) |n| if (std.mem.indexOf(u8, haystack, n) == null) {
        std.debug.print("{s} not in\n{s}\n", .{ n, haystack });
        return error.TestExpectedContains;
    };
}

fn expectRefusals(text: []const u8, swaps: []const [2][]const u8) !void {
    for (swaps) |s| {
        const swapped = try std.mem.replaceOwned(u8, gpa, text, s[0], s[1]);
        defer gpa.free(swapped);
        if (!common.refused(swapped)) {
            std.debug.print("accepted: {s} -> {s}\n", .{ s[0], s[1] });
            return error.TestExpectedRefusal;
        }
    }
}

test "every shipped deck survives printing" {
    // Oracle: round trip, every rule of both domains typed the same.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (common.shipped) |name| {
        var c = try compileText(try common.shippedText(arena.allocator(), name), 1000);
        defer c.deinit();
        try assertRoundTrip(name, &c);
    }
}

// every_rust_twin_survives_printing: in twins.zig, beside the twins.

test "a layer's bounds survive printing, each side on its own" {
    // Oracle: round trip, each printed layer read back as the operation and
    // bounds it had, for every operation that takes bounds, stated on both
    // sides with different values, from above alone and from below alone;
    // and the `with_holes` lines by hand, a strict bound on a count or a
    // length being the next whole one.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "grid 1nm\nlayer m = gds(1, 0)\nlayer e = m.edges()\n");
    const ops = [_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "m.with_holes", "2", "5", "" },
        .{ "m.with_area", "2", "5", "um2" },
        .{ "m.with_width", "200", "500", "nm" },
        .{ "m.with_bbox_max", "200", "500", "nm" },
        .{ "m.with_bbox_min", "200", "500", "nm" },
        .{ "e.with_length", "200", "500", "nm" },
    };
    var n: u32 = 0;
    for (ops) |o| for ([_][2][]const u8{ .{ ">=", "<=" }, .{ ">", "<" } }) |cmp| {
        try text.print(a, "layer both{d} = {s}({s} {s}{s}, {s} {s}{s})\n", .{ n, o[0], cmp[0], o[1], o[3], cmp[1], o[2], o[3] });
        try text.print(a, "layer upper{d} = {s}({s} {s}{s})\n", .{ n, o[0], cmp[1], o[2], o[3] });
        try text.print(a, "layer lower{d} = {s}({s} {s}{s})\n", .{ n, o[0], cmp[0], o[1], o[3] });
        n += 1;
    };
    var c = try roundTripText("bounds", text.items);
    defer c.deinit();
    try expectContains(try printOf(&c), &.{
        "layer both0 = m.with_holes(>= 2, <= 5)\n", "layer upper0 = m.with_holes(<= 5)\n", "layer lower0 = m.with_holes(>= 2)\n",
        "layer both1 = m.with_holes(>= 3, <= 4)\n", "layer upper1 = m.with_holes(<= 4)\n", "layer lower1 = m.with_holes(>= 3)\n",
    });
}

test "a length no decimal states is refused" {
    // Oracle: hand-derived: 1 nm is 3 units of the grid, and one unit is
    // 1/3 nm.
    var c = try compileText("grid 1nm\nlayer m = gds(1, 0)\nrule w width(m) >= 1nm\n", 3000);
    defer c.deinit();
    try testing.expectError(error.Unprintable, printOf(&c));
}

test "a deck with a temperature survives printing" {
    // Oracle: round trip.
    const text =
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer met2 = gds(69, 20)
        \\temperature 358.15K nominal 303.15K
        \\pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um tc1 3.179e-3/K tc2 3.094e-7/K2
        \\pex met2 thickness 360nm height 2006nm sheet 0.125ohm area_cap 17.5aF/um2 fringe_cap 37.6aF/um tc1 3.161e-3/K tc2 -7.272e-7/K2
        \\
    ;
    var c = try roundTripText("temperature", text);
    defer c.deinit();
    try testing.expect(c.cd.deck.temperature != null);
    try expectContains(try printOf(&c), &.{ "temperature 3.5815e2K nominal 3.0315e2K", "sheet 1.25e-1ohm", "tc1 3.179e-3/K tc2 3.094e-7/K2" });
}

test "a deck with lvs statements survives printing" {
    // Oracle: round trip.
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer poly = gds(66, 20)
        \\layer res = gds(66, 13)
        \\layer cap = gds(75, 20)
        \\layer met2_pin = gds(66, 16)
        \\connect conductors [diff, poly]
        \\connect label met2_pin names poly
        \\device mos poly model "nfet" terminals [poly, diff, diff, diff]
        \\device resistor res model "rpoly" terminals [poly, poly]
        \\device capacitor cap model "cmim" terminals [poly, diff]
        \\device inductor res model "spiral" terminals [poly, poly] inductance 2nH
        \\lvs tolerance "nfet" w relative 1%
        \\lvs tolerance "nfet" l relative 0.005 absolute 5nm
        \\lvs tolerance "nfet" as absolute 0.2um2
        \\lvs tolerance "rpoly" r absolute 2kohm
        \\lvs tolerance "cmim" c relative 0.02 absolute 3fF
        \\lvs tolerance "nfet" m absolute 1
        \\lvs ignore_parameter "rpoly" l
        \\lvs asymmetric "nfet"
        \\lvs permute "cmim" top bottom
        \\lvs ignore "cmim"
        \\lvs ignore_shorted "nfet"
        \\lvs ports_by_name
        \\lvs range "nfet" l >= 150nm <= 20um
        \\lvs range "nfet" ad >= 0.1um2
        \\lvs range "nfet" nf <= 8
        \\lvs topology relaxed
        \\lvs connect_implicit "VDD*"
        \\lvs connect_explicit "VSS" "GND"
        \\lvs max_res 1Mohm
        \\lvs min_caps 10fF
        \\lvs same_nets "OUT_PAD" "OUT"
        \\lvs count "nfet" >= 1 <= 4000
        \\lvs recognize_gates
        \\lvs lde "nfet" od diff max 5um well cap scref 950nm
        \\lvs blackbox "SRAM_*"
        \\lvs blackbox "esd_?"
        \\lvs blackbox "pad_*" layout
        \\lvs blackbox "macro" reference
        \\lvs swappable "BUF2" a b
        \\lvs swappable "macro" 1 2 "x.y"
        \\lvs filter_unused u ae c
        \\lvs supply "VDD" "VSS"
        \\lvs power "VPWR" "AVDD"
        \\lvs ground "VGND"
        \\lvs abort_on_supply_error
        \\lvs port_text met2_pin
        \\lvs port_polygon cap
        \\lvs globals_are_ports
        \\lvs open_names keep_one
        \\lvs soft_check upper
        \\lvs abort_on_soft_check
        \\lvs must_join_all_ports
        \\lvs virtual_connect colon
        \\lvs virtual_connect report
        \\
    ;
    var c = try roundTripText("lvs", text);
    defer c.deinit();
    try testing.expectEqual(@as(usize, 6), c.cd.deck.lvs.tolerance.len);
    try expectContains(try printOf(&c), &.{
        "lvs tolerance \"nfet\" l relative 5e-3 absolute 5e0nm",
        "lvs tolerance \"rpoly\" r absolute 2e3ohm",
        "lvs permute \"cmim\" top bottom",
        "lvs range \"nfet\" l >= 150nm <= 20000nm",
        "lvs connect_explicit \"VSS\" \"GND\"",
        "lvs max_res 1e6ohm",
        "lvs min_caps 1e4aF",
        "lvs same_nets \"OUT_PAD\" \"OUT\"",
        "lvs count \"nfet\" >= 1 <= 4000",
        "lvs recognize_gates",
        "lvs blackbox \"SRAM_*\"\nlvs blackbox \"esd_?\"\nlvs blackbox \"pad_*\" layout\nlvs blackbox \"macro\" reference\nlvs swappable \"BUF2\" a b\nlvs swappable \"macro\" 1 2 \"x.y\"",
        "lvs filter_unused u ae c",
        "lvs supply \"VDD\" \"VSS\"",
        "lvs power \"VPWR\" \"AVDD\"",
        "lvs ground \"VGND\"",
        "lvs abort_on_supply_error",
        "lvs port_text met2_pin\nlvs port_polygon cap\nlvs globals_are_ports\nlvs open_names keep_one\nlvs soft_check upper\nlvs abort_on_soft_check\nlvs must_join_all_ports\nlvs virtual_connect colon\nlvs virtual_connect report",
        "lvs lde \"nfet\" od diff max 5000nm well cap scref 950nm",
        "device inductor res model \"spiral\" terminals [poly, poly] inductance 2e0nH",
    });
}

test "a deck ignoring ports survives printing" {
    // Oracle: round trip.
    const text =
        \\grid 1nm
        \\layer poly = gds(66, 20)
        \\connect conductors [poly]
        \\lvs ignore_ports
        \\
    ;
    var c = try roundTripText("lvs", text);
    defer c.deinit();
    try expectContains(try printOf(&c), &.{"lvs ignore_ports"});
}

test "a deck with a soft via survives printing" {
    // Oracle: round trip: the one-way line prints as written, after the
    // two-way vias (catalog LVS-003).
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer licon = gds(66, 44)
        \\layer li = gds(67, 20)
        \\layer sub = gds(64, 20)
        \\connect conductors [diff, li]
        \\connect global sub
        \\connect soft_via licon [li, diff]
        \\connect soft_via licon [li, sub]
        \\
    ;
    var c = try roundTripText("connect", text);
    defer c.deinit();
    try expectContains(try printOf(&c), &.{"connect soft_via licon [li, diff]\nconnect soft_via licon [li, sub]"});
}

test "a deck with a layer of unstated sheet resistance survives printing" {
    // Oracle: round trip.
    const text =
        \\grid 1nm
        \\layer li = gds(1, 0)
        \\layer well = gds(2, 0)
        \\layer tap = gds(3, 0)
        \\connect conductors [li, well]
        \\connect via tap [li, well]
        \\pex well sheet unstated
        \\
    ;
    var c = try roundTripText("unstated", text);
    defer c.deinit();
    try testing.expectEqual(1, c.cd.deck.connectivity.unstated.len);
    try expectContains(try printOf(&c), &.{"pex well sheet unstated\n"});
}

test "a deck with a via stack survives printing" {
    // Oracle: round trip. The stack's hidden cuts are made again from its
    // one line, not printed as layers of their own (catalog LVS-007).
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer poly = gds(66, 20)
        \\layer licon = gds(66, 44)
        \\layer li = gds(67, 20)
        \\layer mcon = gds(67, 44)
        \\layer met1 = gds(68, 20)
        \\connect conductors [diff, poly, li, met1]
        \\connect via licon [li, poly, diff]
        \\connect via mcon [li, met1]
        \\
    ;
    var c = try roundTripText("via stack", text);
    defer c.deinit();
    try testing.expectEqual(@as(usize, 3), c.cd.deck.connectivity.via_cut.len);
    const printed = try printOf(&c);
    try expectContains(printed, &.{ "connect via licon [li, poly, diff]\n", "connect via mcon [li, met1]\n" });
    try testing.expect(std.mem.indexOf(u8, printed, "#") == null);
}

test "a deck with netlist conventions and ignored pins survives printing" {
    // Oracle: round trip through the decompiler, and the spec's spelling of
    // each statement (docs/src/reference/deck/lvs-controls.md).
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer poly = gds(66, 20)
        \\device mos poly model "nfet" terminals [poly, diff, diff, diff]
        \\device bjt diff model "npn" terminals [poly, diff, poly] subckt
        \\lvs multiplier_name "mult"
        \\lvs reverse_wl
        \\lvs implied_mos_area 0.5um
        \\lvs ignore_pin "nfet" bulk
        \\lvs ignore_pin "npn" substrate
        \\netlist_positional_wl
        \\netlist_scale 1um all
        \\
    ;
    var c = try roundTripText("conventions", text);
    defer c.deinit();
    try testing.expect(c.cd.deck.lvs.reverse_wl);
    try expectContains(try printOf(&c), &.{
        "lvs multiplier_name \"mult\"",
        "lvs reverse_wl",
        "lvs implied_mos_area 5e2nm",
        "lvs ignore_pin \"nfet\" bulk",
        "lvs ignore_pin \"npn\" substrate",
        "netlist_positional_wl",
        "netlist_scale 1e3nm all",
        "device bjt diff model \"npn\" terminals [poly, diff, poly] subckt\n",
        "terminals [poly, diff, diff, diff]\n",
    });
}

test "a deck with corners stages and waivers survives printing" {
    // Oracle: round trip.
    const text =
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layer met2 = gds(69, 20)
        \\layer waiver = gds(200, 0)
        \\stage gross
        \\rule m1.w width(met1) >= 140nm
        \\stage fine
        \\rule m1.s space(met1) >= 140nm
        \\rule m2.w width(met2) >= 140nm
        \\stage last
        \\temperature 358.15K nominal 303.15K
        \\pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um tc1 3.179e-3/K tc2 3.094e-7/K2
        \\pex met2 thickness 360nm height 2006nm sheet 0.125ohm area_cap 17.5aF/um2 fringe_cap 37.6aF/um tc1 3.161e-3/K tc2 -7.272e-7/K2
        \\corner cmax met1 thickness 396nm sheet 0.11ohm
        \\corner cmax met2 sheet 0.2ohm tc1 0/K tc2 0/K2
        \\corner cmin met1 fringe_cap 36aF/um
        \\waive m1.s waiver
        \\waive m2.w waiver
        \\extraction rcc coupling_threshold 0.1fF
        \\
    ;
    var c = try roundTripText("corners, stages and waivers", text);
    defer c.deinit();
    try testing.expectEqual(@as(usize, 2), c.cd.deck.corners.len);
    try testing.expectEqual(@as(usize, 3), c.cd.deck.stages.name.len);
    try testing.expectEqual(@as(usize, 2), c.cd.deck.waivers.len);
    try expectContains(try printOf(&c), &.{
        "stage gross\nrule m1.w",
        "stage fine\nrule m1.s",
        "stage last\n",
        "corner cmax met1 thickness 3.96e2nm sheet 1.1e-1ohm",
        "corner cmax met2 sheet 2e-1ohm tc1 0e0/K tc2 0e0/K2",
        "waive m1.s waiver",
        "extraction rcc coupling_threshold 1e2aF",
    });
}

test "a deck with pex_reduce lines survives printing" {
    // Oracle: round trip (parse, print, parse gives the same deck), and
    // the printed lines hand-derived from the statement's definition.
    const text =
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\connect conductors [met1]
        \\pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um
        \\extraction rcc coupling_halo 10
        \\pex_reduce coupling_ratio 0.05
        \\pex_reduce series max_resistance 2kohm
        \\pex_reduce ticer 1.5ps
        \\pex_select nets "A" "B"
        \\pex_select active
        \\pex_exclude met1
        \\pex_partial
        \\pex_scale resistance 2 coupling 0.5 nets "A"
        \\
    ;
    var c = try roundTripText("pex_reduce", text);
    defer c.deinit();
    try testing.expectEqual(1500.0, c.cd.deck.pex_models.reduction.ticer_fs.?);
    try expectContains(try printOf(&c), &.{ "pex_reduce coupling_ratio 5e-2\n", "pex_reduce series max_resistance 2e3ohm\n", "pex_reduce ticer 1.5e3fs\n", "pex_select nets \"A\" \"B\"\n", "pex_select active\n", "pex_exclude met1\n", "pex_partial\n", "pex_scale resistance ", " nets \"A\"\n" });
    const stack = text[0..std.mem.find(u8, text, "extraction").?];
    const pi_text = try std.mem.concat(testing.allocator, u8, &.{ stack, "extraction rc coupling_halo 10\npex_reduce r_only\npex_reduce pi\n" });
    defer testing.allocator.free(pi_text);
    var p = try roundTripText("pex_reduce_pi", pi_text);
    defer p.deinit();
    try expectContains(try printOf(&p), &.{ "pex_reduce r_only\n", "pex_reduce pi\n" });
}

test "a deck with pex models survives printing" {
    // Oracle: round trip; and the refusals
    // docs/src/reference/deck/extraction.md (Metal fill, Device-region
    // capacitance, Through-silicon vias, Substrate network) states (a fill
    // layer that carries no net, a model no `device mos` declares, a key
    // missing, `lde` with no `lvs lde` row (report P14), a substrate port
    // that holds no net or a layer of no thickness).
    const text =
        \\grid 1nm
        \\layer poly = gds(66, 20)
        \\layer diff = gds(65, 20)
        \\layer met1 = gds(68, 20)
        \\layer fill1 = gds(68, 28)
        \\layer via1 = gds(68, 44)
        \\layer gate = poly and diff
        \\connect conductors [poly, diff, met1, fill1]
        \\connect via via1 [met1, fill1]
        \\device mos gate model "nfet" terminals [poly, diff, diff]
        \\pex_tsv via1 length 50um liner 200nm liner_k 3.9 resistivity 0.0172ohm·um doping 1e15 substrate p bias 2V coupling_reach 20um
        \\pex fill1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um
        \\pex_fill fill1 floating
        \\lvs lde "nfet" od diff max 2um
        \\pex_device "nfet" gate_contact_cap 0.3aF/um gate_diffusion_cap 0.25aF/um lde gate_sheet 12.5ohm trench_contact 40ohm·um
        \\pex_substrate ports [diff] backside grounded profile [(3um, 10), (300um, 0.01)]
        \\
    ;
    var c = try roundTripText("pex models", text);
    defer c.deinit();
    try testing.expectEqual(@as(usize, 1), c.cd.deck.pex_models.fill.items.len);
    try testing.expectEqual(12.5, c.cd.deck.pex_models.device.items[0].gate_sheet_ohm);
    try testing.expectEqual(40.0, c.cd.deck.pex_models.device.items[0].trench_contact_ohm_um);
    const tsv = c.cd.deck.pex_models.tsv.items[0];
    try testing.expectEqual(0.0172, tsv.resistivity_ohm_um.?);
    try testing.expectEqual(1e15, tsv.depletion.?.doping_per_cm3);
    try testing.expectEqual(2000.0, tsv.depletion.?.bias_mv);
    try testing.expectEqual(20_000.0, tsv.coupling_reach_nm.?);
    // A line with the gate's sheet resistance alone prints no capacitance.
    var g = try roundTripText("pex gate sheet", "grid 1nm\nlayer poly = gds(66, 20)\nlayer diff = gds(65, 20)\nlayer gate = poly and diff\nconnect conductors [poly, diff]\ndevice mos gate model \"nfet\" terminals [poly, diff, diff]\npex_device \"nfet\" gate_sheet 9ohm\n");
    defer g.deinit();
    try testing.expectEqual(9.0, g.cd.deck.pex_models.device.items[0].gate_sheet_ohm);
    try testing.expectEqual(0.0, g.cd.deck.pex_models.device.items[0].gate_contact_af_um);
    const swaps = [_][2][]const u8{
        .{ "pex_fill fill1", "pex_fill gate" },
        .{ "pex_device \"nfet\"", "pex_device \"pfet\"" },
        .{ " gate_diffusion_cap 0.25aF/um", "" },
        .{ "lvs lde \"nfet\" od diff max 2um\n", "" },
        .{ "gate_contact_cap 0.3aF/um gate_diffusion_cap 0.25aF/um lde gate_sheet 12.5ohm trench_contact 40ohm·um", "" },
        .{ "gate_sheet 12.5ohm", "gate_sheet 0ohm" },
        .{ "trench_contact 40ohm·um", "trench_contact 40ohm" },
        .{ "trench_contact 40ohm·um", "trench_contact -1ohm·um" },
        .{ "gate_sheet 12.5ohm", "gate_sheet 12.5aF/um" },
        .{ "gate_sheet 12.5ohm", "gate_sheet 12.5ohm gate_sheet 1ohm" },
        .{ "floating", "sometimes" },
        .{ "pex_tsv via1", "pex_tsv met1" },
        .{ " liner_k 3.9", "" },
        .{ " bias 2V", "" },
        .{ "substrate p", "substrate q" },
        .{ "resistivity 0.0172ohm·um", "resistivity 0ohm·um" },
        .{ "coupling_reach 20um", "coupling_reach 20" },
        .{ "doping 1e15", "doping 1e15 doping 1e16" },
        .{ "ports [diff]", "ports [gate]" },
        .{ "(3um, 10)", "(0um, 10)" },
        .{ " backside grounded", "" },
        .{ "backside grounded", "backside wet" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with substrate statements survives printing" {
    // Oracle: round trip, each value back in its unit (0.5 fF/µm² is 500
    // aF/µm², 0.8 V is 800 mV); and the refusals
    // docs/src/reference/deck/extraction.md (Substrate network) states (no
    // `pex_substrate` line, a junction or contact stated twice, a junction
    // on a port layer or a contact on none, a grading outside 0 to 1, a
    // negative bias, a value that is not positive, a key missing).
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer nwell = gds(64, 20)
        \\layer pplus = gds(94, 20)
        \\layer dti = gds(60, 20)
        \\connect conductors [diff, nwell]
        \\pex_substrate ports [diff] backside grounded profile [(3um, 10), (300um, 0.01)]
        \\pex_junction nwell depth 2um area 500aF/um2 sidewall 200aF/um grading 0.5 potential 800mV bias 1600mV
        \\pex_contact diff resistivity 300
        \\pex_doping pplus depth 500nm resistivity 0.02
        \\pex_trench dti depth 6um
        \\
    ;
    var c = try roundTripText("substrate", text);
    defer c.deinit();
    const m = &c.cd.deck.pex_models;
    try testing.expectEqual(1, m.junctions.items.len);
    try testing.expectEqual(2000.0, m.junctions.items[0].depth_nm);
    try testing.expectEqual(500.0, m.junctions.items[0].area_af_um2);
    try testing.expectEqual(200.0, m.junctions.items[0].sidewall_af_um);
    try testing.expectEqual(0.5, m.junctions.items[0].grading);
    try testing.expectEqual(800.0, m.junctions.items[0].potential_mv);
    try testing.expectEqual(1600.0, m.junctions.items[0].bias_mv);
    try testing.expectEqual(300.0, m.contacts.items[0].ohm_um2);
    try testing.expectEqual(2, m.regions.items.len);
    try testing.expectEqual(0.02, m.regions.items[0].ohm_cm);
    try testing.expect(std.math.isInf(m.regions.items[1].ohm_cm));
    try testing.expectEqual(6000.0, m.regions.items[1].depth_nm);
    const swaps = [_][2][]const u8{
        .{ "pex_substrate ports [diff] backside grounded profile [(3um, 10), (300um, 0.01)]\n", "" },
        .{ "pex_contact diff resistivity 300\n", "pex_contact diff resistivity 300\npex_contact diff resistivity 30\n" },
        .{ "pex_trench dti depth 6um\n", "pex_trench dti depth 6um\npex_junction nwell depth 1um area 1aF/um2 sidewall 1aF/um grading 0.5 potential 1mV bias 0mV\n" },
        .{ "pex_junction nwell", "pex_junction diff" },
        .{ "pex_contact diff", "pex_contact nwell" },
        .{ "grading 0.5", "grading 1" },
        .{ "bias 1600mV", "bias -1mV" },
        .{ "potential 800mV", "potential 0mV" },
        .{ "resistivity 300", "resistivity 0" },
        .{ "resistivity 0.02", "resistivity -1" },
        .{ "depth 6um", "depth 0um" },
        .{ " sidewall 200aF/um", "" },
        .{ "pex_doping pplus depth 500nm", "pex_doping pplus" },
        .{ "pex_contact diff resistivity 300", "pex_contact diff" },
        .{ "pex_trench dti depth 6um", "pex_trench nolayer depth 6um" },
    };
    try expectRefusals(text, &swaps);
}

test "a tsv layer is no substrate port or junction" {
    // Oracle: docs/src/reference/deck/extraction.md (Substrate network): a
    // TSV's depletion is its `pex_tsv` line's (extract/tsv.zig), so the deck
    // that names its cut layer a substrate port or a junction as well is
    // refused, and the same deck without that is accepted.
    const text =
        \\grid 1nm
        \\layer diff = gds(65, 20)
        \\layer met1 = gds(68, 20)
        \\layer via1 = gds(68, 44)
        \\connect conductors [diff, met1, via1]
        \\connect via via1 [diff, met1]
        \\pex_tsv via1 length 50um liner 200nm liner_k 3.9
        \\pex_substrate ports [diff] backside grounded profile [(3um, 10), (300um, 0.01)]
        \\
    ;
    try testing.expect(!common.refused(text));
    const swaps = [_][2][]const u8{
        .{ "ports [diff]", "ports [diff, via1]" },
        .{ "(300um, 0.01)]\n", "(300um, 0.01)]\npex_junction via1 depth 1um area 1aF/um2 sidewall 1aF/um grading 0.5 potential 800mV bias 0mV\n" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with matching statements survives printing" {
    // Oracle: round trip, each value written in its key's unit (3.9e-9 V·m is
    // 3.9e0mV·um, 5e-9 m is 5e-1%·um, by hand); and the refusals
    // docs/src/reference/deck/matching.md (Rules, Pair or single) states (a
    // model no device declares, a key of another kind's or unit, a basis other
    // than pair or single, a value that is not positive, a statement of
    // nothing).
    const text =
        \\grid 1nm
        \\layer poly = gds(66, 20)
        \\layer diff = gds(65, 20)
        \\layer gate = poly and diff
        \\device mos gate model "nfet" terminals [poly, diff, diff]
        \\device resistor poly model "rpoly" terminals [poly, poly]
        \\matching "nfet" single avt 3.9mV·um abeta 0.5%·um svt 1.63uV/um
        \\matching "rpoly" pair ar 1.5%.um
        \\
    ;
    var c = try roundTripText("matching", text);
    defer c.deinit();
    try expectContains(try printOf(&c), &.{ "matching \"nfet\" single avt 3.9e0mV·um abeta 5e-1%·um svt 1.63e0uV/um\n", "matching \"rpoly\" pair ar 1.5e0%·um\n" });
    const swaps = [_][2][]const u8{
        .{ "matching \"rpoly\"", "matching \"cpoly\"" },
        .{ "pair ar", "pair avt" },
        .{ "\"rpoly\" pair ar", "\"rpoly\" pair ka" },
        .{ "single", "double" },
        .{ "3.9mV·um", "-3.9mV·um" },
        .{ " ar 1.5%.um", "" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with report lines survives printing" {
    // Oracle: round trip; and the refusals
    // docs/src/reference/deck/report-lines.md states (two or more points, each
    // `(x, y)`; a named net; a reach of zero or more, stated once; on the
    // deck's grid).
    const text =
        \\grid 5nm
        \\layer met1 = gds(68, 20)
        \\report p2p "VDD" at [(10um, 20um), (150um, -20um), (0.5um, 90um)]
        \\report p2p "a" at [(0um, 0um), (1um, 0um)]
        \\report p2p "VDD" at [(1um, 2um), (3.5um, -4um)]
        \\report coupling "a" "b"
        \\report cluster 2.5um
        \\
    ;
    var c = try roundTripText("report lines", text);
    defer c.deinit();
    const r = c.cd.deck.reports;
    try testing.expectEqualStrings("VDD", r.p2p.items[0].net);
    try testing.expectEqualSlices([2]i64, &.{ .{ 10_000, 20_000 }, .{ 150_000, -20_000 }, .{ 500, 90_000 } }, r.p2p.items[0].points);
    try testing.expectEqualSlices([2]i64, &.{ .{ 1000, 2000 }, .{ 3500, -4000 } }, r.p2p.items[2].points);
    try testing.expectEqual(@as(?i64, 2500), r.cluster);
    const swaps = [_][2][]const u8{
        .{ ", (1um, 0um)]", "]" },
        .{ "(1um, 0um)", "(1um)" },
        .{ "(1um, 0um)", "1um" },
        .{ "\"a\" \"b\"", "\"a\"" },
        .{ "\"a\" \"b\"", "\"a\" \"\"" },
        .{ "cluster 2.5um", "cluster -1um" },
        .{ "cluster 2.5um", "cluster 2.5um\nreport cluster 1um" },
        .{ "(0um, 0um)", "(2nm, 0um)" },
        .{ "report coupling", "report cuopling" },
        .{ " at [(0um", " [(0um" },
        .{ "(3.5um, -4um)", "(x, -4um)" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with a resistance line survives printing" {
    // Oracle: round trip: the printed deck compiles to the same model,
    // cell (in the 1 nm layout grid's units: 50 nm is 50), plate ratio
    // and meshed nets, and a p2p line keeps `transfer`;
    // and the refusals docs/src/reference/deck/extraction.md states (a
    // positive cell, stated; `plate` and `nets` under `path` only).
    const text =
        \\grid 5nm
        \\layer met1 = gds(68, 20)
        \\resistance path cell 50nm plate 0.5 nets "VDD" "VSS"
        \\report p2p "VDD" at [(0um, 0um), (1um, 0um)] transfer
        \\
    ;
    var c = try roundTripText("resistance line", text);
    defer c.deinit();
    var again = try compileText(try printOf(&c), 1000);
    defer again.deinit();
    for ([_]*const Compiled{ &c, &again }) |k| {
        const r = k.cd.deck.resistance;
        try testing.expectEqual(.path, r.model);
        try testing.expectEqual(50, r.cell);
        try testing.expectEqual(0.5, r.plate_ratio.?);
        try testing.expectEqual(2, r.mesh_nets.len);
        try testing.expectEqualStrings("VDD", r.mesh_nets[0]);
        try testing.expectEqualStrings("VSS", r.mesh_nets[1]);
        try testing.expect(k.cd.deck.reports.p2p.items[0].transfer);
    }
    var mesh = try roundTripText("resistance mesh", "grid 5nm\nlayer met1 = gds(68, 20)\nresistance mesh cell 0.1um\n");
    defer mesh.deinit();
    var mesh_again = try compileText(try printOf(&mesh), 1000);
    defer mesh_again.deinit();
    try testing.expectEqual(.mesh, mesh_again.cd.deck.resistance.model);
    try testing.expectEqual(100, mesh_again.cd.deck.resistance.cell);
    try testing.expectEqual(null, mesh_again.cd.deck.resistance.plate_ratio);
    const swaps = [_][2][]const u8{
        .{ "cell 50nm", "cell 0nm" },
        .{ "cell 50nm", "" },
        .{ "path cell", "mesh cell" },
        .{ "plate 0.5", "plate 1.5" },
        .{ "resistance path", "resistance strip" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with layout edits survives printing" {
    // Oracle: round trip; and the refusals
    // docs/src/reference/deck/fill-and-enhance.md states (an edit draws on a
    // drawn layer, `fill` states every key, `size` is positive).
    const text =
        \\grid 5nm
        \\layer met1 = gds(68, 20)
        \\layer fill1 = gds(68, 28)
        \\layer nofill = gds(68, 99)
        \\layer all1 = met1 or fill1
        \\fill fill1 for all1 size 1um space 0.5um keep 2um avoid [met1, nofill]
        \\widen met1 net "VP*" by 100nm
        \\
    ;
    var c = try roundTripText("layout edits", text);
    defer c.deinit();
    try testing.expectEqual(@as(i64, 500), c.cd.deck.edits.fill.items[0].space);
    try testing.expectEqualStrings("VP*", c.cd.deck.edits.widen.items[0].net);
    const swaps = [_][2][]const u8{
        .{ "fill fill1 for", "fill all1 for" },
        .{ "widen met1", "widen all1" },
        .{ " keep 2um", "" },
        .{ "size 1um", "size 0um" },
        .{ "avoid [met1, nofill]", "avoid [met1, nowhere]" },
    };
    try expectRefusals(text, &swaps);
}

test "a deck with layout controls survives printing" {
    // Oracle: round trip: each control prints as its statement and reads
    // back as the same value (catalog LVS-008, LVS-009).
    const text =
        \\grid 1nm
        \\layer met1 = gds(68, 20)
        \\layout duplicate_cells merge
        \\layout text_depth all
        \\layout select_text_depth top
        \\layout text_cut ";"
        \\layout text_replace "<>" "_"
        \\layout text_numeric ignore
        \\
    ;
    var c = try roundTripText("duplicate cells", text);
    defer c.deinit();
    try testing.expectEqual(.merge, c.cd.deck.layout.duplicate_cells);
    try testing.expectEqual(.all, c.cd.deck.layout.text_depth);
    try testing.expectEqual(.top, c.cd.deck.layers.select_text_depth);
    try expectContains(try printOf(&c), &.{ "layout duplicate_cells merge\n", "layout text_depth all\nlayout select_text_depth top\n", "layout text_cut \";\"\nlayout text_replace \"<>\" \"_\"\nlayout text_numeric ignore\n" });
}
