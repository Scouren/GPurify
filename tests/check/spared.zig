//! `report.Spared`: the nets a `floating_gate` row took as ports, counted and
//! the lowest of their names kept.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const StrId = geom.StrId;
const Spared = @import("check").report.Spared;
const Rng = @import("testgen").Rng;

// ---- private ----

fn lessId(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

test "a run keeps every net's count and the lowest names, in one table or merged from two" {
    // Oracle: a reference, the list sorted whole and cut: names drawn at
    // random with repeats, around the bound and far past it, added one by
    // one, and split at a random place, added apart and merged.
    var seen_past = false;
    for (0..200) |seed| {
        var rng: Rng = .init(seed);
        var all: [300]StrId = undefined;
        const names = all[0..if (seed % 2 == 0) rng.below(300) else Spared.most - 3 + rng.below(7)];
        for (names) |*n| n.* = @fromBackingInt(@as(u32, @intCast(1 + rng.below(400))));
        const rule: StrId = @fromBackingInt(7);
        var whole: Spared = .{ .rule = rule };
        var parts: [2]Spared = .{ whole, whole };
        const at = rng.below(names.len + 1);
        for (names, 0..) |n, i| {
            whole.add(n);
            parts[@intFromBool(i >= at)].add(n);
        }
        parts[0].merge(&parts[1]);
        std.mem.sort(StrId, names, {}, lessId);
        var want: Spared = .{ .rule = rule, .count = @intCast(names.len) };
        const held = @min(names.len, Spared.most);
        @memcpy(want.names[0..held], names[0..held]);
        try testing.expectEqualDeep(want, whole);
        try testing.expectEqualDeep(want, parts[0]);
        seen_past = seen_past or names.len > Spared.most;
    }
    try testing.expect(seen_past);
}
