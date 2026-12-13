//! The `pex_reduce` statement (P32, P33): each method's spelling, its
//! units, and every refusal (docs/src/reference/deck/extraction.md,
//! Network reduction).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const deck = @import("ingest").deck;
const fx = @import("fixture.zig");

test "a pex_reduce line names one method, each at most once" {
    // Oracle: hand-derived from the statement's definition: the fraction
    // as written, 2 kΩ as 2000 Ω, 1.5 ps as 1500 fs and 0.002 ns as 2000 fs,
    // `series` alone unbounded; each misuse's message.
    var none = try fx.ok("");
    defer none.deinit();
    try testing.expectEqual(deck.Reduction{}, none.d().pex_models.reduction);
    try testing.expect(!none.d().pex_models.reduction.changesNetwork());
    var all = try fx.ok("extraction rcc coupling_halo 10\npex_reduce coupling_ratio 0.05\npex_reduce r_only\npex_reduce series max_resistance 2kohm\npex_reduce ticer 1.5ps\n");
    defer all.deinit();
    const r = all.d().pex_models.reduction;
    try testing.expectEqual(0.05, r.coupling_ratio);
    try testing.expect(r.r_only and !r.pi and r.changesNetwork());
    var pi = try fx.ok("extraction rc coupling_halo 10\npex_reduce pi\n");
    defer pi.deinit();
    try testing.expect(pi.d().pex_models.reduction.pi and !pi.d().pex_models.reduction.changesNetwork());
    try testing.expectEqual(2000.0, r.series_max_ohm.?);
    try testing.expectEqual(1500.0, r.ticer_fs.?);
    var bare = try fx.ok("pex_reduce series\npex_reduce ticer 0.002ns\n");
    defer bare.deinit();
    try testing.expect(std.math.isInf(bare.d().pex_models.reduction.series_max_ohm.?));
    try testing.expectEqual(2000.0, bare.d().pex_models.reduction.ticer_fs.?);
    const bad = [_][2][]const u8{
        .{ "pex_reduce prima\n", "unknown pex_reduce method `prima`" },
        .{ "pex_reduce coupling_ratio 1.5\n", "above 0 and below 1" },
        .{ "pex_reduce coupling_ratio 0\n", "above 0 and below 1" },
        .{ "pex_reduce ticer 1h\n", "ticer needs a time in fs, ps or ns" },
        .{ "pex_reduce ticer 0ps\n", "must be positive" },
        .{ "pex_reduce series max_resistance 0ohm\n", "max_resistance must be positive" },
        .{ "pex_reduce series max_resistance 5fF\n", "max_resistance needs" },
        .{ "pex_reduce r_only\npex_reduce r_only\n", "`pex_reduce r_only` is given twice" },
        .{ "pex_reduce ticer 1ps\npex_reduce ticer 2ps\n", "`pex_reduce ticer` is given twice" },
    };
    for (bad) |b| try fx.oneError(b[0], b[1]);
}

test "a pex_reduce method the extraction type leaves nothing for is refused" {
    // Oracle: the statement's definition: node elimination needs
    // resistance (not `c` or `cc`), a time constant or a pi model needs
    // capacitance (not `r`), a coupling ratio needs coupling (`cc`, `rcc`);
    // a pi model holds no coupling and is the nominal stack's (`rc` only,
    // no corner or sensitivity).
    try fx.malformed("extraction cc coupling_halo 10\npex_reduce ticer 1ps\n", "keeps one node per net");
    try fx.malformed("extraction c coupling_halo 10\npex_reduce r_only\n", "keeps one node per net");
    try fx.malformed("extraction r\npex_reduce pi\n", "`extraction r` keeps none");
    try fx.malformed("extraction rc coupling_halo 10\npex_reduce coupling_ratio 0.1\n", "keeps no coupling");
    try fx.malformed("extraction rcc coupling_halo 10\npex_reduce pi\n", "it needs `extraction rc`, not `rcc`");
    const stack = "connect conductors [met1]\npex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um tc1 3e-3/K tc2 1e-6/K2\ntemperature 25C nominal 25C\n";
    try fx.malformed(stack ++ "extraction rc coupling_halo 10\npex_reduce pi\ncorner hot temperature 125C\n", "for the nominal stack only");
    try fx.malformed(stack ++ "extraction rc coupling_halo 10\npex_reduce pi\nsensitivity met1 width step 20nm\n", "for the nominal stack only");
    var fine = try fx.ok("extraction r\npex_reduce r_only\npex_reduce series\n");
    defer fine.deinit();
}
