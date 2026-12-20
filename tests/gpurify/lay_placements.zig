//! Placement boxes (`placements("pattern", ..)`, D34) as exhaustive
//! fixtures over a GDSII hierarchy: one box per placement of a matching
//! cell, nested placements included, and the per-placement rules they
//! state, sky130 x.26 ("advSeal_6um pcell must overlap diff") and the
//! conditional seal-ring rule x.27 (D32: a seal ring asks for a
//! partnum*block placement unless a text says partnum_not_necessary).
//! Every case is placed under all eight symmetries at two translations.
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const harness = @import("harness.zig");
const Depth = harness.Depth;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const c = @import("drc_common.zig");

/// The x.27 rule: no seal ring on a chip with no partnum placement and no
/// waiver text (sky130 periphery rule x.27).
const x27 =
    \\layer partnum = placements("*partnum*block*")
    \\layer waived = extent().with_text(note, "partnum_not_necessary")
    \\layer allowed = partnum or waived
    \\layer chip_ok = extent().interacting(allowed)
    \\rule x.27 forbidden(seal.not_interacting(chip_ok))
    \\
;

pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    var cases: std.ArrayList(Fixture) = .empty;
    try treeInto(arena, &cases);
    try x26Into(arena, &cases);
    try x27Into(arena, &cases);
    try c.everyPlacementInto(arena, cases.items, out);
}

// ---- private ----

/// A layout of one rectangle on `layer`.
fn box(arena: Allocator, layer: []const u8, r: c.Rect) !Layout {
    var l: Layout = .{};
    try l.rect(arena, layer, r[0], r[1], r[2], r[3]);
    return l;
}

/// `TOP` holds a 100 x 50 bar at (-5000, -5000) and places `PAD_1` turned
/// 90 degrees at the origin, `core` mirrored in x at (0, 5000) (so it spans
/// x -200 to 0, y 5000 to 5200) and `INNER`
/// turned 180 degrees at (5000, 0); `PAD_1` holds a 300 x 100 bar and
/// places `INNER` at (1000, 0); `INNER` is a 100 x 100 square, `core` a
/// 200 x 200 one. So `PAD_1`'s box spans its bar and its `INNER`, 1100 x
/// 100; each `INNER` box is 100 x 100; `TOP`'s spans x from -5000 to 5000
/// and y from -5000 to 5200. No two boxes but `TOP`'s touch.
fn treeInto(arena: Allocator, cases: *std.ArrayList(Fixture)) !void {
    var l = try box(arena, "a", .{ -5000, -5000, -4900, -4950 });
    try l.place(arena, "PAD_1", .{ .turns = 1, .mirror = false }, 0, 0);
    try l.place(arena, "core", .{ .turns = 0, .mirror = true }, 0, 5000);
    try l.place(arena, "INNER", .{ .turns = 2, .mirror = false }, 5000, 0);
    var pad = try box(arena, "a", .{ 0, 0, 300, 100 });
    try pad.place(arena, "INNER", .identity, 1000, 0);
    try l.cell(arena, "PAD_1", pad);
    try l.cell(arena, "core", try box(arena, "a", .{ 0, 0, 200, 200 }));
    try l.cell(arena, "INNER", try box(arena, "a", .{ 0, 0, 100, 100 }));
    const deck = try c.newDeck(arena, &.{"a"},
        \\layer d0 = placements("PAD_*")
        \\layer d1 = placements("INNER", "core")
        \\layer d2 = placements("T?P")
        \\layer d3 = placements("pad_*")
        \\rule f0 forbidden(d0)
        \\rule f1 forbidden(d1)
        \\rule f2 forbidden(d2)
        \\rule f3 forbidden(d3)
        \\
    );
    try cases.append(arena, try c.fixture(arena, "derived/placements/tree", &.{"DRC-097"}, deck, l, &.{
        .{ "f0", try c.areas(arena, &.{110_000}) },
        .{ "f1", try c.areas(arena, &.{ 10_000, 10_000, 40_000 }) },
        .{ "f2", try c.areas(arena, &.{102_000_000}) },
        .{ "f3", &.{} },
    }));
}

/// x.26: three placements of 1000 x 200 seal cells: `advSeal_6um` at the
/// origin over a diff square, `advSeal_6um_b` at (0, 2000) over none, and
/// `otherSeal` at (0, 4000) over none, which the pattern does not match.
/// One box, 200,000 nm^2, is flagged.
fn x26Into(arena: Allocator, cases: *std.ArrayList(Fixture)) !void {
    var l = try box(arena, "diff", .{ 400, 50, 600, 150 });
    for ([_][]const u8{ "advSeal_6um", "advSeal_6um_b", "otherSeal" }, 0..) |name, k| {
        try l.place(arena, name, .identity, 0, @as(i64, @intCast(k)) * 2000);
        try l.cell(arena, name, try box(arena, "seal", .{ 0, 0, 1000, 200 }));
    }
    const deck = try c.newDeck(arena, &.{ "seal", "diff" }, "rule x.26 forbidden(placements(\"advSeal_6um*\").not_interacting(diff))\n");
    try cases.append(arena, try c.fixture(arena, "placements/x26", &.{"DRC-097"}, deck, l, &.{.{ "x.26", try c.areas(arena, &.{200_000}) }}));
}

/// x.27 on a 1000 x 100 seal bar in `TOP`: alone, flagged with its area;
/// beside a placed `sky130_partnum_block_v1` (a met1 square), clean; with
/// the text `partnum_not_necessary` on it, clean; with another text,
/// flagged; and a chip with no seal, clean.
fn x27Into(arena: Allocator, cases: *std.ArrayList(Fixture)) !void {
    const deck = try c.newDeck(arena, &.{ "seal", "met1", "note" }, x27);
    const seal: c.Rect = .{ 0, 0, 1000, 100 };
    const alone = try box(arena, "seal", seal);
    try cases.append(arena, try c.fixture(arena, "placements/x27/alone", &.{"DRC-095"}, deck, alone, &.{.{ "x.27", try c.areas(arena, &.{100_000}) }}));
    var with_part = try box(arena, "seal", seal);
    try with_part.place(arena, "sky130_partnum_block_v1", .identity, 2000, 0);
    try with_part.cell(arena, "sky130_partnum_block_v1", try box(arena, "met1", .{ 0, 0, 100, 100 }));
    try cases.append(arena, try c.fixture(arena, "placements/x27/partnum", &.{"DRC-095"}, deck, with_part, &.{.{ "x.27", &.{} }}));
    var waived = try box(arena, "seal", seal);
    try waived.label(arena, "note", 500, 50, "partnum_not_necessary");
    try cases.append(arena, try c.fixture(arena, "placements/x27/waived", &.{"DRC-095"}, deck, waived, &.{.{ "x.27", &.{} }}));
    var other = try box(arena, "seal", seal);
    try other.label(arena, "note", 500, 50, "partnum");
    try cases.append(arena, try c.fixture(arena, "placements/x27/other_text", &.{"DRC-095"}, deck, other, &.{.{ "x.27", try c.areas(arena, &.{100_000}) }}));
    try cases.append(arena, try c.fixture(arena, "placements/x27/no_seal", &.{"DRC-095"}, deck, try box(arena, "met1", .{ 0, 0, 100, 100 }), &.{.{ "x.27", &.{} }}));
}

// ---- tests ----

test "every placement-box fixture holds" {
    // Oracle: each fixture's expected answer, the box areas worked by hand
    // from the drawn hierarchy (the doc comments above), under every
    // symmetry at two translations.
    try c.checkGenerated(fixturesInto);
}
