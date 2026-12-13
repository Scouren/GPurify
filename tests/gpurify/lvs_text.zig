//! The label text policy, end to end through the reader and the engine
//! (catalog LVS-001, report L06): `layout text_cut` ends a text at the
//! first of its characters, `layout text_replace` swaps characters, and
//! `layout text_numeric ignore` drops all-digit texts, before the labels
//! bind and name nets.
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

/// The text fixtures: an `nmos` gated by `n0` between `n1` and `n2`,
/// every net a reference port, compared under `lvs ports_by_name` with the
/// layout's labels spelled as each case says.
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const c = try lf.polar(arena, Dev.mos(.n, 0, 1, 2));
    const reference = try circuit.spice(arena, &c);

    // `n1;pin` names a net of its own unless cut at `;`.
    const cut = try renamed(arena, &c, 1, "n1;pin");
    var f = try texted(arena, "cut_unstated", "", try circuit.draw(arena, &cut), reference);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);
    f = try texted(arena, "cut", "layout text_cut \";\"\n", try circuit.draw(arena, &cut), reference);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // `d<2>` against the reference's `d_2_`: equal once `<` and `>` become
    // `_`.
    const angled = try renamed(arena, &c, 2, "d<2>");
    const plain = try renamed(arena, &c, 2, "d_2_");
    const underscored = try circuit.spice(arena, &plain);
    f = try texted(arena, "replace_unstated", "", try circuit.draw(arena, &angled), underscored);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);
    f = try texted(arena, "replace", "layout text_replace \"<>\" \"_\"\n", try circuit.draw(arena, &angled), underscored);
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);

    // A second label `42` on the `n0` track: two names on one net, one
    // seed conflict measured 2, unless all-digit texts are ignored.
    f = try texted(arena, "numeric_kept", "layout text_numeric keep\n", try numbered(arena, &c), reference);
    try f.claim(arena, .rule("lvs.net_seed_conflict", &.{lf.step(2)}));
    try out.append(arena, f);
    f = try texted(arena, "numeric_ignored", "layout text_numeric ignore\n", try numbered(arena, &c), reference);
    try f.claim(arena, .clean("lvs.net_seed_conflict"));
    try f.claim(arena, .{ .lvs = true });
    try out.append(arena, f);
}

// ---- private ----

/// `c` with net `net` named `name`.
fn renamed(arena: Allocator, c: *const Circuit, net: usize, name: []const u8) !Circuit {
    var out = try c.clone(arena);
    out.names[net] = name;
    return out;
}

/// `c` drawn, with a label `42` on the `n0` track too.
fn numbered(arena: Allocator, c: *const Circuit) !Layout {
    var l = try circuit.draw(arena, c);
    try l.label(arena, "met2_label", -800, circuit.track(0) + 100, "42");
    return l;
}

/// A fixture on the full deck with `lvs ports_by_name` and `extra`.
fn texted(arena: Allocator, name: []const u8, extra: []const u8, layout: Layout, reference: []const u8) !Fixture {
    const deck = try std.mem.concat(arena, u8, &.{ circuit.full_deck, "lvs ports_by_name\n", extra });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/text/{s}", .{name}), &.{"LVS-001"}, deck, lf.lvs);
    f.layout = layout;
    f.reference = reference;
    return f;
}

// ---- tests ----

test "every text-policy fixture holds" {
    // Oracle: hand-derived from the statements' definitions (the comments
    // in `fixturesInto`): each label's text after the policy is fixed by
    // its spelling; under `ports_by_name` a reference port pairs only with
    // the layout net its name labels (catalog LVS-016), and two names on
    // one net are one `lvs.net_seed_conflict` measured 2 (LVS-001).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}

test "a hierarchical comparison under a text policy compares flat and says why" {
    // Oracle: the statement's definition (docs/src/reference/deck/layout.md,
    // Text policy): the per-cell comparison reads texts as written, so a
    // deck rewriting them compares flat, naming the policy; without it the
    // same run compares cell by cell.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c = try lf.polar(arena, Dev.mos(.n, 0, 1, 2));
    for ([_]struct { []const u8, bool }{ .{ "layout text_cut \";\"\n", true }, .{ "", false } }) |case| {
        var f: Fixture = .init("lvs/text/hierarchical", &.{"LVS-001"}, try std.mem.concat(arena, u8, &.{ circuit.full_deck, case[0], "lvs hierarchical\n" }), lf.lvs);
        f.layout = try circuit.draw(arena, &c);
        f.reference = try circuit.spice(arena, &c);
        const r = try harness.run(arena, &f);
        if (case[1]) {
            try testing.expect(r.outputs.lvs_cells == null);
            try testing.expect(std.mem.indexOf(u8, r.outputs.lvs_flat_because.?, "text_cut") != null);
        } else try testing.expect(r.outputs.lvs_cells != null);
    }
}
