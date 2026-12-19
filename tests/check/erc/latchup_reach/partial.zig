//! Partial-polygon victims (report E19, catalog ERC-D5): a victim only
//! partly in an aggressor's reach is measured on the part inside, and the
//! finding names that part by its box (the marker) and its area (a
//! property named for the region layer). Worked by hand.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const check = @import("check");
const Measurement = check.report.Measurement;
const fixture = @import("../fixture.zig");
const Layout = fixture.Layout;
const Fixture = fixture.Fixture;
const Expect = fixture.Expect;
const pc = @import("../ported_circuit.zig");
const reach = @import("root.zig");
const gpa = testing.allocator;

const process =
    \\grid 1nm
    \\layer agg = gds(1, 0)
    \\layer victim = gds(2, 0)
    \\layer tap = gds(3, 0)
    \\
;

// ---- tests ----

test "a victim partly in reach is held to the tap distance on its part only" {
    // Oracle: hand-worked geometry. Aggressor 0..1 µm square, reach 5 µm:
    // on both axes it covers -5..6 µm. The victim strip runs 3..20 µm (y
    // 0..1 µm), tapped only at its near end (a tap 2.5..3 µm). Its part in
    // reach is 3..6 µm: furthest from the tap at x = 6 µm, 3 µm away; the
    // whole strip's far end is 17 µm away. Against 2 µm the part is
    // flagged at 3 µm (not 17 µm); against 4 µm it is clean (the whole
    // strip would not be). The part's box is (3, 0)-(6, 1) µm, its area
    // 3 µm². A second victim 2..10 µm on both axes, diagonal to the
    // aggressor (its corner 1.41 µm from the aggressor's, within 2 µm
    // reach), has as part the square 2..3 µm (1 µm²), whose furthest point
    // from its tap (the edge x = 10 µm) is 8 µm away.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var strip: Layout = .{};
    try strip.rect(arena, "agg", 0, 0, 1000, 1000);
    try strip.rect(arena, "victim", 3000, 0, 20_000, 1000);
    try strip.rect(arena, "tap", 2500, 0, 3000, 1000);
    var corner: Layout = .{};
    try corner.rect(arena, "agg", 0, 0, 1000, 1000);
    try corner.rect(arena, "victim", 2000, 2000, 10_000, 10_000);
    try corner.rect(arena, "tap", 10_000, 2000, 10_500, 10_000);
    const Case = struct { name: []const u8, layout: Layout, within: []const u8, max: []const u8, measured: ?i64, box: [4]i64, area: i128 };
    const cases = [_]Case{
        .{ .name = "strip_2um", .layout = strip, .within = "5um", .max = "2um", .measured = 3000, .box = .{ 3000, 0, 6000, 1000 }, .area = 3_000_000 },
        .{ .name = "strip_4um", .layout = strip, .within = "5um", .max = "4um", .measured = null, .box = .{ 3000, 0, 6000, 1000 }, .area = 3_000_000 },
        .{ .name = "corner", .layout = corner, .within = "2um", .max = "1um", .measured = 8000, .box = .{ 2000, 2000, 3000, 3000 }, .area = 1_000_000 },
    };
    var fixtures: std.ArrayList(Fixture) = .empty;
    for (cases) |cs| {
        const f: Fixture = .{
            .name = try std.fmt.allocPrint(arena, "erc/latchup_victim/part/{s}", .{cs.name}),
            .deck = try std.fmt.allocPrint(arena, "{s}rule lv latchup_victim(agg, victim, tap; within: {s}, max_distance: {s}, pad: none, bias: none, forward: none)\n", .{ process, cs.within, cs.max }),
            .layout = cs.layout,
            .expect = try arena.dupe(Expect, &.{.{ .id = "lv", .findings = if (cs.measured) |m| try arena.dupe(fixture.Finding, &.{pc.length(m)}) else &.{}, .examined = 1 }}),
        };
        try pc.everyPlacement(arena, &fixtures, f);
        const found = try reach.runMarked(arena, &f);
        if (cs.measured == null) {
            try testing.expectEqual(@as(usize, 0), found.len);
            continue;
        }
        try testing.expectEqual(@as(usize, 1), found.len);
        try testing.expectEqual(cs.box, found[0].box.?);
        try testing.expectEqualStrings("victim", found[0].prop);
        try testing.expect(found[0].area.?.eql(Measurement.area(cs.area)));
        // The part's furthest point lies on its far side from the tap.
        try testing.expectEqual(if (cs.box[0] == 3000) @as(i64, 6000) else 2000, found[0].at[0]);
    }
    try fixture.checkAll(fixtures.items);
}
