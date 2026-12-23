//! The Zig twin of `pdks/gf180mcu.deck`: its `unwritten` lines. Translated from the deck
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
    try b.doc.unwritten.append(b.arena, .{ .id = "efuse.unwritten", .layers = &.{"efuse_mk"}, .what = .rules, .names = &.{ "EF.01", "EF.02", "EF.03", "EF.04a", "EF.04b", "EF.04c", "EF.04d", "EF.05", "EF.06", "EF.07", "EF.08", "EF.09", "EF.10", "EF.11", "EF.12", "EF.13", "EF.14", "EF.15", "EF.16a", "EF.16b", "EF.17", "EF.18", "EF.19", "EF.20", "EF.21", "EF.22a", "EF.22b" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "sram.unwritten", .layers = &.{"sramcore"}, .what = .rules, .names = &.{ "S.CO.3_LV", "S.CO.4_LV", "S.CO.4_MV", "S.CO.6_ii_LV", "S.DF.16_LV", "S.DF.16_MV", "S.DF.4c_LV", "S.DF.4c_MV", "S.DF.6_MV", "S.DF.7_MV", "S.DF.8_MV", "S.M1.1_LV", "S.PL.5a_MV", "S.PL.5b_MV" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "ymtp.unwritten", .layers = &.{"ymtp_mk"}, .what = .rules, .names = &.{ "Y.DF.16_LV", "Y.DF.16_MV", "Y.DF.6_MV", "Y.NW.2b_LV", "Y.NW.2b_MV", "Y.PL.1_LV", "Y.PL.1_MV", "Y.PL.2_LV", "Y.PL.2_MV", "Y.PL.4_MV", "Y.PL.5a_LV", "Y.PL.5a_MV", "Y.PL.5b_LV", "Y.PL.5b_MV" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "mcell.unwritten", .layers = &.{"mcell_feol_mk"}, .what = .rules, .names = &.{ "MC.1", "MC.2", "MC.3", "MC.4" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "otp.unwritten", .layers = &.{"otp_mk"}, .what = .rules, .names = &.{ "O.CO.7", "O.DF.3a", "O.DF.6", "O.DF.9", "O.PL.2", "O.PL.3a", "O.PL.4", "O.PL.ORT", "O.SB.11", "O.SB.13_LV", "O.SB.13_MV", "O.SB.2", "O.SB.3", "O.SB.4", "O.SB.5b_LV", "O.SB.9" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "ldmos.unwritten", .layers = &.{ "ldmos_xtor", "mvsd", "mvpsd" }, .what = .rules, .names = &.{ "MDN.1", "MDN.10a", "MDN.10b", "MDN.10c", "MDN.10d", "MDN.10ei", "MDN.10eii", "MDN.10f", "MDN.11", "MDN.12", "MDN.13a", "MDN.13b", "MDN.13c", "MDN.13d", "MDN.14", "MDN.15a", "MDN.15b", "MDN.2a", "MDN.2b", "MDN.3a", "MDN.3b", "MDN.4a", "MDN.4b", "MDN.5ai", "MDN.5aii", "MDN.5b", "MDN.5c", "MDN.6", "MDN.6a", "MDN.7", "MDN.7a", "MDN.8a", "MDN.8b", "MDN.9", "MDP.1", "MDP.10", "MDP.10a", "MDP.10b", "MDP.11", "MDP.12", "MDP.13a", "MDP.13b", "MDP.13c", "MDP.15", "MDP.16a", "MDP.16b", "MDP.1a", "MDP.2", "MDP.3", "MDP.3ai", "MDP.3aii", "MDP.3b", "MDP.3c", "MDP.3d", "MDP.4", "MDP.4a", "MDP.4b", "MDP.5", "MDP.5a", "MDP.6", "MDP.6a", "MDP.7", "MDP.8", "MDP.9a", "MDP.9b", "MDP.9c", "MDP.9d", "MDP.9ei", "MDP.9eii", "MDP.9f" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "bjt.unwritten", .layers = &.{ "drc_bjt", "lvs_bjt" }, .what = .rules, .names = &.{ "BJT.1", "BJT.2", "BJT.3", "LVS_BJT.1" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "guard_ring.unwritten", .layers = &.{"guard_ring_mk"}, .what = .rules, .names = &.{ "GR.1", "GR.11", "GR.2", "GR.3", "GR.4", "GR.6" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "slot.unwritten", .layers = &.{ "metal1_slot", "metal2_slot", "metal3_slot", "metal4_slot", "metal5_slot", "metaltop_slot" }, .what = .rules, .names = &.{ "MSLOT1.0", "MSLOT1.1", "MSLOT1.2", "MSLOT1.3", "MSLOT1.4", "MSLOT1.5", "MSLOT1.7", "MSLOT1.8", "MSLOT1.9", "MSLOT2.0", "MSLOT2.1", "MSLOT2.2", "MSLOT2.3", "MSLOT2.4", "MSLOT2.5", "MSLOT2.7", "MSLOT2.8", "MSLOT2.9", "MSLOT3.0", "MSLOT3.1", "MSLOT3.2", "MSLOT3.3", "MSLOT3.4", "MSLOT3.5", "MSLOT3.7", "MSLOT3.8", "MSLOT3.9", "MSLOT4.0", "MSLOT4.1", "MSLOT4.2", "MSLOT4.3", "MSLOT4.4", "MSLOT4.5", "MSLOT4.7", "MSLOT4.8", "MSLOT4.9", "MSLOT5.0", "MSLOT5.1", "MSLOT5.2", "MSLOT5.3", "MSLOT5.4", "MSLOT5.5", "MSLOT5.7", "MSLOT5.8", "MSLOT5.9", "MSLOT6.0", "MSLOT6.1", "MSLOT6.2", "MSLOT6.3", "MSLOT6.4", "MSLOT6.5", "MSLOT6.7", "MSLOT6.8", "MSLOT6.9" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "exclude.unwritten", .layers = &.{ "ndmy", "pmndmy" }, .what = .rules, .names = &.{ "DE.2", "DE.3", "DE.4" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "dummy_comp.unwritten", .layers = &.{"comp_dummy"}, .what = .rules, .names = &.{ "DCF.11a", "DCF.12", "DCF.1a", "DCF.1b", "DCF.2b", "DCF.4", "DCF.5", "DCF.6a", "DCF.6b", "DCF.6c", "DCF.6d", "DCF.8a" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "dummy_poly2.unwritten", .layers = &.{"poly2_dummy"}, .what = .rules, .names = &.{ "DPF.1", "DPF.11", "DPF.14", "DPF.16", "DPF.19", "DPF.2b", "DPF.4", "DPF.5", "DPF.6a", "DPF.6b", "DPF.6c", "DPF.6d", "DPF.8", "DPF.9" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "dummy_metal.unwritten", .layers = &.{ "metal1_dummy", "metal2_dummy", "metal3_dummy", "metal4_dummy", "metal5_dummy", "metaltop_dummy" }, .what = .rules, .names = &.{ "DM1.2b", "DM1.3", "DM1.8", "DM2.2b", "DM2.3", "DM2.8", "DM3.2b", "DM3.3", "DM3.8", "DM4.2b", "DM4.3", "DM4.8", "DM5.2b", "DM5.3", "DM5.8", "DM6.2b", "DM6.3", "DM6.8" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "lvs_io.unwritten", .layers = &.{"lvs_io"}, .what = .rules, .names = &.{"ESD.10"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "fuse.unwritten", .layers = &.{ "polyfuse", "fusewindow_d" }, .what = .rules, .names = &.{"the fuse and fuse-window rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unwritten", .layers = &.{ "mtpmark", "neo_ee_mk" }, .what = .rules, .names = &.{"the MTP and EEPROM rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "gate.unrecognised", .layers = &.{"gate_other"}, .what = .devices, .names = &.{ "nfet_05v0_dss", "pfet_05v0_dss", "a gate with V5_XTOR and no DUALGATE, with both implants or none, or under a resistor, ESD, SAB, fuse or diode marker" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unrecognised", .layers = &.{ "efuse_mk", "otp_mk", "mtpmark", "ymtp_mk", "neo_ee_mk", "mcell_feol_mk", "polyfuse" }, .what = .devices, .names = &.{ "efuse", "the OTP, MTP, EEPROM and memory cells", "the poly fuse" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "diode.unrecognised", .layers = &.{ "diode_other", "diode_untapped", "well_diode_mk", "mdiode", "schottky_diode", "zener" }, .what = .devices, .names = &.{ "a P+ diode in an untapped Nwell", "diode_nw2ps_*", "diode_pw2dw_*", "diode_dw2ps_*", "sc_diode", "the Zener diode" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "bjt.unrecognised", .layers = &.{ "drc_bjt", "lvs_bjt" }, .what = .devices, .names = &.{ "npn_*", "pnp_*" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "ldmos.unrecognised", .layers = &.{ "ldmos_xtor", "mvsd", "mvpsd", "lvs_drain" }, .what = .devices, .names = &.{ "nfet_10v0_asym", "pfet_10v0_asym" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "passive.unrecognised", .layers = &.{ "metal4_res", "metal5_res", "hvpolyrs", "fhres", "cap_mk", "mim_l_mk", "ind_mk" }, .what = .devices, .names = &.{ "rm4", "rm5", "the high-voltage and high-sheet poly resistors", "cap_mim_*", "the inductors" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "rf.unrecognised", .layers = &.{"lvs_rf"}, .what = .devices, .names = &.{"the RF transistors"} });
}
