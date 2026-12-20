//! The state file (src/gpurify/incremental/state.zig): bytes that read
//! back and write again the same, and every damaged file named for what
//! it is (truncated, corrupt, stale) instead of read.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const check = @import("check");
const report = check.report;
const state = @import("gpurify").incremental.state;

// ---- tests ----

test "a state reads back and writes again the same bytes" {
    // Oracle: round trip. Encode, decode, encode: the two byte strings are
    // equal, and the decoded state holds the values put in.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const s = try sample(arena);
    const bytes = try state.encode(arena, &s, "1.2.3");
    const back = switch (try state.decode(arena, bytes, "1.2.3")) {
        .ok => |b| b,
        else => |d| {
            std.debug.print("decoded as {s}\n", .{@tagName(d)});
            return error.TestUnexpectedResult;
        },
    };
    try testing.expectEqualSlices(u8, bytes, try state.encode(arena, &back, "1.2.3"));
    try testing.expectEqualSlices(u128, s.rows.items, back.rows.items);
    try testing.expectEqualSlices(u8, &s.keys.options, &back.keys.options);
    const r = back.find("m1.space").?;
    try testing.expectEqual(@as(u32, 2), r.regionCount());
    try testing.expectEqualSlices(u32, &.{ 1, 3 }, r.rowsOf(1));
    try testing.expectEqual(@as(i128, 90), r.found.measured.items[1]);
    try testing.expectEqual(@as(usize, 1), r.found.marker_row.items.len);
    try testing.expect(back.find("m2.space") == null);
    try testing.expectEqualSlices(u32, &.{ 0, state.no_class, 0 }, back.find("m1.dn").?.classesOf(0));
}

test "a damaged state is named for what it is, never read" {
    // Oracle: spec. Every prefix of the file is truncated or not a state;
    // any one flipped byte past the header is corrupt (the digest); another
    // tool version or format is stale; trailing bytes are corrupt.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const s = try sample(arena);
    const bytes = try state.encode(arena, &s, "1.2.3");
    for (0..bytes.len) |n| {
        const d = try state.decode(arena, bytes[0..n], "1.2.3");
        const want: std.meta.Tag(state.Decoded) = if (n < state.magic.len) .corrupt else .truncated;
        try testing.expectEqual(want, std.meta.activeTag(d));
    }
    const flipped = try arena.dupe(u8, bytes);
    for (state.magic.len + 4 + 2 + 5..bytes.len) |at| {
        flipped[at] ^= 0x10;
        defer flipped[at] ^= 0x10;
        const d = try state.decode(arena, flipped, "1.2.3");
        // A flipped length reads as short or long; every other byte fails the digest.
        try testing.expect(d == .corrupt or d == .truncated);
    }
    try testing.expectEqualStrings("written by gpurify 1.2.3, this is 1.2.4", (try state.decode(arena, bytes, "1.2.4")).stale);
    const old = try arena.dupe(u8, bytes);
    old[state.magic.len] = 7;
    try testing.expectEqualStrings("state format 7, this build reads format 2", (try state.decode(arena, old, "1.2.3")).stale);
    const long = try std.mem.concat(arena, u8, &.{ bytes, "x" });
    try testing.expectEqualStrings("bytes past the end of the state", (try state.decode(arena, long, "1.2.3")).corrupt);
    try testing.expectEqualStrings("not an incremental state (no header)", (try state.decode(arena, "gds", "1.2.3")).corrupt);
}

/// Four rows, one rule of two regions, three findings, one marked, and a
/// net rule of one region.
fn sample(arena: Allocator) !state.State {
    var s: state.State = .{ .keys = .{ .deck = @splat(1), .options = @splat(2), .layout = @splat(3) } };
    try s.rows.appendSlice(arena, &.{ 11, 22, 33, 44 });
    var found: report.Violations = .{};
    for ([_]i128{ 100, 90, 80 }, 0..) |m, k| {
        try found.push(arena, .{
            .rule = @fromBackingInt(5),
            .layer = @fromBackingInt(2),
            .severity = .@"error",
            .at = .{ .x = @intCast(k), .y = -7 },
            .measured = .length(@intCast(m)),
            .limit = .length(120),
            .shape_a = @fromBackingInt(0),
            .shape_b = if (k == 2) report.no_shape else @fromBackingInt(1),
        });
    }
    try found.setMarker(arena, 1, .{ .shape = .box, .points = &.{ .{ .x = 0, .y = 0 }, .{ .x = 5, .y = 9 } } });
    var r = try state.Rule.init(arena, "m1.space", 120, false);
    try r.addRegion(arena, &.{ 0, 2 }, null, 2, &found, .{ 0, 1 });
    try r.addRegion(arena, &.{ 1, 3 }, null, 2, &found, .{ 1, 3 });
    try s.rules.append(arena, r);
    // A net rule: rows 0, 1 and 3 in one region, 0 and 3 on one net, 1 on none.
    var n = try state.Rule.init(arena, "m1.dn", 300, true);
    try n.addRegion(arena, &.{ 0, 1, 3 }, &.{ 0, state.no_class, 0 }, 1, &found, .{ 2, 3 });
    try s.rules.append(arena, n);
    return s;
}
