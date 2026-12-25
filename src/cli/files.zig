//! The files a run writes at the user's paths. Each is whole or not there:
//! the bytes go to a temporary name in the same directory, renamed onto the
//! path at the end, so a run out of memory or disk, or stopped midway,
//! leaves the earlier file or none, never a part that reads as a result.
//! What stands at the path and is no regular file (a device, a FIFO, a
//! symlink) keeps its place, and the bytes are written through it.
//!
//! Contents:
//! - `pub const Replacement = struct`, `open`, `commit`, `close`
//! - `pub fn replace(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8) !void`

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;

/// A file on its way to a path: `open`, write to `writer.interface`, then
/// `commit`; `close` always, and without a `commit` it takes the bytes away
/// again (those written through a path that is no regular file are out).
pub const Replacement = struct {
    io: std.Io,
    /// The temporary name; null when the bytes go through the path.
    temporary: ?std.Io.File.Atomic,
    file: std.Io.File,
    /// The permissions of the file replaced; null: none was there.
    permissions: ?std.Io.File.Permissions,
    /// `writer.err` says why a write failed.
    writer: std.Io.File.Writer,

    /// Opens a new file for `path` in `dir`, to take the place of any file
    /// there and keep its permissions; one this process may not write is an
    /// error, as writing it would be. A symlink is written through as well:
    /// its target may be a stream this process already holds
    /// (`/dev/stdout`), which a rename would cut off. `path` and `buffer`
    /// live until `close`, and `r` stays where it is.
    pub fn open(r: *Replacement, io: std.Io, dir: std.Io.Dir, path: []const u8, buffer: []u8) !void {
        assert(path.len > 0);
        const there: ?std.Io.File.Stat = dir.statFile(io, path, .{ .follow_symlinks = false }) catch |e| switch (e) {
            error.FileNotFound => null,
            else => return e,
        };
        r.io = io;
        r.permissions = if (there) |stat| stat.permissions else null;
        r.temporary = null;
        if (there) |stat| if (stat.kind != .file) {
            r.file = try dir.createFile(io, path, .{});
            r.writer = r.file.writerStreaming(io, buffer);
            return;
        };
        // A rename asks the directory alone, not the file it takes away.
        if (there != null) (try dir.openFile(io, path, .{ .mode = .write_only })).close(io);
        r.temporary = try dir.createFileAtomic(io, path, .{ .replace = true });
        r.file = r.temporary.?.file;
        r.writer = r.file.writer(io, buffer);
    }

    /// Puts the bytes written so far at the path.
    pub fn commit(r: *Replacement) !void {
        r.writer.interface.flush() catch return r.writer.err.?;
        const temporary = if (r.temporary) |*t| t else return;
        if (r.permissions) |kept| try r.file.setPermissions(r.io, kept);
        try temporary.replace(r.io);
    }

    pub fn close(r: *Replacement) void {
        if (r.temporary) |*t| t.deinit(r.io) else r.file.close(r.io);
        r.* = undefined;
    }
};

/// Puts `data` at `path` in `dir`, as `Replacement` does.
pub fn replace(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    var file: Replacement = undefined;
    try file.open(io, dir, path, &.{});
    defer file.close();
    file.writer.interface.writeAll(data) catch return file.writer.err.?;
    try file.commit();
}

// ---- tests ----

test "a FIFO stays a FIFO and its reader gets the bytes" {
    // Oracle: the kernel: the kind it gives for the path before and after,
    // and what the end held open for reading receives.
    const linux = std.os.linux;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expectEqual(.SUCCESS, linux.errno(linux.mknodat(tmp.dir.handle, "pipe", linux.S.IFIFO | 0o600, 0)));
    const opened = linux.openat(tmp.dir.handle, "pipe", .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0); // both ends, so no open waits
    try testing.expectEqual(.SUCCESS, linux.errno(opened));
    const end: linux.fd_t = @intCast(opened);
    defer _ = linux.close(end);
    try replace(io, tmp.dir, "pipe", "report\n");
    try testing.expectEqual(.named_pipe, (try tmp.dir.statFile(io, "pipe", .{ .follow_symlinks = false })).kind);
    var got: [16]u8 = undefined;
    const n = linux.read(end, &got, got.len);
    try testing.expectEqual(.SUCCESS, linux.errno(n));
    try testing.expectEqualStrings("report\n", got[0..n]);
}

test "a symlink stays one and its target gets the bytes, there before or not" {
    // Oracle: the kernel's kind for the link, and the target read back by
    // its own name. The first target was longer, so a tail left would show.
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "old", .data = "a longer report than the next\n" });
    var buffer: [64]u8 = undefined;
    for ([_][2][]const u8{ .{ "old", "link" }, .{ "new", "dangling" } }) |pair| {
        try tmp.dir.symLink(io, pair[0], pair[1], .{});
        try replace(io, tmp.dir, pair[1], "report\n");
        try testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, pair[1], .{ .follow_symlinks = false })).kind);
        try testing.expectEqualStrings("report\n", try tmp.dir.readFile(io, pair[0], &buffer));
    }
}

test "a file written over keeps its permission bits" {
    // Oracle: the kernel's mode for the path, 0o640 as set before: neither
    // a new file's 0o666 under any usual umask nor all of it.
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "f", .data = "before\n" });
    try tmp.dir.setFilePermissions(io, "f", .fromMode(0o640), .{});
    try replace(io, tmp.dir, "f", "report\n");
    const stat = try tmp.dir.statFile(io, "f", .{});
    try testing.expectEqual(0o640, stat.permissions.toMode() & 0o777);
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("report\n", try tmp.dir.readFile(io, "f", &buffer));
}

test "a file its owner write-protected is refused and keeps its bytes" {
    // Oracle: the kernel's own answer to opening the file for writing. The
    // folder is open to all, so a rename would go through. Root may write
    // any file; this thread asks as nobody, which root alone can become and
    // which leaves any other user as he is.
    const linux = std.os.linux;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.setFilePermissions(io, ".", .fromMode(0o777), .{});
    try tmp.dir.writeFile(io, .{ .sub_path = "f", .data = "before\n" });
    try tmp.dir.setFilePermissions(io, "f", .fromMode(0o444), .{});
    {
        const before = linux.syscall1(.setfsuid, 65534);
        defer _ = linux.syscall1(.setfsuid, before);
        try testing.expectEqual(.ACCES, linux.errno(linux.openat(tmp.dir.handle, "f", .{ .ACCMODE = .WRONLY }, 0)));
        try testing.expectError(error.AccessDenied, replace(io, tmp.dir, "f", "report\n"));
    }
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("before\n", try tmp.dir.readFile(io, "f", &buffer));
}
