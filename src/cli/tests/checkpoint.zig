//! `--checkpoint` and `--resume` end to end (report S10, catalog
//! FLOW-014): the built binary killed by a signal part way through a run,
//! then resumed in process; a damaged unit file; and the refusals by code.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const bin = @import("bin");
const main = @import("../../main.zig");
const runIn = main.runIn;

const io = testing.io;

/// A run with enough rules that a kill lands between two of them: every
/// asap7 DRC, ERC, LVS and PEX row over a standard cell, one worker.
const run_args = [_][]const u8{ "all", "tests/fixtures/asap7/AOI21x1_ASAP7_75t_R.gds", "--deck", "asap7", "--format", "json", "--threads", "1" };

// ---- private ----

/// `run_args` with `extra` after them.
fn argv(arena: Allocator, extra: []const []const u8) ![]const []const u8 {
    return std.mem.concat(arena, []const u8, &.{ &run_args, extra });
}

/// The `.unit` files directory `path` holds.
fn unitCount(path: []const u8) !u32 {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => return 0,
        else => return e,
    };
    defer dir.close(io);
    var n: u32 = 0;
    var it = dir.iterate();
    while (try it.next(io)) |entry| n += @intFromBool(std.mem.endsWith(u8, entry.name, ".unit"));
    return n;
}

/// Each `.unit` file of directory `path` and its inode, which a rewrite
/// (a new file renamed over it) changes.
fn inodes(arena: Allocator, path: []const u8) ![]const struct { []const u8, std.Io.File.INode } {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var out: std.ArrayList(struct { []const u8, std.Io.File.INode }) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".unit")) {
        try out.append(arena, .{ try arena.dupe(u8, entry.name), (try dir.statFile(io, entry.name, .{})).inode });
    };
    return out.items;
}

// ---- tests ----

test "a run killed by a signal part way and resumed prints the uninterrupted run's bytes" {
    // Oracle: the same command line run whole without a checkpoint, in
    // process: its exit code, stdout and stderr. The killed process is the
    // built binary, sent SIGTERM once it has written its first unit and
    // before it wrote its last (the directory's count says which); the
    // units it left keep their inodes through the resume, so the resume
    // read them and ran only the rest.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const whole_dir = try std.fmt.allocPrint(arena, "{s}/whole", .{base});
    const killed_dir = try std.fmt.allocPrint(arena, "{s}/killed", .{base});

    const reference = try runIn(arena, root, &run_args);
    const whole = try runIn(arena, root, try argv(arena, &.{ "--checkpoint", whole_dir }));
    try testing.expectEqual(reference[0], whole[0]);
    try testing.expectEqualStrings(reference[1], whole[1]);
    try testing.expectEqualStrings(reference[2], whole[2]);
    const units = try unitCount(whole_dir);
    try testing.expect(units >= 10);

    var child = try std.process.spawn(io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{bin.gpurify}, try argv(arena, &.{ "--checkpoint", killed_dir }) }),
        .cwd = .{ .path = paths.root },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    // One check a millisecond, for at most a minute.
    for (0..60_000) |_| {
        if (try unitCount(killed_dir) >= 1) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.NoUnitWritten;
    child.kill(io);
    const left = try unitCount(killed_dir);
    try testing.expect(left >= 1);
    // Fails, never skips, when the run finished before the signal.
    try testing.expect(left < units);

    const kept = try inodes(arena, killed_dir);

    const resumed = try runIn(arena, root, try argv(arena, &.{ "--resume", killed_dir }));
    try testing.expectEqual(reference[0], resumed[0]);
    try testing.expectEqualStrings(reference[1], resumed[1]);
    try testing.expectEqualStrings(reference[2], resumed[2]);
    try testing.expectEqual(units, try unitCount(killed_dir));
    // The resume read the killed run's units and wrote none of them again.
    var dir = try std.Io.Dir.cwd().openDir(io, killed_dir, .{});
    defer dir.close(io);
    for (kept) |k| try testing.expectEqual(k[1], (try dir.statFile(io, k[0], .{})).inode);
}

test "a damaged unit is named and run again; a directory from another run refuses by code" {
    // Oracle: the uninterrupted run's stdout (as above) for the damaged
    // case; the coded refusals the reference page lists (E4604 for an
    // option, E4606 for --checkpoint on a used directory), before any
    // byte of stdout.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(arena, "{s}/ck", .{try tmp.dir.realPathFileAlloc(io, ".", arena)});

    const reference = try runIn(arena, root, &run_args);
    _ = try runIn(arena, root, try argv(arena, &.{ "--checkpoint", dir }));
    // Flip one byte of the stage.erc unit's payload.
    const name = try std.fmt.allocPrint(arena, "{s}/stage.erc.unit", .{dir});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, name, arena, .unlimited);
    bytes[bytes.len / 2] ^= 0x40;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = name, .data = bytes });
    const resumed = try runIn(arena, root, try argv(arena, &.{ "--resume", dir }));
    try testing.expectEqual(reference[0], resumed[0]);
    try testing.expectEqualStrings(reference[1], resumed[1]);
    // The note, taken out, leaves the uninterrupted run's stderr.
    const note = "note: checkpoint: unit stage.erc (`erc`) was damaged (checksum); it runs again\n";
    const at = std.mem.indexOf(u8, resumed[2], note) orelse return error.NoNote;
    try testing.expectEqualStrings(reference[2], try std.mem.concat(arena, u8, &.{ resumed[2][0..at], resumed[2][at + note.len ..] }));

    const used = try runIn(arena, root, try argv(arena, &.{ "--checkpoint", dir }));
    try testing.expectEqual(1, used[0]);
    try testing.expectEqualStrings("", used[1]);
    try testing.expect(std.mem.startsWith(u8, used[2], "error: E4606: checkpoint "));

    const other = try runIn(arena, root, try argv(arena, &.{ "--resume", dir, "--skip-rule", "WELL.W.2" }));
    try testing.expectEqual(1, other[0]);
    try testing.expectEqualStrings("", other[1]);
    try testing.expect(std.mem.startsWith(u8, other[2], "error: E4604: checkpoint "));
}
