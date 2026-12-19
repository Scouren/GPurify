//! The process-effect statements (`pex_etch`, `pex_sheet`, `pex_density`,
//! `pex_colour`, `pex_profile`, `pex_via`; reports P10, P11, P12) read,
//! print and refuse as docs/src/reference/deck/extraction.md (Process
//! effects) states. New.
//!
//! Oracle: round trip (`compile(print(d))` prints the same text and holds
//! the same effect rows) and each stored value against the deck line,
//! converted by hand to nm, nm², Ω or µA; the refusals against the doc's
//! list.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const deck = check.deck;
const gpa = testing.allocator;
const common = @import("common.zig");

const text =
    \\grid 1nm
    \\layer met1 = gds(68, 20)
    \\layer met2 = gds(69, 20)
    \\layer via1 = gds(68, 44)
    \\layer mask_a = gds(68, 101)
    \\layer mask_b = gds(68, 102)
    \\connect conductors [met1, met2]
    \\connect via via1 [met1, met2]
    \\pex met1 thickness 360nm height 1376nm sheet 0.125ohm dielectric 3.9 area_cap 25.8aF/um2 fringe_cap 40.5aF/um
    \\pex_etch met1 widths [100nm, 1um] spacings [100nm, 1um] values [-10nm, -5nm, 4nm, 2nm]
    \\pex_density met1 window 50um thickness [(0.2, 380nm), (0.8, 340nm)]
    \\pex_profile met1 sidewall 85 air_gap 20nm
    \\pex_sheet met2 widths [100nm] spacings [100nm, 200nm] values [0.2ohm, 0.15ohm]
    \\pex_colour met1 masks [mask_a, mask_b] sheet [0.12ohm, 0.13ohm] shift 2nm -3nm
    \\pex_profile met2 damage 5nm damage_k 6.5
    \\pex_via via1 area [(0.01um2, 4ohm), (0.04um2, 1ohm)] coverage [(0.5, 1.5), (1, 1)] current [(1mA, 1), (10mA, 1.2)]
    \\
;

test "process effects read, survive printing and keep their values" {
    // Oracle: the values below are the deck line in engine units by hand
    // (1um = 1000 nm, 0.01um2 = 1e4 nm2, 1mA = 1000 uA), and the printed
    // deck compiles back to the same rows.
    var c = try common.compileText(text, 1000);
    defer c.deinit();
    try common.assertRoundTrip("process effects", &c);
    const m = &c.cd.deck.pex_models;
    var why: []const u8 = "";
    var back = try common.compileText(try deck.source.print(c.arena.allocator(), &c.cd, &c.strings, &why), 1000);
    defer back.deinit();
    try testing.expectEqualDeep(m.effects.items, back.cd.deck.pex_models.effects.items);
    try testing.expectEqualDeep(m.via_effects.items, back.cd.deck.pex_models.via_effects.items);
    try testing.expectEqual(@as(usize, 6), m.effects.items.len);
    const etch = m.effects.items[0].effect.etch;
    try testing.expectEqualSlices(f64, &.{ 100, 1000 }, etch.widths_nm);
    try testing.expectEqualSlices(f64, &.{ -10, -5, 4, 2 }, etch.values);
    const dens = m.effects.items[1].effect.density;
    try testing.expectEqual(50_000.0, dens.window_nm);
    try testing.expectEqual([2]f64{ 0.8, 340 }, dens.points[1]);
    const prof = m.effects.items[2].effect.profile;
    try testing.expectEqual(85.0, prof.sidewall_deg);
    try testing.expectEqual(20.0, prof.air_gap_nm);
    try testing.expectEqualSlices(f64, &.{ 0.2, 0.15 }, m.effects.items[3].effect.sheet.values);
    const col = m.effects.items[4].effect.colour;
    try testing.expectEqualStrings("mask_b", col.masks[1]);
    try testing.expectEqual([2]f64{ 2, -3 }, col.shift_nm);
    try testing.expectEqual(6.5, m.effects.items[5].effect.profile.damage_k);
    const via = m.via_effects.items[0];
    try testing.expectEqual([2]f64{ 10_000, 4 }, via.area.?[0]);
    try testing.expectEqual([2]f64{ 0.5, 1.5 }, via.coverage.?[0]);
    try testing.expectEqual([2]f64{ 10_000, 1.2 }, via.current.?[1]);
}

test "process effects refuse what the doc refuses" {
    // Oracle: docs/src/reference/deck/extraction.md (Process effects): a
    // layer that is no conductor, an undeclared mask, a second line of one
    // kind, both pex_sheet and pex_colour on a layer, a grid out of order,
    // a value count off, a non-positive sheet, a density out of 0..1, a
    // damaged sloped wall, damage without damage_k, a via on a non-cut, a
    // coverage above 1, an empty pex_via.
    const swaps = [_][2][]const u8{
        .{ "pex_etch met1", "pex_etch mask_a" },
        .{ "masks [mask_a, mask_b]", "masks [mask_a, mask_c]" },
        .{ "masks [mask_a, mask_b]", "masks [mask_a, mask_a]" },
        .{ "pex_profile met2", "pex_profile met1" },
        .{ "pex_colour met1", "pex_colour met2" },
        .{ "widths [100nm, 1um]", "widths [1um, 100nm]" },
        .{ "values [-10nm, -5nm, 4nm, 2nm]", "values [-10nm, -5nm, 4nm]" },
        .{ "values [0.2ohm, 0.15ohm]", "values [0.2ohm, 0ohm]" },
        .{ "(0.8, 340nm)", "(1.2, 340nm)" },
        .{ "damage 5nm damage_k 6.5", "sidewall 80 damage 5nm damage_k 6.5" },
        .{ " damage_k 6.5", "" },
        .{ "pex_via via1", "pex_via met1" },
        .{ "(1, 1)]", "(1.5, 1)]" },
        .{ "pex_via via1 area [(0.01um2, 4ohm), (0.04um2, 1ohm)] coverage [(0.5, 1.5), (1, 1)] current [(1mA, 1), (10mA, 1.2)]", "pex_via via1" },
        .{ "window 50um", "window 0um" },
        .{ "values [-10nm", "values [-10ohm" },
    };
    for (swaps) |s| {
        const swapped = try std.mem.replaceOwned(u8, gpa, text, s[0], s[1]);
        defer gpa.free(swapped);
        if (!common.refused(swapped)) {
            std.debug.print("accepted: {s} -> {s}\n", .{ s[0], s[1] });
            return error.TestExpectedRefusal;
        }
    }
    // The unchanged deck is accepted, so each refusal is the swap's.
    try testing.expect(!common.refused(text));
}
