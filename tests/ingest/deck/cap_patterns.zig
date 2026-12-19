//! The pattern capacitance statements (P01, P02, P04): `pex_patterns`,
//! `pex_pattern` in its three forms and `pex_field`, their units, their
//! refusals, and their round trip through the printer
//! (docs/src/reference/deck/extraction.md, Pattern capacitance).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const deck = @import("ingest").deck;
const fx = @import("fixture.zig");
const same = @import("../deep.zig").same;
const gpa = testing.allocator;

const stack =
    \\connect conductors [li, met1]
    \\pex li thickness 100nm height 900nm sheet 12ohm dielectric 4 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex met1 thickness 360nm height 1400nm sheet 0.1ohm dielectric 4 area_cap 25aF/um2 fringe_cap 40aF/um
    \\
;

const tables =
    \\pex_patterns stack "abc123" solver "bem" mesh "edge 50nm" error 0.012
    \\pex_pattern li width 170nm area_cap 36.5aF/um2 fringe_cap 41aF/um corner 3.5aF
    \\pex_pattern li spacing 170nm coupling 60aF/um fringe_cap 12aF/um
    \\pex_pattern li spacing 340nm coupling 30aF/um fringe_cap 25aF/um
    \\pex_pattern met1 width 140nm area_cap 25aF/um2 fringe_cap 40aF/um corner -1aF
    \\pex_pattern met1 over li area_cap 80aF/um2 fringe_down 20aF/um fringe_up 18aF/um fringe_under 30aF/um corner -0.05fF corner_upper -2aF corner_lower 1.25aF
    \\pex_field nets "VDD" "clk"
    \\pex_field layers [li]
    \\pex_field uncovered
    \\
;

test "pex_pattern rows keep their layers and values in the deck's units, and pex_field its policy" {
    // Oracle: hand-derived from the statement's definition: lengths in nm,
    // per-area in aF/um2, per-length in aF/um, a corner in aF (-0.05 fF is
    // -50 aF), each row as written, in deck order.
    var o = try fx.ok(stack ++ tables);
    defer o.deinit();
    const t = &o.d().pex_models.patterns;
    const from = t.provenance.?;
    try testing.expectEqualStrings("abc123", from.stack);
    try testing.expectEqualStrings("bem", from.solver);
    try testing.expectEqualStrings("edge 50nm", from.mesh);
    try testing.expectEqual(0.012, from.error_bound);
    try testing.expectEqual(2, t.layer.items.len);
    try testing.expectEqualStrings("li", t.layer.items[0].layer);
    try testing.expectEqual(170.0, t.layer.items[0].width_nm);
    try testing.expectEqual(36.5, t.layer.items[0].area_af_um2);
    try testing.expectEqual(41.0, t.layer.items[0].fringe_af_um);
    try testing.expectEqual(3.5, t.layer.items[0].corner_af);
    try testing.expectEqual(-1.0, t.layer.items[1].corner_af);
    try testing.expectEqual(2, t.spacing.items.len);
    try testing.expectEqual(340.0, t.spacing.items[1].spacing_nm);
    try testing.expectEqual(30.0, t.spacing.items[1].coupling_af_um);
    try testing.expectEqual(25.0, t.spacing.items[1].fringe_af_um);
    const pair = t.pair.items[0];
    try testing.expectEqualStrings("met1", pair.upper);
    try testing.expectEqualStrings("li", pair.lower);
    try testing.expectEqual(80.0, pair.area_af_um2);
    try testing.expectEqual(20.0, pair.down_af_um);
    try testing.expectEqual(18.0, pair.up_af_um);
    try testing.expectEqual(30.0, pair.under_af_um);
    try testing.expectApproxEqAbs(-50.0, pair.corner_af, 1e-9);
    try testing.expectEqual(-2.0, pair.corner_upper_af);
    try testing.expectEqual(1.25, pair.corner_lower_af);
    const f = &o.d().pex_models.field;
    try fx.expectStrings(&.{ "VDD", "clk" }, f.nets.items);
    try fx.expectStrings(&.{"li"}, f.layers.items);
    try testing.expect(f.uncovered);
    var none = try fx.ok("");
    defer none.deinit();
    try testing.expect(!none.d().pex_models.patterns.any() and !none.d().pex_models.field.any());
}

test "a pex_pattern row with a missing, repeated or negative value, or stated twice, is refused" {
    // Oracle: the statement's definition, one refusal per misuse, each
    // message naming what is wrong.
    const bad = [_][2][]const u8{
        .{ "pex_pattern met1 width 140nm area_cap 25aF/um2\n", "states no fringe_cap" },
        .{ "pex_pattern met1 width 140nm area_cap 25aF/um2 area_cap 3aF/um2 fringe_cap 1aF/um corner 0aF\n", "area_cap" },
        .{ "pex_pattern met1 width 140nm area_cap -1aF/um2 fringe_cap 1aF/um corner 0aF\n", "zero or more" },
        .{ "pex_pattern met1 width 140nm area_cap 1aF/um2 fringe_cap 1aF/um\n", "states no corner" },
        .{ "pex_pattern met1 width 0nm area_cap 1aF/um2 fringe_cap 1aF/um corner 0aF\n", "a width is positive" },
        .{ "pex_pattern met1 width 140nm area_cap 1aF/um fringe_cap 1aF/um corner 0aF\n", "area_cap" },
        .{ "pex_pattern met1 width 140nm area_cap 1aF/um2 fringe_cap 1aF/um corner 0aF\npex_pattern met1 width 150nm area_cap 1aF/um2 fringe_cap 1aF/um corner 0aF\n", "width is stated twice" },
        .{ "pex_pattern met1 spacing 140nm coupling 1aF/um fringe_cap 1aF/um\npex_pattern met1 spacing 140nm coupling 2aF/um fringe_cap 1aF/um\n", "is stated twice" },
        .{ "pex_pattern met1 over met1 area_cap 1aF/um2 fringe_down 1aF/um fringe_up 1aF/um fringe_under 1aF/um corner 0aF corner_upper 0aF corner_lower 0aF\n", "over itself" },
        .{ "pex_pattern met1 depth 1nm\n", "expected width, spacing or over" },
        .{ "pex_patterns stack \"a\" solver \"bem\" mesh \"m\"\n", "states no error" },
        .{ "pex_patterns stack \"a\" solver \"bem\" mesh \"m\" error -1\n", "zero or more" },
        .{ "pex_patterns stack \"a\" solver \"bem\" mesh \"m\" error 0\npex_patterns stack \"a\" solver \"bem\" mesh \"m\" error 0\n", "stated twice" },
        .{ "pex_field everything\n", "unknown pex_field form" },
        .{ "pex_field nets\n", "names one or more nets" },
        .{ "pex_field layers [nowhere]\n", "unknown layer `nowhere`" },
    };
    for (bad) |b| try fx.oneError(b[0], b[1]);
}

test "lowering refuses a pattern row off the conductors or a pair or spacing without a width row" {
    // Oracle: the statement's definition: a table row describes a
    // `connect conductors` layer; a spacing row and both layers of a pair
    // extend width rows.
    try fx.malformed(stack ++ "pex_pattern met2 width 140nm area_cap 1aF/um2 fringe_cap 1aF/um corner 0aF\n", "not a `connect conductors` layer");
    try fx.malformed(stack ++ "pex_pattern met1 spacing 140nm coupling 1aF/um fringe_cap 1aF/um\n", "has no width row");
    try fx.malformed(stack ++ "pex_pattern met1 width 140nm area_cap 1aF/um2 fringe_cap 1aF/um corner 0aF\npex_pattern met1 over li area_cap 1aF/um2 fringe_down 1aF/um fringe_up 1aF/um fringe_under 1aF/um corner 0aF corner_upper 0aF corner_lower 0aF\n", "li has no width row");
}

test "every pattern statement prints and reads back to the same rows" {
    // Oracle: law (round trip): `print` is the parser's inverse, so the
    // printed text parses to an equal source and prints to the same bytes.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const src = try deck.parseSource(a, gpa, fx.head ++ stack ++ tables, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "pex_field uncovered\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expect(same(src.pex_models.patterns, again.pex_models.patterns));
    try testing.expect(same(src.pex_models.field, again.pex_models.field));
    try testing.expectEqualStrings(printed, try deck.print(a, &again, try .init(1000), &why));
    var s1: geom.StrTable = .empty;
    defer s1.deinit(gpa);
    _ = try deck.lower(a, gpa, &again, &s1, &diag);
}
