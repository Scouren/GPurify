//! Timing-aware `gpurify fill` (report F22): a critical net's larger
//! keep-out, the lateral coupling fill adds to it against a hand-worked
//! parallel-plate value, and the deck's bound on that coupling.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;

/// One square's coupling to the clock wire: `ε₀·k·t·L/S` with ε₀ =
/// 8.8541878128 aF/um (CODATA 2018), k = 3.9, t = 0.1 um, L = S = 1 um:
/// 3.45313324699 aF, in fF.
const per_square_ff = 8.8541878128 * 3.9 * 0.1 * 1.0 / 1.0 / 1000.0;

/// The die and the clock wire up its left edge, 1 um wide.
const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };
const clk: Rect = .{ "met1", 0, 0, 1_000, 10_000 };

// ---- private ----

/// A 10 um die with a labelled met1 stack (100 nm thick, k 3.9, a
/// coupling halo of ten thicknesses: 1 um), a minimum density of 0.3, and
/// a `fill` line naming `CLK*` critical with `keys` after it.
fn deck(gpa: Allocator, keys: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer m1lbl = gds(1, 5)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [met1]
        \\connect label m1lbl names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\extraction rcc coupling_halo 10
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3
        \\rule f.d space(fill1, met1) >= 1um
        \\fill fill1 for m1all size 1um space 1um keep 1um avoid [met1] critical "CLK*" {s}
        \\
    , .{keys});
}

test "fill reports the coupling it adds to a critical net, a parallel plate per facing square" {
    // Oracle: hand-worked parallel plates. The clock wire runs up x = 0 to
    // 1 um; sites are 1 um squares on a 2 um pitch. The column at x = 2 um
    // is 1 um from the wire (inside the 1 um halo) and faces it along a
    // 1 um run: each of its five squares adds `per_square_ff`; the columns
    // at 4 um and beyond are past the halo and add nothing. The minimum
    // takes all twenty free sites.
    var w: Work = try .init(try deck(testing.allocator, "critical_keep 1um"), &.{ die, clk }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(20, filled.squares.len);
    try testing.expectEqual(1, filled.coupling.len);
    try testing.expectEqualStrings("CLK", filled.coupling[0].net);
    try testing.expectApproxEqRel(5.0 * per_square_ff, filled.coupling[0].added_ff, 1e-12);
}

test "max_coupling bounds the coupling a critical net gains" {
    // Oracle: hand-worked parallel plates against the bound. With
    // `max_coupling 10aF` two squares of the x = 2 um column fit (6.906 aF)
    // and a third would pass 10 aF: the column keeps rows 0 and 1, the
    // other fifteen squares add nothing, and the net gains exactly two.
    var w: Work = try .init(try deck(testing.allocator, "critical_keep 1um max_coupling 10aF"), &.{ die, clk }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(17, filled.squares.len);
    try testing.expectApproxEqRel(2.0 * per_square_ff, filled.coupling[0].added_ff, 1e-12);
    try testing.expect(filled.coupling[0].added_ff <= 10.0 / 1000.0);
    var near: usize = 0;
    for (filled.squares) |s| near += @intFromBool(s.xlo == 2_000);
    try testing.expectEqual(2, near);
}

test "a critical net keeps its larger keep-out, other nets the line's keep" {
    // Oracle: hand-derived. `critical_keep 1500nm` shuts the x = 2 um
    // column beside the clock (1 um away), so nothing couples to it; an
    // unlabelled wire at x = 9 to 10 um keeps only the line's 1 um, which
    // leaves the x = 6 um column (2 um from it) but not x = 8 um (on it).
    const other: Rect = .{ "met1", 9_000, 0, 10_000, 10_000 };
    var w: Work = try .init(try deck(testing.allocator, "critical_keep 1500nm"), &.{ die, clk, other }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    for (filled.squares) |s| try testing.expect(s.xlo == 4_000 or s.xlo == 6_000);
    try testing.expectEqual(10, filled.squares.len);
    try testing.expectEqual(@as(f64, 0), filled.coupling[0].added_ff);
    try testing.expectEqual(0, (try w.drc("out.gds")).len);
}
