//! The public KLayout scripts and Magic technology files the KLayout and
//! Magic front-end tests read: a row of `tests/xcheck/klayout_decks.tsv`
//! → the file in its pinned checkout under the build's -Dfoundry-root
//! (tests/foundry/pdks.tsv, tests/xcheck/svrf_sources.tsv) or in this
//! repository → its translation. Shared by the coverage goldens
//! (klayout_coverage.zig) and the rule-by-rule ledger
//! (tests/gpurify/klayout_ledger.zig).
//!
//! Contents:
//! - `pub const Deck = struct`: one row of `tests/xcheck/klayout_decks.tsv`.
//! - `pub fn decks(a: Allocator) ![]const Deck`: every row.
//! - `pub fn named(a: Allocator, name: []const u8) !Deck`: the row of that name.
//! - `pub fn checkout(a: Allocator, name: []const u8) ![]const u8`: `<foundry_root>/<name>-<commit>`, checked.
//! - `pub fn path(a: Allocator, d: Deck) ![]const u8`: the file's absolute path.
//! - `pub fn translate(a: Allocator, d: Deck) !foreign.Translation`: the file and its includes read and translated.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const foreign = @import("ingest").foreign;
const io = testing.io;

/// One row of `tests/xcheck/klayout_decks.tsv`.
pub const Deck = struct {
    name: []const u8,
    /// A checkout's name, or null for a file of this repository.
    source: ?[]const u8,
    path: []const u8,
    dialect: foreign.Dialect,
    precision: ?foreign.Dec,
    /// `name=value` each.
    defines: []const []const u8,
};

/// The most bytes one script may hold.
const max_file_bytes = 64 << 20;

/// The tables that pin checkouts, name first and commit third.
const pin_tables = [_][]const u8{ "tests/foundry/pdks.tsv", "tests/xcheck/svrf_sources.tsv" };

/// The rows of `tests/xcheck/klayout_decks.tsv`.
pub fn decks(a: Allocator) ![]const Deck {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/tests/xcheck/klayout_decks.tsv", .{paths.root}), a, .unlimited);
    var out: std.ArrayList(Deck) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        var col: [6][]const u8 = undefined;
        for (&col) |*c| c.* = f.next() orelse return error.TestMalformedRow;
        if (f.next() != null) return error.TestMalformedRow;
        const dialect = std.meta.stringToEnum(foreign.Dialect, col[3]) orelse return error.TestMalformedRow;
        const precision: ?foreign.Dec = if (std.mem.eql(u8, col[4], "-")) null else .{ .m = try std.fmt.parseInt(u32, col[4], 10), .e = 0 };
        var defines: std.ArrayList([]const u8) = .empty;
        if (!std.mem.eql(u8, col[5], "-")) {
            var d = std.mem.splitScalar(u8, col[5], ',');
            while (d.next()) |one| try defines.append(a, one);
        }
        const source: ?[]const u8 = if (std.mem.eql(u8, col[1], "-")) null else col[1];
        try out.append(a, .{ .name = col[0], .source = source, .path = col[2], .dialect = dialect, .precision = precision, .defines = defines.items });
    }
    assert(out.items.len != 0);
    return out.items;
}

/// The row of `tests/xcheck/klayout_decks.tsv` named `name`.
pub fn named(a: Allocator, name: []const u8) !Deck {
    for (try decks(a)) |d| if (std.mem.eql(u8, d.name, name)) return d;
    std.debug.print("tests/xcheck/klayout_decks.tsv has no deck {s}\n", .{name});
    return error.TestUnknownDeck;
}

/// `<foundry_root>/<name>-<commit>` as a pin table names it, checked to be
/// at that commit, or an error naming the path.
pub fn checkout(a: Allocator, name: []const u8) ![]const u8 {
    for (pin_tables) |table| {
        const pins = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/{s}", .{ paths.root, table }), a, .unlimited);
        var lines = std.mem.tokenizeScalar(u8, pins, '\n');
        while (lines.next()) |line| {
            if (line[0] == '#') continue;
            var f = std.mem.splitScalar(u8, line, '\t');
            if (!std.mem.eql(u8, f.next().?, name)) continue;
            _ = f.next() orelse return error.TestMalformedRow;
            const commit = f.next() orelse return error.TestMalformedRow;
            assert(commit.len == 40);
            const dir = try std.fmt.allocPrint(a, "{s}/{s}-{s}", .{ paths.foundry_root, name, commit });
            const head = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/.git/HEAD", .{dir}), a, .limited(256)) catch "";
            if (!std.mem.eql(u8, std.mem.trim(u8, head, " \n"), commit)) {
                std.debug.print("{s} is missing or not at {s}: point -Dfoundry-root at a root holding it\n", .{ dir, commit });
                return error.TestMissingCheckout;
            }
            return dir;
        }
    }
    std.debug.print("no pin table names {s}\n", .{name});
    return error.TestUnpinned;
}

/// The absolute path of `d`'s file.
pub fn path(a: Allocator, d: Deck) ![]const u8 {
    const root = if (d.source) |s| try checkout(a, s) else paths.root;
    return std.fmt.allocPrint(a, "{s}/{s}", .{ root, d.path });
}

/// `d` read and translated, its notes naming the file by its table path.
pub fn translate(a: Allocator, d: Deck) !foreign.Translation {
    const full = try path(a, d);
    const root = full[0 .. full.len - d.path.len];
    var files: std.ArrayList(foreign.File) = .empty;
    try files.append(a, .{ .name = d.path, .text = try std.Io.Dir.cwd().readFileAlloc(io, full, a, .limited(max_file_bytes)) });
    while (files.items.len <= foreign.max_files) switch (try foreign.translate(a, testing.allocator, d.dialect, files.items, .{ .precision = d.precision, .defines = d.defines })) {
        .done => |t| return t,
        // An include, by its path within the checkout.
        .need => |name| try files.append(a, .{ .name = name, .text = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}{s}", .{ root, name }), a, .limited(max_file_bytes)) }),
    };
    return error.TestTooManyFiles;
}
