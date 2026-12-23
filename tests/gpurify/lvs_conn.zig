//! The connectivity statements LVS signoff decks use, end to end through
//! the reader and the engine: a `connect via` stack whose upper lower layers
//! shield the lower ones (catalog LVS-007, report L04); a layout that
//! defines a cell twice, read as `layout duplicate_cells` says (catalog
//! LVS-008, report L09); a sub-cell's text naming a net under `layout
//! text_depth all` (catalog LVS-009, report L06).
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
const testing = std.testing;
const ingest = @import("ingest");
const gpurify = @import("gpurify");

pub fn fixturesInto(arena: Allocator, depth: Depth, out: *std.ArrayList(Fixture)) !void {
    _ = depth;
    try viaStackInto(arena, out);
    try textDepthInto(arena, out);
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

/// A met1 wire labelled `X` in the top cell, and a cell `LEAF` of one met1
/// square labelled `Y`, placed at `(dx, 0)`: on the wire's end at 0.
fn labelledLeaf(arena: Allocator, dx: i64) !Layout {
    var leaf: Layout = .{};
    try leaf.rect(arena, "met1", 0, 0, 200, 200);
    try leaf.label(arena, "mlbl", 100, 100, "Y");
    var l: Layout = .{};
    try l.rect(arena, "met1", -800, 0, 200, 200);
    try l.label(arena, "mlbl", -700, 100, "X");
    try l.cell(arena, "LEAF", leaf);
    try l.place(arena, "LEAF", harness.Symmetry.identity, dx, 0);
    return l;
}

/// LVS-009 (report L06): `layout text_depth all` places every cell's text
/// as a label; the top cell's alone otherwise.
///
/// Oracle: the nets worked by hand from the statement's definition
/// (docs/src/reference/deck/layout.md, Text depth), read through the row a
/// short between two labelled nets gives (DRC-086):
/// - LEAF on the wire's end: the wire and the square are one net. With
///   every cell's text it carries `X` and `Y`, a short in one step; with
///   the top cell's text alone (unstated, or `top`) only `X`, no short.
/// - metamorphic: LEAF placed apart, its `Y` names a net of its own, so
///   `all` reads no short, as `top` does.
fn textDepthInto(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const body = "connect conductors [met1]\nconnect label mlbl names met1\nrule w width(met1) >= 100nm\n";
    const unstated = try c.newDeck(arena, &.{ "met1", "mlbl" }, body);
    const top = try c.newDeck(arena, &.{ "met1", "mlbl" }, try std.mem.concat(arena, u8, &.{ body, "layout text_depth top\n" }));
    const all = try c.newDeck(arena, &.{ "met1", "mlbl" }, try std.mem.concat(arena, u8, &.{ body, "layout text_depth all\n" }));
    const Case = struct { name: []const u8, deck: []const u8, dx: i64, short: bool };
    const cases = [_]Case{
        .{ .name = "unstated/touching", .deck = unstated, .dx = 0, .short = false },
        .{ .name = "top/touching", .deck = top, .dx = 0, .short = false },
        .{ .name = "all/touching", .deck = all, .dx = 0, .short = true },
        .{ .name = "all/apart", .deck = all, .dx = 1000, .short = false },
    };
    var fixtures: std.ArrayList(Fixture) = .empty;
    for (cases) |k| {
        var f: Fixture = .init(try std.fmt.allocPrint(arena, "text_depth/{s}", .{k.name}), &.{ "LVS-009", "DRC-086" }, k.deck, harness.drc);
        f.layout = try labelledLeaf(arena, k.dx);
        try f.claim(arena, .clean("w"));
        if (k.short) {
            try f.claim(arena, .rule("lvs.net_seed_conflict", &.{.any()}));
            try f.claim(arena, .rule("lvs.short_path", &.{c.count(1)}));
            try f.claim(arena, .{ .passes = false });
        } else try f.claim(arena, .{ .passes = true });
        try fixtures.append(arena, f);
    }
    try c.everyPlacementInto(arena, fixtures.items, out);
}

/// The met1 rules each finding the duplicate-cell layout gives under
/// `statement` (empty: none), by rule id in report order; `DuplicateCell`
/// when the run refuses the layout.
fn duplicateRun(arena: Allocator, statement: []const u8) ![]const []const u8 {
    // LEAF twice: a 100 nm square, then a 400 nm square at x 1000 nm; TOP
    // places LEAF at the origin.
    const fixture = ingest.gds.fixture;
    const small = fixture.Boundary{ .layer = 1, .datatype = 0, .xs = &.{ 0, 100, 100, 0 }, .ys = &.{ 0, 0, 100, 100 } };
    const big = fixture.Boundary{ .layer = 1, .datatype = 0, .xs = &.{ 1000, 1400, 1400, 1000 }, .ys = &.{ 0, 0, 400, 400 } };
    const bytes = try fixture.library(arena, &.{
        .{ .name = "LEAF", .boundaries = &.{small} },
        .{ .name = "TOP", .refs = &.{.{ .cell = "LEAF" }} },
        .{ .name = "LEAF", .boundaries = &.{big} },
    }, 1e-9);
    const deck = try std.mem.concat(arena, u8, &.{
        \\grid 1nm
        \\layer met1 = gds(1, 0)
        \\rule met1.w width(met1) >= 150nm
        \\rule met1.a area(met1) >= 0.2um2
        \\
        ,
        statement,
    });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "dup.deck", .data = deck });
    var diag: gpurify.LoadDiagnostic = .{};
    const loaded = try gpurify.loadBytes(testing.allocator, arena, testing.io, tmp.dir, .{ .layout = "dup.gds", .deck = "dup.deck" }, bytes, &.{}, &diag);
    try testing.expectEqual(1, loaded.duplicate_cells.len);
    try testing.expectEqualStrings("LEAF", loaded.strings.resolve(loaded.duplicate_cells[0]));
    var ediag: gpurify.ExtractDiagnostic = .none;
    const extracted = try gpurify.extract(testing.allocator, arena, &loaded, &ediag);
    var out: gpurify.Outputs = .{};
    _ = try gpurify.runChecks(testing.allocator, arena, &loaded, &extracted, .{ .checks = .{ .drc = true } }, &out);
    const ids = try arena.alloc([]const u8, out.violations.rule.items.len);
    for (out.violations.rule.items, ids) |rule, *id| id.* = loaded.strings.resolve(rule);
    return ids;
}

// ---- tests ----

test "every via-stack and text-depth fixture holds" {
    // Oracle: each fixture's nets, worked by hand from the statement's
    // definition (the doc comments of `viaStackInto` and `textDepthInto`),
    // under every symmetry at two translations.
    try c.checkGenerated(fixturesInto);
}

test "a cell defined twice is read as layout duplicate_cells says, and refused unless it says" {
    // Oracle: the spec example (docs/src/reference/lvs/extraction.md,
    // LVS-008), worked by hand: the 100 nm square is under 150 nm wide and
    // its 10000 nm2 under 0.2 um2; the 400 nm square is wide enough and its
    // 160000 nm2 is under 0.2 um2. `first` reads the small square, `last`
    // the big one, `merge` both; no statement, or `refuse`, refuses the
    // layout as every run did before the statement.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { statement: []const u8, want: []const []const u8 };
    const cases = [_]Case{
        .{ .statement = "layout duplicate_cells first\n", .want = &.{ "met1.w", "met1.a" } },
        .{ .statement = "layout duplicate_cells last\n", .want = &.{"met1.a"} },
        .{ .statement = "layout duplicate_cells merge\n", .want = &.{ "met1.w", "met1.a", "met1.a" } },
    };
    for (cases) |case| {
        const got = try duplicateRun(arena, case.statement);
        try testing.expectEqual(case.want.len, got.len);
        for (case.want, got) |w, g| try testing.expectEqualStrings(w, g);
    }
    try testing.expectError(error.DuplicateCell, duplicateRun(arena, ""));
    try testing.expectError(error.DuplicateCell, duplicateRun(arena, "layout duplicate_cells refuse\n"));
}
