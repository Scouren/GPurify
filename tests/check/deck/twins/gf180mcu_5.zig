//! The Zig twin of `pdks/gf180mcu.deck`: part 5, in statement order. Translated from the deck
//! text by a reader independent of the parser (a line-by-line rewrite of the
//! statements, loops unrolled and layer lists written out).
//! tests/check/deck/twins.zig holds it to the parsed text.
//!
//! Contents:
//! - `pub fn build(b: *DeckBuilder) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const check = @import("check");
const DeckBuilder = check.deck.DeckBuilder;
const row = check.deck.rules.row;
const l = check.deck.expr.layer;

/// Part 5 of the deck's statements.
pub fn build(b: *DeckBuilder) Allocator.Error!void {
    @setEvalBranchQuota(1_000_000);
    try b.derived("nwell_far", l("nwell_n_dn").sized(430));
    try b.derived("nwell_deep", l("nwell_n_dn").sized(-430));
    try b.derived("nwell_rim", l("nwell_n_dn").not(l("nwell_deep")));
    try b.derived("lvpwell_far", l("lvpwell_dn").sized(430));
    try b.derived("lvpwell_deep", l("lvpwell_dn").sized(-430));
    try b.derived("lvpwell_rim", l("lvpwell_dn").not(l("lvpwell_deep")));
    try b.derived("np_free", l("nplus").notInteracting(l("ncomp").interacting(l("pcomp"))));
    try b.derived("np_butt", l("nplus").edges().@"and"(l("pcomp").edges()));
    try b.derived("np_ends", l("ncomp").edges().not(l("pplus").edges()));
    try b.rule("NP.3a", row(.min_spacing_diff, .{ .a = l("np_free"), .b = l("pcomp").@"and"(l("nwell")).group().@"or"(l("pcomp").@"and"(l("dnwell")).not(l("lvpwell")).group()) }, .{ .limit = 160 }));
    try b.rule("NP.3bi", row(.min_spacing_diff, .{ .a = l("np_free").@"and"(l("lvpwell_dn")), .b = l("pcomp").@"and"(l("lvpwell_rim")) }, .{ .limit = 160 }));
    try b.rule("NP.3bii", row(.min_spacing_diff, .{ .a = l("np_free").@"and"(l("lvpwell_dn")), .b = l("pcomp").@"and"(l("lvpwell_deep")) }, .{ .limit = 80 }));
    try b.rule("NP.3ci", row(.min_spacing_diff, .{ .a = l("np_free").not(l("dnwell")), .b = l("pcomp").@"and"(l("nwell_far")).not(l("dnwell")) }, .{ .limit = 160 }));
    try b.rule("NP.3cii", row(.min_spacing_diff, .{ .a = l("np_free").not(l("dnwell")), .b = l("pcomp").not(l("dnwell")).not(l("nwell_far")) }, .{ .limit = 80 }));
    try b.rule("NP.4a", row(.forbidden, .{ .layer = l("np_butt").extended(0, 0, 320, 0).@"and"(l("pgate")) }, .{}));
    try b.rule("NP.4b", row(.forbidden, .{ .layer = l("poly2").edges().interacting(l("pgate")).insidePart(l("pgate").sized(320)).extended(0, 0, 220, 0).@"and"(l("nplus")) }, .{}));
    try b.rule("NP.5b", row(.edge_enclosure, .{ .edges = l("np_ends").outsidePart(l("nwell").@"or"(l("dnwell")).group().not(l("lvpwell"))), .outer = l("nplus") }, .{ .limit = 160 }));
    try b.derived("np_dn_tap", l("ncomp").inside(l("dnwell")).not(l("ncomp").inside(l("lvpwell"))).group().edges().not(l("pplus").edges()));
    try b.rule("NP.5ci", row(.edge_enclosure, .{ .edges = l("np_dn_tap").insidePart(l("lvpwell_far")).withLength(&.{.{ .at_least = 5 }}), .outer = l("nplus") }, .{ .limit = 160 }));
    try b.rule("NP.5cii", row(.edge_enclosure_euclidean, .{ .edges = l("np_dn_tap").not(l("np_dn_tap").insidePart(l("lvpwell_far"))), .outer = l("nplus").@"or"(l("pplus")) }, .{ .limit = 20 }));
    try b.derived("np_nw_tap", l("ncomp").interacting(l("nwell")).outside(l("dnwell")).edges().not(l("pplus").edges()));
    try b.rule("NP.5di", row(.edge_enclosure, .{ .edges = l("np_nw_tap").insidePart(l("nwell_rim")).withLength(&.{.{ .at_least = 5 }}), .outer = l("nplus") }, .{ .limit = 160 }));
    try b.rule("NP.5dii", row(.edge_enclosure_euclidean, .{ .edges = l("np_nw_tap").insidePart(l("nwell_n_dn")).not(l("np_nw_tap").insidePart(l("nwell_rim"))), .outer = l("nplus").@"or"(l("pplus")) }, .{ .limit = 20 }));
    try b.rule("NP.11", row(.forbidden, .{ .layer = l("np_butt").insidePart(l("nwell_far").not(l("nwell_n_dn").sized(-5)).group().@"or"(l("lvpwell_rim"))) }, .{}));
    try b.rule("NP.12", row(.forbidden, .{ .layer = l("pgate").sized(320).@"and"(l("poly2")).group().interacting(l("pgate")).@"and"(l("nplus")) }, .{}));
    try b.derived("pp_free", l("pplus").notInteracting(l("pcomp").interacting(l("ncomp"))));
    try b.derived("pp_butt", l("pplus").edges().@"and"(l("ncomp").edges()));
    try b.derived("pp_ends", l("pcomp").edges().not(l("nplus").edges()));
    try b.rule("PP.3a", row(.min_spacing_diff, .{ .a = l("pp_free"), .b = l("ncomp").@"and"(l("lvpwell")).group().@"or"(l("ncomp").not(l("nwell_n_dn")).group()) }, .{ .limit = 160 }));
    try b.rule("PP.3bi", row(.min_spacing_diff, .{ .a = l("pp_free").@"and"(l("dnwell")), .b = l("ncomp").not(l("lvpwell_far")) }, .{ .limit = 80 }));
    try b.rule("PP.3bii", row(.min_spacing_diff, .{ .a = l("pp_free").@"and"(l("dnwell")), .b = l("ncomp").@"and"(l("lvpwell_far")) }, .{ .limit = 160 }));
    try b.rule("PP.3ci", row(.min_spacing_diff, .{ .a = l("pp_free").@"and"(l("nwell_n_dn")), .b = l("ncomp").@"and"(l("nwell_deep")) }, .{ .limit = 80 }));
    try b.rule("PP.3cii", row(.min_spacing_diff, .{ .a = l("pp_free").@"and"(l("nwell_n_dn")), .b = l("ncomp").@"and"(l("nwell_rim")) }, .{ .limit = 160 }));
    try b.rule("PP.4a", row(.forbidden, .{ .layer = l("pp_butt").extended(0, 0, 320, 0).@"and"(l("ngate")) }, .{}));
    try b.rule("PP.4b", row(.forbidden, .{ .layer = l("poly2").edges().interacting(l("ngate")).insidePart(l("ngate").sized(320)).extended(0, 0, 220, 0).@"and"(l("pplus")) }, .{}));
    try b.rule("PP.5b", row(.edge_enclosure, .{ .edges = l("pp_ends").insidePart(l("nwell").@"or"(l("dnwell").not(l("lvpwell")).group())), .outer = l("pplus") }, .{ .limit = 160 }));
    try b.derived("pp_lv_tap", l("pcomp").interacting(l("lvpwell")).inside(l("dnwell")).edges().not(l("nplus").edges()));
    try b.rule("PP.5ci", row(.edge_enclosure_euclidean, .{ .edges = l("pp_lv_tap").insidePart(l("lvpwell_dn")).not(l("pp_lv_tap").insidePart(l("lvpwell_rim"))), .outer = l("nplus").@"or"(l("pplus")) }, .{ .limit = 20 }));
    try b.rule("PP.5cii", row(.edge_enclosure, .{ .edges = l("pp_lv_tap").insidePart(l("lvpwell_rim")).withLength(&.{.{ .at_least = 5 }}), .outer = l("pplus") }, .{ .limit = 160 }));
    try b.derived("pp_sub_tap", l("pcomp").outside(l("dnwell")).notInteracting(l("guard_ring_mk")).edges().not(l("nplus").edges()));
    try b.rule("PP.5di", row(.edge_enclosure_euclidean, .{ .edges = l("pp_sub_tap").not(l("pp_sub_tap").insidePart(l("nwell_far"))), .outer = l("nplus").@"or"(l("pplus")) }, .{ .limit = 20 }));
    try b.rule("PP.5dii", row(.edge_enclosure, .{ .edges = l("pp_sub_tap").insidePart(l("nwell_far")).withLength(&.{.{ .at_least = 5 }}), .outer = l("pplus") }, .{ .limit = 160 }));
    try b.rule("PP.11", row(.forbidden, .{ .layer = l("pp_butt").insidePart(l("nwell_rim").@"or"(l("lvpwell_far").not(l("lvpwell_dn").sized(-5)).group())) }, .{}));
    try b.rule("PP.12", row(.forbidden, .{ .layer = l("ngate").sized(320).@"and"(l("poly2")).group().interacting(l("ngate")).@"and"(l("pplus")) }, .{}));
    try b.derived("sab_npoly", l("sab").@"and"(l("poly2")).@"and"(l("nplus")));
    try b.derived("sab_ppoly", l("sab").@"and"(l("poly2")).@"and"(l("pplus")));
    try b.derived("sab_near_np", l("implant").interacting(l("poly2").interacting(l("sab_main"))));
    try b.rule("SB.14a", row(.forbidden, .{ .layer = l("sab_npoly").@"and"(l("sab_ppoly").notInteracting(l("sab_npoly")).sized(560)) }, .{}));
    try b.rule("SB.14a.butt", row(.forbidden, .{ .layer = l("sab_npoly").notInteracting(l("sab_ppoly")).@"and"(l("sab_ppoly").sized(560)) }, .{}));
    try b.rule("SB.14b", row(.forbidden, .{ .layer = l("sab_npoly").@"and"(l("pgate").notInteracting(l("sab_npoly")).sized(560)) }, .{}));
    try b.rule("SB.14b.butt", row(.forbidden, .{ .layer = l("sab_npoly").notInteracting(l("pgate")).@"and"(l("pgate").sized(560)) }, .{}));
    try b.rule("SB.15a", row(.min_spacing_diff, .{ .a = l("sab").@"and"(l("poly2")), .b = l("implant").outside(l("sab").@"and"(l("poly2"))) }, .{ .limit = 180 }));
    try b.rule("SB.15b", row(.min_spacing_diff, .{ .a = l("poly2").overlapping(l("sab_near_np")).@"and"(l("sab_main")), .b = l("sab_near_np").outside(l("sab_main").@"and"(l("poly2"))) }, .{ .limit = 320 }));
    try b.rule("SB.16", row(.forbidden, .{ .layer = l("sab_main").outside(l("lvs_io").@"or"(l("esd_mk"))).interacting(l("tgate")) }, .{}));
    try b.derived("hres_sab", l("sab").interacting(l("pplus")).interacting(l("res_mk")).interacting(l("resistor")));
    try b.derived("hres_strip", l("pplus").@"and"(l("sab")).group().interacting(l("hres_poly")));
    try b.derived("res_big", l("res_mk").withArea(&.{.{ .above = 15000000000 }}).withBboxMin(&.{.{ .above = 80000 }}));
    try b.rule("HRES.9", row(.edge_enclosure_euclidean, .{ .edges = l("hres_poly").edges().insidePart(l("hres_sab")), .outer = l("hres_sab") }, .{ .limit = 280 }));
    try b.rule("HRES.9.on", row(.forbidden, .{ .layer = l("hres_poly").edges().@"and"(l("hres_sab").edges()) }, .{}));
    try b.rule("HRES.9.hole", row(.forbidden, .{ .layer = l("hres_sab").holes().@"and"(l("hres_poly")) }, .{}));
    try b.rule("HRES.9.end", row(.forbidden, .{ .layer = l("hres_sab").edges().insidePart(l("hres_poly")).extended(0, 0, 5, 5).interactingCount(l("hres_sab").not(l("hres_poly")), 1, 1) }, .{}));
    try b.rule("HRES.10", row(.forbidden, .{ .layer = l("hres_strip").not(l("hres_strip").withBboxMin(&.{.{ .exactly = 100 }})) }, .{}));
    try b.rule("HRES.10.out", row(.forbidden, .{ .layer = l("pplus").outside(l("sab")).interacting(l("hres_poly")) }, .{}));
    try b.rule("HRES.12a", row(.forbidden, .{ .layer = l("res_mk").interacting(l("resistor")).edges().not(l("poly2").not(l("pplus")).group().@"and"(l("sab")).group().edges()).group().insidePart(l("poly2")) }, .{}));
    try b.rule("HRES.12b", row(.min_spacing_diff, .{ .a = l("res_big"), .b = l("res_mk").not(l("res_big")) }, .{ .limit = 20000 }));
    try b.rule("HRES.12b.big", row(.min_spacing, .{ .layer = l("res_big") }, .{ .limit = 20000 }));
    try b.rule("LRES.9a", row(.forbidden, .{ .layer = l("res_mk").interacting(l("lres_poly")).edges().not(l("poly2").@"and"(l("nplus")).@"and"(l("sab")).group().edges()).group().insidePart(l("poly2")) }, .{}));
    try b.rule("LRES.9b", row(.min_spacing_diff, .{ .a = l("res_big"), .b = l("res_mk").not(l("res_big")) }, .{ .limit = 20000 }));
    try b.rule("LRES.9b.big", row(.min_spacing, .{ .layer = l("res_big") }, .{ .limit = 20000 }));
    try b.rule("PRES.9a", row(.forbidden, .{ .layer = l("res_mk").interacting(l("pres_poly")).edges().not(l("poly2").@"and"(l("pplus")).@"and"(l("sab")).group().edges()).group().insidePart(l("poly2")) }, .{}));
    try b.rule("PRES.9b", row(.min_spacing_diff, .{ .a = l("res_big"), .b = l("res_mk").not(l("res_big")) }, .{ .limit = 20000 }));
    try b.rule("PRES.9b.big", row(.min_spacing, .{ .layer = l("res_big") }, .{ .limit = 20000 }));
    try b.rule("NAT.8", row(.forbidden, .{ .layer = l("nat").overlapping(l("dualgate")).not(l("dualgate")) }, .{}));
    try b.rule("NAT.9", row(.forbidden, .{ .layer = l("poly2").@"and"(l("nat")).not(l("ncomp")).group().interactingCount(l("ngate").@"and"(l("nat")), 2, null) }, .{}));
    try b.rule("NAT.9.space", row(.min_spacing_diff, .{ .a = l("poly2").not(l("nat")), .b = l("nat") }, .{ .limit = 300 }));
    try b.derived("nat_multi", l("nat").interactingCount(l("comp"), 2, null));
    try b.derived("nat_alone", l("nat_multi").inside(l("nat_multi").sized(3000).notInteractingCount(l("nat_multi"), 2, null)));
    try b.rule("NAT.6", row(.net_spacing, .{ .layer = l("sd").@"and"(l("nat_multi")) }, .{ .same_net = false, .limit = 4740 }));
    try b.rule("NAT.6.alone", row(.net_spacing, .{ .layer = l("sd").@"and"(l("nat_alone")) }, .{ .same_net = false, .limit = 10000 }));
    try b.derived("nat_tap", l("ptap").notInteracting(l("sd")));
    try b.rule("NAT.6.tap", row(.net_spacing, .{ .layer = l("sd").@"and"(l("nat_multi")), .other = l("nat_tap").@"and"(l("nat_multi")) }, .{ .same_net = false, .limit = 4740 }));
    try b.rule("NAT.6.tap_alone", row(.net_spacing, .{ .layer = l("sd").@"and"(l("nat_alone")), .other = l("nat_tap").@"and"(l("nat_alone")) }, .{ .same_net = false, .limit = 10000 }));
}
