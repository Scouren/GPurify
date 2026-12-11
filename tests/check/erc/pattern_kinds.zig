//! The circuit-pattern kinds (catalog ERC-C1) end to end on drawn
//! circuits, with the four patterns `pdks/patterns/esd.deck` ships read
//! from that file: `esd_stage` per pad, `rail_clamp` per supply pair, and
//! `pattern_bounds` on matched parts' widths and lengths, fingers summed.
//!
//! The nets: VDD (power), VSS (ground) and signals, each a labelled met2
//! track; pads at the left end of the pad nets' tracks. A part is one
//! column: two diffusions, a marker `w` tall (a MOS's gate 200 nm long),
//! and met1 risers to its nets' tracks.

const std = @import("std");
const testing = std.testing;
const paths = @import("paths");
const fixture = @import("fixture.zig");
const Fixture = fixture.Fixture;
const pc = @import("ported_circuit.zig");
const drawn_ = @import("drawn.zig");
const Part = drawn_.Part;
const gpa = testing.allocator;

const vdd = 0;
const vss = 1;
const pad = 2;
const t = 3;
const g = 4;
const core = 5;
const pad2 = 6;
const labels = [_][]const u8{ "VDD", "VSS", "PAD", "T", "G", "CORE", "PAD2" };

/// The RC clamp with one inverter between VDD and VSS.
const clamp_rc = [_]Part{
    .{ .kind = .res, .a = vdd, .b = t },
    .{ .kind = .cap, .a = t, .b = vss },
};
const clamp_rest = [_]Part{
    .{ .kind = .pfet, .g = t, .a = vdd, .b = g },
    .{ .kind = .nfet, .g = t, .a = vss, .b = g },
    .{ .kind = .nfet, .g = g, .a = vss, .b = vdd },
};

/// The rules: the shipped patterns, and two of the test's with bounds.
const rules =
    \\pattern gg_wide(pad, ground) [mos "nfet" (ground, ground, pad) w >= 2um]
    \\pattern gg_long(pad, ground) [mos "nfet" (ground, ground, pad) l >= 300nm]
    \\rule stage_two esd_stage(pad; patterns: ["two_stage"])
    \\rule stage_any esd_stage(pad; patterns: ["two_stage", "ggnmos"])
    \\rule clamp rail_clamp(; patterns: ["rc_clamp"])
    \\rule clamp_diodes rail_clamp(; patterns: ["diode_string"])
    \\rule wide pattern_bounds(; patterns: ["gg_wide"])
    \\rule long pattern_bounds(; patterns: ["gg_long"])
    \\
;

// ---- private ----

/// PAD's two stages: diodes to both rails, a resistor to CORE, and a
/// grounded-gate NMOS there `w` wide.
fn twoStage(w: i64) [4]Part {
    return .{
        .{ .kind = .diode, .a = pad, .b = vdd },
        .{ .kind = .diode, .a = vss, .b = pad },
        .{ .kind = .res, .a = pad, .b = core },
        .{ .kind = .nfet, .g = vss, .a = vss, .b = core, .w = w },
    };
}

fn deckText(arena: std.mem.Allocator) ![]const u8 {
    const path = try std.fmt.allocPrint(arena, "{s}/pdks/patterns/esd.deck", .{paths.root});
    const shipped = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
    return std.mem.concat(arena, u8, &.{ drawn_.process, shipped, rules });
}

// ---- tests ----

test "pads, rail clamps and stage sizes on a clean and a broken circuit" {
    // Oracle: hand-derived from the drawn parts. Circuit one: VDD/VSS has
    // the RC clamp (R, C, one inverter, shunt NMOS); PAD has both stages
    // (CORE's NMOS 1 um wide); PAD2 only a grounded-gate NMOS 1 um wide.
    // So two_stage misses PAD2; two_stage or ggnmos covers both pads; no
    // diode joins VDD to VSS; gg_wide and gg_long match the two grounded
    // NMOS (CORE's, PAD2's), each 1000 nm wide (< 2 um) and 200 nm long
    // (< 300 nm). Circuit two: the capacitor gone, CORE's NMOS 2 um, and
    // PAD2's NMOS two 1 um fingers (the second drawn source for drain): no
    // clamp; both matches 2000 nm wide, so gg_wide is clean.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const deck = try deckText(arena);
    const pads = [_]usize{ pad, pad2 };
    const gg2: Part = .{ .kind = .nfet, .g = vss, .a = vss, .b = pad2 };
    const one = clamp_rc ++ clamp_rest ++ twoStage(1000) ++ [_]Part{gg2};
    const two = clamp_rc[0..1].* ++ clamp_rest ++ twoStage(2000) ++ [_]Part{ gg2, .{ .kind = .nfet, .g = vss, .a = pad2, .b = vss } };
    var out: std.ArrayList(Fixture) = .empty;
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/pattern/clean_pad_one",
        .deck = deck,
        .layout = (try drawn_.drawPads(arena, &labels, &one, &pads)).layout,
        .intent = try drawn_.railIntent(arena),
        .expect = &.{
            .{ .id = "stage_two", .findings = &.{pc.count(0)}, .examined = 2 },
            .{ .id = "stage_any", .examined = 2 },
            .{ .id = "clamp", .examined = 1 },
            .{ .id = "clamp_diodes", .findings = &.{pc.count(0)}, .examined = 1 },
            .{ .id = "wide", .findings = &.{ pc.length(1000), pc.length(1000) }, .examined = 2 },
            .{ .id = "long", .findings = &.{ pc.length(200), pc.length(200) }, .examined = 2 },
        },
    });
    try pc.everyPlacement(arena, &out, .{
        .name = "erc/pattern/no_capacitor_fingers",
        .deck = deck,
        .layout = (try drawn_.drawPads(arena, &labels, &two, &pads)).layout,
        .intent = try drawn_.railIntent(arena),
        .expect = &.{
            .{ .id = "stage_two", .findings = &.{pc.count(0)}, .examined = 2 },
            .{ .id = "stage_any", .examined = 2 },
            .{ .id = "clamp", .findings = &.{pc.count(0)}, .examined = 1 },
            .{ .id = "clamp_diodes", .findings = &.{pc.count(0)}, .examined = 1 },
            .{ .id = "wide", .examined = 2 },
            .{ .id = "long", .findings = &.{ pc.length(200), pc.length(200) }, .examined = 2 },
        },
    });
    try fixture.checkAll(out.items);
}

test "without design intent the pattern kinds skip" {
    // Oracle: the kinds' contract: `power` and `ground` bind to declared
    // supplies, so with no intent every row says so rather than clean.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = clamp_rc ++ clamp_rest;
    const skipped: fixture.Want = .skipped;
    try fixture.checkAll(&.{.{
        .name = "erc/pattern/no_intent",
        .deck = try deckText(arena),
        .layout = (try drawn_.draw(arena, &labels, &one)).layout,
        .expect = &.{
            .{ .id = "stage_two", .outcome = skipped },
            .{ .id = "clamp", .outcome = skipped },
            .{ .id = "wide", .outcome = skipped },
        },
    }});
}
