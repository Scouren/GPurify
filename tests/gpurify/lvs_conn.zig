//! The connectivity statements LVS signoff decks use, end to end through
//! the reader and the engine: a `connect via` stack whose upper lower layers
//! shield the lower ones (catalog LVS-007, report L04).
//!
//! Contents:
//! - `pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const harness = @import("harness.zig");
const Depth = harness.Depth;
const Fixture = harness.Fixture;
const Layout = harness.Layout;
const c = @import("drc_common.zig");

pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    try viaStackInto(arena, out);
}

// ---- private ----

/// A deck on diff, poly, a contact and met1, each labelled from its own text
/// layer, the contact joining met1 down as `vias` says.
fn stackDeck(arena: Allocator, vias: []const u8) ![]const u8 {
    const body = try std.mem.concat(arena, u8, &.{
        \\connect conductors [diff, poly, met1]
        \\connect touch_within_layer
        \\connect label dlbl names diff
        \\connect label plbl names poly
        \\connect label mlbl names met1
        \\rule w width(met1) >= 100nm
        \\
        ,
        vias,
    });
    return c.newDeck(arena, &.{ "diff", "poly", "cont", "met1", "dlbl", "plbl", "mlbl" }, body);
}

/// A diffusion labelled `D` crossed by a poly labelled `G`, with one
/// contact at `cont` under a met1 pad 50 nm larger on each side, the pad
/// labelled `metal` (none when empty).
fn crossed(arena: Allocator, cont: [4]i64, poly_over_diff: bool, metal: []const u8) !Layout {
    var l: Layout = .{};
    try l.rect(arena, "diff", 0, 0, 2000, 1000);
    try l.label(arena, "dlbl", 100, 100, "D");
    if (poly_over_diff) {
        try l.rect(arena, "poly", 800, -200, 1200, 1200);
        try l.label(arena, "plbl", 1000, 1100, "G");
    } else {
        try l.rect(arena, "poly", 800, 1500, 1200, 1900);
        try l.label(arena, "plbl", 1000, 1700, "G");
    }
    try l.rect(arena, "cont", cont[0], cont[1], cont[2], cont[3]);
    try l.rect(arena, "met1", cont[0] - 50, cont[1] - 50, cont[2] + 50, cont[3] + 50);
    if (metal.len > 0) try l.label(arena, "mlbl", cont[0] - 25, cont[1] - 25, metal);
    return l;
}

/// LVS-007 (report L04): `connect via cont [met1, poly, diff]` joins met1 to
/// poly where the contact lands on poly, and to diff only where it lies
/// outside poly: poly shields the diffusion under it.
///
/// Oracle: the nets worked by hand from the statement's definition
/// (docs/src/reference/deck/connectivity.md, Via stacks), read through the
/// one row a short between two labelled nets gives (DRC-086):
/// - a contact wholly on the gate poly joins met1 to poly alone: no short
///   under the stack, where the two pairwise lines a deck would otherwise
///   write join met1 to both and short `D` to `G` (diff, met1, poly: two
///   steps);
/// - a contact on bare diffusion joins its pad, labelled `X`, to the
///   diffusion under the stack too: `D` and `X` short in one step;
/// - a contact half on poly and half off joins met1 to both: `D` and `G`
///   short through met1 (the shield is by area, not by contact);
/// - metamorphic: with poly beside the diffusion, not over it, the stack and
///   the two pairwise lines give the same nets (a contact on poly: no short).
fn viaStackInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const stack = try stackDeck(arena, "connect via cont [met1, poly, diff]\n");
    const pairwise = try stackDeck(arena, "connect via cont [met1, poly]\nconnect via cont [met1, diff]\n");
    const on_gate = [4]i64{ 900, 400, 1100, 600 };
    const on_diff = [4]i64{ 200, 400, 400, 600 };
    const straddling = [4]i64{ 1100, 400, 1300, 600 };
    const on_poly_beside = [4]i64{ 900, 1600, 1100, 1800 };
    const Case = struct { name: []const u8, deck: []const u8, layout: Layout, steps: ?[]const u32 };
    const cases = [_]Case{
        .{ .name = "stack/contact_on_gate", .deck = stack, .layout = try crossed(arena, on_gate, true, ""), .steps = null },
        .{ .name = "pairwise/contact_on_gate", .deck = pairwise, .layout = try crossed(arena, on_gate, true, ""), .steps = &.{ 1, 2 } },
        .{ .name = "stack/contact_on_diff", .deck = stack, .layout = try crossed(arena, on_diff, true, "X"), .steps = &.{1} },
        .{ .name = "stack/contact_straddling", .deck = stack, .layout = try crossed(arena, straddling, true, ""), .steps = &.{ 1, 2 } },
        .{ .name = "stack/poly_beside", .deck = stack, .layout = try crossed(arena, on_poly_beside, false, ""), .steps = null },
        .{ .name = "pairwise/poly_beside", .deck = pairwise, .layout = try crossed(arena, on_poly_beside, false, ""), .steps = null },
    };
    var fixtures: std.ArrayList(Fixture) = .empty;
    for (cases) |k| {
        var f: Fixture = .init(try std.fmt.allocPrint(arena, "via_stack/{s}", .{k.name}), &.{ "LVS-007", "DRC-086" }, k.deck, harness.drc);
        f.layout = k.layout;
        try f.claim(arena, .clean("w"));
        if (k.steps) |steps| {
            try f.claim(arena, .rule("lvs.net_seed_conflict", &.{.any()}));
            const counts = try arena.alloc(harness.Finding, steps.len);
            for (steps, counts) |n, *o| o.* = c.count(n);
            try f.claim(arena, .rule("lvs.short_path", counts));
            try f.claim(arena, .{ .passes = false });
        } else try f.claim(arena, .{ .passes = true });
        try fixtures.append(arena, f);
    }
    try c.everyPlacementInto(arena, fixtures.items, out);
}

test "every via-stack fixture holds" {
    // Oracle: each fixture's nets, worked by hand from the statement's
    // definition (the doc comment of `viaStackInto`), under every symmetry
    // at two translations.
    try c.checkGenerated(fixturesInto);
}
