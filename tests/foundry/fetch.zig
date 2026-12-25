//! `fetch.sh` writes into the folder it is given and into nothing a symbolic
//! link there points at: a link to another's checkouts is for reading.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const io = testing.io;

/// Two of the repositories the script's own list names, each a checkout of
/// one commit in `shared/`, with a file and the sparse paths it was given.
const setup =
    \\set -eu
    \\cp "$1/tests/foundry/fetch.sh" .
    \\mkdir shared own
    \\: > pdks.tsv
    \\for name in a b; do
    \\  git init -q shared/new
    \\  echo one > shared/new/one
    \\  echo two > shared/new/two
    \\  git -C shared/new add .
    \\  git -C shared/new -c user.name=t -c user.email=t -c commit.gpgsign=false commit -qm t
    \\  commit=$(git -C shared/new rev-parse HEAD)
    \\  mv shared/new "shared/$name-$commit"
    \\  git -C "shared/$name-$commit" sparse-checkout set --no-cone /one
    \\  printf '%s\t%s\t%s\t%s\n' "$name" "none" "$commit" "/one /two" >> pdks.tsv
    \\done
    \\cp -a shared/a-* own/
    \\ln -s "$PWD"/shared/b-* own/
    \\ln -s shared all
;

/// Everything under `shared/`, names and contents.
const state = "cd shared && find . -type f | sort | xargs sha256sum && find . | sort";

// ---- private ----

/// The exit code and standard error of `bash -c script` in `dir`.
fn bash(a: Allocator, dir: std.Io.Dir, script: []const u8, out: *[]const u8) !struct { code: u8, err: []const u8 } {
    const ran = try std.process.run(a, io, .{ .argv = &.{ "bash", "-c", script, "bash", paths.root }, .cwd = .{ .dir = dir } });
    out.* = ran.stdout;
    return switch (ran.term) {
        .exited => |code| .{ .code = code, .err = ran.stderr },
        else => error.Stopped,
    };
}

// ---- tests ----

test "fetch.sh refuses a link before it writes, and names it" {
    // Oracle: the files the link points at, each hashed before and after, and
    // git's own record of the paths checked out; a real copy still follows
    // its new paths.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var out: []const u8 = "";
    const made = try bash(a, tmp.dir, setup, &out);
    if (made.code != 0) std.debug.print("{s}\n", .{made.err});
    try testing.expectEqual(0, made.code);
    _ = try bash(a, tmp.dir, state, &out);
    const before = out;
    try testing.expect(before.len > 0);
    // The link beside the real copy, alone and among all; the root itself,
    // with and without the slash that hides a link from a test.
    for ([_][]const u8{ "bash fetch.sh own b", "bash fetch.sh own", "bash fetch.sh all", "bash fetch.sh all/" }) |run| {
        const refused = try bash(a, tmp.dir, run, &out);
        errdefer std.debug.print("{s}: {s}\n", .{ run, refused.err });
        try testing.expect(refused.code != 0);
        try testing.expect(std.mem.indexOf(u8, refused.err, "is a symbolic link to") != null);
        try testing.expect(std.mem.indexOf(u8, refused.err, "shared") != null);
        _ = try bash(a, tmp.dir, state, &out);
        try testing.expectEqualStrings(before, out);
        // The real copy, listed first, was not fetched either.
        try testing.expectEqual(1, (try bash(a, tmp.dir, "test -e own/a-*/two", &out)).code);
    }
    const kept = try bash(a, tmp.dir, "bash fetch.sh own a && test -e own/a-*/two", &out);
    try testing.expectEqual(0, kept.code);
}
