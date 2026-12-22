//! The public decks the foreign-deck tests read: a row of
//! `tests/xcheck/svrf_decks.tsv` → its pinned checkout under the build's
//! -Dfoundry-root (`tests/xcheck/svrf_sources.tsv`) → its translation,
//! each include read from the deck's directory. Shared by the coverage
//! goldens (coverage.zig) and the FreePDK45 ledger
//! (tests/gpurify/svrf_ledger.zig).
//!
//! Contents:
//! - `pub const Deck = struct`: one row of `tests/xcheck/svrf_decks.tsv`.
//! - `pub fn decks(a: Allocator) ![]const Deck`: every row.
//! - `pub fn named(a: Allocator, name: []const u8) !Deck`: the row of that name.
//! - `pub fn checkout(a: Allocator, name: []const u8) ![]const u8`: `<foundry_root>/<name>-<commit>`, checked.
//! - `pub fn translate(a: Allocator, d: Deck) !foreign.Translation`: the deck read from its checkout, translated.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const foreign = @import("ingest").foreign;
const io = testing.io;

/// One row of `tests/xcheck/svrf_decks.tsv`.
pub const Deck = struct {
    name: []const u8,
    source: []const u8,
    dir: []const u8,
    entry: []const u8,
    dialect: foreign.Dialect,
    precision: ?foreign.Dec,
};

/// The most bytes one deck file may hold.
const max_file_bytes = 64 << 20;

/// The rows of `tests/xcheck/svrf_decks.tsv`.
pub fn decks(a: Allocator) ![]const Deck {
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

/// The row of `tests/xcheck/svrf_decks.tsv` named `name`.
pub fn named(a: Allocator, name: []const u8) !Deck {
    assert(name.len != 0);
    const all = try decks(a);
    for (all) |d| if (std.mem.eql(u8, d.name, name)) return d;
    std.debug.print("tests/xcheck/svrf_decks.tsv has no deck {s}\n", .{name});
    return error.TestUnknownDeck;
}

/// The checkout of `tests/xcheck/svrf_sources.tsv`'s `name`:
/// `<foundry_root>/<name>-<commit>` at that commit, or an error naming the
/// path and the command that fetches it.
pub fn checkout(a: Allocator, name: []const u8) ![]const u8 {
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
/// with the file read relative to the deck's directory. FreePDK3 includes
/// IC Validator's own headers, which are not public: they are assumed to
/// set nothing, so the goldens hold what the reader makes of the rest.
pub fn translate(a: Allocator, d: Deck) !foreign.Translation {
    const root = try std.fmt.allocPrint(a, "{s}/{s}", .{ try checkout(a, d.source), d.dir });
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{});
    defer dir.close(io);
    var files: std.ArrayList(foreign.File) = .empty;
    try files.append(a, .{ .name = d.entry, .text = try dir.readFileAlloc(io, d.entry, a, .limited(max_file_bytes)) });
    // Each answer names a file not yet read; the front end reads at most `max_files`.
    while (files.items.len <= foreign.max_files) {
        switch (try foreign.translate(a, testing.allocator, d.dialect, files.items, .{ .precision = d.precision, .assume_unread_unrelated = true })) {
            .done => |t| return t,
            .need => |path| try files.append(a, .{ .name = path, .text = dir.readFileAlloc(io, path, a, .limited(max_file_bytes)) catch null }),
        }
    }
    return error.TestTooManyFiles;
}
