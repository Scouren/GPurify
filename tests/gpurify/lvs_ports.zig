//! Port text and polygon layers and the port switches, end to end through
//! the reader and the engine (catalog LVS-022, report L07): under `lvs
//! port_text` only a net a label on a port text layer names is a layout
//! port, so `lvs ports_by_name` pairs a reference port only with a net its
//! port text names; under `lvs port_polygon` only a port text inside a
//! port polygon counts. A port stops a series merge: `lvs ignore_ports`
//! drops every port, `lvs globals_are_ports` makes the reference's
//! `.global` nets ports.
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

/// A second text layer on met2, read as port text when the case says, and
/// a port polygon layer.
const pin_layer = "layer met2_pin = gds(12, 16)\nconnect label met2_pin names met2\nlayer pinbox = gds(81, 10)\n";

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

    // Port polygons round every port text: each is a port, a match.
    const polygon = "lvs port_text met2_pin\nlvs port_polygon pinbox\nlvs ports_by_name\n";
    f = try ported(arena, "polygon_all", polygon, try boxed(arena, &c, c.nets()), reference);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // The last port text outside every port polygon is no port: that
    // reference port pairs with nothing.
    f = try ported(arena, "polygon_one_outside", polygon, try boxed(arena, &c, c.nets() - 1), reference);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);

    try switchesInto(arena, out);
}

// ---- private ----

/// The port switches on a stack of two `nmos` through `n3`, gates on `n0`
/// (catalog LVS-041's series merge): a port never merges in series.
fn switchesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const stack = try Circuit.init(arena, 4, &.{ Dev.mos(.n, 0, 1, 3), Dev.mos(.n, 0, 3, 2) });
    const inner = try stack.internal(arena, 3);
    const one = try Circuit.init(arena, 3, &.{Dev.mos(.n, 0, 1, 2).sized(1000, 300)});
    const long = try circuit.spice(arena, &one);

    // The stack's middle labelled is a port: two transistors against one.
    var f = try ported(arena, "labelled_stack", "", try circuit.draw(arena, &stack), long);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);

    // `ignore_ports`: no port, so the stack merges into one transistor.
    f = try ported(arena, "ignore_ports", "lvs ignore_ports\n", try circuit.draw(arena, &stack), long);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // A reference stack whose middle is a `.global` net: merged as any
    // internal net, it matches an unlabelled stack.
    const global = try std.mem.concat(arena, u8, &.{ ".global n3\n", try circuit.spice(arena, &inner) });
    f = try ported(arena, "global_internal", "", try circuit.draw(arena, &inner), global);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // `globals_are_ports`: the global middle is a reference port, so the
    // reference stays two transistors and the unlabelled stack merges.
    f = try ported(arena, "global_port", "lvs globals_are_ports\n", try circuit.draw(arena, &inner), global);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);

    // A layout stack labelled in the middle keeps its two transistors too.
    f = try ported(arena, "global_port_labelled", "lvs globals_are_ports\n", try circuit.draw(arena, &stack), global);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);
}

/// `c` pinned on every net, a port polygon round the first `count` port
/// texts.
fn boxed(arena: Allocator, c: *const Circuit, count: usize) !Layout {
    var l = try pinned(arena, c, c.nets());
    for (0..count) |k| try l.rect(arena, "pinbox", -900, circuit.track(k), -700, circuit.track(k) + 200);
    return l;
}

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

test "every port fixture holds" {
    // Oracle: hand-derived from the statements' definitions (the comments
    // in `fixturesInto` and `switchesInto`): which nets a port text names,
    // and which port texts lie in a port polygon, is fixed by the drawing;
    // under `ports_by_name` a reference port pairs only with the layout
    // port of its name (catalog LVS-016); a series merge never crosses a
    // port (catalog LVS-041, the curated `series/labelled_stack_vs_long`).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}

test "a hierarchical comparison under a port switch compares flat and says why" {
    // Oracle: the statements' definitions (docs/src/reference/deck/
    // lvs-controls.md): `ignore_ports` and `globals_are_ports` set the top
    // cell's ports, which a cell-by-cell comparison pairs by its own rule,
    // so either sends the run flat, naming the switch.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try lf.polar(arena, Dev.mos(.n, 0, 1, 2));
    for ([_][]const u8{ "lvs ignore_ports\n", "lvs globals_are_ports\n" }) |extra| {
        const f = try ported(arena, "hierarchical", try std.mem.concat(arena, u8, &.{ extra, "lvs hierarchical\n" }), try circuit.draw(arena, &c), try circuit.spice(arena, &c));
        const r = try harness.run(arena, &f);
        try testing.expect(r.outputs.lvs_cells == null);
        try testing.expect(std.mem.indexOf(u8, r.outputs.lvs_flat_because.?, "ignore_ports") != null);
    }
}
