//! The Zig twin of `pdks/gf180mcu.deck`: part 3, in statement order. Translated from the deck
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

/// Part 3 of the deck's statements.
pub fn build(b: *DeckBuilder) Allocator.Error!void {
    @setEvalBranchQuota(1_000_000);
    try b.derived("tgate", l("gate").not(l("res_mk")));
    try b.derived("nwell_n_dn", l("nwell").notInteracting(l("dnwell")));
    try b.derived("all_nwell", l("dnwell").not(l("lvpwell")).group().@"or"(l("nwell")));
    try b.rule("MC.1", row(.min_width, .{ .layer = l("mcell_feol_mk") }, .{ .limit = 400 }));
    try b.rule("MC.2", row(.min_spacing, .{ .layer = l("mcell_feol_mk") }, .{ .limit = 400 }));
    try b.rule("MC.2.notch", row(.notch, .{ .layer = l("mcell_feol_mk") }, .{ .limit = 400 }));
    try b.rule("MC.2.corner", row(.min_width, .{ .layer = l("mcell_feol_mk").interacting(l("mcell_feol_mk").sized(5).not(l("mcell_feol_mk")).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("mcell_feol_mk")) }, .{ .limit = 5 }));
    try b.rule("MC.3", row(.min_area, .{ .layer = l("mcell_feol_mk") }, .{ .limit = 350000 }));
    try b.rule("MC.4", row(.min_enclosed_area, .{ .layer = l("mcell_feol_mk") }, .{ .limit = 350000 }));
    try b.rule("DE.2", row(.min_width, .{ .layer = l("ndmy").@"or"(l("pmndmy")) }, .{ .limit = 800 }));
    try b.rule("DE.3", row(.forbidden, .{ .layer = l("ndmy").withArea(&.{.{ .above = 15000000000 }}).withBboxMin(&.{.{ .above = 80000 }}) }, .{}));
    try b.rule("DE.4", row(.min_spacing, .{ .layer = l("ndmy") }, .{ .limit = 20000 }));
    try b.rule("DE.4.notch", row(.notch, .{ .layer = l("ndmy") }, .{ .limit = 20000 }));
    try b.rule("DE.4.corner", row(.min_width, .{ .layer = l("ndmy").interacting(l("ndmy").sized(5).not(l("ndmy")).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("ndmy")) }, .{ .limit = 5 }));
    try b.derived("npn_mk", l("drc_bjt").interacting(l("ncomp").@"and"(l("lvs_bjt")).@"and"(l("dnwell"))).interacting(l("pcomp").@"and"(l("lvpwell")).@"and"(l("dnwell"))).interacting(l("ncomp").@"and"(l("dnwell")).not(l("lvs_bjt"))));
    try b.rule("BJT.1", row(.forbidden, .{ .layer = l("dnwell").interacting(l("npn_mk")).not(l("npn_mk")) }, .{}));
    try b.rule("BJT.2", row(.forbidden, .{ .layer = l("pcomp").outside(l("all_nwell")).interacting(l("drc_bjt")).not(l("drc_bjt")) }, .{}));
    try b.rule("BJT.3", row(.min_spacing_diff, .{ .a = l("comp").outside(l("drc_bjt")), .b = l("drc_bjt") }, .{ .limit = 100 }));
    try b.rule("LVS_BJT.1", row(.forbidden, .{ .layer = l("ncomp").interacting(l("lvs_bjt")).inside(l("dnwell")).@"or"(l("pcomp").interacting(l("lvs_bjt")).inside(l("nwell"))).group().not(l("lvs_bjt")) }, .{}));
    try b.derived("sram_lv", l("sramcore").notInteracting(l("v5_xtor")).notInteracting(l("dualgate")));
    try b.derived("nw_sram_lv", l("nwell_n_dn").@"and"(l("sram_lv")));
    try b.derived("co_sram_lv", l("contact").@"and"(l("sram_lv")));
    try b.rule("S.DF.4c_LV", row(.min_enclosure, .{ .inner = l("pcomp_out_dn").@"and"(l("sram_lv")).group().interacting(l("nw_sram_lv")), .outer = l("nw_sram_lv") }, .{ .limit = 400 }));
    try b.rule("S.DF.16_LV", row(.min_spacing_diff, .{ .a = l("ncomp_psub").@"and"(l("sram_lv")), .b = l("nw_sram_lv") }, .{ .limit = 400 }));
    try b.rule("S.CO.3_LV", row(.min_enclosure, .{ .inner = l("co_sram_lv").interacting(l("poly2").@"and"(l("sram_lv"))), .outer = l("poly2").@"and"(l("sram_lv")) }, .{ .limit = 40 }));
    try b.rule("S.CO.4_LV", row(.min_enclosure, .{ .inner = l("co_sram_lv").interacting(l("comp").@"and"(l("sram_lv"))), .outer = l("comp").@"and"(l("sram_lv")) }, .{ .limit = 30 }));
    try b.rule("S.M1.1_LV", row(.min_width, .{ .layer = l("metal1").@"and"(l("sram_lv")) }, .{ .limit = 220 }));
    try b.derived("m1_sram_lv", l("metal1").@"and"(l("sram_lv")));
    try b.derived("sco_h20", l("co_sram_lv").edges().horizontal().extended(0, 0, 20, 0));
    try b.derived("sco_h40", l("co_sram_lv").edges().horizontal().extended(0, 0, 40, 0));
    try b.derived("sco_v20", l("co_sram_lv").edges().vertical().extended(0, 0, 20, 0));
    try b.derived("sco_v40", l("co_sram_lv").edges().vertical().extended(0, 0, 40, 0));
    try b.rule("S.CO.6_ii_LV", row(.forbidden, .{ .layer = l("sco_v40").not(l("sco_v40").inside(l("m1_sram_lv"))).group().interacting(l("sco_h20").not(l("sco_h20").inside(l("m1_sram_lv")))) }, .{}));
    try b.rule("S.CO.6_ii_LV.v", row(.forbidden, .{ .layer = l("sco_h40").not(l("sco_h40").inside(l("m1_sram_lv"))).group().interacting(l("sco_v20").not(l("sco_v20").inside(l("m1_sram_lv")))) }, .{}));
    try b.derived("sram_mv", l("sramcore").overlapping(l("v5_xtor")));
    try b.derived("nw_sram_mv", l("nwell_n_dn").@"and"(l("sram_mv")));
    try b.derived("lvp_sram_mv", l("lvpwell_dn").@"and"(l("sram_mv")));
    try b.derived("comp_sram_mv", l("comp").@"and"(l("sram_mv")));
    try b.derived("poly_sram_mv", l("poly2").@"and"(l("sram_mv")));
    try b.rule("S.DF.4c_MV", row(.min_enclosure, .{ .inner = l("pcomp_out_dn").@"and"(l("sram_mv")).group().interacting(l("nw_sram_mv")), .outer = l("nw_sram_mv") }, .{ .limit = 450 }));
    try b.rule("S.DF.6_MV", row(.enclosure_euclidean, .{ .inner = l("poly_sram_mv"), .outer = l("comp_sram_mv") }, .{ .limit = 320, .by_outer = false }));
    try b.rule("S.DF.7_MV", row(.min_spacing_diff, .{ .a = l("pcomp_in_dn").@"and"(l("sram_mv")).group().outside(l("lvp_sram_mv")), .b = l("lvp_sram_mv") }, .{ .limit = 450 }));
    try b.rule("S.DF.8_MV", row(.min_enclosure, .{ .inner = l("ncomp_in_dn").@"and"(l("sramcore")).group().interacting(l("lvp_sram_mv")), .outer = l("lvp_sram_mv") }, .{ .limit = 450 }));
    try b.rule("S.DF.16_MV", row(.min_spacing_diff, .{ .a = l("ncomp_psub").@"and"(l("sram_mv")), .b = l("nw_sram_mv") }, .{ .limit = 450 }));
    try b.rule("S.PL.5a_MV", row(.min_spacing_diff, .{ .a = l("poly_sram_mv").outside(l("comp_sram_mv")), .b = l("comp_sram_mv") }, .{ .limit = 120 }));
    try b.rule("S.PL.5b_MV", row(.separation_euclidean, .{ .a = l("poly_sram_mv").overlapping(l("comp_sram_mv")), .b = l("comp_sram_mv") }, .{ .limit = 120 }));
    try b.rule("S.CO.4_MV", row(.min_enclosure, .{ .inner = l("contact").@"and"(l("sram_mv")).group().interacting(l("comp_sram_mv")), .outer = l("comp_sram_mv") }, .{ .limit = 40 }));
    try b.derived("ymtp_lv", l("ymtp_mk").notInteracting(l("v5_xtor")).notInteracting(l("dualgate")));
    try b.derived("ymtp_mv", l("ymtp_mk").overlapping(l("dualgate")));
    try b.derived("comp_ymtp_lv", l("comp").@"and"(l("ymtp_lv")));
    try b.derived("comp_ymtp_mv", l("comp").@"and"(l("ymtp_mv")));
    try b.derived("poly_ymtp_lv", l("poly2").@"and"(l("ymtp_lv")));
    try b.derived("poly_ymtp_mv", l("poly2").@"and"(l("ymtp_mv")));
    try b.rule("Y.NW.2b_LV", row(.min_spacing, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_lv")) }, .{ .limit = 1000 }));
    try b.rule("Y.NW.2b_LV.notch", row(.notch, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_lv")) }, .{ .limit = 1000 }));
    try b.rule("Y.NW.2b_LV.corner", row(.min_width, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_lv")).group().interacting(l("nwell_n_dn").@"and"(l("ymtp_lv")).group().sized(5).not(l("nwell_n_dn").@"and"(l("ymtp_lv")).group()).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("nwell_n_dn").@"and"(l("ymtp_lv")).group()) }, .{ .limit = 5 }));
    try b.rule("Y.NW.2b_MV", row(.min_spacing, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_mv")) }, .{ .limit = 1000 }));
    try b.rule("Y.NW.2b_MV.notch", row(.notch, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_mv")) }, .{ .limit = 1000 }));
    try b.rule("Y.NW.2b_MV.corner", row(.min_width, .{ .layer = l("nwell_n_dn").@"and"(l("ymtp_mv")).group().interacting(l("nwell_n_dn").@"and"(l("ymtp_mv")).group().sized(5).not(l("nwell_n_dn").@"and"(l("ymtp_mv")).group()).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("nwell_n_dn").@"and"(l("ymtp_mv")).group()) }, .{ .limit = 5 }));
    try b.rule("Y.DF.6_MV", row(.enclosure_euclidean, .{ .inner = l("poly_ymtp_mv"), .outer = l("comp_ymtp_mv").not(l("otp_mk")) }, .{ .limit = 150, .by_outer = false }));
    try b.rule("Y.DF.16_LV", row(.min_spacing_diff, .{ .a = l("ncomp").@"and"(l("ymtp_lv")).group().outside(l("all_nwell")), .b = l("nwell_n_dn") }, .{ .limit = 270 }));
    try b.rule("Y.DF.16_MV", row(.min_spacing_diff, .{ .a = l("ncomp").@"and"(l("ymtp_mv")).group().outside(l("all_nwell")), .b = l("nwell_n_dn") }, .{ .limit = 230 }));
    try b.rule("Y.PL.1_LV", row(.min_width, .{ .layer = l("poly_ymtp_lv").outside(l("plfuse")) }, .{ .limit = 130 }));
    try b.rule("Y.PL.1_MV", row(.forbidden, .{ .layer = l("poly_ymtp_mv").outside(l("plfuse")) }, .{}));
    try b.rule("Y.PL.2_LV", row(.edge_width, .{ .edges = l("poly_ymtp_lv").edges().@"and"(l("tgate").edges()).group().outsidePart(l("otp_mk")) }, .{ .limit = 130 }));
    try b.rule("Y.PL.2_MV", row(.edge_width, .{ .edges = l("poly_ymtp_mv").edges().@"and"(l("tgate").edges()).group().outsidePart(l("otp_mk")) }, .{ .limit = 470 }));
    try b.rule("Y.PL.4_MV", row(.enclosure_euclidean, .{ .inner = l("comp_ymtp_mv"), .outer = l("poly_ymtp_mv") }, .{ .limit = 160, .by_outer = false }));
    try b.rule("Y.PL.5_LV", row(.separation_euclidean, .{ .a = l("poly_ymtp_lv"), .b = l("comp_ymtp_lv") }, .{ .limit = 40 }));
    try b.rule("Y.PL.5_MV", row(.separation_euclidean, .{ .a = l("poly_ymtp_mv"), .b = l("comp_ymtp_mv") }, .{ .limit = 200 }));
    try b.derived("comp_otp", l("comp").@"and"(l("otp_mk")));
    try b.derived("poly_otp", l("poly2").@"and"(l("otp_mk")));
    try b.derived("sab_otp", l("sab").@"and"(l("otp_mk")));
    try b.derived("tgate_otp", l("tgate").@"and"(l("otp_mk")));
    try b.derived("sab_otp_lv", l("sab_otp").notInteracting(l("v5_xtor")).notInteracting(l("dualgate")));
    try b.rule("O.DF.3a", row(.min_spacing, .{ .layer = l("comp_otp") }, .{ .limit = 240 }));
    try b.rule("O.DF.3a.notch", row(.notch, .{ .layer = l("comp_otp") }, .{ .limit = 240 }));
    try b.rule("O.DF.3a.corner", row(.min_width, .{ .layer = l("comp_otp").interacting(l("comp_otp").sized(5).not(l("comp_otp")).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("comp_otp")) }, .{ .limit = 5 }));
    try b.rule("O.DF.6", row(.edge_enclosure, .{ .edges = l("poly_otp").edges().insidePart(l("comp_otp")), .outer = l("comp_otp") }, .{ .limit = 220 }));
    try b.rule("O.DF.9", row(.min_area, .{ .layer = l("comp_otp") }, .{ .limit = 144400 }));
    try b.rule("O.PL.2", row(.edge_width, .{ .edges = l("poly_otp").edges().@"and"(l("tgate").edges()) }, .{ .limit = 220 }));
    try b.rule("O.PL.3a", row(.min_spacing, .{ .layer = l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")) }, .{ .limit = 180 }));
    try b.rule("O.PL.3a.notch", row(.notch, .{ .layer = l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")) }, .{ .limit = 180 }));
    try b.rule("O.PL.3a.corner", row(.min_width, .{ .layer = l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")).group().interacting(l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")).group().sized(5).not(l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")).group()).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("tgate").@"or"(l("poly2").not(l("comp")).group()).group().@"and"(l("otp_mk")).group()) }, .{ .limit = 5 }));
    try b.rule("O.PL.4", row(.enclosure_euclidean, .{ .inner = l("comp_otp"), .outer = l("poly_otp") }, .{ .limit = 140, .by_outer = false }));
    try b.rule("O.SB.2", row(.min_spacing, .{ .layer = l("sab_otp") }, .{ .limit = 280 }));
    try b.rule("O.SB.2.notch", row(.notch, .{ .layer = l("sab_otp") }, .{ .limit = 280 }));
    try b.rule("O.SB.2.corner", row(.min_width, .{ .layer = l("sab_otp").interacting(l("sab_otp").sized(5).not(l("sab_otp")).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("sab_otp")) }, .{ .limit = 5 }));
    try b.rule("O.SB.3", row(.min_spacing_diff, .{ .a = l("sab").outside(l("comp")).@"and"(l("otp_mk")), .b = l("comp").outside(l("sab")) }, .{ .limit = 90 }));
    try b.rule("O.SB.4", row(.min_spacing_diff, .{ .a = l("sab_otp"), .b = l("contact") }, .{ .limit = 30 }));
    try b.rule("O.SB.5b_LV", row(.min_spacing_diff, .{ .a = l("sab_otp_lv").outside(l("tgate")), .b = l("tgate").outside(l("sab")) }, .{ .limit = 100 }));
    try b.rule("O.SB.9", row(.enclosure_euclidean, .{ .inner = l("poly_otp"), .outer = l("sab_otp") }, .{ .limit = 100, .by_outer = false }));
    try b.rule("O.SB.11", row(.overlap, .{ .a = l("sab_otp"), .b = l("comp") }, .{ .limit = 40 }));
    try b.rule("O.SB.13_LV", row(.min_area, .{ .layer = l("sab_otp_lv") }, .{ .limit = 1488000 }));
    try b.rule("O.SB.13_MV", row(.min_area, .{ .layer = l("sab_otp").@"and"(l("v5_xtor")) }, .{ .limit = 2000000 }));
    try b.rule("O.CO.7", row(.min_spacing_diff, .{ .a = l("contact").interacting(l("comp_otp")), .b = l("tgate_otp") }, .{ .limit = 130 }));
    try b.rule("O.PL.ORT", row(.forbidden, .{ .layer = l("comp_otp").not(l("poly_otp")).group().edges().@"and"(l("tgate").edges()).group().vertical().notInteracting(l("v5_xtor")) }, .{}));
}
