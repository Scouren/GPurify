//! The deck lines of the resistance debug (reports E40, E41): `report
//! path <rule id> [heatmap <len>]` read, printed and read back, and each
//! misuse refused by name. New in the Zig port.

const std = @import("std");
const testing = std.testing;
const ingest = @import("ingest");
const deck = ingest.deck;
const fx = @import("fixture.zig");
const ok = fx.ok;
const oneError = fx.oneError;
const malformed = fx.malformed;
const gpa = testing.allocator;

const p2p_rule = "rule r1 p2p_resistance(; max: 1ohm)\nrule r2 p2p_resistance(; max: 2ohm)\n";

test "report path reads its rule and pitch, prints, and reads back the same" {
    // Oracle: construct-from-answer and round trip. 2 µm at the 5 nm grid
    // is 2000 nm; a line without `heatmap` has pitch 0; the printed deck
    // parses to the same lines (deck/print's law for every statement).
    var o = try ok(p2p_rule ++ "report path r1 heatmap 2um\nreport path r2\n");
    defer o.deinit();
    const lines = o.d().reports.path.items;
    try testing.expectEqual(@as(usize, 2), lines.len);
    try testing.expectEqualStrings("r1", lines[0].rule);
    try testing.expectEqual(@as(i64, 2000), lines[0].pitch);
    try testing.expectEqualStrings("r2", lines[1].rule);
    try testing.expectEqual(@as(i64, 0), lines[1].pitch);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: deck.Diag = .{};
    const text = fx.head ++ p2p_rule ++ "report path r1 heatmap 2um\nreport path r2\n";
    const src = try deck.parseSource(a, gpa, text, try .init(1000), &diag);
    var why: []const u8 = "";
    const printed = try deck.print(a, &src, try .init(1000), &why);
    try testing.expect(std.mem.indexOf(u8, printed, "report path r1 heatmap 2000nm\nreport path r2\n") != null);
    const again = try deck.parseSource(a, gpa, printed, try .init(1000), &diag);
    try testing.expectEqual(src.reports.path.items.len, again.reports.path.items.len);
    for (src.reports.path.items, again.reports.path.items) |x, y| {
        try testing.expectEqualStrings(x.rule, y.rule);
        try testing.expectEqual(x.pitch, y.pitch);
    }
}

test "report path refuses each misuse by name" {
    // Oracle: definition (fail closed): a rule the deck lacks, a rule
    // stated twice, an unknown key and a pitch that is not positive are
    // each refused, the message naming what is wrong.
    const bad = [_][2][]const u8{
        .{ p2p_rule ++ "report path r1\nreport path r1\n", "report path r1 is already stated" },
        .{ p2p_rule ++ "report path r1 grid 1um\n", "unknown report path key `grid`" },
        .{ p2p_rule ++ "report path r1 heatmap 0um\n", "heatmap pitch must be positive" },
        .{ p2p_rule ++ "report paths r1\n", "unknown report `paths`" },
    };
    for (bad) |b| try oneError(b[0], b[1]);
    try malformed(p2p_rule ++ "report path r9\n", "report path r9: no rule of the deck has that id");
}
