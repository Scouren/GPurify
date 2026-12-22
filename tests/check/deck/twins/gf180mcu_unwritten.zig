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
    try b.doc.unwritten.append(b.arena, .{ .id = "ldmos.unwritten", .layers = &.{ "ldmos_xtor", "mvsd", "mvpsd" }, .what = .rules, .names = &.{ "MDN.1", "MDN.10a", "MDN.10b", "MDN.10c", "MDN.10d", "MDN.10ei", "MDN.10eii", "MDN.10f", "MDN.11", "MDN.12", "MDN.13a", "MDN.13b", "MDN.13c", "MDN.13d", "MDN.14", "MDN.15a", "MDN.15b", "MDN.2a", "MDN.2b", "MDN.3a", "MDN.3b", "MDN.4a", "MDN.4b", "MDN.5ai", "MDN.5aii", "MDN.5b", "MDN.5c", "MDN.6", "MDN.6a", "MDN.7", "MDN.7a", "MDN.8a", "MDN.8b", "MDN.9", "MDP.1", "MDP.10", "MDP.10a", "MDP.10b", "MDP.11", "MDP.12", "MDP.13a", "MDP.13b", "MDP.13c", "MDP.15", "MDP.16a", "MDP.16b", "MDP.1a", "MDP.2", "MDP.3", "MDP.3ai", "MDP.3aii", "MDP.3b", "MDP.3c", "MDP.3d", "MDP.4", "MDP.4a", "MDP.4b", "MDP.5", "MDP.5a", "MDP.6", "MDP.6a", "MDP.7", "MDP.8", "MDP.9a", "MDP.9b", "MDP.9c", "MDP.9d", "MDP.9ei", "MDP.9eii", "MDP.9f" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "lvs_io.unwritten", .layers = &.{"lvs_io"}, .what = .rules, .names = &.{"ESD.10"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "fuse.unwritten", .layers = &.{ "polyfuse", "fusewindow_d" }, .what = .rules, .names = &.{"the fuse and fuse-window rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unwritten", .layers = &.{ "mtpmark", "neo_ee_mk" }, .what = .rules, .names = &.{"the MTP and EEPROM rules"} });
    try b.doc.unwritten.append(b.arena, .{ .id = "memory.unrecognised", .layers = &.{ "efuse_mk", "otp_mk", "mtpmark", "ymtp_mk", "neo_ee_mk", "mcell_feol_mk", "polyfuse" }, .what = .devices, .names = &.{ "efuse", "the OTP, MTP, EEPROM and memory cells", "the poly fuse" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "diode.unrecognised", .layers = &.{ "diode_mk", "well_diode_mk", "mdiode", "schottky_diode", "zener" }, .what = .devices, .names = &.{ "diode_nd2ps_*", "diode_pd2nw_*", "diode_nw2ps_*", "diode_pw2dw_*", "diode_dw2ps_*", "sc_diode", "the Zener diode" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "bjt.unrecognised", .layers = &.{ "drc_bjt", "lvs_bjt" }, .what = .devices, .names = &.{ "npn_*", "pnp_*" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "ldmos.unrecognised", .layers = &.{ "ldmos_xtor", "mvsd", "mvpsd", "lvs_drain" }, .what = .devices, .names = &.{ "nfet_10v0_asym", "pfet_10v0_asym" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "passive.unrecognised", .layers = &.{ "metal4_res", "metal5_res", "hvpolyrs", "fhres", "cap_mk", "mim_l_mk", "ind_mk" }, .what = .devices, .names = &.{ "rm4", "rm5", "the high-voltage and high-sheet poly resistors", "cap_mim_*", "the inductors" } });
    try b.doc.unwritten.append(b.arena, .{ .id = "rf.unrecognised", .layers = &.{"lvs_rf"}, .what = .devices, .names = &.{"the RF transistors"} });
}
