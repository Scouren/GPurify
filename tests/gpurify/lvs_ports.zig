//! Port text layers, end to end through the reader and the engine (catalog
//! LVS-022, report L07): under `lvs port_text` only a net a label on a port
//! text layer names is a layout port, so `lvs ports_by_name` pairs a
//! reference port only with a net its port text names.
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

/// A second text layer on met2, read as port text when the case says.
const pin_layer = "layer met2_pin = gds(12, 16)\nconnect label met2_pin names met2\n";

/// The port fixtures: an `nmos` gated by `n0` between `n1` and `n2`, every
/// net a reference port, compared under `lvs ports_by_name` with its nets
/// labelled on the plain text layer, the port text layer or both.
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const c = try lf.polar(arena, Dev.mos(.n, 0, 1, 2));
    const reference = try circuit.spice(arena, &c);
    const by_name = "lvs ports_by_name\n";
    const port_text = "lvs port_text met2_pin\nlvs ports_by_name\n";

    // No port text layer: every labelled net is a port, as before.
    var f = try ported(arena, "unstated", by_name, try circuit.draw(arena, &c), reference);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // Port text layer stated, every label plain text: no layout net is a
    // port, so no reference port pairs by its name, a mismatch.
    f = try ported(arena, "plain_text", port_text, try circuit.draw(arena, &c), reference);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);

    // Port text layer stated, each net also labelled on it: a match.
    f = try ported(arena, "port_text", port_text, try pinned(arena, &c, c.nets()), reference);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // One net's port text missing: that reference port pairs with nothing.
    f = try ported(arena, "one_missing", port_text, try pinned(arena, &c, c.nets() - 1), reference);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);

    // Without `ports_by_name` names pair nothing, so the port layer changes
    // no verdict.
    f = try ported(arena, "structural", "lvs port_text met2_pin\n", try circuit.draw(arena, &c), reference);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);
}

// ---- private ----

/// `c` drawn, its first `count` nets labelled on the port text layer too.
fn pinned(arena: Allocator, c: *const Circuit, count: usize) !Layout {
    var l = try circuit.draw(arena, c);
    for (0..count) |k| try l.label(arena, "met2_pin", -800, circuit.track(k) + 100, c.names[k]);
    return l;
}

/// A fixture on the full deck with the port text layer and `extra`.
fn ported(arena: Allocator, name: []const u8, extra: []const u8, layout: Layout, reference: []const u8) !Fixture {
    const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, pin_layer, extra });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/ports/{s}", .{name}), &.{"LVS-022"}, deck, lf.lvs);
    f.layout = layout;
    f.reference = reference;
    return f;
}

// ---- tests ----

test "every port-text fixture holds" {
    // Oracle: hand-derived from the statement's definition (the comments
    // in `fixturesInto`): which nets a port text names is fixed by the
    // drawing; under `ports_by_name` a reference port pairs only with the
    // layout port of its name (catalog LVS-016).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}
