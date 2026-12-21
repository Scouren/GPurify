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

test "a fill line prints and reads back to the same row" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source, and printing that again
    // gives the same text.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ every_key, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src.edits.fill.items, again.edits.fill.items));
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
}

test "a fill value out of its range is refused with its code where it is written" {
    // Oracle: the refusal table of docs/src/reference/deck/fill-and-enhance.md
    // (Density fill), one case per code and bound.
    const line = "fill fill1 for m1all size 1um space 500nm keep 1um avoid [met1, met2]";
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
