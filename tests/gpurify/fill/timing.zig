//! Timing-aware `gpurify fill` (report F22): a critical net's larger
//! keep-out, the capacitance fill adds to it (floating and grounded)
//! against the extraction's form for two facing wires, worked by hand, and
//! series capacitors, and the deck's bound on it.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const testgen = @import("testgen");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;

/// One square's coupling to the clock wire, 1 um away along 1 um under a
/// reach of 2 um: 26.78288 aF, in fF.
const lateral_ff = facingFf(1, 1, 1, 2);

/// One 1 um square's capacitance to ground: 30 aF/um² over 1 um² plus
/// 40 aF/um along its 4 um perimeter, 190 aF, in fF.
const ground_ff = (30.0 * 1.0 + 40.0 * 4.0) / 1000.0;

/// What a floating square adds to the clock: the lateral coupling in
/// series with the square's own capacitance to ground (two capacitors in
/// series, the piece charge-free): 23.47393 aF, in fF.
const floating_ff = lateral_ff * ground_ff / (lateral_ff + ground_ff);

/// The die and the clock wire up its left edge, 1 um wide.
const die: Rect = .{ "die", 0, 0, 10_000, 10_000 };
const clk: Rect = .{ "met1", 0, 0, 1_000, 10_000 };

// ---- private ----

/// Two sidewalls that face each other along `run` across `gap`, µm, fF:
/// the PEX page's form for wires 0.1 um thick, 1 um over a plane, k 3.9,
/// written out again. The net's wire counts as wide as the `reach`, and a
/// gap over nine tenths of that fades out to none at it. ε₀ = 8.8541878128 aF/um
/// (CODATA 2018).
fn facingFf(run: f64, gap: f64, wide: f64, reach: f64) f64 {
    var sum: f64 = 0;
    for ([_]f64{ wide, reach }) |w| sum += 0.1 / gap * @exp(-0.0546 * gap) + 1.3 * w / (w + 5.33 * gap) + 0.868 * std.math.pow(f64, w / (w + gap), 0.235) * @exp(-0.644 * gap);
    return 8.8541878128 * 3.9 * run * @min(1.0, 10.0 - 10.0 * gap / reach) * sum / 2.0 / 1000.0;
}

/// A 10 um die with a labelled met1 stack (100 nm thick, k 3.9, a
/// coupling halo of twenty thicknesses: 2 um), a minimum density of 0.3, and
/// a `fill` line naming `CLK*` critical with `keys` after it. With
/// `grounded`, fill1 is a conductor PEX treats as grounded fill.
fn deck(gpa: Allocator, grounded: bool, keys: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer m1lbl = gds(1, 5)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [met1{s}]
        \\connect label m1lbl names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\extraction rcc coupling_halo 20
        \\{s}
        \\rule pd.min density(m1all, die; window: 10um, step: 10um) >= 0.3
        \\rule f.d space(fill1, met1) >= 1um
        \\fill fill1 for m1all size 1um space 1um keep 1um avoid [met1] critical "CLK*" {s}
        \\
    , .{ if (grounded) ", fill1" else "", if (grounded) "pex fill1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um\npex_fill fill1 grounded" else "", keys });
}

test "fill reports the coupling it adds to a critical net, two facing walls per facing square" {
    // Oracle: the hand-worked form (`facingFf`). The clock wire runs up x = 0 to
    // 1 um; sites are 1 um squares on a 2 um pitch. The column at x = 2 um
    // is 1 um from the wire (inside the 2 um halo) and faces it along a
    // 1 um run: each of its five floating squares adds `floating_ff`; the
    // columns at 4 um and beyond are 3 um away, past the halo, and add nothing. The
    // minimum takes all twenty free sites.
    var w: Work = try .init(try deck(testing.allocator, false, "critical_keep 1um"), &.{ die, clk }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(20, filled.squares.len);
    try testing.expectEqual(1, filled.coupling.len);
    try testing.expectEqualStrings("CLK", filled.coupling[0].net);
    try testing.expectApproxEqRel(5.0 * floating_ff, filled.coupling[0].added_ff, 1e-12);
}

test "a critical net whose only label lies on no shape is refused, naming the label" {
    // Oracle: docs/src/reference/deck/fill-and-enhance.md (Timing-aware
    // fill): the wire may be the clock, and no label says so; a stray text
    // no `critical` pattern matches stops nothing.
    for ([_]struct { []const u8, bool }{ .{ "CLK", true }, .{ "DATA", false } }) |case| {
        var w: Work = try .init(try deck(testing.allocator, false, "critical_keep 1um"), &.{ die, clk }, &.{.{ "m1lbl", case[0], 50_000, 50_000 }});
        defer w.deinit();
        if (case[1]) try testing.expectError(error.UnplacedNet, w.fill(.{})) else try testing.expectEqual(20, (try w.fill(.{}))[0][0].squares.len);
    }
}

test "grounded fill adds its whole lateral coupling to a critical net" {
    // Oracle: the hand-worked form. `pex_fill fill1 grounded` ties
    // each square to ground, so the clock gains each facing square's
    // lateral coupling whole: five times `lateral_ff`, more than floating.
    var w: Work = try .init(try deck(testing.allocator, true, "critical_keep 1um"), &.{ die, clk }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(20, filled.squares.len);
    try testing.expectApproxEqRel(5.0 * lateral_ff, filled.coupling[0].added_ff, 1e-12);
}

test "max_coupling bounds the coupling a critical net gains" {
    // Oracle: the hand-worked form against the bound. With
    // `max_coupling 75aF` two squares of the x = 2 um column fit
    // (53.566 aF) and a third would pass 75 aF (80.349): the column keeps
    // rows 0 and 1, the other fifteen add nothing, and the net gains two.
    var w: Work = try .init(try deck(testing.allocator, false, "critical_keep 1um max_coupling 75aF"), &.{ die, clk }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    try testing.expectEqual(17, filled.squares.len);
    try testing.expectApproxEqRel(2.0 * floating_ff, filled.coupling[0].added_ff, 1e-12);
    try testing.expect(filled.coupling[0].added_ff <= 75.0 / 1000.0);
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
    var w: Work = try .init(try deck(testing.allocator, false, "critical_keep 1500nm"), &.{ die, clk, other }, &.{.{ "m1lbl", "CLK", 500, 5_000 }});
    defer w.deinit();
    const filled = (try w.fill(.{}))[0][0];
    for (filled.squares) |s| try testing.expect(s.xlo == 4_000 or s.xlo == 6_000);
    try testing.expectEqual(10, filled.squares.len);
    try testing.expectEqual(@as(f64, 0), filled.coupling[0].added_ff);
    try testing.expectEqual(0, (try w.drc("out.gds")).len);
}

test "the reported coupling is that of the squares written, wherever short windows are packed again" {
    // Oracle: the coupling summed afresh over the squares in the written
    // layout by the hand-worked form (grounded fill: the lateral
    // coupling whole) to the one rectangle the clock is, on 10 random
    // layouts. No window reaches its minimum, so the ones along the clock,
    // which hold the squares that couple to it, are all packed again.
    const text =
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer m1lbl = gds(1, 5)
        \\layer die = gds(3, 0)
        \\layer m1all = met1 or fill1
        \\connect conductors [met1, fill1]
        \\connect label m1lbl names met1
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex fill1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex_fill fill1 grounded
        \\extraction rcc coupling_halo 10
        \\rule pd.min density(m1all, die; window: 5um, step: 5um) >= 0.8
        \\fill fill1 for m1all size 700nm space 300nm keep 300nm avoid [met1] critical "CLK" critical_keep 300nm
        \\
    ;
    var moved: usize = 0;
    for (0..10) |seed| {
        var rng: testgen.Rng = .init(seed);
        const x = rng.range(60, 130) * 100;
        const clock: Rect = .{ "met1", x, 1_000, x + 400, 19_000 };
        var rects: std.ArrayList(Rect) = .empty;
        defer rects.deinit(testing.allocator);
        try rects.appendSlice(testing.allocator, &.{ .{ "die", 0, 0, 20_000, 20_000 }, clock });
        for (0..@intCast(rng.range(2, 8))) |_| {
            const wx = rng.range(0, 180) * 100;
            const wy = rng.range(0, 180) * 100;
            if (wx <= x + 400 and x <= wx + 1_500) continue; // it would be the clock's
            try rects.append(testing.allocator, .{ "met1", wx, wy, wx + 1_500, wy + rng.range(4, 20) * 100 });
        }
        var w: Work = try .init(try testing.allocator.dupe(u8, text), rects.items, &.{.{ "m1lbl", "CLK", x + 200, 10_000 }});
        defer w.deinit();
        const alone = (try w.fill(.{ .off_lattice = false }))[1];
        const got = try w.fill(.{});
        moved += @intFromBool(!std.mem.eql(u8, alone, got[1]));
        var want: f64 = 0;
        for (try w.boxes("out.gds", "fill1")) |b| {
            // Beside the clock, or past one of its ends.
            const across = @min(b[2], clock[3]) - @max(b[0], clock[1]);
            const up = @min(b[3], clock[4]) - @max(b[1], clock[2]);
            const run: f64 = @floatFromInt(@max(across, up));
            const gap: f64 = @floatFromInt(-@min(across, up));
            const deep: f64 = @floatFromInt(if (across < up) b[2] - b[0] else b[3] - b[1]);
            if (run > 0 and gap > 0 and gap <= 1_000) want += facingFf(run / 1000, gap / 1000, deep / 1000, 1);
        }
        errdefer std.debug.print("seed {d}: {d} fF reported, {d} fF written\n", .{ seed, got[0][0].coupling[0].added_ff, want });
        try testing.expect(want > 0);
        try testing.expectApproxEqRel(want, got[0][0].coupling[0].added_ff, 1e-9);
    }
    try testing.expect(moved > 5);
}
