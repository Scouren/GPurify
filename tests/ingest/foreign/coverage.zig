//! The SVRF, PVL and PXL front end on the public decks of
//! `tests/xcheck/svrf_decks.tsv`: each translates, its text reads back
//! through GPurify's own deck parser, and the statements it refuses or
//! notes are held to the deck's golden `tests/xcheck/svrf_<deck>.notes.tsv`
//! by name. Runs under -Dcomparison-tests=true, the decks read from the
//! checkouts `tests/xcheck/svrf_fetch.sh` makes under -Dfoundry-root.
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const ingest = @import("ingest");
const geom = @import("geom");
const record = @import("../../foundry/record.zig");
const sources = @import("sources.zig");
const Problems = @import("../../foundry/ledger.zig").Problems;

// ---- private ----

/// Translates `d`, reads its text back and holds its notes to its golden.
fn cover(a: Allocator, d: sources.Deck, problems: *Problems) !void {
    const t = try sources.translate(a, d);
    const notes = try a.alloc([]const u8, t.notes.len);
    for (t.notes, notes) |n, *line| {
        assert(std.mem.indexOfAny(u8, n.what, "\t\n") == null);
        // The line number is padded so the golden's sorted order is the deck's.
        line.* = try std.fmt.allocPrint(a, "{s}\t{d:0>5}\t{t}\t{s}", .{ n.file, n.line, n.code, n.what });
    }
    try record.heldInto(a, try std.fmt.allocPrint(a, "tests/xcheck/svrf_{s}.notes.tsv", .{d.name}), "note", notes, problems);
    const text = t.text orelse return problems.append(a, try std.fmt.allocPrint(a, "{s}: nothing translated", .{d.name}));
    const dbu = (t.precision orelse return error.TestNoPrecision).integer() orelse return error.TestFractionalPrecision;
    var diag: ingest.deck.Diag = .{};
    _ = ingest.deck.parseSource(a, testing.allocator, text, try geom.Grid.init(@intCast(dbu)), &diag) catch |err| {
        for (diag.diagnostics) |e| std.debug.print("{s}: line {d}: {s}\n", .{ d.name, e.line, e.message });
        try problems.append(a, try std.fmt.allocPrint(a, "{s}: the translation does not read back ({t})", .{ d.name, err }));
    };
}

// ---- tests ----

test "every public SVRF, PVL and PXL deck refuses and notes exactly the statements its golden names" {
    // Oracle: golden with recorded provenance. Each golden line was read
    // against the deck's own statement at that line when recorded (the
    // decks are pinned by commit in tests/xcheck/svrf_sources.tsv); the
    // lists are compared by name, never by count. A translation must also
    // read back through GPurify's own deck parser, an independent reader.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var problems: Problems = .empty;
    for (try sources.decks(a)) |d| try cover(a, d, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(@as(usize, 0), problems.items.len);
}
