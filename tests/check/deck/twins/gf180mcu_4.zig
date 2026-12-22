//! The Zig twin of `pdks/gf180mcu.deck`: part 4, in statement order. Translated from the deck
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

/// Part 4 of the deck's statements.
pub fn build(b: *DeckBuilder) Allocator.Error!void {
    @setEvalBranchQuota(1_000_000);
    try b.derived("mdn_mk", l("ldmos_xtor").@"and"(l("dualgate")));
    try b.derived("mdn_poly", l("poly2").@"and"(l("dualgate")).@"and"(l("ldmos_xtor").interacting(l("mvsd"))));
    try b.derived("mdn_gate", l("poly2").@"and"(l("mdn_mk")).@"and"(l("ncomp")));
    try b.derived("mdn_ch", l("mdn_gate").not(l("mvsd")));
    try b.derived("mdn_source", l("ncomp").interacting(l("poly2").@"and"(l("mdn_mk")).@"and"(l("mvsd"))).not(l("poly2")));
    try b.derived("mdn_drain", l("ncomp").@"and"(l("mdn_mk")).group().inside(l("mvsd")));
    try b.derived("mdn_mvsd", l("mvsd").@"and"(l("mdn_mk")));
    try b.derived("mdn_ptap", l("pcomp").@"and"(l("mdn_mk")));
    try b.derived("mdn_group", l("ncomp").@"and"(l("mdn_mk")).group().interacting(l("mvsd")).sized(360).sized(-360).extents());
    try b.derived("mdn_single", l("mdn_mvsd").covering(l("ncomp").notInteracting(l("poly2"))).interactingCount(l("ncomp"), 2, 2));
    try b.derived("mvsd_sd", l("sd").@"and"(l("nplus")).@"and"(l("mvsd")));
    try b.derived("mvsd_one", l("mvsd").interactingCount(l("mvsd_sd"), 1, 1));
    try b.derived("mvsd_net", l("mvsd_one").@"or"(l("mvsd_sd").@"and"(l("mvsd_one")).group()));
    try b.derived("mdn_comp", l("ncomp").interacting(l("mdn_poly")));
    try b.derived("mdn_end", l("mdn_comp").edges().notInteracting(l("poly2")).extended(0, 0, 5, 5));
    try b.derived("mdn_long", l("mdn_comp").edges().interacting(l("mdn_end")).interacting(l("mdn_poly")));
    try b.derived("mdn_far", l("mdn_comp").edges().interacting(l("mvsd")).notInteracting(l("mdn_comp").not(l("mvsd"))));
    try b.derived("mdn_field", l("mdn_poly").edges().interacting(l("mdn_far").extended(0, 0, 1000, 0)));
    try b.derived("mdn_src_side", l("mdn_ch").edges().insidePart(l("ncomp")).notInteracting(l("mvsd")).extended(0, 0, 0, 20000));
    try b.rule("MDN.1", row(.min_width, .{ .layer = l("mvsd") }, .{ .limit = 1000 }));
    try b.rule("MDN.2a", row(.net_spacing, .{ .layer = l("mvsd_net") }, .{ .same_net = true, .limit = 1000 }));
    try b.rule("MDN.2a.notch", row(.notch, .{ .layer = l("mvsd") }, .{ .limit = 1000 }));
    try b.rule("MDN.2b", row(.net_spacing, .{ .layer = l("mvsd_net") }, .{ .same_net = false, .limit = 2000 }));
    try b.rule("MDN.2b.own", row(.min_spacing_diff, .{ .a = l("mvsd").not(l("mvsd_net")), .b = l("mvsd_net") }, .{ .limit = 2000 }));
    try b.rule("MDN.2b.owns", row(.min_spacing, .{ .layer = l("mvsd").not(l("mvsd_net")) }, .{ .limit = 2000 }));
    try b.rule("MDN.2b.corner", row(.min_width, .{ .layer = l("mvsd").interacting(l("mvsd").sized(5).not(l("mvsd")).group().withWidth(&.{.{ .below = 5 }})).sized(10).not(l("mvsd")) }, .{ .limit = 5 }));
    try b.rule("MDN.3a", row(.enclosure_euclidean, .{ .inner = l("mvsd"), .outer = l("mdn_gate") }, .{ .limit = 600, .by_outer = false }));
    try b.rule("MDN.3b", row(.forbidden, .{ .layer = l("mdn_ch").interacting(l("mdn_src_side")).not(l("mdn_src_side")) }, .{}));
    try b.rule("MDN.4a", row(.edge_width, .{ .edges = l("mdn_ch").edges().@"and"(l("ncomp").edges()) }, .{ .limit = 4000 }));
    try b.rule("MDN.4b", row(.forbidden, .{ .layer = l("mdn_ch").edges().@"and"(l("ncomp").edges()).group().extended(0, 0, 0, 50005).inside(l("mdn_ch")) }, .{}));
    try b.rule("MDN.5ai", row(.min_spacing_diff, .{ .a = l("mdn_ptap").notInteracting(l("ncomp")), .b = l("mvsd") }, .{ .limit = 1000 }));
    try b.rule("MDN.5aii", row(.min_spacing_diff, .{ .a = l("mdn_ptap").interacting(l("ncomp")), .b = l("mvsd") }, .{ .limit = 920 }));
    try b.rule("MDN.5b", row(.min_spacing_diff, .{ .a = l("mdn_source"), .b = l("mdn_ptap").notInteracting(l("mdn_source")) }, .{ .limit = 400 }));
    try b.rule("MDN.5b.on", row(.forbidden, .{ .layer = l("mdn_source").@"and"(l("mdn_ptap")) }, .{}));
    try b.rule("MDN.5b.butt", row(.notch, .{ .layer = l("mdn_source").@"or"(l("mdn_ptap")).group().interacting(l("mdn_source")) }, .{ .limit = 400 }));
    try b.rule("MDN.5c", row(.forbidden, .{ .layer = l("mdn_group").interacting(l("pcomp").holes()).edges().horizontal().extended(0, 0, 15000, 0).notInteracting(l("pcomp")) }, .{}));
    try b.rule("MDN.5c.v", row(.forbidden, .{ .layer = l("mdn_group").interacting(l("pcomp").holes()).edges().vertical().extended(0, 0, 15000, 0).notInteracting(l("pcomp")) }, .{}));
    try b.rule("MDN.6", row(.forbidden, .{ .layer = l("ncomp").@"or"(l("poly2")).@"or"(l("mvsd")).group().@"and"(l("ldmos_xtor")).not(l("dualgate")) }, .{}));
    try b.rule("MDN.6a", row(.min_enclosure, .{ .inner = l("ncomp").@"and"(l("ldmos_xtor")), .outer = l("dualgate") }, .{ .limit = 500 }));
    try b.rule("MDN.7", row(.forbidden, .{ .layer = l("ncomp").interacting(l("mvsd")).not(l("poly2")).not(l("mvsd")).group().@"or"(l("ngate").interacting(l("mvsd")).not(l("mvsd")).group()).@"or"(l("ncomp").@"and"(l("mvsd")).group()).group().@"and"(l("dualgate")).not(l("ldmos_xtor")) }, .{}));
    try b.rule("MDN.7a", row(.forbidden, .{ .layer = l("dualgate").overlapping(l("ldmos_xtor")).@"or"(l("dualgate").@"and"(l("mvsd")).group()).group().not(l("ldmos_xtor")) }, .{}));
    try b.rule("MDN.8a", row(.min_spacing_diff, .{ .a = l("mvsd"), .b = l("nwell") }, .{ .limit = 1000 }));
    try b.rule("MDN.8b", row(.net_spacing, .{ .layer = l("mvsd_net"), .other = l("nwell_con") }, .{ .same_net = false, .limit = 2000 }));
    try b.rule("MDN.8b.own", row(.min_spacing_diff, .{ .a = l("mvsd").not(l("mvsd_net")), .b = l("nwell") }, .{ .limit = 2000 }));
    try b.rule("MDN.9", row(.min_spacing_diff, .{ .a = l("mdn_mvsd"), .b = l("ncomp").notInteracting(l("mvsd")) }, .{ .limit = 4000 }));
    try b.rule("MDN.10a", row(.min_width, .{ .layer = l("mdn_poly") }, .{ .limit = 1200 }));
    try b.rule("MDN.10b", row(.edge_enclosure, .{ .edges = l("mdn_long").insidePart(l("mdn_poly")), .outer = l("mdn_poly") }, .{ .limit = 400 }));
    try b.rule("MDN.10b.on", row(.forbidden, .{ .layer = l("mdn_long").@"and"(l("mdn_poly").edges()) }, .{}));
    try b.rule("MDN.10c", row(.edge_enclosure, .{ .edges = l("mdn_far"), .outer = l("mdn_poly") }, .{ .limit = 200 }));
    try b.rule("MDN.10c.max", row(.forbidden, .{ .layer = l("mdn_far").extended(0, 0, 300, 0).@"and"(l("mdn_poly")).group().not(l("mdn_far").extended(0, 0, 200, 0)) }, .{}));
    try b.rule("MDN.10d", row(.min_spacing_diff, .{ .a = l("mdn_drain"), .b = l("mdn_poly") }, .{ .limit = 160 }));
    try b.rule("MDN.10d.max", row(.forbidden, .{ .layer = l("mdn_group").not(l("ncomp")).not(l("poly2")).not(l("mdn_field").extended(0, 0, 160, 0).@"and"(l("mdn_far").extended(0, 0, 1000, 0)).group()).group().inside(l("mvsd")) }, .{}));
    try b.rule("MDN.10ei", row(.min_spacing_diff, .{ .a = l("mdn_poly"), .b = l("pcomp").notInteracting(l("ncomp")) }, .{ .limit = 400 }));
    try b.rule("MDN.10eii", row(.min_spacing_diff, .{ .a = l("mdn_poly"), .b = l("pcomp").interacting(l("ncomp")) }, .{ .limit = 320 }));
    try b.rule("MDN.10f", row(.forbidden, .{ .layer = l("mdn_poly").not(l("nplus")).group().interactingCount(l("mdn_poly").@"and"(l("nplus")), 2, null) }, .{}));
    try b.rule("MDN.10f.out", row(.forbidden, .{ .layer = l("poly2").@"and"(l("ldmos_xtor")).group().interacting(l("poly2").not(l("ldmos_xtor"))) }, .{}));
    try b.rule("MDN.11", row(.min_width, .{ .layer = l("mdn_gate").@"and"(l("mvsd")) }, .{ .limit = 400 }));
    try b.rule("MDN.11.max", row(.forbidden, .{ .layer = l("mdn_gate").@"and"(l("mvsd")).group().sized(-200) }, .{}));
    try b.rule("MDN.11.drain", row(.forbidden, .{ .layer = l("mdn_mvsd").notCovering(l("ncomp").notInteracting(l("poly2"))) }, .{}));
    try b.rule("MDN.11.out", row(.forbidden, .{ .layer = l("mvsd").covering(l("ncomp")).outside(l("tgate")).@"and"(l("mdn_mk")) }, .{}));
    try b.rule("MDN.12", row(.min_enclosure, .{ .inner = l("mdn_drain").notInteracting(l("poly2")), .outer = l("mdn_mvsd") }, .{ .limit = 500 }));
    try b.rule("MDN.12.out", row(.forbidden, .{ .layer = l("mdn_mvsd").notCovering(l("ncomp").notInteracting(l("poly2"))) }, .{}));
    try b.rule("MDN.13a", row(.forbidden, .{ .layer = l("mdn_ch").edges().withLength(&.{.{ .above = 50000 }}) }, .{}));
    try b.rule("MDN.13b", row(.forbidden, .{ .layer = l("mdn_ch").notInteractingCount(l("mdn_source"), 1, 1).@"or"(l("mdn_ch").notInteractingCount(l("mvsd"), 1, 1)).@"or"(l("mdn_source").interacting(l("mvsd"))) }, .{}));
    try b.derived("mdn_shared", l("mdn_source").interactingCount(l("mdn_ch"), 2, 2).@"or"(l("mdn_source").interacting(l("pcomp").interactingCount(l("mdn_source"), 2, 2))));
    try b.rule("MDN.13c", row(.forbidden, .{ .layer = l("mvsd").covering(l("ncomp").notInteracting(l("poly2"))).interactingCount(l("ncomp"), 2, 2).interacting(l("mdn_ch").interacting(l("mdn_shared"))) }, .{}));
    try b.rule("MDN.13d", row(.forbidden, .{ .layer = l("pcomp").holes().interactingCount(l("mdn_single").inside(l("pcomp").holes()), 2, null) }, .{}));
    try b.rule("MDN.13d.multi", row(.forbidden, .{ .layer = l("pcomp").holes().covering(l("mdn_single")).covering(l("mdn_mvsd").covering(l("ncomp").notInteracting(l("poly2"))).interactingCount(l("ncomp"), 3, 3)) }, .{}));
    try b.rule("MDN.13d.butt", row(.forbidden, .{ .layer = l("mdn_source").sized(1000).sized(-1000).extents().not(l("pcomp")).group().interactingCount(l("mdn_ch"), 2, 2) }, .{}));
    try b.rule("MDN.14", row(.min_spacing_diff, .{ .a = l("mvsd"), .b = l("dnwell") }, .{ .limit = 6000 }));
    try b.rule("MDN.15a", row(.min_width, .{ .layer = l("comp").@"and"(l("mdn_mvsd")) }, .{ .limit = 220 }));
    try b.rule("MDN.15b", row(.forbidden, .{ .layer = l("contact").interacting(l("ncomp").@"and"(l("mdn_mvsd"))).not(l("ncomp").@"and"(l("mvsd")).group()) }, .{}));
}
