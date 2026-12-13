//! LVS-078: the reference read by its writer's conventions, and pins left
//! out of the comparison (report id L17), as fixtures. Each case's reference
//! is compared under the deck word and without it; the verdicts are worked
//! by hand from docs/src/reference/deck/lvs-controls.md (Netlist
//! conventions, Ignored pins).
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const harness = @import("harness.zig");
const Depth = harness.Depth;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const Dev = circuit.Dev;
const Circuit = circuit.Circuit;
const lf = @import("lvs_fixture.zig");

pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    try multiplierInto(arena, out);
    try reversedInto(arena, out);
    try impliedInto(arena, out);
    try ignoredPinInto(arena, out);
}

// ---- private ----

/// The layout of `drawn` against `written`'s card under `controls` (deck
/// lines), claiming `matched`.
fn under(arena: Allocator, name: []const u8, controls: []const u8, drawn: *const Circuit, written: *const Circuit, matched: bool) !Fixture {
    const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, controls });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/conventions/{s}", .{name}), &.{"LVS-078"}, deck, lf.lvs);
    f.layout = try circuit.draw(arena, drawn);
    try f.claim(arena, .{ .lvs = matched });
    f.reference = try circuit.spice(arena, written);
    return f;
}

/// `lvs multiplier_name`: a card stating `mult = k` is `k` devices in
/// parallel only when the deck names `mult`; `m` and `mult` multiply.
fn multiplierInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const two = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 2, 1) });
    const four = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 2, 1), Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 2, 1) });
    const mult2 = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).param("mult", 2.0)});
    const m2_mult2 = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).times(2).param("mult", 2.0)});
    const named = "lvs multiplier_name \"mult\"\n";
    const cases = [_]struct { []const u8, []const u8, *const Circuit, *const Circuit, bool }{
        .{ "mult2_vs_two", named, &two, &mult2, true },
        .{ "mult2_vs_two_unnamed", "", &two, &mult2, false },
        .{ "m2_mult2_vs_four", named, &four, &m2_mult2, true },
        .{ "m2_mult2_vs_two", named, &two, &m2_mult2, false },
    };
    for (cases) |case| try out.append(arena, try under(arena, case[0], case[1], case[2], case[3], case[4]));
}

/// `lvs reverse_wl`: the reference writes a transistor's length as `w` and
/// its width as `l`.
fn reversedInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const drawn = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).sized(2000, 150)});
    const traded = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).sized(150, 2000)});
    const reverse = "lvs reverse_wl\n";
    const cases = [_]struct { []const u8, []const u8, *const Circuit, bool }{
        .{ "reversed_wl", reverse, &traded, true },
        .{ "reversed_wl_unswitched", "", &traded, false },
        .{ "plain_wl_under_reverse", reverse, &drawn, false },
        .{ "plain_wl", "", &drawn, true },
    };
    for (cases) |case| try out.append(arena, try under(arena, case[0], case[1], &drawn, case[2], case[3]));
}

/// `lvs implied_mos_area len`: a transistor card stating `w` and no
/// diffusion has `as = ad = w·len`, `ps = pd = 2(w + len)`. The drawing's
/// diffusions are 500 by 1000 nm (`circuit.drawMos`, catalog LVS-060): 500 nm
/// implies them, 10 % over does not; a card stating its own keeps them.
fn impliedInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const drawn = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    const stated = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).param("as", 5e-13).param("ad", 5e-13).param("ps", 3e-6).param("pd", 3e-6)});
    const cases = [_]struct { []const u8, []const u8, *const Circuit, bool }{
        .{ "implied_exact", "lvs implied_mos_area 500nm\n", &drawn, true },
        .{ "implied_10pct_over", "lvs implied_mos_area 550nm\n", &drawn, false },
        .{ "implied_unstated", "", &drawn, true },
        .{ "implied_stated_wins", "lvs implied_mos_area 550nm\n", &stated, true },
    };
    for (cases) |case| try out.append(arena, try under(arena, case[0], case[1], &drawn, case[2], case[3]));
}

/// `lvs ignore_pin`: an `nmosb` whose bulk is drawn on n3 and written on n1
/// matches only when its bulk is ignored; ignoring its gate instead leaves
/// the bulk compared. The ignored pin's net stays, empty on both sides.
fn ignoredPinInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const drawn = try Circuit.init(arena, 4, &.{Dev.mos(.b, 0, 1, 2).sized(2000, 150).bulk(3)});
    const written = try Circuit.init(arena, 4, &.{Dev.mos(.b, 0, 1, 2).sized(2000, 150).bulk(1)});
    const cases = [_]struct { []const u8, []const u8, *const Circuit, bool }{
        .{ "bulk_ignored", "lvs ignore_pin \"nmosb\" bulk\n", &written, true },
        .{ "bulk_compared", "", &written, false },
        .{ "gate_ignored_bulk_compared", "lvs ignore_pin \"nmosb\" gate\n", &written, false },
        .{ "bulk_ignored_same", "lvs ignore_pin \"nmosb\" bulk\n", &drawn, true },
    };
    for (cases) |case| try out.append(arena, try under(arena, case[0], case[1], &drawn, case[2], case[3]));
}

test "every netlist-convention and ignored-pin fixture holds" {
    // Oracle: hand-derived verdicts from the rules in
    // docs/src/reference/deck/lvs-controls.md (Netlist conventions, Ignored
    // pins), each case with its unswitched twin; the diffusion values are
    // the drawn rectangles' area and perimeter, worked by hand.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), .merge, &fixtures);
    try harness.checkAll(fixtures.items);
}
