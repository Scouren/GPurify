//! OpenROAD's router DRC (TritonRoute, `drt::check_drc`) as the second
//! checker of the LEF spacing kinds (the cut-layer cases in
//! tritonroute_cuts.zig): per case, one LEF layer rule and the
//! deck row that states it, on a few rectangles each its own net, and the
//! verdict (flagged or clean) of each side. Every case where the two
//! differ is a line of tests/xcheck/tritonroute.differences.tsv with its
//! cause; an unrecorded difference, or a recorded one that is gone,
//! fails. Built only with `-Dcomparison-tests=true`; it fails, never
//! skips, when `openroad` is not on `PATH`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const paths = @import("paths");
const testgen = @import("testgen");
const common = @import("common.zig");
const cuts = @import("tritonroute_cuts.zig");
const io = testing.io;

const ledger = "tests/xcheck/tritonroute.differences.tsv";

/// One comparison: the LEF statements inside `LAYER M1` (after its fixed
/// header), the deck row `r` that states them, and rectangles on M1 as
/// `[net, xlo, ylo, xhi, yhi]` in nanometres.
const Case = struct { name: []const u8, lef: []const u8, deck: []const u8, rects: []const [5]i64 };

const two_widths_lef =
    \\  SPACINGTABLE TWOWIDTHS
    \\    WIDTH 0.0 0.15 0.20 0.50 1.00
    \\    WIDTH 0.25 PRL -0.1 0.20 0.25 0.50 1.00
    \\    WIDTH 1.5 PRL 1.5 0.50 0.50 0.60 1.00
    \\    WIDTH 3.0 PRL 3.0 1.00 1.00 1.00 1.20 ;
    \\
;
const two_widths_deck = "rule r two_width_table(met1; width: [0nm, 250nm, 1500nm, 3000nm], prl: [none, -100nm, 1500nm, 3000nm], " ++
    "space: [[150nm, 200nm, 500nm, 1000nm], [200nm, 250nm, 500nm, 1000nm], [500nm, 500nm, 600nm, 1000nm], [1000nm, 1000nm, 1000nm, 1200nm]])\n";
const two_sides_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.1 ENDOFLINE 0.11 WITHIN 0.05 MINLENGTH 0.3 TWOSIDES ;\" ;\n";
const min_length_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.1 ENDOFLINE 0.11 WITHIN 0.05 MINLENGTH 0.3 ;\" ;\n";
const end_to_end_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.1 ENDOFLINE 0.11 WITHIN 0.05 ENDTOEND 0.15 ;\" ;\n";
/// TritonRoute reads `SPACINGTABLE INFLUENCE` only after a
/// `PARALLELRUNLENGTH` table (LEFPARS-1595 otherwise); 100 everywhere.
const prl_table = "  SPACINGTABLE\n    PARALLELRUNLENGTH 0.0\n    WIDTH 0.0 0.1 ;\n";
const influence_lef = prl_table ++ "  SPACINGTABLE INFLUENCE\n    WIDTH 1.5 WITHIN 0.5 SPACING 0.5 ;\n";
const influence_deck = "rule r influence_space(met1; width: [1500nm], within: [500nm], space: [500nm])\n";
const influence2_lef = prl_table ++ "  SPACINGTABLE INFLUENCE\n    WIDTH 1.5 WITHIN 0.5 SPACING 0.5\n    WIDTH 3.0 WITHIN 1.0 SPACING 1.0 ;\n";
const influence2_deck = "rule r influence_space(met1; width: [1500nm, 3000nm], within: [500nm, 1000nm], space: [500nm, 1000nm])\n";

const keep_out_4 = keepOut("4", false);
const keep_out_4_corner = keepOut("4", true);
const keep_out_1_corner = keepOut("1", true);
/// The line whose end keeps out x = -300..1300, y = -200..1000.
const keep_out_line = [5]i64{ 0, 0, -3000, 1000, 0 };
/// `SPACING 0.5 RANGE 2.01 2000.0 INFLUENCE 1.000 RANGE 0.1 0.2` (LEF/DEF
/// 5.8's example with a stub range) and its deck row.
const influence_range_lef = "  SPACING 0.5 RANGE 2.01 2000.0 INFLUENCE 1.000 RANGE 0.1 0.2 ;\n";
const influence_range_deck = "rule r wide_space(met1; width: 2010nm, attached: 1000nm, stub: (min: 100nm, max: 200nm)) >= 500nm\n";
const convex_50 = cornerLef("CONVEXCORNER", "WIDTH 0.0 SPACING 0.05");
const convex_50_deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none");
/// One figure: a 100 square, a second square 30 past its upper right
/// corner both ways, and a 60-wide path joining them far around.
const loop = [_][5]i64{ .{ 0, 0, 0, 100, 100 }, .{ 0, 0, 0, 60, 1000 }, .{ 0, 0, 940, 600, 1000 }, .{ 0, 540, 130, 600, 1000 }, .{ 0, 130, 130, 600, 190 }, .{ 0, 130, 130, 230, 230 } };

const two_wires_lef = "  PROPERTY LEF58_TWOWIRESFORBIDDENSPACING \"TWOWIRESFORBIDDENSPACING 0.1 0.15 MINSPANLENGTH 0.2 MAXSPANLENGTH 0.1 PRL 0.2 ;\" ;\n";
const two_wires_deck = "rule r forbidden_space(met1; min: 100nm, max: 150nm, prl: 200nm, span: (min: 200nm, min_exact: false, max: 100nm, max_exact: false), along: vertical)\n";
const exact_wires_lef = "  PROPERTY LEF58_TWOWIRESFORBIDDENSPACING \"TWOWIRESFORBIDDENSPACING 0.1 0.15 MINSPANLENGTH 0.2 EXACTSPANLENGTH MAXSPANLENGTH 0.1 EXACTSPANLENGTH PRL 0.2 ;\" ;\n";
const exact_wires_deck = "rule r forbidden_space(met1; min: 100nm, max: 150nm, prl: 200nm, span: (min: 200nm, min_exact: true, max: 100nm, max_exact: true), along: vertical)\n";
/// One figure: a 300-wide block 500 tall and an 80-wide wire on up from
/// its right side.
const block_and_wire = [_][5]i64{ .{ 0, 0, 0, 300, 500 }, .{ 0, 220, 500, 300, 1500 } };
const width_table_lef = "  PROPERTY LEF58_WIDTHTABLE \"WIDTHTABLE 0.10 0.20 0.40 ;\" ;\n";
const width_table_deck = "rule r width(met1, vertical; allowed: [100nm, 200nm, 400nm], open_last: true)\n";
/// LEF58 wrong-direction spacing on the vertical M1: gaps across
/// horizontal edges at least 0.15 long, run over 0.1; with LENGTH, and
/// with a negative PRL (rows the deck cannot state: each case's row is
/// the rule without them).
const wrong_dir_space_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.12 WRONGDIRECTION NONEOL 0.15 PRL 0.1 ;\" ;\n";
const wrong_dir_length_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.12 WRONGDIRECTION NONEOL 0.15 PRL 0.1 LENGTH 0.5 ;\" ;\n";
const wrong_dir_negative_lef = "  PROPERTY LEF58_SPACING \"SPACING 0.12 WRONGDIRECTION NONEOL 0.15 PRL -0.1 ;\" ;\n";
const wrong_dir_space_deck = "rule r facing_space(met1.edges().horizontal().with_length(>= 150nm); prl: 100nm) >= 120nm\n";
/// Two 1000 plates, one above the other, 100 apart.
const stacked_plates = [_][5]i64{ .{ 0, 0, 0, 1000, 1000 }, .{ 1, 0, 1100, 1000, 2100 } };
const wrong_dir_table_lef = "  PROPERTY LEF58_WIDTHTABLE \"WIDTHTABLE 0.10 0.20 0.40 WRONGDIRECTION ;\" ;\n";

/// A line end 100 wide at y = 0 whose left side runs 1000 and whose right
/// side, past a jog, runs 200; a wide bar 60 above it.
const jogged_end = [_][5]i64{ .{ 0, 0, -1000, 100, 0 }, .{ 0, 100, -1000, 400, -200 }, .{ 1, -500, 60, 600, 400 } };

const cases = [_]Case{
    // Two 300-wide wires; the pair 160 apart in x and 50, 120 or (in
    // line) -220 apart in y. A run of -50 exceeds the 250 row's -100.
    .{ .name = "two_widths.diagonal_50", .lef = two_widths_lef, .deck = two_widths_deck, .rects = &.{ .{ 0, 0, 0, 1000, 300 }, .{ 1, 1160, 350, 2160, 650 } } },
    .{ .name = "two_widths.diagonal_120", .lef = two_widths_lef, .deck = two_widths_deck, .rects = &.{ .{ 0, 0, 0, 1000, 300 }, .{ 1, 1160, 420, 2160, 720 } } },
    .{ .name = "two_widths.in_line_220", .lef = two_widths_lef, .deck = two_widths_deck, .rects = &.{ .{ 0, 0, 0, 1000, 300 }, .{ 1, 0, 520, 1000, 820 } } },
    .{ .name = "eol.min_length_two_sides", .lef = two_sides_lef, .deck = "rule r eol_space(met1; eol_width: 110nm, within: 50nm, parallel: none, end_to_end: none, side_length: (length: 300nm, maximum: false, two_sides: true), opposite_width: none, parallel_more: none, end_prl: none, wrong_dir: none, extension: none, enclose_cut: none) >= 100nm\n", .rects = &jogged_end },
    .{ .name = "eol.min_length", .lef = min_length_lef, .deck = "rule r eol_space(met1; eol_width: 110nm, within: 50nm, parallel: none, end_to_end: none, side_length: (length: 300nm, maximum: false, two_sides: false), opposite_width: none, parallel_more: none, end_prl: none, wrong_dir: none, extension: none, enclose_cut: none) >= 100nm\n", .rects = &jogged_end },
    // Two ends 120 apart, in line or 30 off line (inside WITHIN 0.05).
    .{ .name = "eol.end_to_end_in_line", .lef = end_to_end_lef, .deck = "rule r eol_space(met1; eol_width: 110nm, within: 50nm, parallel: none, end_to_end: 150nm) >= 100nm\n", .rects = &.{ .{ 0, 0, -1000, 100, 0 }, .{ 1, 0, 120, 100, 1000 } } },
    // A 2000-wide wire along x and two 200-wide stubs on it `g` apart; two
    // free shapes whose gap reaches 100 into the wire's reach; two free
    // shapes beside the wire's end, one above the other (their gap faces
    // across the wire's long axis).
    .{ .name = "influence.stubs_400", .lef = influence_lef, .deck = influence_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2000 }, .{ 0, 2000, 2000, 2200, 3000 }, .{ 0, 2600, 2000, 2800, 3000 } } },
    .{ .name = "influence.stubs_500", .lef = influence_lef, .deck = influence_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2000 }, .{ 0, 2000, 2000, 2200, 3000 }, .{ 0, 2700, 2000, 2900, 3000 } } },
    .{ .name = "influence.free_in_reach", .lef = influence_lef, .deck = influence_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2000 }, .{ 1, 2000, 2400, 2200, 3400 }, .{ 2, 2600, 2400, 2800, 3400 } } },
    .{ .name = "influence.free_off_reach", .lef = influence_lef, .deck = influence_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2000 }, .{ 1, 2000, 2600, 2200, 3600 }, .{ 2, 2600, 2600, 2800, 3600 } } },
    .{ .name = "influence.across_long_axis", .lef = influence_lef, .deck = influence_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2000 }, .{ 1, 10100, 200, 11100, 400 }, .{ 2, 10100, 800, 11100, 1000 } } },
    // Stubs 800 apart on a plate exactly 3000 wide, then 3001 wide.
    .{ .name = "influence.second_row_at_width", .lef = influence2_lef, .deck = influence2_deck, .rects = &.{ .{ 0, 0, 0, 10000, 3000 }, .{ 0, 2000, 3000, 2200, 4000 }, .{ 0, 3000, 3000, 3200, 4000 } } },
    .{ .name = "influence.second_row_past_width", .lef = influence2_lef, .deck = influence2_deck, .rects = &.{ .{ 0, 0, 0, 10000, 3001 }, .{ 0, 2000, 3001, 2200, 4001 }, .{ 0, 3000, 3001, 3200, 4001 } } },
    // EXCEPTWITHIN per maximal rectangle: a U whose right leg reaches the
    // side zone and whose left leg intrudes; an L whose foot reaches it
    // and whose upright intrudes; a block reaching into the zone or only
    // touching it.
    .{ .name = "keep_out.u_shape", .lef = keep_out_4[0], .deck = keep_out_4[1], .rects = &.{ keep_out_line, .{ 1, 500, 500, 700, 3000 }, .{ 1, 500, 2500, 1600, 3000 }, .{ 1, 1400, 500, 1600, 3000 } } },
    .{ .name = "keep_out.l_shape", .lef = keep_out_4[0], .deck = keep_out_4[1], .rects = &.{ keep_out_line, .{ 1, 500, 500, 1600, 700 }, .{ 1, 500, 700, 700, 3000 } } },
    .{ .name = "keep_out.block_into_zone", .lef = keep_out_4[0], .deck = keep_out_4[1], .rects = &.{ keep_out_line, .{ 1, -250, 500, 1401, 2000 } } },
    .{ .name = "keep_out.block_touching_zone", .lef = keep_out_4[0], .deck = keep_out_4[1], .rects = &.{ keep_out_line, .{ 1, -250, 500, 1400, 2000 } } },
    // CORNERONLY: a corner outside the zones, though its block reaches one;
    // a corner strictly inside the zone, and one on its edge.
    .{ .name = "keep_out.corner_block_through_zone", .lef = keep_out_4_corner[0], .deck = keep_out_4_corner[1], .rects = &.{ keep_out_line, .{ 1, 500, 500, 2500, 2000 } } },
    .{ .name = "keep_out.corner_in_zone", .lef = keep_out_1_corner[0], .deck = keep_out_1_corner[1], .rects = &.{ keep_out_line, .{ 1, 1101, 500, 2500, 2000 } } },
    .{ .name = "keep_out.corner_on_zone_edge", .lef = keep_out_1_corner[0], .deck = keep_out_1_corner[1], .rects = &.{ keep_out_line, .{ 1, 1100, 500, 2500, 2000 } } },
    // The LEF influence example with a stub range, the stub in range.
    .{ .name = "influence_range.lef_example", .lef = influence_range_lef, .deck = influence_range_deck, .rects = &.{ .{ 0, 0, 0, 10000, 2010 }, .{ 0, 5000, 2010, 5200, 4010 }, .{ 1, 5650, 2510, 5850, 4000 } } },
    // LEF58_CORNERSPACING: a 100 square and one past its upper right
    // corner by (dx, dy); a width table; Euclidean; two spacings; same
    // metal; a concave corner; two line ends.
    .{ .name = "corner.box_40_40", .lef = convex_50, .deck = convex_50_deck, .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 140, 140, 240, 240 } } },
    .{ .name = "corner.level_20_0", .lef = convex_50, .deck = convex_50_deck, .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 120, 100, 220, 200 } } },
    .{ .name = "corner.alongside_20_-10", .lef = convex_50, .deck = convex_50_deck, .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 120, 90, 220, 190 } } },
    .{ .name = "corner.box_49_10", .lef = convex_50, .deck = convex_50_deck, .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 149, 110, 249, 210 } } },
    .{ .name = "corner.box_50_10", .lef = convex_50, .deck = convex_50_deck, .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 150, 110, 250, 210 } } },
    .{ .name = "corner.c2c_30_30", .lef = cornerLef("CONVEXCORNER CORNERTOCORNER", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: true, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 130, 130, 230, 230 } } },
    .{ .name = "corner.c2c_40_40", .lef = cornerLef("CONVEXCORNER CORNERTOCORNER", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: true, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 140, 140, 240, 240 } } },
    .{ .name = "corner.width_200", .lef = cornerLef("CONVEXCORNER", "WIDTH 0.0 SPACING 0.05 WIDTH 0.2 SPACING 0.1"), .deck = cornerDeck("corner: convex, width: [0nm, 200nm], space: [50nm, 100nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 200, 200 }, .{ 1, 270, 270, 370, 370 } } },
    .{ .name = "corner.width_201", .lef = cornerLef("CONVEXCORNER", "WIDTH 0.0 SPACING 0.05 WIDTH 0.2 SPACING 0.1"), .deck = cornerDeck("corner: convex, width: [0nm, 200nm], space: [50nm, 100nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 201, 201 }, .{ 1, 271, 271, 371, 371 } } },
    .{ .name = "corner.xy_40_20", .lef = cornerLef("CONVEXCORNER", "WIDTH 0.0 SPACING 0.05 0.03"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: [30nm], corner_to_corner: false, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 100, 100 }, .{ 1, 140, 120, 240, 220 } } },
    .{ .name = "corner.same_metal", .lef = convex_50, .deck = convex_50_deck, .rects = &loop },
    .{ .name = "corner.except_same_metal", .lef = cornerLef("CONVEXCORNER EXCEPTSAMEMETAL", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: metal"), .rects = &loop },
    .{ .name = "corner.concave", .lef = cornerLef("CONCAVECORNER", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: concave, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: none, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 100, 1000 }, .{ 0, 0, 0, 1000, 100 }, .{ 1, 130, 130, 230, 230 } } },
    .{ .name = "corner.eol_80", .lef = cornerLef("CONVEXCORNER EXCEPTEOL 0.08", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: 80nm, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 60, 1000 }, .{ 1, 90, 1030, 150, 2000 } } },
    .{ .name = "corner.eol_60", .lef = cornerLef("CONVEXCORNER EXCEPTEOL 0.06", "WIDTH 0.0 SPACING 0.05"), .deck = cornerDeck("corner: convex, width: [0nm], space: [50nm], space_y: none, corner_to_corner: false, except_eol: 60nm, min_length: none, except_same: none"), .rects = &.{ .{ 0, 0, 0, 60, 1000 }, .{ 1, 90, 1030, 150, 2000 } } },
    // LEF58_TWOWIRESFORBIDDENSPACING on the vertical layer: two wires
    // 1000 long 120 apart of spans (a, b); wires across the direction; a
    // wire beside one figure's narrow part, then beside its block.
    .{ .name = "two_wires.span_300_80", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &.{ .{ 0, 0, 0, 300, 1000 }, .{ 1, 420, 0, 500, 1000 } } },
    .{ .name = "two_wires.span_150_80", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &.{ .{ 0, 0, 0, 150, 1000 }, .{ 1, 270, 0, 350, 1000 } } },
    .{ .name = "two_wires.span_200_100", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &.{ .{ 0, 0, 0, 200, 1000 }, .{ 1, 320, 0, 420, 1000 } } },
    .{ .name = "two_wires.across", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &.{ .{ 0, 0, 0, 1000, 300 }, .{ 1, 0, 420, 1000, 500 } } },
    .{ .name = "two_wires.narrow_part", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &(block_and_wire ++ [_][5]i64{.{ 1, 420, 600, 720, 1400 }}) },
    .{ .name = "two_wires.beside_block", .lef = two_wires_lef, .deck = two_wires_deck, .rects = &(block_and_wire ++ [_][5]i64{.{ 1, 420, 0, 720, 400 }}) },
    .{ .name = "two_wires.exact_200_100", .lef = exact_wires_lef, .deck = exact_wires_deck, .rects = &.{ .{ 0, 0, 0, 200, 1000 }, .{ 1, 320, 0, 420, 1000 } } },
    .{ .name = "two_wires.exact_300_100", .lef = exact_wires_lef, .deck = exact_wires_deck, .rects = &.{ .{ 0, 0, 0, 300, 1000 }, .{ 1, 420, 0, 520, 1000 } } },
    // A vertical wire 100 wide (M1 runs vertically) carrying a stretch 280
    // or 420 wide; a horizontal wire 280 wide under WRONGDIRECTION.
    .{ .name = "width_table.stretch_280", .lef = width_table_lef, .deck = width_table_deck, .rects = &.{ .{ 0, 0, 0, 100, 3000 }, .{ 0, -90, 1000, 190, 2000 } } },
    .{ .name = "width_table.stretch_420", .lef = width_table_lef, .deck = width_table_deck, .rects = &.{ .{ 0, 0, 0, 100, 3000 }, .{ 0, -160, 1000, 260, 2000 } } },
    .{ .name = "width_table.wrong_direction_280", .lef = wrong_dir_table_lef, .deck = "rule r width(met1, horizontal; allowed: [100nm, 200nm, 400nm], open_last: true)\n", .rects = &.{.{ 0, 0, 0, 3000, 280 }} },
    .{ .name = "wrong_dir.prl", .lef = wrong_dir_space_lef, .deck = wrong_dir_space_deck, .rects = &stacked_plates },
    .{ .name = "wrong_dir.length", .lef = wrong_dir_length_lef, .deck = wrong_dir_space_deck, .rects = &stacked_plates },
    .{ .name = "wrong_dir.negative_prl", .lef = wrong_dir_negative_lef, .deck = "rule r facing_space(met1.edges().horizontal().with_length(>= 150nm)) >= 120nm\n", .rects = &stacked_plates },
    // A protrusion 60 wide and 200 long off a 2000 plate, under LENGTH 0.5.
    .{ .name = "protrusion.length", .lef = "  PROTRUSIONWIDTH 0.1 LENGTH 0.5 WIDTH 1.0 ;\n", .deck = "rule r protrusion_width(met1; wide: 1000nm) >= 100nm\n", .rects = &.{ .{ 0, 0, 0, 2000, 2000 }, .{ 0, 2000, 900, 2200, 960 } } },
    .{ .name = "eol.end_to_end_off_line", .lef = end_to_end_lef, .deck = "rule r eol_space(met1; eol_width: 110nm, within: 50nm, parallel: none, end_to_end: 150nm) >= 100nm\n", .rects = &.{ .{ 0, 0, -1000, 100, 0 }, .{ 1, 130, 120, 230, 1000 } } },
};

// ---- private ----

/// `LEF58_EOLKEEPOUT 1.3 EXTENSION 0.2 0.3 1.0 EXCEPTWITHIN low 0.8
/// [CORNERONLY]` and the deck row that states it.
fn keepOut(comptime low: []const u8, comptime corner: bool) [2][]const u8 {
    const flag = if (corner) " CORNERONLY" else "";
    return .{
        "  PROPERTY LEF58_EOLKEEPOUT \"EOLKEEPOUT 1.3 EXTENSION 0.2 0.3 1.0 EXCEPTWITHIN 0." ++ low ++ " 0.8" ++ flag ++ " ;\" ;\n",
        "rule r eol_keep_out(met1; eol_width: 1300nm, backward: 200nm, side: 300nm, forward: 1000nm, except_within: (low: " ++ low ++ "00nm, high: 800nm), corner_only: " ++ (if (corner) "true" else "false") ++ ")\n",
    };
}
/// `LEF58_CORNERSPACING` with the corner type and qualifiers `q` and the
/// spacing rows `rows`.
fn cornerLef(comptime q: []const u8, comptime rows: []const u8) []const u8 {
    return "  PROPERTY LEF58_CORNERSPACING \"CORNERSPACING " ++ q ++ " " ++ rows ++ " ;\" ;\n";
}

/// The `corner_space` row with parameters `q`.
fn cornerDeck(comptime q: []const u8) []const u8 {
    return "rule r corner_space(met1; " ++ q ++ ")\n";
}

/// Whether the deck row flags the case.
fn ours(a: Allocator, case: Case) !bool {
    var boxes: std.ArrayList([4]i64) = .empty;
    for (case.rects) |r| try boxes.append(a, r[1..5].*);
    var layout = try common.met1(boxes.items);
    defer layout.deinit();
    var r = try common.run(try common.newDeck(a, &.{"met1"}, case.deck), &layout);
    defer r.deinit();
    const row = r.row("r");
    if (row.outcome != .ran) {
        std.debug.print("{s}: the deck row did not run: {any}\n", .{ case.name, row.outcome });
        return error.TestUnexpectedResult;
    }
    return row.findings.len > 0;
}

/// Whether TritonRoute flags the case: the LEF and DEF written to a fresh
/// directory, `drt::check_drc` run on them, its report read.
fn theirs(a: Allocator, case: Case) !bool {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var lef: std.Io.Writer.Allocating = .init(a);
    try lef.writer.print(
        \\VERSION 5.8 ;
        \\BUSBITCHARS "[]" ;
        \\DIVIDERCHAR "/" ;
        \\UNITS
        \\  DATABASE MICRONS 1000 ;
        \\END UNITS
        \\MANUFACTURINGGRID 0.001 ;
        \\LAYER M1
        \\  TYPE ROUTING ;
        \\  DIRECTION VERTICAL ;
        \\  PITCH 0.2 ;
        \\  WIDTH 0.05 ;
        \\{s}END M1
        \\LAYER V1
        \\  TYPE CUT ;
        \\  SPACING 0.05 ;
        \\  WIDTH 0.05 ;
        \\END V1
        \\LAYER M2
        \\  TYPE ROUTING ;
        \\  DIRECTION HORIZONTAL ;
        \\  PITCH 0.2 ;
        \\  WIDTH 0.05 ;
        \\  SPACING 0.05 ;
        \\END M2
        \\END LIBRARY
        \\
    , .{case.lef});
    var def: std.Io.Writer.Allocating = .init(a);
    const w = &def.writer;
    var nets: u32 = 0;
    for (case.rects) |r| nets = @max(nets, @as(u32, @intCast(r[0])) + 1);
    try w.print("VERSION 5.8 ;\nDIVIDERCHAR \"/\" ;\nBUSBITCHARS \"[]\" ;\nDESIGN top ;\nUNITS DISTANCE MICRONS 1000 ;\n" ++
        "DIEAREA ( -20000 -20000 ) ( 20000 20000 ) ;\nGCELLGRID X -20000 DO 41 STEP 1000 ;\nGCELLGRID Y -20000 DO 41 STEP 1000 ;\nNETS {d} ;\n", .{nets});
    for (0..nets) |n| {
        try w.print("- n{d}\n", .{n});
        var first = true;
        for (case.rects) |r| if (r[0] == n) {
            try w.print("  {s} M1 ( {d} {d} ) RECT ( 0 0 {d} {d} )\n", .{ if (first) "+ ROUTED" else "  NEW", r[1], r[2], r[3] - r[1], r[4] - r[2] });
            first = false;
        };
        try w.writeAll("  ;\n");
    }
    try w.writeAll("END NETS\nEND DESIGN\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "t.lef", .data = lef.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.def", .data = def.written() });
    try tmp.dir.writeFile(io, .{ .sub_path = "run.tcl", .data = "read_lef t.lef\nread_def t.def\ndrt::check_drc -output_file drc.rpt\nexit\n" });
    var diag: testgen.oracle.Diagnostic = .{};
    const stdout = try testgen.oracle.run(a, io, tmp.dir, &.{ "openroad", "-no_splash", "-exit", "run.tcl" }, 300, &diag);
    if (std.mem.indexOf(u8, stdout, "ERROR") != null) {
        std.debug.print("{s}: openroad reported an error:\n{s}\n", .{ case.name, stdout });
        return error.TestUnexpectedResult;
    }
    const rpt = try tmp.dir.readFileAlloc(io, "drc.rpt", a, .unlimited);
    return std.mem.indexOf(u8, rpt, "violation type:") != null;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn verdict(flagged: bool) []const u8 {
    return if (flagged) "flagged" else "clean";
}

/// The first three columns of a ledger line: what is compared.
fn key(line: []const u8) []const u8 {
    var tabs: usize = 0;
    for (line, 0..) |ch, i| if (ch == '\t') {
        tabs += 1;
        if (tabs == 3) return line[0..i];
    };
    return line;
}

// ---- tests ----

test "LEF spacing kinds: TritonRoute gives the same verdict but where the ledger says" {
    // Oracle: OpenROAD's router DRC on the same LEF rule and shapes, an
    // implementation that shares nothing with GPurify's; each recorded
    // difference names the reading that causes it.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList([]const u8) = .empty;
    for (cases) |case| {
        const g = try ours(a, case);
        const t = try theirs(a, case);
        if (g != t) try found.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\t{s}", .{ case.name, verdict(g), verdict(t) }));
    }
    for (cuts.cases) |case| {
        const g = try cuts.ours(a, case);
        const t = try cuts.theirs(a, case);
        if (g != t) try found.append(a, try std.fmt.allocPrint(a, "{s}\t{s}\t{s}", .{ case.name, verdict(g), verdict(t) }));
    }
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, ledger });
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var recorded: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| if (line[0] != '#') try recorded.append(a, key(line));
    assert(recorded.items.len <= cases.len + cuts.cases.len);
    std.mem.sort([]const u8, recorded.items, {}, lessText);
    std.mem.sort([]const u8, found.items, {}, lessText);
    var same = recorded.items.len == found.items.len;
    if (same) for (recorded.items, found.items) |r, f| {
        same = same and std.mem.eql(u8, r, f);
    };
    if (!same) {
        std.debug.print("{s} differs from what TritonRoute and GPurify give (case, ours, theirs):\n", .{ledger});
        for (found.items) |f| std.debug.print("  {s}\n", .{f});
        return error.TestUnexpectedResult;
    }
}
