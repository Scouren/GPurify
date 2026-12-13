//! Every curated LVS fixture run again with `lvs hierarchical` stated
//! (report ids L22, S02; catalog LVS-010): each claim it makes of the flat
//! comparison must hold of the comparison made cell pair by cell pair,
//! and a run that compares flat all the same must say why.

const std = @import("std");
const testing = std.testing;
const harness = @import("harness.zig");
const Fixture = harness.Fixture;
const curated_a = @import("lvs_curated_a.zig");
const curated_b = @import("lvs_curated_b.zig");
const curated_c = @import("lvs_curated_c.zig");

// ---- tests ----

test "every curated LVS fixture holds when compared cell by cell" {
    // Oracle: each fixture's own claims, the brute-force oracle's verdict
    // (`lvs_oracle.zig`) or a hand-derived one, made of the flat
    // comparison, which never sees a cell. A run that compares flat names
    // its reason; most compare cell by cell.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fixtures: std.ArrayList(Fixture) = .empty;
    try curated_a.fixturesInto(arena, .merge, &fixtures);
    try curated_b.fixturesInto(arena, .merge, &fixtures);
    try curated_c.fixturesInto(arena, .merge, &fixtures);
    var failures: std.ArrayList([]const u8) = .empty;
    var by_cell: usize = 0;
    var compared: usize = 0;
    for (fixtures.items) |f| {
        if (!f.checks.lvs or f.reference == null or f.known != null) continue;
        compared += 1;
        var h = f;
        h.name = try std.fmt.allocPrint(arena, "hierarchical/{s}", .{f.name});
        h.deck = try std.mem.concat(arena, u8, &.{ f.deck, "lvs hierarchical\n" });
        const ran = harness.run(arena, &h);
        var broken: std.ArrayList([]const u8) = .empty;
        try harness.brokenInto(arena, &h, ran, &broken);
        if (ran) |r| {
            if (r.outputs.lvs_cells != null) by_cell += 1;
            if (r.outputs.lvs != null and r.outputs.lvs_cells == null and r.outputs.lvs_flat_because == null) try broken.append(arena, "compared flat without a reason");
        } else |_| {}
        if (broken.items.len > 0) try failures.append(arena, try std.fmt.allocPrint(arena, "{s}: {s}", .{ h.name, try std.mem.join(arena, "; ", broken.items) }));
    }
    for (failures.items[0..@min(failures.items.len, 40)]) |line| std.debug.print("{s}\n", .{line});
    try testing.expectEqual(0, failures.items.len);
    try testing.expect(compared >= 50);
    try testing.expect(by_cell * 2 >= compared);
}
