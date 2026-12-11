//! The pinned checkouts the comparison suites read: a name of
//! `tests/foundry/pdks.tsv` → its sparse checkout under the build's
//! `-Dfoundry-root`, at the pinned commit, or an error naming the path and
//! the command that fetches it. Moved out of decks.zig when the PEX bench
//! (pex_bench.zig) became its second reader.
//!
//! Contents:
//! - `pub fn checkout(a: Allocator, name: []const u8) ![]const u8`: `<foundry_root>/<name>-<commit>`, checked.
//! - `pub fn need(a: Allocator, dir: []const u8, rel: []const u8) ![]const u8`: `<dir>/<rel>`, which must exist.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const io = testing.io;

/// The checkout of pinned repository `name`: `<foundry_root>/<name>-<commit>`
/// at that commit, or an error naming the path and the command to fetch it.
pub fn checkout(a: Allocator, name: []const u8) ![]const u8 {
    const pins = try std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/tests/foundry/pdks.tsv", .{paths.root}), a, .unlimited);
    var lines = std.mem.tokenizeScalar(u8, pins, '\n');
    const row = while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        if (std.mem.eql(u8, f.next().?, name)) break f;
    } else {
        std.debug.print("tests/foundry/pdks.tsv pins no {s}\n", .{name});
        return error.TestUnpinned;
    };
    var f = row;
    const url = f.next().?;
    const commit = f.next().?;
    assert(commit.len == 40);
    const dir = try std.fmt.allocPrint(a, "{s}/{s}-{s}", .{ paths.foundry_root, name, commit });
    const head = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/.git/HEAD", .{dir}), a, .limited(256)) catch "";
    if (!std.mem.eql(u8, std.mem.trim(u8, head, " \n"), commit)) {
        std.debug.print("{s} is missing or not at {s}: fetch it with `tests/foundry/fetch.sh {s} {s}` (a sparse clone of {s}), or point -Dfoundry-root at a root holding it\n", .{ dir, commit, paths.foundry_root, name, url });
        return error.TestMissingCheckout;
    }
    return dir;
}

/// `<dir>/<rel>`, which must exist.
pub fn need(a: Allocator, dir: []const u8, rel: []const u8) ![]const u8 {
    assert(dir.len != 0 and rel.len != 0);
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, rel });
    std.Io.Dir.cwd().access(io, path, .{}) catch {
        std.debug.print("the foundry checkout lacks {s}\n", .{path});
        return error.TestMissingFile;
    };
    return path;
}
