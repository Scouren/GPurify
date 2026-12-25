//! The Zig twin of `pdks/ihp_sg13g2.deck`: its `unwritten` lines. Translated from the deck
//! text by a reader independent of the parser (a line-by-line rewrite of the
//! statements, layer lists written out). The last part calls it;
//! tests/check/deck/twins.zig holds it to the parsed text.
//!
//! Contents:
//! - `pub fn build(b: *DeckBuilder) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const check = @import("check");
const DeckBuilder = check.deck.DeckBuilder;

/// The deck's statements named above.
pub fn build(b: *DeckBuilder) Allocator.Error!void {
    try b.doc.unwritten.append(b.arena, .{ .id = "digibnd.unwritten", .layers = &.{"digibnd_drawing0"}, .what = .rules, .names = &.{"the DigiBnd rules: IHP's deck reads the layer from 16/0 alone"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "npn.unwritten", .layers = &.{ "nldb", "pldb", "emwind3", "emwihv3", "redbulay", "colopen", "inldpwl", "nbulaycut" }, .what = .rules, .names = &.{"the rules of the mask each draws"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "bump.unwritten", .layers = &.{"passiv_pdl"}, .what = .rules, .names = &.{"the rules of a Passiv for the pad's redistribution layer"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "seal.unwritten", .layers = &.{"edgeseal_bound"}, .what = .rules, .names = &.{"the seal-ring density rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "tsv.unwritten", .layers = &.{ "backmetal1", "backmetal1_mask", "backmetal1_filler", "backmetal1_slit", "backmetal1_opc", "backpassiv", "intbondvia", "intbondmet", "devbondvia", "devbondmet", "devtrench", "redist", "deepvia" }, .what = .rules, .names = &.{ "TSV_G.*", "the backside and bonding rules" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "mask.unwritten", .layers = &.{ "activ_opc", "activ_iopc", "biwind_opc", "gatpoly_opc", "gatpoly_iopc", "cont_opc", "metal1_mask", "metal1_opc", "metal2_mask", "metal2_opc", "metal3_mask", "metal3_opc", "emwind_opc", "metal4_mask", "metal4_opc", "metal5_mask", "metal5_opc", "topmetal1_mask", "topmetal2_mask" }, .what = .rules, .names = &.{"the rules of the mask each draws"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "implant.unwritten", .layers = &.{ "pwell", "ic", "nldd", "pldd", "next", "pext", "nexthv", "pexthv", "isonwell" }, .what = .rules, .names = &.{"the rules of a generated well or implant drawn by hand"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "module.unwritten", .layers = &.{ "graphbot", "graphtop", "antvia1", "antmetal2", "graphcont", "siwg", "siwg_filler", "sigrating", "singrating", "graphpas", "graphpad", "graphmetal1", "graphmetal1_filler", "graphmetal1_slit", "graphmetal1_opc", "graphmet1l", "graphmet1l_filler", "graphmet1l_slit", "graphmet1l_opc", "graphgate", "sinwg", "sinwg_filler", "mempad", "antmetal1", "snsring", "sensor", "snsarms", "snscmosvia", "flm", "hafniumox", "memvia", "rfmem", "snsbotvia", "snstopvia", "fgetch", "ctrgat", "fgimp", "alcustop", "exchange0", "exchange1", "exchange2", "exchange3", "exchange4" }, .what = .rules, .names = &.{"the rules of each process module"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "gate.unrecognised", .layers = &.{"gate_other"}, .what = .devices, .names = &.{ "scr1", "SVaricap", "a gate under a marker or an implant that makes it no transistor" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "npn.unrecognised", .layers = &.{ "trans", "nldb", "emwind", "pldb", "emwind3", "emwihv3", "redbulay", "colopen", "inldpwl", "nbulaycut", "emwihv" }, .what = .devices, .names = &.{ "npn13G2", "npn13G2L", "npn13G2V" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "diode.unrecognised", .layers = &.{ "diode_other", "esd_other" }, .what = .devices, .names = &.{ "schottky_nbl1", "the isolated diodes", "an ESD diode of neither one emitter nor two" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "poly_res.unrecognised", .layers = &.{"rbody_other"}, .what = .devices, .names = &.{"a PolyRes body without EXTBlock, or whose implants make it none of rsil, rppd and rhigh"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "mim.unrecognised", .layers = &.{"mim_rf"}, .what = .devices, .names = &.{"rfcmim"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "tap.unrecognised", .layers = &.{ "ntap1", "ptap1" }, .what = .devices, .names = &.{ "ntap1", "ptap1" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "metal_res.unrecognised", .layers = &.{ "metal1_res", "metal2_res", "backmetal1_res", "metal3_res", "metal4_res", "metal5_res", "topmetal1_res", "topmetal2_res", "thinfilmres" }, .what = .devices, .names = &.{ "res_metal1 to res_topmetal2", "the thin-film resistor" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "probe.unrecognised", .layers = &.{ "metal1_iprobe", "metal1_diffprb", "metal2_iprobe", "metal2_diffprb", "backmetal1_iprobe", "backmetal1_diffprb", "metal3_iprobe", "metal3_diffprb", "metal4_iprobe", "metal4_diffprb", "metal5_iprobe", "metal5_diffprb", "recog_iprobe", "recog_diffprb", "topmetal1_iprobe", "topmetal1_diffprb", "topmetal2_iprobe", "topmetal2_diffprb" }, .what = .devices, .names = &.{ "iprobe", "diffprb" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "special.unrecognised", .layers = &.{ "activ_lvs", "fbe", "digisub", "memcap", "varicap", "smos", "recog", "recog_tsv", "recog_pillar", "recog_sbump", "recog_otp", "recog_pdiode", "recog_mom", "recog_momf", "recog_pcm", "ind", "radhard" }, .what = .devices, .names = &.{ "SVaricap", "the inductors", "the OTP cell", "the MoM capacitors", "the photodiode", "the memory cells", "the isolated digital substrate" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "norcx.unrecognised", .layers = &.{ "activ_noqrc", "gatpoly_noqrc", "metal1_noqrc", "metal2_noqrc", "backmetal1_noqrc", "metal3_noqrc", "metal4_noqrc", "metal5_noqrc", "topmetal1_noqrc", "topmetal2_noqrc", "norcx", "norcx_m2m3", "norcx_m2m4", "norcx_m2m5", "norcx_m2tm1", "norcx_m2tm2", "norcx_m3m4", "norcx_m3m5", "norcx_m3tm1", "norcx_m3tm2", "norcx_m4m5", "norcx_m4tm1", "norcx_m4tm2", "norcx_m5tm1", "norcx_m5tm2", "norcx_tm1tm2", "norcx_m1sub", "norcx_m2sub", "norcx_m3sub", "norcx_m4sub", "norcx_m5sub", "norcx_tm1sub", "norcx_tm2sub" }, .what = .devices, .names = &.{"the areas extraction leaves out: their parasitics are written all the same"} });
}
