//! Colon labels as virtual connects, end to end through the reader and the
//! engine (catalog LVS-002, report L01): under `lvs virtual_connect colon`
//! a label `VDD:` names the net `VDD`, and every net so named is one net
//! for the comparison; `lvs virtual_connect report` reports the open the
//! join covers, as a warning.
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

/// The colon fixtures: two `nmos` gated by `G` from `VSS`, each drain on a
/// rail of its own, both rails labelled as each case says, compared with
/// the same two transistors on one `VDD`.
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    var one = try Circuit.init(arena, 3, &.{ Dev.mos(.n, 0, 1, 2), Dev.mos(.n, 0, 1, 2) });
    one.names[0] = "G";
    one.names[1] = "VDD";
    one.names[2] = "VSS";
    const reference = try circuit.spice(arena, &one);
    const colon = "lvs virtual_connect colon\n";
    const report = "lvs virtual_connect colon\nlvs virtual_connect report\n";

    // No statement: `VDD:` is a name of its own on two nets, an open, and
    // the circuits differ.
    var f = try virtual(arena, "unstated", "", try split(arena, "VDD:", "VDD:"), reference);
    try f.claim(arena, .rule("lvs.label_conflict", &.{.any()}));
    try f.claim(arena, .{ .lvs = false });
    try f.claim(arena, .{ .passes = false });
    try out.append(arena, f);

    // `colon`: both rails are `VDD`, one net to compare; the open the join
    // covers is not reported.
    f = try virtual(arena, "colon", colon, try split(arena, "VDD:", "VDD:"), reference);
    try f.claim(arena, .clean("lvs.label_conflict"));
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .{ .passes = true });
    try out.append(arena, f);

    // `report`: the same join, its open one warning row.
    f = try virtual(arena, "report", report, try split(arena, "VDD:", "VDD:"), reference);
    try f.claim(arena, .rule("lvs.label_conflict", &.{lf.step(2)}));
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .{ .passes = true });
    try out.append(arena, f);

    // One rail `VDD:`, the other plain `VDD`: one name, joined.
    f = try virtual(arena, "colon_and_plain", colon, try split(arena, "VDD:", "VDD"), reference);
    try f.claim(arena, .clean("lvs.label_conflict"));
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .{ .passes = true });
    try out.append(arena, f);

    // A plain `VDD` on both rails is no colon join: an open as before.
    f = try virtual(arena, "plain", colon, try split(arena, "VDD", "VDD"), reference);
    try f.claim(arena, .rule("lvs.label_conflict", &.{.any()}));
    try f.claim(arena, .{ .lvs = false });
    try f.claim(arena, .{ .passes = false });
    try out.append(arena, f);
}

// ---- private ----

/// The two transistors with their drains on two rails, labelled `a` and
/// `b`.
fn split(arena: Allocator, a: []const u8, b: []const u8) !Layout {
    var c = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 0, 1, 3), Dev.mos(.n, 0, 2, 3) });
    c.names[0] = "G";
    c.names[1] = a;
    c.names[2] = b;
    c.names[3] = "VSS";
    return circuit.draw(arena, &c);
}

/// A fixture on the full deck with `extra` after it.
fn virtual(arena: Allocator, name: []const u8, extra: []const u8, layout: Layout, reference: []const u8) !Fixture {
    const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, extra });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/virtual/{s}", .{name}), &.{"LVS-002"}, deck, lf.lvs);
    f.layout = layout;
    f.reference = reference;
    return f;
}

// ---- tests ----

test "every colon virtual-connect fixture holds" {
    // Oracle: hand-derived from the statement's definition (the comments
    // in `fixturesInto`): which rails one name labels is fixed by the
    // drawing, and joining the two rails gives the reference's one `VDD`.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}
