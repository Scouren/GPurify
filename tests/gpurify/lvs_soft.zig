//! One-way soft vias end to end through the reader and the engine
//! (catalog LVS-003, report L05): `connect soft_via tap [met1, pwell]`
//! gives a well one net of those tapping it, keeps the others apart,
//! reports the conflict as `lvs.soft_conflict` where `lvs soft_check`
//! says, and stops the stage under `lvs abort_on_soft_check`.
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const circuit = @import("lvs_circuit.zig");
const Circuit = circuit.Circuit;
const Dev = circuit.Dev;
const lf = @import("lvs_fixture.zig");

/// The soft fixtures, on an `nmosb` and an `nmos` from `n1` to `n2`: `M1`
/// the `nmosb`, gated by `n0`, its well tapped to `n3`, and `M2` the
/// `nmos`, gated by `n4`, with no well. A second tap in `M1`'s well joins
/// it to `n4` too: to
/// the right of `M1`'s own tap (x 1200 nm against -700 nm), or to its left
/// (x -1600 nm, the well drawn out to reach it).
pub fn fixturesInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const c = try twoWells(arena);
    const reference = try circuit.spice(arena, &c);
    const right = try tapped(arena, &c, false);
    const left = try tapped(arena, &c, true);

    // Two-way, the second tap shorts `n3` to `n4` through the well.
    var f = try soft(arena, "two_way", false, "", right, reference);
    try f.claim(arena, .{ .lvs = false });
    try out.append(arena, f);
    // One way, the well keeps `M1`'s own tap's net, the leftmost cut's:
    // the bulk is on `n3` as the reference says, and one conflict of 2.
    f = try soft(arena, "one_way", true, "", right, reference);
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .rule("lvs.soft_conflict", &.{lf.step(2)}));
    try out.append(arena, f);
    // The second tap leftmost: the well takes `n4`, so the bulk leaves the
    // reference's `n3`.
    f = try soft(arena, "one_way_left", true, "", left, reference);
    try f.claim(arena, .{ .lvs = false });
    try f.claim(arena, .rule("lvs.soft_conflict", &.{lf.step(2)}));
    try out.append(arena, f);
    // One tap only: one way and two-way agree, and nothing conflicts.
    f = try soft(arena, "one_tap", true, "", try circuit.draw(arena, &c), reference);
    try f.claim(arena, .{ .lvs = true });
    try f.claim(arena, .clean("lvs.soft_conflict"));
    try out.append(arena, f);
}

// ---- private ----

/// The two-well circuit of `fixturesInto`.
fn twoWells(arena: Allocator) !Circuit {
    return Circuit.init(arena, 5, &.{ Dev.mos(.b, 0, 1, 2).bulk(3), Dev.mos(.n, 4, 1, 2) });
}

/// `c` drawn with a second tap in `M1`'s well, on `n4`'s track: right of
/// the diffusion, or (`left`) in a strip of well drawn out to the left,
/// with `n4`'s track drawn out above it.
fn tapped(arena: Allocator, c: *const Circuit, left: bool) !Layout {
    var l = try circuit.draw(arena, c);
    const t = circuit.track(4);
    if (left) {
        try l.rect(arena, "pwell", -1700, -400, -850, 1300);
        try l.rect(arena, "met2", -1700, t, -900, t + 200);
        try l.rect(arena, "tap", -1600, 100, -1400, 400);
        try circuit.stub(arena, &l, -1600, -1400, 100, 4);
    } else {
        // `M1`: diffusion to x 1150, well to x 1450.
        try l.rect(arena, "tap", 1200, 100, 1400, 400);
        try circuit.stub(arena, &l, 1200, 1400, 100, 4);
    }
    return l;
}

/// A fixture on the full deck, its well tap one way (`connect soft_via`)
/// or as stated (two-way), with `extra` after it.
fn soft(arena: Allocator, name: []const u8, one_way: bool, extra: []const u8, layout: Layout, reference: []const u8) !Fixture {
    const base = if (one_way) try circuit.edited(arena, circuit.full_deck, "connect via tap [pwell, met1]", "connect soft_via tap [met1, pwell]") else circuit.full_deck;
    const deck = try std.mem.concat(arena, u8, &.{ base, extra });
    var f: Fixture = .init(try std.fmt.allocPrint(arena, "lvs/soft/{s}", .{name}), &.{"LVS-003"}, deck, lf.lvs);
    f.layout = layout;
    f.reference = reference;
    return f;
}

/// The run of the one-way right-tap fixture with `extra`, under `checks`.
fn runRight(arena: Allocator, extra: []const u8, checks: gpurify.Checks) !gpurify.Run {
    const c = try twoWells(arena);
    var f = try soft(arena, "switch", true, extra, try tapped(arena, &c, false), try circuit.spice(arena, &c));
    f.checks = checks;
    return harness.run(arena, &f);
}

/// The layer the only `lvs.soft_conflict` row of `r` sits on, by name.
fn conflictLayer(r: *const gpurify.Run) ![]const u8 {
    var found: ?[]const u8 = null;
    for (0..r.outputs.violations.len()) |k| {
        const v = r.outputs.violations.get(@intCast(k));
        if (!std.mem.eql(u8, r.loaded.strings.resolve(v.rule), "lvs.soft_conflict")) continue;
        if (found != null) return error.TestUnexpectedResult;
        found = r.loaded.strings.resolve(r.loaded.deck.deck.layers.name(v.layer));
    }
    return found orelse error.TestUnexpectedResult;
}

// ---- tests ----

test "every soft-via fixture holds" {
    // Oracle: hand-derived from the statement's definition (the comments
    // in `fixturesInto`; docs/src/reference/deck/connectivity.md, Soft
    // vias): a well two nets tap takes the one whose cut lies leftmost
    // and joins none of the others; a two-way via joins them all.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try fixturesInto(arena.allocator(), &fixtures);
    try harness.checkAll(fixtures.items);
}

test "a soft conflict sits where soft_check says and stops the stage only under abort_on_soft_check" {
    // Oracle: the statements' definitions (docs/src/reference/deck/
    // lvs-controls.md, soft_check): by default the row is on the well,
    // under `upper` on the losing tap's met1; under the abort flag the
    // stage refuses before comparing, without it it compares and matches.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lower = try runRight(arena, "", lf.lvs);
    try testing.expectEqualStrings("pwell", try conflictLayer(&lower));
    try testing.expect(lower.outputs.lvs.?.verdict == .match);
    const upper = try runRight(arena, "lvs soft_check upper\n", lf.lvs);
    try testing.expectEqualStrings("met1", try conflictLayer(&upper));
    const stopped = try runRight(arena, "lvs abort_on_soft_check\n", lf.lvs);
    try testing.expect(stopped.summary.lvs == .refused);
    try testing.expect(stopped.outputs.lvs == null);
    try testing.expectEqualStrings("pwell", try conflictLayer(&stopped));
}

test "a hierarchical comparison or an extraction under a soft via says why it cannot" {
    // Oracle: the statement's definition (docs/src/reference/deck/
    // connectivity.md, Soft vias): which net wins a well is decided across
    // the whole layout, so `lvs hierarchical` compares flat, naming the
    // statement; the resistor network joins every via both ways, so PEX
    // refuses rather than join what the deck keeps apart.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const flat = try runRight(arena, "lvs hierarchical\n", lf.lvs);
    try testing.expect(flat.outputs.lvs_cells == null);
    try testing.expect(std.mem.indexOf(u8, flat.outputs.lvs_flat_because.?, "soft_via") != null);
    const pex = try runRight(arena, "", .{ .pex = true });
    switch (pex.summary.pex) {
        .refused => |why| try testing.expect(std.mem.indexOf(u8, why, "soft_via") != null),
        else => return error.TestUnexpectedResult,
    }
}
