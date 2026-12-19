//! `matching_surroundings` (GF180MCU MP.5, MP.10) and `matching_well`
//! (well proximity) on hand-built matched groups (catalog ERC-H2), each
//! under the plane's symmetries, and the first difference's layer and
//! corner pinned as drawn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const Measurement = @import("check").report.Measurement;
const pc = @import("../ported_circuit.zig");
const length = pc.length;
const board = @import("board.zig");
const Unit = board.Unit;
const Extra = board.Extra;
const a = board.a;
const b = board.b;
const gpa = testing.allocator;

// ---- private ----

inline fn area(nm2: i64) Finding {
    return .{ .measured = .area(nm2) };
}

/// Units A and B in columns 0 and 1, in the group, and `extra`.
fn pair(arena: Allocator, extra: []const Extra) !fixture.Layout {
    return board.layout(arena, .{ .units = &.{ .{ .col = 0, .nets = a }, .{ .col = 1, .nets = b } }, .group = board.rowGroup(2), .extra = extra });
}

/// `matching_surroundings` over diff and poly, hand-derived. A unit's gate
/// is x `x0 + 1000 .. 1200`, y 0 .. 1000; a 1.5 µm window runs x `x0 - 500
/// .. x0 + 2700`, y -1500 .. 2500, holding the unit's own diffusions and
/// poly and nothing of its neighbour (4 µm away). Identical units: clean. A
/// 200 x 1000 diffusion at x `x0 + 2400` beside B only: 200000 nm² apart.
/// The same beside A on the other side (x -400): 400000 apart as drawn,
/// clean when mirroring is allowed. At x `x0 + 2800` it is outside a 1.5
/// µm window (clean) and half inside a 1.7 µm one (100000). B's poly 200
/// longer: 40000. A slanted diffusion edge in a window: refused.
fn surroundings(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const Case = struct { name: []const u8, window: []const u8 = "1500nm", mirror: bool = false, extra: []const Extra = &.{}, findings: []const Finding = &.{} };
    const beside_b: Extra = .{ .layer = "diff", .box = .{ 6400, 0, 6600, 1000 } };
    const cases = [_]Case{
        .{ .name = "identical" },
        .{ .name = "extra", .extra = &.{beside_b}, .findings = &.{area(200_000)} },
        .{ .name = "mirrored", .extra = &.{ beside_b, .{ .layer = "diff", .box = .{ -400, 0, -200, 1000 } } }, .findings = &.{area(400_000)} },
        .{ .name = "mirrored/allowed", .mirror = true, .extra = &.{ beside_b, .{ .layer = "diff", .box = .{ -400, 0, -200, 1000 } } } },
        .{ .name = "outside", .extra = &.{.{ .layer = "diff", .box = .{ 6800, 0, 7000, 1000 } }} },
        .{ .name = "outside/wider", .window = "1700nm", .extra = &.{.{ .layer = "diff", .box = .{ 6800, 0, 7000, 1000 } }}, .findings = &.{area(100_000)} },
        .{ .name = "poly", .extra = &.{.{ .layer = "poly", .box = .{ 5000, 1600, 5200, 1800 } }}, .findings = &.{area(40_000)} },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_surroundings/{s}", .{cs.name}),
        .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule ms matching_surroundings(grp, diff, poly; window: {s}, mirror: {s})\n", .{ cs.window, if (cs.mirror) "true" else "false" })),
        .layout = try pair(arena, cs.extra),
        .expect = try arena.dupe(Expect, &.{.{ .id = "ms", .findings = cs.findings, .examined = 2 }}),
    });
    var slanted = try pair(arena, &.{});
    try slanted.polygon(arena, "diff", &.{ .{ 2400, 0 }, .{ 2600, 0 }, .{ 2400, 200 } });
    try pc.everyPlacement(arena, out, .{
        .name = "erc/matching_surroundings/slanted",
        .deck = try board.deck(arena, "rule ms matching_surroundings(grp, diff; window: 1500nm, mirror: true)\n"),
        .layout = slanted,
        .expect = &.{.{ .id = "ms", .outcome = .refused }},
    });
}

/// The units of the well boards: 1 µm units in columns 0 to 3, the group
/// over them, and a well (`wellm`, which connects nothing) x -2000 ..
/// 16000 by y -9000 .. 10000.
fn wellBoard(arena: Allocator, od: bool) !fixture.Layout {
    var units: [4]Unit = undefined;
    for (&units, 0..) |*u, k| u.* = .{ .col = @intCast(k), .nets = if (k == 0 or k == 3) a else b, .od = od or k != 2 };
    return board.layout(arena, .{ .units = &units, .group = board.rowGroup(4), .extra = &.{.{ .layer = "wellm", .box = .{ -2000, -9000, 16000, 10000 } }} });
}

/// `matching_well`, hand-derived. Gate `k` is x `4000 k + 1000 .. 1200`, y
/// 0 .. 1000; the well edges lie 9000 below and above it, `4000 k + 3000`
/// left and `14800 - 4000 k` right, so the nearest (SC) are 3000, 7000,
/// 6800 and 2800: 200, 4200, 4000 and 0 past the nearest. Tolerance 199:
/// three findings; 200: two; 4200: clean. Capped at 3 µm the distances are
/// 3000, 3000, 3000 and 2800: three findings of 200 against 199. A unit
/// with no OD under its gate cannot be measured: refused.
fn well(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const Case = struct { name: []const u8, tolerance: i64, max: []const u8 = "10um", findings: []const Finding };
    const cases = [_]Case{
        .{ .name = "below", .tolerance = 199, .findings = &.{ length(200), length(4200), length(4000) } },
        .{ .name = "at", .tolerance = 200, .findings = &.{ length(4200), length(4000) } },
        .{ .name = "wide", .tolerance = 4200, .findings = &.{} },
        .{ .name = "capped", .tolerance = 199, .max = "3um", .findings = &.{ length(200), length(200), length(200) } },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_well/{s}", .{cs.name}),
        .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule mw matching_well(grp, od, wellm; tolerance: {d}nm, max: {s})\n", .{ cs.tolerance, cs.max })),
        .layout = try wellBoard(arena, true),
        .expect = try arena.dupe(Expect, &.{.{ .id = "mw", .findings = cs.findings, .examined = 4 }}),
    });
    try pc.everyPlacement(arena, out, .{
        .name = "erc/matching_well/unmeasured",
        .deck = try board.deck(arena, "rule mw matching_well(grp, od, wellm; tolerance: 0nm, max: 10um)\n"),
        .layout = try wellBoard(arena, false),
        .expect = &.{.{ .id = "mw", .outcome = .refused }},
    });
}

// Oracle: the hand-derived windows and well distances each case's doc
// comment works out, under three placements (as drawn, transposed far off,
// turned half way).
test "matching_surroundings and matching_well report their derived findings" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try surroundings(arena, &all);
    try well(arena, &all);
    try fixture.checkAll(all.items);
}

// Oracle: hand-derived: of the two units, the one that differs from the
// group's first sits at the extra diffusion; its first differing cell is
// that diffusion's lower-left corner, on layer diff, and B's longer poly's
// is (5000, 1600) on layer poly.
test "the first difference is reported by layer and corner" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { extra: Extra, layer: []const u8, at: [2]i64, area: i64 };
    const cases = [_]Case{
        .{ .extra = .{ .layer = "diff", .box = .{ 6400, 0, 6600, 1000 } }, .layer = "diff", .at = .{ 6400, 0 }, .area = 200_000 },
        .{ .extra = .{ .layer = "poly", .box = .{ 5000, 1600, 5200, 1800 } }, .layer = "poly", .at = .{ 5000, 1600 }, .area = 40_000 },
    };
    for (cases) |cs| {
        const f: Fixture = .{
            .name = "erc/matching_surroundings/corner",
            .deck = try board.deck(arena, "rule ms matching_surroundings(grp, diff, poly; window: 1500nm, mirror: false)\n"),
            .layout = try pair(arena, &.{cs.extra}),
        };
        const ran = try fixture.run(arena, &f);
        try testing.expectEqual(@as(usize, 1), ran.findings.len);
        const found = ran.findings[0];
        try testing.expectEqualStrings(cs.layer, found.layer);
        try testing.expectEqual(cs.at, found.at);
        try testing.expect(fixture.same(Measurement.area(cs.area), found.measured));
    }
}
