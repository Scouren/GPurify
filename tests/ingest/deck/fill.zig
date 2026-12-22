//! `fill` lines (catalog FLOW-007): every key reads to its row, the line
//! prints back to text that reads to the same row, and every value out of
//! its range is refused with its code where it is written
//! (docs/src/reference/deck/fill-and-enhance.md, Density fill).

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const deck = ingest.deck;
const Code = deck.Code;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

/// The layers and stack a timing-aware line needs, after the fixture's header.
const stack =
    \\layer fill1 = gds(68, 28)
    \\layer m1all = met1 or fill1
    \\connect conductors [met1, met2]
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex met2 thickness 200nm height 1500nm sheet 0.1ohm dielectric 4 area_cap 30aF/um2 fringe_cap 40aF/um
    \\extraction rcc coupling_halo 10
    \\
;

/// Every optional key of a `fill` line.
const every_key = stack ++
    \\fill fill1 for m1all size [2um, 1um, 500nm] space 500nm keep 1um avoid [met1, met2] keep_by [(met2, 2um)] stagger 750nm cover_density 0.4 density_balance 10% density_cmp 0.2 critical "CLK*" critical_keep 3um max_coupling 0.5fF
    \\
;

/// The keys of multi-patterning-aware and of grounded fill, one line each.
const mask_and_ground = stack ++
    \\layer fill2 = gds(68, 29)
    \\layer met1_a = met1.lele(mask: 1, space: 300nm)
    \\layer met1_b = met1.lele(mask: 2, space: 300nm)
    \\layer tie_cut = gds(68, 44)
    \\connect conductors [m1all]
    \\connect via tie_cut [m1all, met2]
    \\fill fill1 for m1all size 1um space 500nm keep 1um avoid [met1] masks [(met1_a, fill1), (met1_b, fill2)] mask_space 400nm
    \\fill fill1 for m1all size 1um space 500nm keep 1um avoid [met1] ground "VSS*" tie tie_cut tie_size 200nm tie_enclosure 50nm tie_space 250nm link 300nm
    \\
;

// ---- private ----

/// `body` is refused with `code` exactly at the `nth` (from 0) `needle`
/// after the fixture's header and the stack.
fn coded(body: []const u8, code: Code, needle: []const u8, nth: usize) !void {
    const text = try std.mem.concat(gpa, u8, &.{ fx.head, stack, body });
    defer gpa.free(text);
    var o = try fx.runText(text);
    defer o.deinit();
    var at = fx.head.len + stack.len;
    for (0..nth + 1) |k| at = std.mem.indexOfPos(u8, text, if (k == 0) at else at + 1, needle).?;
    for (try fx.errors(&o)) |d| if (d.code == code) {
        if (d.start == at and d.end == at + needle.len) return;
        std.debug.print("{t} at {d}..{d} `{s}`, wanted `{s}` at {d}: {s}\n", .{ code, d.start, d.end, text[d.start..d.end], needle, at, d.message });
        return error.TestUnexpectedResult;
    };
    std.debug.print("wanted {t} for {s}, got:\n", .{ code, body });
    for (o.diag.diagnostics) |d| std.debug.print("  {t} {s}\n", .{ d.code, d.message });
    return error.TestUnexpectedResult;
}

test "every fill key reads to its row" {
    // Oracle: spec example, the values converted by hand on the 1 nm layout
    // grid: 2 um is 2000, 10% is 0.1, 0.5 fF is 500 aF; keys left out
    // read as their documented defaults.
    var o = try fx.ok(every_key);
    defer o.deinit();
    const f = o.d().edits.fill.items[0];
    try testing.expectEqualSlices(i64, &.{ 2000, 1000, 500 }, f.sizes);
    try testing.expectEqual(@as(i64, 500), f.space);
    try testing.expectEqual(@as(i64, 1000), f.keep);
    try testing.expectEqual(1, f.keep_by.len);
    try testing.expectEqualStrings("met2", f.keep_by[0].layer);
    try testing.expectEqual(@as(i64, 2000), f.keep_by[0].keep);
    try testing.expectEqual(@as(i64, 750), f.stagger);
    try testing.expectEqual(@as(?f64, 0.4), f.cover_density);
    try testing.expectApproxEqAbs(0.1, f.density_balance.?, 1e-15);
    try testing.expectEqual(@as(?f64, 0.2), f.density_cmp);
    try testing.expectEqualStrings("CLK*", f.critical.?.net);
    try testing.expectEqual(@as(i64, 3000), f.critical.?.keep);
    try testing.expectApproxEqAbs(500.0, f.critical.?.max_coupling_af.?, 1e-9);
    var plain = try fx.ok(stack ++ "fill fill1 for m1all size 1um space 1um keep 0nm avoid [met1]\n");
    defer plain.deinit();
    const p = plain.d().edits.fill.items[0];
    try testing.expectEqualSlices(i64, &.{1000}, p.sizes);
    try testing.expect(p.keep_by.len == 0 and p.stagger == 0 and p.cover_density == null and p.density_balance == null and p.density_cmp == null and p.critical == null);
}

test "mask and ground keys read to their rows" {
    // Oracle: spec example, the values converted by hand; `link` left out
    // reads as none, and a line without either states neither.
    var o = try fx.ok(mask_and_ground);
    defer o.deinit();
    const rows = o.d().edits.fill.items;
    try testing.expectEqual(2, rows[0].masks.len);
    try testing.expectEqualStrings("met1_b", rows[0].masks[1].layer);
    try testing.expectEqualStrings("fill2", rows[0].masks[1].fill);
    try testing.expectEqual(@as(i64, 400), rows[0].mask_space);
    try testing.expect(rows[0].ground == null and rows[1].masks.len == 0);
    const g = rows[1].ground.?;
    try testing.expectEqualStrings("VSS*", g.net);
    try testing.expectEqualStrings("tie_cut", g.tie);
    try testing.expectEqual([4]i64{ 200, 50, 250, 300 }, [4]i64{ g.size, g.enclosure, g.space, g.link.? });
    // The cut joins fill1 through the union that holds it.
    try testing.expectEqual(o.layer("met2"), deck.tieOf(&o.d().layers, o.d().connectivity, o.layer("tie_cut"), o.layer("fill1")).?);
}

test "a fill line prints and reads back to the same row" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source, and printing that again
    // gives the same text.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    for ([_][]const u8{ fx.head ++ every_key, fx.head ++ mask_and_ground }) |text| {
        const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
        var why: []const u8 = "";
        const printed = try deck.print(a, &src, try .init(1000), &why);
        const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
        try testing.expect(same(src.edits.fill.items, again.edits.fill.items));
        try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
    }
}

test "a fill value out of its range is refused with its code where it is written" {
    // Oracle: the refusal table of docs/src/reference/deck/fill-and-enhance.md
    // (Density fill), one case per code and bound.
    const line = "fill fill1 for m1all size 1um space 500nm keep 1um avoid [met1, met2]";
    const tied = " ground \"VSS\" tie met2 tie_enclosure 50nm tie_space 200nm";
    const Case = struct { []const u8, Code, []const u8, usize };
    const cases = [_]Case{
        .{ "fill fill1 for m1all size 0um space 500nm keep 1um avoid [met1]\n", .E3001, "0um", 0 },
        .{ "fill fill1 for m1all size 1um space 0nm keep 1um avoid [met1]\n", .E3001, "0nm", 0 },
        .{ "fill fill1 for m1all size 1um space 500nm keep -5nm avoid [met1]\n", .E3001, "-5nm", 0 },
        .{ line ++ " stagger 1500nm\n", .E3001, "1500nm", 0 },
        .{ line ++ " keep_by [(met1, -5nm)]\n", .E3001, "-5nm", 0 },
        .{ line ++ " critical \"CLK\" critical_keep 900nm\n", .E3001, "900nm", 0 },
        .{ line ++ " cover_density 0.0\n", .E3002, "0.0", 0 },
        .{ line ++ " cover_density 1.5\n", .E3002, "1.5", 0 },
        .{ line ++ " density_balance 1.0\n", .E3002, "1.0", 0 },
        .{ line ++ " density_cmp 0%\n", .E3002, "0%", 0 },
        .{ "fill fill1 for m1all size [1um, 1um] space 500nm keep 1um avoid [met1]\n", .E3003, "1um", 1 },
        .{ "fill fill1 for m1all size [1um, 2um] space 500nm keep 1um avoid [met1]\n", .E3003, "2um", 0 },
        .{ "fill fill1 for m1all size [] space 500nm keep 1um avoid [met1]\n", .E3003, "[]", 0 },
        .{ line ++ " keep_by [(met3, 1um)]\n", .E3004, "[", 1 },
        .{ line ++ " keep_by [(met1, 1um), (met1, 2um)]\n", .E3004, "[", 1 },
        .{ line ++ " critical \"CLK\"\n", .E3005, "\"CLK\"", 0 },
        .{ line ++ " critical_keep 2um\n", .E3005, "2um", 0 },
        .{ line ++ " max_coupling 1fF\n", .E3005, "1fF", 0 },
        .{ line ++ " critical \"CLK\" critical_keep 2um max_coupling 0fF\n", .E3005, "0fF", 0 },
        .{ line ++ " critical \"\" critical_keep 2um\n", .E3005, "\"\"", 0 },
        .{ line ++ " masks [(met1, fill1)] mask_space 1um\n", .E3007, "[(met1, fill1)]", 0 },
        .{ line ++ " masks [(met1, fill1), (met1, met2)] mask_space 1um\n", .E3007, "(met1, met2)", 0 },
        .{ line ++ " masks [(met1, met2), (met2, fill1)] mask_space 1um\n", .E3007, "[", 1 },
        .{ line ++ " masks [(met1, fill1), (met2, met2)]\n", .E3007, "[", 1 },
        .{ line ++ " mask_space 1um\n", .E3007, "1um", 2 },
        .{ line ++ " masks [(met1, fill1), (met2, met2)] mask_space 0nm\n", .E3001, "0nm", 1 },
        .{ line ++ " ground \"VSS\"\n", .E3008, "\"VSS\"", 0 },
        .{ line ++ " ground \"\" tie met2\n", .E3008, "\"\"", 0 },
        .{ line ++ " ground \"VSS\" tie met2 tie_size 200nm tie_enclosure 50nm\n", .E3008, "met2", 1 },
        .{ line ++ " tie met2\n", .E3008, "met2", 1 },
        .{ line ++ " link 200nm\n", .E3008, "200nm", 0 },
        .{ line ++ tied ++ " tie_size 950nm\n", .E3008, "950nm", 0 },
        .{ line ++ tied ++ " tie_size 200nm link 1100nm\n", .E3008, "1100nm", 0 },
    };
    for (cases) |c| try coded(c[0], c[1], c[2], c[3]);
}

test "timing-aware fill without the stack its estimate reads is refused" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (Timing-aware
    // fill): E3006 when no `coupling_halo` is stated, when an avoided
    // conductor has no `pex` thickness and dielectric, and when no avoided
    // layer is a conductor.
    const timed = " critical \"CLK\" critical_keep 2um\n";
    try fx.malformed("layer fill1 = gds(68, 28)\nlayer m1all = met1 or fill1\nconnect conductors [met1]\npex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um\nfill fill1 for m1all size 1um space 1um keep 1um avoid [met1]" ++ timed, "E3006: fill fill1 critical: the deck states no `coupling_halo`");
    try fx.malformed("layer fill1 = gds(68, 28)\nlayer m1all = met1 or fill1\nconnect conductors [met1, met3]\npex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um\nextraction rcc coupling_halo 10\nfill fill1 for m1all size 1um space 1um keep 1um avoid [met1, met3]" ++ timed, "E3006: fill fill1 critical: conductor met3");
    try fx.malformed(stack ++ "fill fill1 for m1all size 1um space 1um keep 1um avoid [li]" ++ timed, "E3006: fill fill1 critical: no avoid layer");
}

test "grounded fill with no via to tie it, and virtual fill that ties or colours, are refused" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (Grounded fill):
    // E3009 when no `connect via` row joins the tie layer's cut to the fill
    // layer; a virtual fill layer whose line states `ground` or `masks`.
    const ground = "fill fill1 for m1all size 1um space 500nm keep 1um avoid [met1] ground \"VSS\" tie cut tie_size 200nm tie_enclosure 50nm tie_space 200nm\n";
    try fx.malformed(stack ++ "layer cut = gds(68, 44)\nconnect via cut [met1, met2]\n" ++ ground, "E3009: fill fill1 ground: no `connect via cut [..]` joins fill1");
    const joined = stack ++ "layer cut = gds(68, 44)\nconnect conductors [fill1]\nconnect via cut [fill1, met2]\npex fill1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um\npex cut thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um\npex_fill fill1 floating virtual\n";
    try fx.malformed(joined ++ ground, "pex_fill fill1 virtual: its `fill` line states ground");
    try fx.malformed(joined ++ "layer fill2 = gds(68, 29)\nfill fill1 for m1all size 1um space 500nm keep 1um avoid [met1] masks [(met1, fill1), (met2, fill2)] mask_space 400nm\n", "pex_fill fill1 virtual: its `fill` line states masks");
}
