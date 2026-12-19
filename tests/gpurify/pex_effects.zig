//! The PEX stage's process effects (P10, P11, P12) end to end: deck lines
//! through `gpurify pex` to the network. The layout: met1 wires A and B,
//! 10 µm long, 200 nm wide, 600 nm apart, each joined at its middle by one
//! 200 × 200 nm via to a met2 stub.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const gpa = testing.allocator;

const base =
    \\grid 1nm
    \\extraction rcc coupling_halo 10
    \\layer met1 = gds(1, 0)
    \\layer via1 = gds(2, 0)
    \\layer met2 = gds(3, 0)
    \\connect conductors [met1, met2]
    \\connect touch_within_layer
    \\connect via via1 [met1, met2]
    \\connect label met1 names met1
    \\pex met1 thickness 100nm height 1000nm sheet 0.1ohm dielectric 3.9 area_cap 30aF/um2 fringe_cap 40aF/um
    \\pex via1 thickness 100nm height 1100nm sheet 2ohm dielectric 3.9 area_cap 0aF/um2 fringe_cap 0aF/um
    \\pex met2 thickness 100nm height 2000nm sheet 0.05ohm dielectric 3.9 area_cap 20aF/um2 fringe_cap 30aF/um
    \\
;

// ---- private ----

fn runWith(a: Allocator, lines: []const u8) !gpurify.Run {
    return runSolving(a, lines, &.{});
}

/// `runWith`, the nets `quasistatic` names sent to the field solver.
fn runSolving(a: Allocator, lines: []const u8, quasistatic: []const []const u8) !gpurify.Run {
    var f: harness.Fixture = .init("pex_effects", &.{"PEX-007"}, try std.mem.concat(a, u8, &.{ base, lines }), .{ .pex = true });
    var l: harness.Layout = .{};
    for ([2]i64{ 0, 800 }) |y| {
        try l.rect(a, "met1", 0, y, 10000, y + 200);
        try l.rect(a, "via1", 4900, y, 5100, y + 200);
        try l.rect(a, "met2", 4800, y, 6000, y + 200);
    }
    try l.label(a, "met1", 100, 100, "A");
    try l.label(a, "met1", 100, 900, "B");
    f.layout = l;
    f.quasistatic = quasistatic;
    return harness.run(a, &f);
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

fn ohmA(a: Allocator, lines: []const u8) !f64 {
    const r = try runWith(a, lines);
    try ran(&r);
    try testing.expectEqual(@as(usize, 0), r.outputs.pex_notes.len);
    return harness.parasiticTotal(&r, "A", .resistance).?;
}

// ---- tests ----

test "a sheet table and a via area table reach the network through the deck" {
    // Oracle: metamorphic, by hand. A's resistance is a sum of series
    // terms, each linear in its layer's sheet: with met1's sheet at 0.2 and
    // 0.3 Ω/sq from a flat pex_sheet table the rise over the plain run
    // is R_met1 and 2·R_met1 (to 1e-12); a one-cut via read from a
    // pex_via area table at 4 Ω and then 8 Ω adds exactly 4 Ω. A table
    // read on its grid point leaves no header note.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try ohmA(a, "");
    const one = try ohmA(a, "pex_sheet met1 widths [200nm, 400nm] spacings [600nm, 1um] values [0.2ohm, 0.2ohm, 0.2ohm, 0.2ohm]\n") - plain;
    const two = try ohmA(a, "pex_sheet met1 widths [200nm, 400nm] spacings [600nm, 1um] values [0.3ohm, 0.3ohm, 0.3ohm, 0.3ohm]\n") - plain;
    try testing.expect(one > 0);
    try testing.expectApproxEqRel(2 * one, two, 1e-12);
    const cut4 = try ohmA(a, "pex_via via1 area [(0.04um2, 4ohm)]\n");
    const cut8 = try ohmA(a, "pex_via via1 area [(0.04um2, 8ohm)]\n");
    try testing.expectApproxEqRel(4.0, cut8 - cut4, 1e-12);
}

test "a table read off its grid notes the layer; an effect that leaves no width refuses" {
    // Oracle: the spec (docs/src/reference/deck/extraction.md, Process
    // effects): a 200 nm wire read from a table whose widths stop at
    // 150 nm is held at the edge and named in one header note; a −300 nm
    // bias on a 200 nm wire leaves no width and refuses PEX naming met1.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runWith(a, "pex_sheet met1 widths [100nm, 150nm] spacings [600nm, 1um] values [0.2ohm, 0.2ohm, 0.2ohm, 0.2ohm]\n");
    try ran(&r);
    try testing.expectEqual(@as(usize, 1), r.outputs.pex_notes.len);
    try testing.expect(std.mem.startsWith(u8, r.outputs.pex_notes[0], "layer met1: "));
    const bad = try runWith(a, "pex_etch met1 widths [200nm] spacings [600nm] values [-300nm]\n");
    switch (bad.summary.pex) {
        .refused => |why| try testing.expectEqualStrings("layer met1: an etch bias or side-wall slope leaves a region no width", why),
        else => return error.TestUnexpectedResult,
    }
}

test "a field-solved net beside a process effect is refused; without the effect it runs" {
    // Oracle: the stated policy (checks_pex.zig): the field solve reads the
    // drawn rectangle in the nominal stack, so a net sent to it (here by
    // --quasistatic A) beside a stated pex_sheet is refused with that
    // message, never solved without the effect; the same run with no
    // effect line field-solves A.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const effect = try runSolving(a, "pex_sheet met1 widths [200nm, 400nm] spacings [600nm, 1um] values [0.2ohm, 0.2ohm, 0.2ohm, 0.2ohm]\n", &.{"A"});
    switch (effect.summary.pex) {
        .refused => |why| try testing.expectEqualStrings("the field solve reads the drawn rectangle in the nominal stack, and the deck states process effects (pex_etch, pex_sheet, pex_density, pex_colour, pex_profile, pex_via)", why),
        else => return error.TestUnexpectedResult,
    }
    const plain = try runSolving(a, "", &.{"A"});
    try ran(&plain);
    try testing.expectEqual(@as(usize, 1), plain.outputs.field_solved.len);
}
