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
const paths = @import("paths");
const ingest = @import("ingest");
const geom = @import("geom");
const record = @import("../../foundry/record.zig");
const Problems = @import("../../foundry/ledger.zig").Problems;
const foreign = ingest.foreign;
const io = testing.io;

/// The most bytes one deck file may hold.
const max_file_bytes = 64 << 20;

/// One row of `tests/xcheck/svrf_decks.tsv`.
const Deck = struct {
    name: []const u8,
    source: []const u8,
    dir: []const u8,
    entry: []const u8,
    dialect: foreign.Dialect,
    precision: ?foreign.Dec,
};

// ---- private ----

/// The rows of `tests/xcheck/svrf_decks.tsv`.
fn decks(a: Allocator) ![]const Deck {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/tests/xcheck/svrf_decks.tsv", .{paths.root}), a, .unlimited);
    var out: std.ArrayList(Deck) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const name = f.next().?;
        const source = f.next() orelse return error.TestMalformedRow;
        const dir = f.next() orelse return error.TestMalformedRow;
        const entry = f.next() orelse return error.TestMalformedRow;
        const dialect = std.meta.stringToEnum(foreign.Dialect, f.next() orelse return error.TestMalformedRow) orelse return error.TestMalformedRow;
        const p = f.next() orelse return error.TestMalformedRow;
        if (f.next() != null) return error.TestMalformedRow;
        const precision: ?foreign.Dec = if (std.mem.eql(u8, p, "-")) null else .{ .m = try std.fmt.parseInt(u32, p, 10), .e = 0 };
        try out.append(a, .{ .name = name, .source = source, .dir = dir, .entry = entry, .dialect = dialect, .precision = precision });
    }
    assert(out.items.len != 0);
    return out.items;
}

/// The checkout of `tests/xcheck/svrf_sources.tsv`'s `name`:
/// `<foundry_root>/<name>-<commit>` at that commit, or an error naming the
/// path and the command that fetches it.
fn checkout(a: Allocator, name: []const u8) ![]const u8 {
    const pins = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/tests/xcheck/svrf_sources.tsv", .{paths.root}), a, .unlimited);
    var lines = std.mem.tokenizeScalar(u8, pins, '\n');
    var f = while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        if (std.mem.eql(u8, f.next().?, name)) break f;
    } else {
        std.debug.print("tests/xcheck/svrf_sources.tsv pins no {s}\n", .{name});
        return error.TestUnpinned;
    };
    _ = f.next().?;
    const commit = f.next().?;
    assert(commit.len == 40);
    const dir = try std.fmt.allocPrint(a, "{s}/{s}-{s}", .{ paths.foundry_root, name, commit });
    const head = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/.git/HEAD", .{dir}), a, .limited(256)) catch "";
    if (!std.mem.eql(u8, std.mem.trim(u8, head, " \n"), commit)) {
        std.debug.print("{s} is missing or not at {s}: fetch it with `tests/xcheck/svrf_fetch.sh {s} {s}`, or point -Dfoundry-root at a root holding it\n", .{ dir, commit, paths.foundry_root, name });
        return error.TestMissingCheckout;
    }
    return dir;
}

/// Translates `d` read from its checkout, answering each include request
/// with the file read relative to the deck's directory.
fn translate(a: Allocator, d: Deck) !foreign.Translation {
    const root = try std.fmt.allocPrint(a, "{s}/{s}", .{ try checkout(a, d.source), d.dir });
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{});
    defer dir.close(io);
    var files: std.ArrayList(foreign.File) = .empty;
    try files.append(a, .{ .name = d.entry, .text = try dir.readFileAlloc(io, d.entry, a, .limited(max_file_bytes)) });
    // Each answer names a file not yet read; the front end reads at most `max_files`.
    while (files.items.len <= foreign.max_files) {
        switch (try foreign.translate(a, testing.allocator, d.dialect, files.items, .{ .precision = d.precision })) {
            .done => |t| return t,
            .need => |path| try files.append(a, .{ .name = path, .text = dir.readFileAlloc(io, path, a, .limited(max_file_bytes)) catch null }),
        }
    }
    return error.TestTooManyFiles;
}

/// Translates `d`, reads its text back and holds its notes to its golden.
fn cover(a: Allocator, d: Deck, problems: *Problems) !void {
    const t = try translate(a, d);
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
    for (try decks(a)) |d| try cover(a, d, &problems);
    for (problems.items) |p| std.debug.print("{s}\n", .{p});
    try testing.expectEqual(@as(usize, 0), problems.items.len);
}
