//! `--help`, `-h` and `--version` through the CLI, against reviewed goldens,
//! and the option table against the reference page (gap report F17).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const options = @import("../options.zig");
const main = @import("../../main.zig");
const runIn = main.runIn;

// ---- tests ----

/// The first line of every help golden: where its bytes come from.
const provenance = "# gpurify --help output, written from the option table (src/cli/options.zig) and reviewed against docs/src/reference/cli.md.\n";

/// Null when `got` is the golden's bytes after its provenance line; else
/// the failure, after writing the golden when it is missing or under
/// `-Dupdate-goldens`.
fn compareGolden(arena: Allocator, root: std.Io.Dir, golden: []const u8, got: []const u8) !?[]const u8 {
    const fresh = try std.fmt.allocPrint(arena, "{s}{s}", .{ provenance, got });
    const want = root.readFileAlloc(testing.io, golden, arena, .unlimited) catch |err| switch (err) {
        error.FileNotFound => {
            try root.writeFile(testing.io, .{ .sub_path = golden, .data = fresh });
            return try std.fmt.allocPrint(arena, "{s}: new golden written; review it and commit", .{golden});
        },
        else => return err,
    };
    if (std.mem.eql(u8, want, fresh)) return null;
    if (paths.update_goldens) {
        try root.writeFile(testing.io, .{ .sub_path = golden, .data = fresh });
        return try std.fmt.allocPrint(arena, "{s}: golden rewritten (-Dupdate-goldens); review the diff", .{golden});
    }
    return try std.fmt.allocPrint(arena, "{s}: differs from its golden at byte {d}", .{ golden, std.mem.indexOfDiff(u8, want, fresh).? });
}

/// Every option the page's `## Options` table names in its first column.
fn pageOptions(arena: Allocator, page: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const start = std.mem.indexOf(u8, page, "\n## Options\n").?;
    const end = start + 1 + std.mem.indexOf(u8, page[start + 1 ..], "\n#").?;
    var lines = std.mem.splitScalar(u8, page[start..end], '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "| `")) continue;
        const first = line[2 .. 2 + std.mem.indexOf(u8, line[2..], " |").?];
        var names = std.mem.tokenizeAny(u8, first, "`, ");
        while (names.next()) |name| try out.append(arena, name);
    }
    std.mem.sort([]const u8, out.items, {}, lessString);
    return out.items;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

test "help for gpurify and for each command is its reviewed golden, in every spelling" {
    // Oracle: golden (tests/golden/cli/help*.txt, each opening with its
    // provenance line), reviewed by hand against the reference page. `-h`
    // and `--help`, before or after the arguments, print the same bytes to
    // stdout and exit 0.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    var failures: std.ArrayList([]const u8) = .empty;
    const top = try runIn(arena, root, &.{"--help"});
    try testing.expectEqual(0, top[0]);
    try testing.expectEqualStrings("", top[2]);
    try testing.expectEqualStrings(top[1], (try runIn(arena, root, &.{"-h"}))[1]);
    if (try compareGolden(arena, root, "tests/golden/cli/help.txt", top[1])) |f| try failures.append(arena, f);
    for (std.enums.values(options.Command)) |c| {
        const name = @tagName(c);
        const asked = try runIn(arena, root, &.{ name, "--help" });
        try testing.expectEqual(0, asked[0]);
        try testing.expectEqualStrings("", asked[2]);
        try testing.expectEqualStrings(asked[1], (try runIn(arena, root, &.{ name, "t.gds", "--deck", "d", "-h" }))[1]);
        const golden = try std.fmt.allocPrint(arena, "tests/golden/cli/help-{s}.txt", .{name});
        if (try compareGolden(arena, root, golden, asked[1])) |f| try failures.append(arena, f);
    }
    for (failures.items) |f| std.debug.print("{s}\n", .{f});
    try testing.expectEqual(0, failures.items.len);
}

test "--version prints the version build.zig.zon states, the one the report headers carry" {
    // Oracle: the text of build.zig.zon, read here (its `.version = "..."`
    // field), and the header of Rust's golden bytes for one corpus case
    // (tests/golden/drc/DRC_VALID_ZERO.all): one number in all three places.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const zon = try root.readFileAlloc(testing.io, "build.zig.zon", arena, .unlimited);
    const field = "\n    .version = \"";
    const at = std.mem.indexOf(u8, zon, field).? + field.len;
    const stated = zon[at..][0..std.mem.indexOfScalar(u8, zon[at..], '"').?];
    const version = try runIn(arena, root, &.{"--version"});
    try testing.expectEqual(0, version[0]);
    try testing.expectEqualStrings("", version[2]);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "gpurify {s}\n", .{stated}), version[1]);
    const golden = try root.readFileAlloc(testing.io, "tests/golden/drc/DRC_VALID_ZERO.all", arena, .unlimited);
    try testing.expect(std.mem.indexOf(u8, golden, try std.fmt.allocPrint(arena, "{{\"header\":{{\"tool_version\":\"{s}\",", .{stated})) != null);
}

test "the reference page lists every option of the table, and no other" {
    // Oracle: docs/src/reference/cli.md, `## Options`: its option names,
    // compared with the table's spellings (and `-h`) as sorted name lists.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(testing.io, paths.root, .{});
    defer root.close(testing.io);
    const page = try root.readFileAlloc(testing.io, "docs/src/reference/cli.md", arena, .unlimited);
    var table: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(options.Flag)) |f| try table.append(arena, options.spelling(f));
    try table.append(arena, "-h");
    std.mem.sort([]const u8, table.items, {}, lessString);
    const listed = try pageOptions(arena, page);
    const same = listed.len == table.items.len and for (listed, table.items) |a, b| {
        if (!std.mem.eql(u8, a, b)) break false;
    } else true;
    if (!same) {
        for (listed) |n| std.debug.print("page: {s}\n", .{n});
        for (table.items) |n| std.debug.print("table: {s}\n", .{n});
        return error.TestPageDiffers;
    }
}
