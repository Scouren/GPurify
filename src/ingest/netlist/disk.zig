//! A netlist's path on disk → the table of files `read.readFiles` reads:
//! the netlist, then each file its includes name, read in rounds until
//! `source.expand` asks for none. Only files an expansion reaches are
//! read, so a `.lib` section nobody selects names no file that must exist.
//!
//! Contents:
//! - `pub fn gather(arena: Allocator, scratch: Allocator, io: std.Io, dir: std.Io.Dir, first: File, dialect: Dialect, diag: *Diagnostic) Error![]const File`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const netlist = @import("root.zig");
const Error = netlist.Error;
const Diagnostic = netlist.Diagnostic;
const Dialect = @import("lex.zig").Dialect;
const source = @import("source.zig");
const File = source.File;

/// `first`, a netlist already read (its path under `dir`), then every file
/// its expansion includes read from `dir`. Only the file table, its paths
/// and texts go into `arena`; each round's expansion lives in an arena on
/// `scratch` freed before the next round, so the peak is the files plus
/// one expansion (at most `source.max_expanded_tokens` lexed, 48 B a
/// token). A file that cannot be read is `MissingInclude`, the diagnostic
/// naming it.
pub fn gather(arena: Allocator, scratch: Allocator, io: std.Io, dir: std.Io.Dir, first: File, dialect: Dialect, diag: *Diagnostic) Error![]const File {
    var files: std.ArrayList(File) = .empty;
    try files.append(arena, first);
    // Each round reads the files one level deeper, so the depth cap bounds them.
    for (0..source.max_include_depth + 1) |_| {
        var round: std.heap.ArenaAllocator = .init(scratch);
        defer round.deinit();
        var missing: std.ArrayList([]const u8) = .empty;
        _ = try source.expand(round.allocator(), files.items, dialect, source.max_expanded_tokens, &missing, diag);
        if (missing.items.len == 0) return files.items;
        try files.ensureUnusedCapacity(arena, missing.items.len);
        for (missing.items) |p| {
            const path = try arena.dupe(u8, p);
            files.appendAssumeCapacity(.{ .path = path, .text = try readText(arena, io, dir, path, diag) });
        }
    }
    diag.set(0, "{s}", .{first.path});
    return error.TooDeep;
}

// ---- private ----

fn readText(arena: Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, diag: *Diagnostic) Error![]const u8 {
    assert(path.len > 0);
    return dir.readFileAlloc(io, path, arena, .unlimited) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        diag.set(0, "{s}", .{path});
        return error.MissingInclude;
    };
}
