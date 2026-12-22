//! The Zig twin of `pdks/gf180mcu.deck`: the layers of the foundry's list
//! no rule of the deck reads. Translated from the deck
//! text by a reader independent of the parser (a line-by-line rewrite of the
//! statements, layer lists written out). Part 1 calls it where the deck states them;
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
    try b.layer("efuse_mk", .{ 80, 5 });
    try b.layer("sramcore", .{ 108, 5 });
    try b.layer("mtpmark", .{ 122, 5 });
    try b.layer("ymtp_mk", .{ 86, 17 });
    try b.layer("neo_ee_mk", .{ 88, 17 });
    try b.layer("mcell_feol_mk", .{ 11, 17 });
    try b.layer("polyfuse", .{ 220, 0 });
    try b.layer("fusewindow_d", .{ 96, 1 });
    try b.layer("diode_mk", .{ 115, 5 });
    try b.layer("well_diode_mk", .{ 153, 51 });
    try b.layer("mdiode", .{ 116, 5 });
    try b.layer("schottky_diode", .{ 241, 0 });
    try b.layer("zener", .{ 178, 0 });
    try b.layer("lvs_bjt", .{ 118, 5 });
    try b.layer("mim_l_mk", .{ 117, 10 });
    try b.layer("ind_mk", .{ 151, 5 });
    try b.layer("lvs_rf", .{ 100, 5 });
    try b.layer("lvs_drain", .{ 100, 7 });
    try b.layer("hvpolyrs", .{ 123, 5 });
    try b.layer("fhres", .{ 227, 0 });
    try b.layer("metal4_res", .{ 110, 14 });
    try b.layer("metal5_res", .{ 110, 15 });
    try b.layer("lvs_io", .{ 119, 5 });
    try b.layer("guard_ring_mk", .{ 167, 5 });
    try b.layer("latchup_mk", .{ 137, 5 });
    try b.layer("comp_dummy", .{ 22, 4 });
    try b.layer("ndmy", .{ 111, 5 });
    try b.layer("pmndmy", .{ 152, 5 });
    try b.layer("metal1_slot", .{ 34, 3 });
    try b.layer("metal2_slot", .{ 36, 3 });
    try b.layer("metal3_slot", .{ 42, 3 });
    try b.layer("metal4_slot", .{ 46, 3 });
    try b.layer("metal5_slot", .{ 81, 3 });
    try b.layer("metaltop_slot", .{ 53, 3 });
    try b.layer("pr_bndry", .{ 0, 0 });
    try b.layer("border", .{ 63, 0 });
    try b.layer("probe_mk", .{ 13, 17 });
    try b.layer("opc_drc", .{ 124, 5 });
    try b.layer("dev_wf_mk", .{ 128, 17 });
    try b.layer("metal1_blk", .{ 34, 5 });
    try b.layer("metal2_blk", .{ 36, 5 });
    try b.layer("metal3_blk", .{ 42, 5 });
    try b.layer("metal4_blk", .{ 46, 5 });
    try b.layer("metal5_blk", .{ 81, 5 });
    try b.layer("metaltop_blk", .{ 53, 5 });
    try b.layer("ubmpperi", .{ 183, 0 });
    try b.layer("ubmparray", .{ 184, 0 });
    try b.layer("ubmeplate", .{ 185, 0 });
    try b.ignore(.{ 63, 63 });
}
