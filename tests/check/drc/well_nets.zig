//! Deep n-well as a net (D30, catalog DRC-081): sky130 nwell.7 spaces an
//! n-well from a deep n-well on another net, which needs deep n-well to
//! carry one. A deck opts in with the connect lines it already has: deep
//! n-well listed as a conductor, joined to each n-well it overlaps through
//! their overlap as a cut. The shipped sky130 deck does not, since that
//! would change its extraction and LVS goldens; these fixtures do.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const kinds = @import("drc_kinds/root.zig");
const Measurement = check.report.Measurement;
const len = kinds.len;

const head =
    \\grid 5nm
    \\layer dnwell = gds(64, 18)
    \\layer nwell = gds(64, 20)
    \\layer dnwell_tie = dnwell and nwell
    \\connect conductors [nwell, dnwell]
    \\connect touch_within_layer
    \\
;
const tie = "connect via dnwell_tie [nwell, dnwell]\n";
const rule = "rule nwell.7 space(nwell, dnwell; nets: different) >= 4.5um\n";

/// A 10 um deep n-well D; its ring R overlapping its right edge; W1 4 um
/// right of D; W2 5 um above it.
const layout = [_]kinds.Rect{
    .{ "dnwell", .{ 0, 0, 10_000, 10_000 } },
    .{ "nwell", .{ 9_000, 0, 11_000, 10_000 } },
    .{ "nwell", .{ 14_000, 0, 16_000, 2_000 } },
    .{ "nwell", .{ 0, 15_000, 2_000, 17_000 } },
};

// ---- tests ----

test "nwell.7: an n-well near a deep n-well on another net is flagged, its own ring is not" {
    // Oracle: construct-from-answer on a 1 nm grid, sky130 nwell.7 (4.5 um,
    // deep n-well to n-well on separate nets): R overlaps D, so the tie
    // makes them one net and R is clean; W1 is 4000 from D on its own net,
    // flagged; W2 is 5000 from D, clean. Without the tie line R is a net of
    // its own over D, so it is flagged too, at 0.
    const want = [2]Measurement{ len(4_000), len(4_500) };
    var tied = try kinds.runRects(head ++ tie ++ rule, &layout);
    defer tied.deinit();
    try testing.expectEqualSlices([2]Measurement, &.{want}, try kinds.pairs(&tied, "nwell.7"));
    var apart = try kinds.runRects(head ++ rule, &layout);
    defer apart.deinit();
    const got = try kinds.pairs(&apart, "nwell.7");
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqual(@as(usize, 1), kinds.countOf(got, want));
    try testing.expectEqual(@as(usize, 1), kinds.countOf(got, .{ len(0), len(4_500) }));
}
