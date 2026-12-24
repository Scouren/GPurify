//! The power and ground names an LVS signoff deck states, end to end
//! through the reader and the engine (catalog LVS-021, report L08): `lvs
//! power` and `lvs ground` lists, the `lvs.supply_error` row on a layout
//! net carrying a name from each or on a list no net carries, and `lvs
//! abort_on_supply_error` stopping the stage before the comparison.
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const Circuit = circuit.Circuit;
const Dev = circuit.Dev;
const lf = @import("lvs_fixture.zig");
const gpurify = @import("gpurify");

/// The supply fixtures: an `nmos` gated by `G` between `VDD` and `VSS`,
/// each net a labelled port, compared with the same circuit, under the
/// power and ground lists each case states.
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const rails = try railed(arena);
    const reference = try circuit.spice(arena, &rails);
    const lists = "lvs power \"VDD\" \"VCC\"\nlvs ground \"VSS\" \"GND\"\n";

    // Each rail on its own net, both lists carried: no row, a match.
    var f = try supplied(arena, "apart", lists, try circuit.draw(arena, &rails), reference);
    try f.claim(arena, .clean("lvs.supply_error"));
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .{ .passes = true });
    try out.append(arena, f);

    // A `GND` label on the `VDD` track: one net with a power name and a
    // ground name, one row measured 2 names against 1 (the two labels
    // also seed one net twice).
    f = try supplied(arena, "power_on_ground", lists, try bridged(arena, &rails), reference);
    try f.claim(arena, .rule("lvs.supply_error", &.{lf.step(2)}));
    try f.claim(arena, .{ .passes = false });
    try out.append(arena, f);

    // A ground list no layout net carries: one row on no shape, measured
    // 0 nets against 1; the comparison still matches.
    f = try supplied(arena, "ground_missing", "lvs power \"VDD\"\nlvs ground \"AGND\"\n", try circuit.draw(arena, &rails), reference);
    try f.claim(arena, .rule("lvs.supply_error", &.{lf.step(0)}));
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .{ .passes = false });
    try out.append(arena, f);

    // No label anywhere: neither list is carried, a row each.
    var bare = try rails.clone(arena);
    @memset(bare.ports, false);
    f = try supplied(arena, "no_label", lists, try circuit.draw(arena, &bare), reference);
    try f.claim(arena, .rule("lvs.supply_error", &.{ lf.step(0), lf.step(0) }));
    try f.claim(arena, .{ .passes = false });
    try out.append(arena, f);
}

// ---- private ----

/// An `nmos` gated by `G`, its channel between `VDD` and `VSS`.
fn railed(arena: Allocator) !Circuit {
    var c = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2)});
    c.names[0] = "G";
    c.names[1] = "VDD";
    c.names[2] = "VSS";
    return c;
}

/// `rails` drawn, with a `GND` label on the `VDD` track.
fn bridged(arena: Allocator, rails: *const Circuit) !Layout {
    var l = try circuit.draw(arena, rails);
    try l.label(arena, "met2_label", -800, circuit.track(1) + 100, "GND");
    return l;
}

/// A fixture on the full deck with `extra` after it.
fn supplied(arena: Allocator, name: []const u8, extra: []const u8, layout: Layout, reference: []const u8) !Fixture {
    const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, extra });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/supply/{s}", .{name}), &.{"LVS-021"}, deck, lf.lvs);
    f.layout = layout;
    f.reference = reference;
    return f;
}

/// The LVS stage of `rails` drawn as `layout`, under `extra`.
fn stageOf(arena: Allocator, extra: []const u8, layout: Layout) !gpurify.Run {
    const rails = try railed(arena);
    const f = try supplied(arena, "abort", extra, layout, try circuit.spice(arena, &rails));
    return harness.run(arena, &f);
}

// ---- tests ----

test "every supply fixture holds" {
    // Oracle: hand-derived from the row's definition (the comments in
    // `fixturesInto`): which names each drawn net carries is fixed by the
    // drawing, a net with a power and a ground name is one row, a list no
    // net carries is one row.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}

test "a supply error stops the LVS stage only under abort_on_supply_error" {
    // Oracle: the spec example (docs/src/reference/deck/lvs-controls.md,
    // LVS-021), worked by hand: the drawing shorts VDD to a ground name, so
    // the stage refuses before comparing under the flag, and compares
    // without it; with no supply error the flag changes nothing; with no
    // power or ground list the row does not run.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rails = try railed(arena);
    const lists = "lvs power \"VDD\"\nlvs ground \"VSS\" \"GND\"\n";
    const aborts = "lvs power \"VDD\"\nlvs ground \"VSS\" \"GND\"\nlvs abort_on_supply_error\n";

    const stopped = try stageOf(arena, aborts, try bridged(arena, &rails));
    try testing.expect(stopped.summary.lvs == .refused);
    try testing.expect(stopped.outputs.lvs == null);

    const compared = try stageOf(arena, lists, try bridged(arena, &rails));
    try testing.expect(compared.summary.lvs == .ran);
    try testing.expect(compared.outputs.lvs != null);

    const clean = try stageOf(arena, aborts, try circuit.draw(arena, &rails));
    try testing.expect(clean.summary.lvs == .ran);
    try testing.expect(clean.outputs.lvs.?.verdict == .match);

    const unstated = try stageOf(arena, "", try bridged(arena, &rails));
    const rule = unstated.loaded.strings.get("lvs.supply_error").?;
    for (unstated.outputs.runs.items) |r| try testing.expect(r.rule != rule);
    for (compared.outputs.runs.items) |r| {
        if (r.rule == compared.loaded.strings.get("lvs.supply_error").?) break;
    } else return error.TestUnexpectedResult;
}
