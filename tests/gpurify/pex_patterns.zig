//! Pattern capacitance tables (P01) and the engine policy (P04) through a
//! PEX run. The layout: three labelled met1 wires A, B and C, 4 µm by
//! 200 nm, 600 nm apart, and a narrower wire D, 100 nm wide, far above
//! them. The deck carries hand-written `pex_pattern` rows whose
//! provenance line states a stack hash; the run refuses another stack's
//! and prices the nets with the right one.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const check = @import("check");
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;

const base =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\connect conductors [met1]
    \\connect touch_within_layer
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex_pattern met1 width 200nm area_cap 25aF/um2 fringe_cap 35aF/um corner 1.5aF
    \\pex_pattern met1 spacing 600nm coupling 20aF/um fringe_cap 10aF/um
    \\pex_pattern met1 spacing 1200nm coupling 5aF/um fringe_cap 30aF/um
    \\
;

/// What the refusal names as this deck's stack hash.
const hash_lead = "and this stack hashes to ";

// ---- private ----

/// A, B, C: met1 wires 4 µm by 200 nm, 600 nm apart; D 2 µm by 100 nm,
/// 5 µm above C.
fn layout(arena: Allocator) !harness.Layout {
    var l: harness.Layout = .{};
    try l.rect(arena, "met1", 0, 0, 4000, 200);
    try l.rect(arena, "met1", 0, 800, 4000, 1000);
    try l.rect(arena, "met1", 0, 1600, 4000, 1800);
    try l.rect(arena, "met1", 0, 6800, 2000, 6900);
    try l.label(arena, "met1", 100, 100, "A");
    try l.label(arena, "met1", 100, 900, "B");
    try l.label(arena, "met1", 100, 1700, "C");
    try l.label(arena, "met1", 100, 6850, "D");
    return l;
}

fn runWith(a: Allocator, lines: []const u8, quasistatic: []const []const u8) !gpurify.Run {
    var f: harness.Fixture = .init("pex_patterns", &.{ "PEX-002", "PEX-018" }, try std.mem.concat(a, u8, &.{ base, lines }), .{ .pex = true });
    f.layout = try layout(a);
    f.quasistatic = quasistatic;
    return harness.run(a, &f);
}

/// The provenance line with this deck's stack hash, read from the
/// refusal a wrong hash gets.
fn provenance(a: Allocator) ![]const u8 {
    const wrong = try runWith(a, "pex_patterns stack \"0000\" solver \"hand\" mesh \"none\" error 0\n", &.{});
    const why = switch (wrong.summary.pex) {
        .refused => |w| w,
        else => return error.TestUnexpectedResult,
    };
    try testing.expect(std.mem.indexOf(u8, why, "characterised on the stack hashing to 0000") != null);
    try testing.expect(std.mem.indexOf(u8, why, "rerun `gpurify characterise`") != null);
    const at = (std.mem.indexOf(u8, why, hash_lead) orelse return error.TestUnexpectedResult) + hash_lead.len;
    const hash = why[at .. at + 64];
    return std.fmt.allocPrint(a, "pex_patterns stack \"{s}\" solver \"hand\" mesh \"none\" error 0\n", .{hash});
}

fn ran(r: *const gpurify.Run) !void {
    switch (r.summary.pex) {
        .ran => {},
        .refused => |why| {
            std.debug.print("pex refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
        else => return error.TestUnexpectedResult,
    }
}

/// The net names `r` field-solved, in net order.
fn solvedNames(a: Allocator, r: *const gpurify.Run) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (r.outputs.field_solved) |n| try out.append(a, r.loaded.strings.resolve(r.extracted.ports.namesOf(@fromBackingInt(n))[0]));
    return out.items;
}

fn hasNote(r: *const gpurify.Run, text: []const u8) bool {
    for (r.outputs.engine_notes) |n| if (std.mem.indexOf(u8, n, text) != null) return true;
    return false;
}

// ---- tests ----

test "pattern tables of another stack are refused, and the deck's own price each net from them" {
    // Oracle: hand-summed from the table's definition. A (4 µm by 200 nm)
    // takes area 25 aF/µm² x 0.8 µm² = 20, its outer edge 35 x 4 = 140,
    // its inner edge the 600 nm row's fringe 10 x 4 = 40, its two ends
    // 35 x 0.2 x 2 = 14 and its four corners 4 x 1.5 = 6: 220 aF; B, two
    // inner edges, 20 + 80 + 14 + 6 = 120 aF. A to B couples 20 x 4 = 80
    // aF. The closed forms (30 aF/µm² and 40 aF/µm) would give A more. And
    // the refusal of a wrong hash names both hashes (`provenance`).
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const line = try provenance(a);
    const r = try runWith(a, line, &.{});
    try ran(&r);
    try testing.expectApproxEqRel(0.220, harness.parasiticTotal(&r, "A", .ground_cap).?, 1e-9);
    try testing.expectApproxEqRel(0.120, harness.parasiticTotal(&r, "B", .ground_cap).?, 1e-9);
    try testing.expect(hasNote(&r, "capacitance: pattern tables (stack "));
    try testing.expect(hasNote(&r, "net D is not covered by the pattern tables (a shape on met1 narrower than the table's 200nm) and keeps them"));
    try testing.expectEqual(@as(usize, 0), r.outputs.field_solved.len);
}

test "pex_field sends named and uncovered nets to the field solver and the header says why" {
    // Oracle: the deck's policy (docs/src/reference/deck/extraction.md,
    // Pattern capacitance): `pex_field nets "B"` names B, D is narrower
    // than the 200 nm width row, so `pex_field uncovered` takes it too,
    // and `--quasistatic C` names C; A stays on the tables. Name lists
    // compared, and each note's reason.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const line = try provenance(a);
    const r = try runWith(a, try std.mem.concat(a, u8, &.{ line, "pex_field nets \"B\"\npex_field uncovered\n" }), &.{"C"});
    try ran(&r);
    const want: []const []const u8 = &.{ "B", "C", "D" };
    try testing.expectEqualDeep(want, try solvedNames(a, &r));
    try testing.expect(hasNote(&r, "net B field solved: named by pex_field nets"));
    try testing.expect(hasNote(&r, "net C field solved: named by --quasistatic"));
    try testing.expect(hasNote(&r, "net D field solved: not covered by the pattern tables (a shape on met1 narrower than the table's 200nm)"));
    try testing.expect(!hasNote(&r, "net A field solved"));
}

test "pex_field uncovered without tables is refused" {
    // Oracle: the deck reference: `pex_field uncovered` needs tables to
    // say what they do not cover.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const deck_without = base[0..std.mem.indexOf(u8, base, "pex_pattern ").?];
    var f: harness.Fixture = .init("pex_patterns", &.{"PEX-018"}, try std.mem.concat(a, u8, &.{ deck_without, "pex_field uncovered\n" }), .{ .pex = true });
    f.layout = try layout(a);
    const r = try harness.run(a, &f);
    switch (r.summary.pex) {
        .refused => |why| try testing.expect(std.mem.indexOf(u8, why, "pex_field uncovered") != null),
        else => return error.TestUnexpectedResult,
    }
}

test "characterise chooses each conductor above the substrate at its narrowest legal line and spacing" {
    // Oracle: the SkyWater SKY130 design rules as published (periphery
    // rules li.1/li.3, m1.1/m1.2, m2.1/m2.2, m3.1/m3.2, m4.1/m4.2,
    // m5.1/m5.2): li1 170/170 nm (li.1a's 140 nm holds only inside a vpp
    // capacitor, so a line legal in every cell is 170), met1 and met2
    // 140/140, met3 and met4
    // 300/300, met5 1600/1600; the wells, at height 0, are junctions and
    // stay out.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var strings: geom.StrTable = .empty;
    var diag: check.deck.compile.Diag = .{};
    const cd = try check.deck.compile.compile(a, a, gpurify.pdks.sky130, try .init(1000), &strings, &diag);
    var choices: std.ArrayList(gpurify.characterise.Choice) = .empty;
    try gpurify.characterise.choicesInto(a, &cd, &choices);
    const want = [_]struct { []const u8, f64, f64 }{ .{ "li_c", 170, 170 }, .{ "met1", 140, 140 }, .{ "met2", 140, 140 }, .{ "met3", 300, 300 }, .{ "met4", 300, 300 }, .{ "met5", 1600, 1600 } };
    for (want) |w| {
        const layer = cd.deck.layers.id(&strings, w[0]).?;
        const got = for (choices.items) |c| (if (c.layer == layer) break c) else return error.TestUnexpectedResult;
        try testing.expectApproxEqAbs(w[1], got.width_nm, 1e-9);
        try testing.expectApproxEqAbs(w[2], got.spacing_nm, 1e-9);
    }
    for ([_][]const u8{ "nwell", "pwell_iso" }) |name| {
        const layer = cd.deck.layers.id(&strings, name).?;
        for (choices.items) |c| try testing.expect(c.layer != layer);
    }
}

test "process effects on a pattern-priced layer: resistance ones apply, capacitance-moving ones refuse" {
    // Oracle: the stated policy (analytical.zig `PatternEffects`). The
    // tables price capacitance only, so a pex_sheet of twice the row's
    // sheet doubles A's resistance (one 20-square region: 2 Ω to 4 Ω) and
    // leaves its pattern-priced 220 aF to the bit; an etch bias or an air
    // gap would move the capacitance the tables price from the drawn
    // shapes, and is refused naming met1, never ignored.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const line = try provenance(a);
    const plain = try runWith(a, line, &.{});
    try ran(&plain);
    const sheet = try runWith(a, try std.mem.concat(a, u8, &.{ line, "pex_sheet met1 widths [200nm, 400nm] spacings [600nm, 1um] values [0.2ohm, 0.2ohm, 0.2ohm, 0.2ohm]\n" }), &.{});
    try ran(&sheet);
    try testing.expectApproxEqRel(2.0, harness.parasiticTotal(&plain, "A", .resistance).?, 1e-12);
    try testing.expectApproxEqRel(4.0, harness.parasiticTotal(&sheet, "A", .resistance).?, 1e-12);
    try testing.expectEqual(harness.parasiticTotal(&plain, "A", .ground_cap).?, harness.parasiticTotal(&sheet, "A", .ground_cap).?);
    for ([_][]const u8{ "pex_etch met1 widths [200nm] spacings [600nm] values [10nm]\n", "pex_profile met1 air_gap 700nm\n" }) |effect| {
        const r = try runWith(a, try std.mem.concat(a, u8, &.{ line, effect }), &.{});
        switch (r.summary.pex) {
            .refused => |why| try testing.expectEqualStrings("layer met1: pex_etch, pex_profile or a pex_colour shift moves the capacitance of a layer the pex_pattern tables price from the drawn shapes", why),
            else => return error.TestUnexpectedResult,
        }
    }
}
