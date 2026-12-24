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
    try b.doc.unwritten.append(b.arena, .{ .id = "fuse.unwritten", .layers = &.{ "polyfuse", "fusewindow_d" }, .what = .rules, .names = &.{"the fuse and fuse-window rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unwritten", .layers = &.{ "mtpmark", "neo_ee_mk" }, .what = .rules, .names = &.{"the MTP and EEPROM rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "gate.unrecognised", .layers = &.{"gate_other"}, .what = .devices, .names = &.{ "nfet_05v0_dss", "pfet_05v0_dss", "a gate with V5_XTOR and no DUALGATE, with both implants or none, or under a resistor, ESD, SAB, fuse or diode marker" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unrecognised", .layers = &.{ "efuse_mk", "otp_mk", "mtpmark", "ymtp_mk", "neo_ee_mk", "mcell_feol_mk", "polyfuse" }, .what = .devices, .names = &.{ "efuse", "the OTP, MTP, EEPROM and memory cells", "the poly fuse" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "diode.unrecognised", .layers = &.{ "diode_other", "diode_untapped", "well_diode_mk", "mdiode", "schottky_diode", "zener" }, .what = .devices, .names = &.{ "a P+ diode in an untapped Nwell", "diode_nw2ps_*", "diode_pw2dw_*", "diode_dw2ps_*", "sc_diode", "the Zener diode" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "bjt.unrecognised", .layers = &.{ "drc_bjt", "lvs_bjt" }, .what = .devices, .names = &.{ "npn_*", "pnp_*" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "ldmos.unrecognised", .layers = &.{ "ldmos_xtor", "mvsd", "mvpsd", "lvs_drain" }, .what = .devices, .names = &.{ "nfet_10v0_asym", "pfet_10v0_asym" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "passive.unrecognised", .layers = &.{ "metal4_res", "metal5_res", "hvpolyrs", "fhres", "mim_other", "ind_mk" }, .what = .devices, .names = &.{ "rm4", "rm5", "the high-voltage and high-sheet poly resistors", "a FuseTop plate without both CAP_MK and MIM_L_MK", "the inductors" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "rf.unrecognised", .layers = &.{"lvs_rf"}, .what = .devices, .names = &.{"the RF transistors"} });
}
