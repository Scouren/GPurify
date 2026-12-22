//! The KLayout and Magic front ends on the public scripts and technology
//! files of `tests/xcheck/klayout_decks.tsv`: each translates, its text
//! reads back through GPurify's own deck parser and prints and parses to
//! the same tables, and the statements it refuses or notes are held to
//! the deck's golden `tests/xcheck/klayout_<deck>.notes.tsv` by name.
//! Runs under -Dcomparison-tests=true, the files read from the checkouts
//! under -Dfoundry-root.
const std = @import("std");
const testing = std.testing;
const record = @import("../../../foundry/record.zig");
const sources = @import("sources.zig");
const svrf = @import("../svrf.zig");
const Problems = @import("../../../foundry/ledger.zig").Problems;

// ---- private ----

/// Translates `d`, reads its text back and holds its notes to its golden.
fn cover(a: std.mem.Allocator, d: sources.Deck, problems: *Problems) !void {
    const t = try sources.translate(a, d);
    const notes = try a.alloc([]const u8, t.notes.len);
    for (t.notes, notes) |n, *line| {
        std.debug.assert(std.mem.indexOfAny(u8, n.what, "\t\n") == null);
        // The line number is padded so the golden's sorted order is the file's.
        // A statement of an included file names that file.
        const file = if (std.mem.eql(u8, n.file, d.path)) "" else try std.fmt.allocPrint(a, "{s}:", .{std.fs.path.basename(n.file)});
        line.* = try std.fmt.allocPrint(a, "{s}{d:0>5}\t{t}\t{s}", .{ file, n.line, n.code, n.what });
    }
    try record.heldInto(a, try std.fmt.allocPrint(a, "tests/xcheck/klayout_{s}.notes.tsv", .{d.name}), "note", notes, problems);
    const text = t.text orelse return problems.append(a, try std.fmt.allocPrint(a, "{s}: nothing translated", .{d.name}));
    const dbu = (t.precision orelse return error.TestNoPrecision).integer() orelse return error.TestFractionalPrecision;
    _ = svrf.roundTrip(a, text, @intCast(dbu)) catch |err| {
        try problems.append(a, try std.fmt.allocPrint(a, "{s}: the translation does not read back or print back ({t})", .{ d.name, err }));
    };
}

// ---- tests ----

test "every public KLayout script and Magic technology file refuses and notes exactly the statements its golden names" {
    // Oracle: golden with recorded provenance. Each golden line was read
    // against the script's own statement at that line when recorded (the
    // files are pinned by commit); the lists are compared by name, never
    // by count. A translation must also read back through GPurify's own
    // deck parser and print back to the same tables (round trip).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: Problems = .empty;
    for (try sources.decks(a)) |d| try cover(a, d, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(@as(usize, 0), problems.items.len);
}
