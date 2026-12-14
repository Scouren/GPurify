//! The `pex_reduce` statement (P32, P33): each method's spelling, its
//! units, and every refusal (docs/src/reference/deck/extraction.md,
//! Network reduction); `pex_select` and `pex_exclude` (P34); `pex_scale`
//! (P38).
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

test "pex_select keeps names and active as written; pex_exclude names a declared marker once" {
    // Oracle: the statements' definitions: `nets` lines append in order,
    // `active` sets a flag, either alone selects; a marker must be a
    // declared layer, named once; each misuse's message.
    var none = try fx.ok("");
    defer none.deinit();
    try testing.expect(!none.d().pex_models.select.any());
    var some = try fx.ok("pex_select nets \"A\" \"B\"\npex_select nets \"C\"\npex_select active\npex_exclude met2\npex_exclude met3\n");
    defer some.deinit();
    const m = some.d().pex_models;
    try testing.expect(m.select.any() and m.select.active);
    try testing.expectEqual(3, m.select.nets.items.len);
    try testing.expectEqualStrings("C", m.select.nets.items[2]);
    try testing.expectEqualStrings("met3", m.exclude.items[1]);
    var active = try fx.ok("pex_select active\n");
    defer active.deinit();
    try testing.expect(active.d().pex_models.select.any());
    try fx.oneError("pex_select\n", "nets or active");
    try fx.oneError("pex_select all\n", "unknown pex_select form `all`");
    try fx.oneError("pex_select nets\n", "names one or more nets in quotes");
    try fx.oneError("pex_select nets \"\"\n", "a net name is not empty");
    try fx.oneError("pex_select active \"A\"\n", "takes nothing after it");
    try fx.oneError("pex_exclude met2\npex_exclude met2\n", "pex_exclude met2 is stated twice");
    try fx.oneError("pex_exclude nowhere\n", "nowhere");
}

test "pex_partial is a bare statement, stated at most once" {
    // Oracle: the statement's definition: absent it is off, present on;
    // a second line or a word after it is refused with its message.
    var none = try fx.ok("");
    defer none.deinit();
    try testing.expect(!none.d().pex_models.partial);
    var on = try fx.ok("pex_partial\n");
    defer on.deinit();
    try testing.expect(on.d().pex_models.partial);
    try fx.oneError("pex_partial\npex_partial\n", "pex_partial is stated twice");
    try fx.oneError("pex_partial yes\n", "pex_partial takes nothing after it");
}

test "pex_scale states factors once each, positive, and optional nets" {
    // Oracle: the statement's definition: unstated factors are 1, lines
    // keep their order, nets as written; each misuse's message.
    var two = try fx.ok("pex_scale resistance 1.1 coupling 0.5\npex_scale capacitance 2 nets \"A\" \"B\"\n");
    defer two.deinit();
    const rows = two.d().pex_models.scale.items;
    try testing.expectEqual(2, rows.len);
    try testing.expectEqualSlices(f64, &.{ 1.1, 1, 0.5, 1 }, &rows[0].factors);
    try testing.expectEqual(0, rows[0].nets.len);
    try testing.expectEqualSlices(f64, &.{ 1, 2, 1, 1 }, &rows[1].factors);
    try testing.expectEqualStrings("B", rows[1].nets[1]);
    try fx.oneError("pex_scale\n", "at least one factor");
    try fx.oneError("pex_scale nets \"A\"\n", "at least one factor");
    try fx.oneError("pex_scale speed 2\n", "unknown pex_scale key `speed`");
    try fx.oneError("pex_scale resistance 0\n", "a pex_scale factor is positive");
    try fx.oneError("pex_scale resistance 2 resistance 3\n", "pex_scale states resistance twice");
    try fx.oneError("pex_scale resistance 2 nets\n", "nets names one or more nets in quotes");
}
