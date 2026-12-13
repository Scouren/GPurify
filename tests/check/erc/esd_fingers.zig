//! ESD device geometry beyond widths and spaces (catalog ERC-C11): a
//! transistor's finger count and total finger width, as `pattern_bounds`
//! on parallel fingers merged into one part, and its drain ballast, as the
//! silicide block's cover straight out from the gate's drain edge (an
//! edge `enclosure`): a length, not a resistance.

const std = @import("std");
const testing = std.testing;
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const pc = @import("ported_circuit.zig");
const drawn_ = @import("drawn.zig");
const Part = drawn_.Part;
const drc = @import("../drc/common.zig");
const gpa = testing.allocator;

const ballast_deck =
    \\layer gate = poly and diff
    \\layer drain_edge = (gate.edges() and poly.edges()).interacting(sab)
    \\rule BAL enclosure(drain_edge, sab) >= 1um
    \\
;

// ---- private ----

/// Gate 2000..2200 across a diffusion 0..5000 by 0..1000; the silicide
/// block from the gate's right (drain) edge to `x`, well past the
/// diffusion above and below.
fn ballasted(x: i64) !drc.Layout {
    var l: drc.Layout = .{};
    errdefer l.deinit();
    try l.rect("diff", 0, 0, 5000, 1000);
    try l.rect("poly", 2000, -1500, 2200, 2500);
    try l.rect("sab", 2200, -2000, x, 3000);
    return l;
}

// ---- tests ----

test "the drain ballast is the silicide block's length straight out from the gate" {
    // Oracle: hand-computed: the block covers 1200 nm (2200 to 3400) past
    // the gate's drain edge, against 1 um; 800 nm (to 3000) is short by
    // 200 nm. The source edge has no block and is not held.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try drc.newDeck(arena, &.{ "diff", "poly", "sab" }, ballast_deck);
    var long = try ballasted(3400);
    defer long.deinit();
    try drc.checkEverywhere("ballast/long", text, &long, &.{.{ .id = "BAL", .findings = &.{} }});
    var short = try ballasted(3000);
    defer short.deinit();
    try drc.checkEverywhere("ballast/short", text, &short, &.{.{ .id = "BAL", .findings = &.{drc.Finding.length(800)} }});
}

test "finger count and total finger width bound a transistor's merged fingers" {
    // Oracle: hand-computed from the drawn parts: three 1 um fingers of
    // one nfet (G, VSS, D; the middle one drawn drain for source) are one
    // part of 3 fingers and 3000 nm; a lone 1 um nfet on D2 is 1 finger
    // and 1000 nm. `nf >= 2` misses the lone one (1), `nf <= 2` the
    // three (3), `w >= 2um` the lone one (1000 nm).
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vdd, const vss, const gn, const d, const d2 = .{ 0, 1, 2, 3, 4 };
    _ = vdd;
    const labels = [_][]const u8{ "VDD", "VSS", "G", "D", "D2" };
    const parts = [_]Part{
        .{ .kind = .nfet, .g = gn, .a = vss, .b = d },
        .{ .kind = .nfet, .g = gn, .a = d, .b = vss },
        .{ .kind = .nfet, .g = gn, .a = vss, .b = d },
        .{ .kind = .nfet, .g = gn, .a = vss, .b = d2 },
    };
    const deck = drawn_.process ++
        \\pattern esd_few(g, s, d) [mos "nfet" (g, s, d) nf >= 2]
        \\pattern esd_many(g, s, d) [mos "nfet" (g, s, d) nf <= 2]
        \\pattern esd_wide(g, s, d) [mos "nfet" (g, s, d) w >= 2um]
        \\rule few pattern_bounds(; patterns: ["esd_few"])
        \\rule many pattern_bounds(; patterns: ["esd_many"])
        \\rule wide pattern_bounds(; patterns: ["esd_wide"])
        \\
    ;
    var out: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/pattern_bounds/fingers",
        .deck = deck,
        .layout = (try drawn_.draw(arena, &labels, &parts)).layout,
        .intent = try drawn_.railIntent(arena),
        .expect = &.{
            .{ .id = "few", .findings = &.{pc.count(1)}, .examined = 2 },
            .{ .id = "many", .findings = &.{pc.count(3)}, .examined = 2 },
            .{ .id = "wide", .findings = &.{pc.length(1000)}, .examined = 2 },
        },
    });
    try fixture.checkAll(out.items);
}

test "a length bound reads a merged part's least or greatest finger length" {
    // Oracle: hand-computed from the drawn gates: two fingers of one nfet
    // (G, VSS, D), 200 nm and 300 nm long, are one part. `l >= 250nm`
    // reads its least length, 200 nm, and misses; `l <= 250nm` its
    // greatest, 300 nm, and misses; `l >= 150nm` and `l <= 350nm` hold.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vss, const gn, const d = .{ 1, 2, 3 };
    const labels = [_][]const u8{ "VDD", "VSS", "G", "D" };
    const parts = [_]Part{
        .{ .kind = .nfet, .g = gn, .a = vss, .b = d, .l = 200 },
        .{ .kind = .nfet, .g = gn, .a = d, .b = vss, .l = 300 },
    };
    const deck = drawn_.process ++
        \\pattern long_min(g, s, d) [mos "nfet" (g, s, d) l >= 250nm]
        \\pattern long_max(g, s, d) [mos "nfet" (g, s, d) l <= 250nm]
        \\pattern in_range(g, s, d) [mos "nfet" (g, s, d) l >= 150nm l <= 350nm]
        \\rule at_least pattern_bounds(; patterns: ["long_min"])
        \\rule at_most pattern_bounds(; patterns: ["long_max"])
        \\rule both pattern_bounds(; patterns: ["in_range"])
        \\
    ;
    var out: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/pattern_bounds/finger_lengths",
        .deck = deck,
        .layout = (try drawn_.draw(arena, &labels, &parts)).layout,
        .intent = try drawn_.railIntent(arena),
        .expect = &.{
            .{ .id = "at_least", .findings = &.{pc.length(200)}, .examined = 1 },
            .{ .id = "at_most", .findings = &.{pc.length(300)}, .examined = 1 },
            .{ .id = "both", .examined = 1 },
        },
    });
    try fixture.checkAll(out.items);
}
