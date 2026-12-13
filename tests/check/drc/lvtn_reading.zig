//! sky130 lvtn.3b under both public readings of direction-dependent
//! spacing (DRC-055, D21), chosen by one deck switch, `lvtn_3b_magic`.
//! Magic's sky130 technology file reads the rule from the gate: from each
//! source or drain edge of a transistor without lvtn, 415 nm out into the
//! diffusion must hold no low-threshold transistor (`edge4way allfetsnolvt
//! allactivenonfet 415 ~(pfetlvt,nfetlvt,pdiodelvt,ndiodelvt)/a ...`).
//! The deck writes that as a box 415 nm out from each standard gate's
//! source and drain edges, which must not overlap a gate under lvtn.
//! sky130's KLayout deck reads it as lvtn facing source and drain closer
//! than 235 nm by projection (`space(lvtn, sd, projection)`, as the rows
//! of DRC-055 pin it). Each case states both verdicts; Magic's are its
//! own, recorded from Magic 8.3.681 with the sky130A technology file
//! open_pdks 0ec4fa67 builds (`drc check`, `drc listall why`, the lvtn.3b
//! message), on these layouts written to GDS with an nsdm implant
//! (93/44) over x -200..4200, y -200..1700 so Magic reads nfets.
//!
//! Contents: tests only.

const std = @import("std");
const common = @import("common.zig");
const gpa = common.gpa;
const F = common.Finding;

/// The deck: base layers, the switch bound to `{s}`, both readings.
const deck_text =
    \\grid 1nm
    \\layer diff = gds(65, 20)
    \\layer poly = gds(66, 20)
    \\layer lvtn = gds(125, 44)
    \\layer gate = poly and diff
    \\layer sd = diff not poly
    \\let lvtn_3b_magic = {s}
    \\if lvtn_3b_magic {{
    \\    layer lvtn_3b_std = gate not lvtn
    \\    layer lvtn_3b_lvt = gate and lvtn
    \\    layer lvtn_3b_sd = lvtn_3b_std.edges() and sd.edges()
    \\    layer lvtn_3b_zone = lvtn_3b_sd.extended(begin: 0nm, end: 0nm, out: 415nm, in: 0nm)
    \\    rule lvtn.3b forbidden(lvtn_3b_zone and lvtn_3b_lvt)
    \\}}
    \\if not lvtn_3b_magic {{
    \\    rule lvtn.3b space(lvtn, sd, projection) >= 235nm
    \\}}
    \\
;

/// A standard nfet: a diffusion strip 500 tall and a 150-wide gate at x
/// 1000..1150, its source and drain edges vertical.
const nfet = [_]Rect{ .{ "diff", .{ 0, 0, 4000, 500 } }, .{ "poly", .{ 1000, -200, 1150, 600 } } };

const Rect = struct { []const u8, [4]i64 };

// ---- private ----

/// Runs the deck with the switch at `magic` over `shapes`: whether
/// lvtn.3b flags them.
fn flagged(magic: bool, shapes: []const Rect) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var l: common.Layout = .{};
    defer l.deinit();
    for (shapes) |r| try l.rect(r[0], r[1][0], r[1][1], r[1][2], r[1][3]);
    var run = try common.run(try std.fmt.allocPrint(a, deck_text, .{if (magic) "true" else "false"}), &l);
    defer run.deinit();
    const row = run.row("lvtn.3b");
    try std.testing.expectEqual(@import("check").report.Outcome.ran, row.outcome);
    return row.findings.len > 0;
}

// ---- tests ----

test "lvtn.3b: Magic's reading, from the gate along source and drain" {
    // Oracle: Magic's own verdicts on these layouts (the module doc). An
    // LVT gate (150 wide, lvtn over it) on the same strip `g` past the
    // standard gate's drain edge: flagged at 300 and 414, clean at 415
    // and 600, and flagged on the source side at 300. An LVT gate on a
    // second strip 300 above (the gate-width direction) and one off the
    // gate's corner: clean.
    const cases = [_]struct { []const u8, []const Rect, bool }{
        .{ "drain_300", &.{ .{ "poly", .{ 1450, -200, 1600, 700 } }, .{ "lvtn", .{ 1450, -300, 1650, 800 } } }, true },
        .{ "drain_414", &.{ .{ "poly", .{ 1564, -200, 1714, 700 } }, .{ "lvtn", .{ 1564, -300, 1764, 800 } } }, true },
        .{ "drain_415", &.{ .{ "poly", .{ 1565, -200, 1715, 700 } }, .{ "lvtn", .{ 1565, -300, 1765, 800 } } }, false },
        .{ "drain_600", &.{ .{ "poly", .{ 1750, -200, 1900, 700 } }, .{ "lvtn", .{ 1750, -300, 1950, 800 } } }, false },
        .{ "source_300", &.{ .{ "poly", .{ 550, -200, 700, 600 } }, .{ "lvtn", .{ 500, -300, 700, 800 } } }, true },
        .{ "width_300", &.{ .{ "diff", .{ 0, 800, 4000, 1300 } }, .{ "poly", .{ 1000, 700, 1150, 1500 } }, .{ "lvtn", .{ 950, 650, 1250, 1600 } } }, false },
        .{ "corner", &.{ .{ "diff", .{ 1300, 800, 4000, 1300 } }, .{ "poly", .{ 1450, 700, 1600, 1400 } }, .{ "lvtn", .{ 1400, 650, 1700, 1500 } } }, false },
    };
    for (cases) |cs| {
        var shapes: std.ArrayList(Rect) = .empty;
        defer shapes.deinit(gpa);
        try shapes.appendSlice(gpa, &nfet);
        try shapes.appendSlice(gpa, cs[1]);
        if (try flagged(true, shapes.items) != cs[2]) {
            std.debug.print("{s}: Magic's reading disagrees with Magic ({s})\n", .{ cs[0], if (cs[2]) "flagged" else "clean" });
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
    try std.testing.expect(try flagged(false, &.{ lvtn, .{ "diff", .{ 734, 100, 1100, 400 } } }));
    try std.testing.expect(!try flagged(false, &.{ lvtn, .{ "diff", .{ 735, 100, 1100, 400 } } }));
    try std.testing.expect(!try flagged(false, &.{ lvtn, .{ "diff", .{ 600, 600, 900, 900 } } }));
    // Magic's reading does not see a lone lvtn beside a diffusion.
    try std.testing.expect(!try flagged(true, &.{ lvtn, .{ "diff", .{ 734, 100, 1100, 400 } } }));
}
