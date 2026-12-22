//! sky130 lvtn.3b under both public readings of direction-dependent
//! spacing (DRC-055, D21), chosen by one deck switch, `lvtn_3b_magic`
//! (lvtn_cases.zig holds the deck, the layouts and the readings). Magic's
//! reading is held to the ledger of Magic's verdicts on those layouts
//! (tests/xcheck/lvtn_3b_magic.tsv), which lvtn_magic.zig holds to a live
//! Magic run under `-Dcomparison-tests`; KLayout's reading to the
//! projection metric's definition. `pdks/sky130.deck` ships the switch, on
//! Magic's reading, and is held to both the same way.
//!
//! Contents: tests only.

const std = @import("std");
const common = @import("common.zig");
const cases = @import("lvtn_cases.zig");
const gpa = common.gpa;
const Rect = cases.Rect;

// ---- tests ----

test "lvtn.3b: Magic's reading, from the gate along source and drain" {
    // Oracle: Magic's own verdicts on these layouts, the ledger
    // tests/xcheck/lvtn_3b_magic.tsv (lvtn_magic.zig holds it to a live
    // Magic run): an LVT gate 300 or 414 past the standard gate's drain
    // edge is flagged, 415 or 600 clean; 300 past its source edge flagged;
    // one across the gate's width or off its corner clean.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try cases.ledger(a);
    for (cases.cases, want) |cs, magic_says| {
        if (try cases.flagged(true, try cases.shapesOf(a, cs)) != magic_says) {
            std.debug.print("{s}: Magic's reading disagrees with Magic ({s})\n", .{ cs.name, if (magic_says) "flagged" else "clean" });
            return error.TestUnexpectedResult;
        }
    }
}

test "lvtn.3b: the KLayout reading, lvtn facing source and drain" {
    // Oracle: the DRC-055 fixture's definition (KLayout's projection
    // metric): lvtn [0, 500]² against a source or drain region (diffusion
    // without poly) beside it 234 away is flagged, 235 away clean; one
    // off its corner diagonally is clean. With the switch off the deck
    // holds this reading under the same rule name.
    const lvtn: Rect = .{ "lvtn", .{ 0, 0, 500, 500 } };
    try std.testing.expect(try cases.flagged(false, &.{ lvtn, .{ "diff", .{ 734, 100, 1100, 400 } } }));
    try std.testing.expect(!try cases.flagged(false, &.{ lvtn, .{ "diff", .{ 735, 100, 1100, 400 } } }));
    try std.testing.expect(!try cases.flagged(false, &.{ lvtn, .{ "diff", .{ 600, 600, 900, 900 } } }));
    // Magic's reading does not see a lone lvtn beside a diffusion.
    try std.testing.expect(!try cases.flagged(true, &.{ lvtn, .{ "diff", .{ 734, 100, 1100, 400 } } }));
}

test "lvtn.3b: the shipped sky130 deck gives Magic's verdicts, and the other reading with its switch off" {
    // Oracle: Magic's verdicts on these layouts, the ledger
    // tests/xcheck/lvtn_3b_magic.tsv (lvtn_magic.zig holds it to a live
    // Magic run). Off, the projection metric's definition with the periphery
    // manual's 0.235 um "of lvtn to pfet": an lvtn edge 234 from a pfet's
    // gate is flagged, 235 is clean, and so is any distance to an nfet's.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try cases.ledger(a);
    for (cases.cases, want) |cs, magic_says| {
        if (try cases.flaggedShipped(true, try cases.shapesOf(a, cs)) != magic_says) {
            std.debug.print("{s}: pdks/sky130.deck disagrees with Magic ({s})\n", .{ cs.name, if (magic_says) "flagged" else "clean" });
            return error.TestUnexpectedResult;
        }
    }
    const nfet = cases.nfet;
    const psdm: Rect = .{ "psdm", .{ -200, -200, 4200, 700 } };
    try std.testing.expect(try cases.flaggedShipped(false, &(nfet ++ .{ psdm, .{ "lvtn", .{ 1384, 0, 2000, 500 } } })));
    try std.testing.expect(!try cases.flaggedShipped(false, &(nfet ++ .{ psdm, .{ "lvtn", .{ 1385, 0, 2000, 500 } } })));
    try std.testing.expect(!try cases.flaggedShipped(false, &(nfet ++ .{.{ "lvtn", .{ 1384, 0, 2000, 500 } }})));
}
