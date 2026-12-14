//! `matching_symmetry`, `matching_alignment` and `matching_cluster` on
//! hand-built matched groups (catalog ERC-H2): under the placements that
//! keep a declared axis's direction (as drawn, turned half way, mirrored),
//! under all three of `pc.everyPlacement` where the check has no direction;
//! and the symmetry law: moving a unit away from the axis never makes its
//! finding disappear.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const fixture = @import("../fixture.zig");
const Fixture = fixture.Fixture;
const Finding = fixture.Finding;
const Expect = fixture.Expect;
const Symmetry = fixture.Symmetry;
const pc = @import("../ported_circuit.zig");
const length = pc.length;
const board = @import("board.zig");
const Unit = board.Unit;
const a = board.a;
const b = board.b;
const gpa = testing.allocator;

/// The placements that keep a vertical axis vertical.
const keep_axis = [_]Symmetry{ .identity, .{ .turns = 2, .mirror = false }, .{ .turns = 0, .mirror = true } };

/// Every unit 1 µm wide.
const ones: [4]i64 = @splat(1000);

// ---- private ----

/// A B B A in columns 0 to 3, the last moved `shift` along x and the third
/// `lift` along y, widths `w`; the group `group`, centred on the unmoved
/// gates.
fn abbaIn(arena: Allocator, shift: i64, lift: i64, w: [4]i64, group: board.Box) !fixture.Layout {
    const units = [_]Unit{
        .{ .col = 0, .nets = a, .w = w[0] },
        .{ .col = 1, .nets = b, .w = w[1] },
        .{ .col = 2, .nets = b, .w = w[2], .dy = lift },
        .{ .col = 3, .nets = a, .w = w[3], .dx = shift },
    };
    return board.layout(arena, .{ .units = try arena.dupe(Unit, &units), .group = group });
}

/// `abbaIn` with the group just round the four columns.
fn abba(arena: Allocator, shift: i64, lift: i64, w: [4]i64) !fixture.Layout {
    return abbaIn(arena, shift, lift, w, board.rowGroup(4));
}

/// `matching_symmetry`, hand-derived. Gate centres are x `4000 k + 1100`,
/// y 500, the group's centre (7100, 500). As drawn every unit's mirror
/// image is a unit's centre: clean. The last unit moved 300 right (13400):
/// its image (800) is 300 from the first's centre and the first's image
/// (13100) 300 from it: two findings of 300, flagged against 299, clean at
/// 300. About a horizontal axis every unit is its own image: clean however
/// far it moves along x. About the centre point (x and y reflected) the
/// moved case reads as about the vertical axis, under every placement.
fn symmetry(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const Case = struct { name: []const u8, axis: []const u8 = "vertical", shift: i64, tolerance: i64, findings: []const Finding, every: bool = false };
    const cases = [_]Case{
        .{ .name = "drawn", .shift = 0, .tolerance = 0, .findings = &.{} },
        .{ .name = "moved/below", .shift = 300, .tolerance = 299, .findings = &.{ length(300), length(300) } },
        .{ .name = "moved/at", .shift = 300, .tolerance = 300, .findings = &.{} },
        .{ .name = "horizontal", .axis = "horizontal", .shift = 900, .tolerance = 0, .findings = &.{} },
        .{ .name = "point/below", .axis = "point", .shift = 300, .tolerance = 299, .findings = &.{ length(300), length(300) }, .every = true },
        .{ .name = "point/drawn", .axis = "point", .shift = 0, .tolerance = 0, .findings = &.{}, .every = true },
    };
    for (cases) |cs| {
        const f: Fixture = .{
            .name = try std.fmt.allocPrint(arena, "erc/matching_symmetry/{s}", .{cs.name}),
            .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule sy matching_symmetry(grp; axis: {s}, tolerance: {d}nm)\n", .{ cs.axis, cs.tolerance })),
            .layout = try abba(arena, cs.shift, 0, ones),
            .expect = try arena.dupe(Expect, &.{.{ .id = "sy", .findings = cs.findings, .examined = 4 }}),
        };
        if (cs.every) try pc.everyPlacement(arena, out, f) else try board.placed(arena, out, f, &keep_axis);
    }
}

/// `matching_alignment`, hand-derived. In one row every unit shares its y
/// with the others: clean. The third unit lifted 150: it shares no row
/// (150 off) or column (4000 off) with another: one finding of 150,
/// against 149; clean at 150. The others still share a row.
fn alignment(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const Case = struct { name: []const u8, lift: i64, tolerance: i64, findings: []const Finding };
    const cases = [_]Case{
        .{ .name = "row", .lift = 0, .tolerance = 0, .findings = &.{} },
        .{ .name = "lifted/below", .lift = 150, .tolerance = 149, .findings = &.{length(150)} },
        .{ .name = "lifted/at", .lift = 150, .tolerance = 150, .findings = &.{} },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_alignment/{s}", .{cs.name}),
        .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule al matching_alignment(grp; tolerance: {d}nm)\n", .{cs.tolerance})),
        .layout = try abba(arena, 0, cs.lift, ones),
        .expect = try arena.dupe(Expect, &.{.{ .id = "al", .findings = cs.findings, .examined = 4 }}),
    });
}

/// `matching_cluster`, hand-derived. Equal units: the centroid is (7100,
/// 500), the units 6000, 2000, 2000 and 6000 from it: two findings of 6000
/// against 5999, clean at 6000. The last unit 2 µm wide weighs twice (gate
/// area 200 x 2000) and its centre is (13100, 1000): the centroid is
/// (41500 / 5, 3500 / 5) = (8300, 700), and the units lie √(7200² + 200²)
/// ≈ 7202.8, √(3200² + 200²) ≈ 3206.2, √(800² + 200²) ≈ 824.6 and
/// √(4800² + 300²) ≈ 4809.4 from it: against 3000, findings of 7203, 3207
/// and 4810 (rounded up).
fn cluster(arena: Allocator, out: *std.ArrayList(Fixture)) !void {
    const Case = struct { name: []const u8, radius: i64, w: [4]i64 = ones, findings: []const Finding };
    const cases = [_]Case{
        .{ .name = "equal/below", .radius = 5999, .findings = &.{ length(6000), length(6000) } },
        .{ .name = "equal/at", .radius = 6000, .findings = &.{} },
        .{ .name = "weighted", .radius = 3000, .w = .{ 1000, 1000, 1000, 2000 }, .findings = &.{ length(7203), length(3207), length(4810) } },
    };
    for (cases) |cs| try pc.everyPlacement(arena, out, .{
        .name = try std.fmt.allocPrint(arena, "erc/matching_cluster/{s}", .{cs.name}),
        .deck = try board.deck(arena, try std.fmt.allocPrint(arena, "rule cl matching_cluster(grp; radius: {d}nm)\n", .{cs.radius})),
        .layout = try abba(arena, 0, 0, cs.w),
        .expect = try arena.dupe(Expect, &.{.{ .id = "cl", .findings = cs.findings, .examined = 4 }}),
    });
}

// Oracle: the hand-derived centres, images, rows and centroids each case's
// doc comment works out, under the placements that keep the case's axis.
test "matching_symmetry, matching_alignment and matching_cluster report their derived findings" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var all: std.ArrayList(Fixture) = .empty;
    try symmetry(arena, &all);
    try alignment(arena, &all);
    try cluster(arena, &all);
    try fixture.checkAll(all.items);
}

// Oracle: metamorphic: the last unit moved further from the vertical axis,
// 100 nm at a time, keeps a finding at itself, and its measure never
// shrinks (the group drawn wide enough that the unit stays in it).
test "moving a unit away from the axis never removes its symmetry finding" {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var last: i128 = 0;
    var shift: i64 = 100;
    while (shift <= 3000) : (shift += 100) {
        const f: Fixture = .{
            .name = "erc/matching_symmetry/law",
            .deck = try board.deck(arena, "rule sy matching_symmetry(grp; axis: vertical, tolerance: 50nm)\n"),
            // Centred on (7100, 500) as `rowGroup(4)` is, 4 µm wider each
            // side, so the moved unit stays in the group.
            .layout = try abbaIn(arena, shift, 0, ones, .{ -5000, -500, 19_200, 1500 }),
        };
        const ran = try fixture.run(arena, &f);
        // The moved unit's gate marker starts at x 13000 + shift.
        const mine = for (ran.findings) |fd| {
            if (std.mem.eql(u8, fd.id, "sy") and fd.at[0] == 13000 + shift) break fd;
        } else {
            std.debug.print("shift {d}: no finding at the moved unit among {any}\n", .{ shift, ran.findings });
            return error.TestUnexpectedResult;
        };
        try testing.expect(mine.measured.raw >= last);
        last = mine.measured.raw;
    }
    try testing.expectEqual(@as(i128, 3000), last);
}
