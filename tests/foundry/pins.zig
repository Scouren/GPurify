//! The pinned checkouts the comparison suites read: a name of
//! `tests/foundry/pdks.tsv` → its sparse checkout under the build's
//! `-Dfoundry-root`, at the pinned commit, or an error naming the path and
//! the command that fetches it. Moved out of decks.zig when the PEX bench
//! (pex_bench.zig) became its second reader.
//!
//! Contents:
//! - `pub fn checkout(a: Allocator, name: []const u8) ![]const u8`: `<foundry_root>/<name>-<commit>`, checked.
//! - `pub fn need(a: Allocator, dir: []const u8, rel: []const u8) ![]const u8`: `<dir>/<rel>`, which must exist.
//! - `pub fn gdsUnder(a: Allocator, dir: []const u8) ![]const []const u8`: every `.gds` layout under `dir`, links followed.
//! - `pub fn filesUnder(a: Allocator, dir: []const u8, comptime ext: []const u8) ![]const []const u8`: the same of any extension.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const testing = std.testing;
const paths = @import("paths");
const io = testing.io;

/// The most directory entries `filesUnder` walks.
const max_entries = 1 << 20;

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

/// `filesUnder` for the layouts.
pub fn gdsUnder(a: Allocator, dir: []const u8) ![]const []const u8 {
    return filesUnder(a, dir, ".gds");
}

/// Every file under `dir` whose name ends in `ext`, `<dir>/<path>`, sorted.
/// A symbolic link is followed to the file it names; an `ext` link that
/// names no file, an `ext` entry of another kind but a directory, or no
/// such file at all is an error naming it (a skipped layout would be a
/// structure never compared).
pub fn filesUnder(a: Allocator, dir: []const u8, comptime ext: []const u8) ![]const []const u8 {
    assert(dir.len != 0 and ext[0] == '.');
    var root = try std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(a);
    defer walker.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    var walked: usize = 0;
    while (try walker.next(io)) |e| : (walked += 1) {
        assert(walked < max_entries);
        if (!std.mem.endsWith(u8, e.basename, ext)) continue;
        const kind = switch (e.kind) {
            .sym_link => if (root.statFile(io, e.path, .{})) |target| target.kind else |_| .unknown,
            else => e.kind,
        };
        if (kind == .directory) continue;
        if (kind != .file) {
            std.debug.print("{s}/{s} is a " ++ ext ++ " entry but no file (a {t}{s})\n", .{ dir, e.path, e.kind, if (e.kind == .sym_link) " naming no file" else "" });
            return error.TestNotALayout;
        }
        try out.append(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, e.path }));
    }
    std.mem.sort([]const u8, out.items, {}, lessText);
    if (out.items.len == 0) {
        std.debug.print("no " ++ ext ++ " file under {s}\n", .{dir});
        return error.TestNoLayouts;
    }
    assert(out.items.len <= walked);
    return out.items;
}

// ---- private ----

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

// ---- tests ----

test "every .gds under a directory is a layout, a link followed; a link to no file fails" {
    // Oracle: a tree built by hand: a.gds, sub/b.gds, c.gds linking to
    // a.gds, notes.txt: three layouts, the link one of them, sorted. Add
    // d.gds linking to a missing file and the listing fails.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.gds", .data = "a" });
    try tmp.dir.createDirPath(io, "sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/b.gds", .data = "b" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "n" });
    try tmp.dir.symLink(io, "a.gds", "c.gds", .{});
    const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const want = [_][]const u8{ "a.gds", "c.gds", "sub/b.gds" };
    const got = try gdsUnder(a, dir);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, w }), g);
    try tmp.dir.symLink(io, "missing.gds", "d.gds", .{});
    try testing.expectError(error.TestNotALayout, gdsUnder(a, dir));
}
