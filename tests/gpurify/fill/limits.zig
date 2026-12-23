//! Every distance `gpurify fill` compares, at its limit and one database
//! unit inside it, on each path that compares it: the lattice, the packing
//! off it, and a re-fill of squares already drawn.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const work = @import("work.zig");
const Work = work.Work;
const Rect = work.Rect;
const Label = work.Label;

/// One fill of `shapes` over a die from the origin by `line`: `want`
/// squares, or for a re-fill how many of those in `shapes` stay.
const Case = struct { name: []const u8, line: []const u8 = plain, die: [2]i64, shapes: []const Rect = &.{}, options: gpurify.fill.Options = lattice, want: usize };

const lattice: gpurify.fill.Options = .{ .off_lattice = false };
const packing: gpurify.fill.Options = .{};
const refill: gpurify.fill.Options = .{ .off_lattice = false, .eco = true };

const plain = "size 1um space 500nm keep 300nm avoid [met1, nofill] keep_by [(nofill, 700nm)]";
const masks = " masks [(mask_a, fill1), (mask_b, fill2)] mask_space 1um";

/// mask_b's metal over everything, so every square goes on mask_a.
const all_b: Rect = .{ "mask_b", -1_000, -1_000, 9_000, 9_000 };

/// The ground net under one square, its cut in the square's middle: with
/// 400 nm round 200 nm nowhere else in 1 um.
const net: Rect = .{ "met2", 0, 0, 1_000, 1_000 };
const vss: Label = .{ "m2lbl", "VSS", 10, 10 };
const drawn: Rect = .{ "fill1", 0, 0, 1_000, 1_000 };
const drawn_cut: Rect = .{ "via1", 400, 400, 600, 600 };

const site = [2]i64{ 1_000, 1_000 };

const cases = [_]Case{
    // The die: its last site ends on its edge.
    .{ .name = "die", .die = site, .want = 1 },
    .{ .name = "die, inside", .die = .{ 999, 1_000 }, .want = 0 },
    // keep, square at a corner; keep_by.
    .{ .name = "keep", .die = site, .shapes = &.{.{ "met1", 1_300, 0, 2_000, 1_000 }}, .want = 1 },
    .{ .name = "keep, inside", .die = site, .shapes = &.{.{ "met1", 1_299, 0, 2_000, 1_000 }}, .want = 0 },
    .{ .name = "keep corner", .die = site, .shapes = &.{.{ "met1", 1_300, 1_299, 2_000, 2_000 }}, .want = 1 },
    .{ .name = "keep corner, inside", .die = site, .shapes = &.{.{ "met1", 1_299, 1_299, 2_000, 2_000 }}, .want = 0 },
    .{ .name = "keep_by", .die = site, .shapes = &.{.{ "nofill", 1_700, 0, 2_000, 1_000 }}, .want = 1 },
    .{ .name = "keep_by, inside", .die = site, .shapes = &.{.{ "nofill", 1_699, 0, 2_000, 1_000 }}, .want = 0 },
    // Off the lattice, whose one site the shape blocks: what is left holds
    // a square exactly, along x and along y.
    .{ .name = "keep, packed", .die = .{ 1_500, 1_000 }, .shapes = &.{.{ "met1", -100, 0, 200, 1_000 }}, .options = packing, .want = 1 },
    .{ .name = "keep, packed, inside", .die = .{ 1_500, 1_000 }, .shapes = &.{.{ "met1", -100, 0, 201, 1_000 }}, .options = packing, .want = 0 },
    .{ .name = "keep, packed up", .die = .{ 1_000, 1_500 }, .shapes = &.{.{ "met1", 0, -100, 1_000, 200 }}, .options = packing, .want = 1 },
    .{ .name = "keep, packed up, inside", .die = .{ 1_000, 1_500 }, .shapes = &.{.{ "met1", 0, -100, 1_000, 201 }}, .options = packing, .want = 0 },
    .{ .name = "keep_by, packed", .die = .{ 1_900, 1_000 }, .shapes = &.{.{ "nofill", -100, 0, 200, 1_000 }}, .options = packing, .want = 1 },
    .{ .name = "keep_by, packed, inside", .die = .{ 1_900, 1_000 }, .shapes = &.{.{ "nofill", -100, 0, 201, 1_000 }}, .options = packing, .want = 0 },
    // A square already drawn, against metal drawn since.
    .{ .name = "keep, re-filled", .die = site, .shapes = &.{ drawn, .{ "met1", 1_300, 0, 2_000, 1_000 } }, .options = refill, .want = 1 },
    .{ .name = "keep, re-filled, inside", .die = site, .shapes = &.{ drawn, .{ "met1", 1_299, 0, 2_000, 1_000 } }, .options = refill, .want = 0 },
    // space: to fill the design drew, between sites, to a larger square,
    // between packed squares, and between two already drawn.
    .{ .name = "space to drawn fill", .die = site, .shapes = &.{.{ "fill1", 1_500, 0, 2_000, 1_000 }}, .want = 1 },
    .{ .name = "space to drawn fill, inside", .die = site, .shapes = &.{.{ "fill1", 1_499, 0, 2_000, 1_000 }}, .want = 0 },
    .{ .name = "space to drawn fill, packed", .die = .{ 1_700, 1_000 }, .shapes = &.{.{ "fill1", -100, 0, 200, 1_000 }}, .options = packing, .want = 1 },
    .{ .name = "space to drawn fill, packed, inside", .die = .{ 1_700, 1_000 }, .shapes = &.{.{ "fill1", -100, 0, 201, 1_000 }}, .options = packing, .want = 0 },
    .{ .name = "space between sites", .die = .{ 2_500, 1_000 }, .want = 2 },
    .{ .name = "space between sites, inside", .die = .{ 2_499, 1_000 }, .want = 1 },
    .{ .name = "space to a larger square", .line = "size [1000nm, 200nm] space 200nm keep 0nm avoid [met1]", .die = .{ 1_400, 1_001 }, .want = 4 },
    .{ .name = "space to a larger square, inside", .line = "size [1001nm, 200nm] space 200nm keep 0nm avoid [met1]", .die = .{ 1_400, 1_001 }, .want = 1 },
    .{ .name = "space, packed", .die = .{ 3_000, 1_000 }, .shapes = &.{.{ "met1", -100, 0, 200, 1_000 }}, .options = packing, .want = 2 },
    .{ .name = "space, packed, inside", .die = .{ 2_999, 1_000 }, .shapes = &.{.{ "met1", -100, 0, 200, 1_000 }}, .options = packing, .want = 1 },
    .{ .name = "space, packed up", .die = .{ 1_000, 3_000 }, .shapes = &.{.{ "met1", 0, -100, 1_000, 200 }}, .options = packing, .want = 2 },
    .{ .name = "space, packed up, inside", .die = .{ 1_000, 2_999 }, .shapes = &.{.{ "met1", 0, -100, 1_000, 200 }}, .options = packing, .want = 1 },
    // Beside a square already placed: its neighbour's site is blocked low
    // down, so a row 400 nm up holds one more to its right, or to its left.
    .{ .name = "space, packed right of a square", .die = .{ 2_500, 1_500 }, .shapes = &.{.{ "met1", 1_600, -1_000, 2_500, 100 }}, .options = packing, .want = 2 },
    .{ .name = "space, packed right of a square, inside", .die = .{ 2_499, 1_500 }, .shapes = &.{.{ "met1", 1_600, -1_000, 2_500, 100 }}, .options = packing, .want = 1 },
    .{ .name = "space, packed left of a square", .die = .{ 2_500, 1_500 }, .shapes = &.{ .{ "met1", 0, -1_000, 900, 100 }, .{ "met1", -400, 0, -300, 1_500 } }, .options = packing, .want = 2 },
    .{ .name = "space, packed left of a square, inside", .die = .{ 2_500, 1_500 }, .shapes = &.{ .{ "met1", 0, -1_000, 900, 100 }, .{ "met1", -400, 0, -299, 1_500 } }, .options = packing, .want = 1 },
    .{ .name = "space, re-filled", .die = .{ 3_000, 1_000 }, .shapes = &.{ drawn, .{ "fill1", 1_500, 0, 2_500, 1_000 } }, .options = refill, .want = 2 },
    .{ .name = "space, re-filled, inside", .die = .{ 3_000, 1_000 }, .shapes = &.{ drawn, .{ "fill1", 1_499, 0, 2_499, 1_000 } }, .options = refill, .want = 1 },
    // On nothing of the density layer, though it may touch it.
    .{ .name = "density layer", .die = site, .shapes = &.{.{ "other", 1_000, 0, 2_000, 1_000 }}, .want = 1 },
    .{ .name = "density layer, inside", .die = site, .shapes = &.{.{ "other", 999, 0, 2_000, 1_000 }}, .want = 0 },
    // mask_space to its mask's metal and squares; a corner is 1 um off at
    // 600 by 800 nm. Rows 800 nm apart, the second 1.6 um along, put the
    // second square at such a corner of the first.
    .{ .name = "mask_space", .line = plain ++ masks, .die = site, .shapes = &.{ all_b, .{ "mask_a", 2_000, 0, 2_500, 500 } }, .want = 1 },
    .{ .name = "mask_space, inside", .line = plain ++ masks, .die = site, .shapes = &.{ all_b, .{ "mask_a", 1_999, 0, 2_500, 500 } }, .want = 0 },
    .{ .name = "mask_space corner", .line = plain ++ masks, .die = site, .shapes = &.{ all_b, .{ "mask_a", 1_600, 1_800, 2_500, 2_500 } }, .want = 1 },
    .{ .name = "mask_space corner, inside", .line = plain ++ masks, .die = site, .shapes = &.{ all_b, .{ "mask_a", 1_600, 1_799, 2_500, 2_500 } }, .want = 0 },
    .{ .name = "mask_space to a square", .line = "size 1um space 1000nm keep 0nm avoid [met1]" ++ masks, .die = .{ 3_000, 1_000 }, .shapes = &.{all_b}, .want = 2 },
    .{ .name = "mask_space to a square, inside", .line = "size 1um space 999nm keep 0nm avoid [met1]" ++ masks, .die = .{ 3_000, 1_000 }, .shapes = &.{all_b}, .want = 1 },
    .{ .name = "mask_space to a square's corner", .line = "size 1um space 800nm keep 0nm avoid [met1] stagger 1600nm" ++ masks, .die = .{ 2_600, 2_800 }, .shapes = &.{all_b}, .want = 2 },
    .{ .name = "mask_space to a square's corner, inside", .line = "size 1um space 799nm keep 0nm avoid [met1] stagger 1600nm" ++ masks, .die = .{ 2_600, 2_800 }, .shapes = &.{all_b}, .want = 1 },
    // tie_space to a cut the design drew, along x and at a corner 600 by
    // 800 nm off, and between two squares' cuts, 1.3 um apart.
    .{ .name = "tie_space", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, .{ "via1", 1_600, 400, 1_800, 600 } }, .want = 1 },
    .{ .name = "tie_space, inside", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, .{ "via1", 1_599, 400, 1_799, 600 } }, .want = 0 },
    .{ .name = "tie_space corner", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, .{ "via1", 1_200, 1_400, 1_400, 1_600 } }, .want = 1 },
    .{ .name = "tie_space corner, inside", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, .{ "via1", 1_200, 1_399, 1_400, 1_599 } }, .want = 0 },
    .{ .name = "tie_space between ties", .line = plain ++ tied(1_300), .die = .{ 2_500, 1_000 }, .shapes = &.{.{ "met2", 0, 0, 2_500, 1_000 }}, .want = 2 },
    .{ .name = "tie_space between ties, inside", .line = plain ++ tied(1_301), .die = .{ 2_500, 1_000 }, .shapes = &.{.{ "met2", 0, 0, 2_500, 1_000 }}, .want = 1 },
    .{ .name = "tie_space, re-filled", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, drawn, drawn_cut, .{ "via1", 1_600, 400, 1_800, 600 } }, .options = refill, .want = 1 },
    .{ .name = "tie_space, re-filled, inside", .line = plain ++ tied(1_000), .die = site, .shapes = &.{ net, drawn, drawn_cut, .{ "via1", 1_599, 400, 1_799, 600 } }, .options = refill, .want = 0 },
    // A square beside a cut the design drew, but not on it.
    .{ .name = "design cut", .line = plain ++ tied(100), .die = site, .shapes = &.{ net, .{ "via1", 1_000, 400, 1_200, 600 } }, .want = 1 },
    .{ .name = "design cut, inside", .line = plain ++ tied(100), .die = site, .shapes = &.{ net, .{ "via1", 999, 400, 1_199, 600 } }, .want = 0 },
    // tie_enclosure in the ground shape, and in the square.
    .{ .name = "tie_enclosure in the net", .line = plain ++ tied(100), .die = site, .shapes = &.{net}, .want = 1 },
    .{ .name = "tie_enclosure in the net, inside", .line = plain ++ tied(100), .die = site, .shapes = &.{.{ "met2", 0, 0, 1_000, 999 }}, .want = 0 },
    .{ .name = "tie_enclosure in the net, re-filled", .line = plain ++ tied(100), .die = site, .shapes = &.{ net, drawn, drawn_cut }, .options = refill, .want = 1 },
    .{ .name = "tie_enclosure in the net, re-filled, inside", .line = plain ++ tied(100), .die = site, .shapes = &.{ .{ "met2", 0, 0, 1_000, 999 }, drawn, drawn_cut }, .options = refill, .want = 0 },
    .{ .name = "tie_enclosure in the square", .line = "size [1200nm, 1000nm] space 500nm keep 300nm avoid [met1]" ++ tied(100), .die = site, .shapes = &.{.{ "met2", -500, -500, 1_500, 1_500 }}, .want = 1 },
    .{ .name = "tie_enclosure in the square, inside", .line = "size [1200nm, 999nm] space 500nm keep 300nm avoid [met1]" ++ tied(100), .die = site, .shapes = &.{.{ "met2", -500, -500, 1_500, 1_500 }}, .want = 0 },
    // link: the run two squares face along (1 um less the row's shift), the
    // gap a bar crosses (`space`, no more), and the keep along the bar.
    .{ .name = "link width", .line = "size 1um space 500nm keep 300nm avoid [met1] stagger 600nm" ++ tied(100) ++ " link 400nm", .die = .{ 1_601, 2_500 }, .shapes = &.{net}, .want = 2 },
    .{ .name = "link width, inside", .line = "size 1um space 500nm keep 300nm avoid [met1] stagger 601nm" ++ tied(100) ++ " link 400nm", .die = .{ 1_601, 2_500 }, .shapes = &.{net}, .want = 1 },
    .{ .name = "link gap", .line = "size [1000nm, 200nm] space 200nm keep 0nm avoid [met1]" ++ tied(100) ++ " link 100nm", .die = .{ 1_400, 1_000 }, .shapes = &.{net}, .want = 4 },
    .{ .name = "link gap, past it", .line = "size [999nm, 200nm] space 200nm keep 0nm avoid [met1]" ++ " ground \"VSS\" tie via1 tie_size 199nm tie_enclosure 400nm tie_space 100nm link 100nm", .die = .{ 1_400, 1_000 }, .shapes = &.{net}, .want = 1 },
    .{ .name = "link keep", .line = "size 1um space 500nm keep 100nm avoid [met1]" ++ tied(100) ++ " link 400nm", .die = .{ 1_000, 2_500 }, .shapes = &.{ net, .{ "met1", 800, 1_200, 900, 1_300 } }, .want = 2 },
    .{ .name = "link keep, inside", .line = "size 1um space 500nm keep 100nm avoid [met1]" ++ tied(100) ++ " link 400nm", .die = .{ 1_000, 2_500 }, .shapes = &.{ net, .{ "met1", 799, 1_200, 900, 1_300 } }, .want = 1 },
};

// ---- private ----

/// The keys of a tie with 400 nm round a 200 nm cut, `space` nm apart.
fn tied(comptime space: u32) []const u8 {
    return std.fmt.comptimePrint(" ground \"VSS\" tie via1 tie_size 200nm tie_enclosure 400nm tie_space {d}nm", .{space});
}

/// Every layer a case draws, a stack whose coupling reaches 1 um, a
/// minimum no fill reaches, and the `fill` line.
fn deck(gpa: Allocator, line: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa,
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\layer fill1 = gds(1, 1)
        \\layer fill2 = gds(1, 2)
        \\layer other = gds(1, 3)
        \\layer m1lbl = gds(1, 5)
        \\layer mask_a = gds(1, 8)
        \\layer mask_b = gds(1, 9)
        \\layer nofill = gds(2, 0)
        \\layer die = gds(3, 0)
        \\layer met2 = gds(4, 0)
        \\layer m2lbl = gds(4, 5)
        \\layer via1 = gds(5, 0)
        \\layer m1all = met1 or fill1 or fill2 or other
        \\connect conductors [met1, fill1, met2]
        \\connect via via1 [fill1, met2]
        \\connect label m1lbl names met1
        \\connect label m2lbl names met2
        \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex fill1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
        \\pex met2 thickness 100nm height 1600nm sheet 0.1ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 40aF/um
        \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
        \\extraction rcc coupling_halo 10
        \\rule pd.min density(m1all, die; window: 5um, step: 5um) >= 1
        \\fill fill1 for m1all {s}
        \\
    , .{line});
}

fn run(c: Case, labels: []const Label) !struct { usize, f64 } {
    var rects: std.ArrayList(Rect) = .empty;
    defer rects.deinit(testing.allocator);
    try rects.append(testing.allocator, .{ "die", 0, 0, c.die[0], c.die[1] });
    try rects.appendSlice(testing.allocator, c.shapes);
    var w: Work = try .init(try deck(testing.allocator, c.line), rects.items, labels);
    defer w.deinit();
    const filled = (try w.fill(c.options))[0];
    var n: usize = 0;
    for (filled) |f| n += if (c.options.eco) f.kept else f.squares.len;
    return .{ n, if (filled[0].coupling.len > 0) filled[0].coupling[0].added_ff else 0 };
}

// ---- tests ----

test "every distance fill keeps holds at its limit and not one unit inside it" {
    // Oracle: hand-derived, each case a die with room for the squares it
    // names and one shape or one key that decides whether they stand.
    var bad: usize = 0;
    for (cases) |c| {
        const n, _ = run(c, if (std.mem.indexOf(u8, c.line, "ground") != null) &.{vss} else &.{}) catch |e| {
            std.debug.print("{s}: {t}\n", .{ c.name, e });
            return e;
        };
        if (n == c.want) continue;
        std.debug.print("{s}: {d} squares, wanted {d}\n", .{ c.name, n, c.want });
        bad += 1;
    }
    try testing.expectEqual(0, bad);
}

test "a critical net's keep, reach and crossing hold at their limits" {
    // Oracle: hand-derived on one site 1 um wide. The clock keeps 700 nm
    // where other metal keeps 300. It couples across less than ten
    // thicknesses, 1 um, and has faded to nothing there. Under a bound a
    // square may touch the clock on another metal in the view from above,
    // and not overlap it.
    const line = plain ++ " critical \"CLK\" critical_keep 700nm";
    const clock: Label = .{ "m1lbl", "CLK", 2_100, 500 };
    for ([_]i64{ 1_700, 1_699 }, [_]usize{ 1, 0 }) |x, want| {
        const n, _ = try run(.{ .name = "", .line = line, .die = site, .shapes = &.{.{ "met1", x, 0, 2_500, 1_000 }}, .want = want }, &.{clock});
        try testing.expectEqual(want, n);
    }
    for ([_]i64{ 1_999, 2_000 }, [_]bool{ true, false }) |x, couples| {
        const n, const added = try run(.{ .name = "", .line = line, .die = site, .shapes = &.{.{ "met1", x, 0, 2_500, 1_000 }}, .want = 1 }, &.{clock});
        try testing.expectEqual(1, n);
        try testing.expectEqual(couples, added > 0);
    }
    for ([_]i64{ 1_000, 999 }, [_]usize{ 1, 0 }) |x, want| {
        const n, _ = try run(.{ .name = "", .line = line ++ " max_coupling 1fF", .die = site, .shapes = &.{.{ "met2", x, 0, 2_500, 1_000 }}, .want = want }, &.{.{ "m2lbl", "CLK", 2_100, 500 }});
        try testing.expectEqual(want, n);
    }
}
