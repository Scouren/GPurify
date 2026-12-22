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
}
