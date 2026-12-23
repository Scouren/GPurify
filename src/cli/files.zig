//! The files a run writes at the user's paths. Each is whole or not there:
//! the bytes go to a temporary name in the same directory, renamed onto the
//! path at the end, so a run out of memory or disk, or stopped midway,
//! leaves the earlier file or none, never a part that reads as a result.
//!
//! Contents:
//! - `pub fn replace(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8) !void`

const std = @import("std");
const assert = std.debug.assert;

/// Puts `data` at `path` in `dir`, over any file there.
pub fn replace(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    assert(path.len > 0);
    var file = try dir.createFileAtomic(io, path, .{ .replace = true });
    defer file.deinit(io);
    try file.file.writePositionalAll(io, data, 0);
    try file.replace(io);
}
