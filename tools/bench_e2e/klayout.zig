//! KLayout on the same file, as the benchmark's second checker and its
//! runtime reference. In: a directory holding `synth.gds` and `synth.drc`
//! (testgen/synth/scripts.zig), a mode (`flat`, `tiled`, `deep`) and a
//! thread count. Out: KLayout's wall time from spawn to exit (its own read
//! included), its peak resident memory, and its findings read back from
//! the report database. A missing `klayout` is an error with a message,
//! never a skipped row.
//!
//! Contents:
//! - `pub const Timed = struct`, `pub const Error`
//! - `pub fn run(found_arena: Allocator, io: Io, dir: Io.Dir, mode: []const u8, threads: u16) Error!Timed`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const synth = @import("testgen").synth;

/// One KLayout run: wall ms, peak resident bytes (null if not reported),
/// and its findings, in the caller's arena.
pub const Timed = struct { ms: f64, peak_rss: ?u64, found: synth.answer.Found };

/// `Missing`: no `klayout` on `PATH`; `Failed`: it ran and did not exit 0
/// (its streams are in `klayout.out` and `klayout.err`).
pub const Error = error{ Missing, Failed, BadLyrdb } || std.process.SpawnError || std.process.Child.WaitError ||
    Io.File.OpenError || Io.Dir.ReadFileAllocError || Allocator.Error;

/// Runs `klayout -b` on `dir`'s script and layout in `mode` (module doc).
pub fn run(found_arena: Allocator, io: Io, dir: Io.Dir, mode: []const u8, threads: u16) Error!Timed {
    assert(threads > 0);
    assert(std.mem.eql(u8, mode, "flat") or std.mem.eql(u8, mode, "tiled") or std.mem.eql(u8, mode, "deep"));
    var args: [4][64]u8 = undefined;
    const mode_arg = std.fmt.bufPrint(&args[0], "mode={s}", .{mode}) catch unreachable;
    const threads_arg = std.fmt.bufPrint(&args[1], "threads={d}", .{threads}) catch unreachable;
    const out = try dir.createFile(io, "klayout.out", .{});
    defer out.close(io);
    const err = try dir.createFile(io, "klayout.err", .{});
    defer err.close(io);
    const start = Io.Timestamp.now(io, .awake);
    var child = std.process.spawn(io, .{
        .argv = &.{ "klayout", "-b", "-r", "synth.drc", "-rd", "input=synth.gds", "-rd", "report=klayout.lyrdb", "-rd", mode_arg, "-rd", threads_arg },
        .cwd = .{ .dir = dir },
        .stdin = .ignore,
        .stdout = .{ .file = out },
        .stderr = .{ .file = err },
        .request_resource_usage_statistics = true,
    }) catch |e| switch (e) {
        error.FileNotFound => {
            std.debug.print("klayout is not on PATH: run under /home/user/bin/toolsenv or `nix develop .#comparison`\n", .{});
            return error.Missing;
        },
        else => |other| return other,
    };
    const term = try child.wait(io);
    const ns = start.durationTo(Io.Timestamp.now(io, .awake)).nanoseconds;
    if (!term.success()) {
        std.debug.print("klayout {s} failed ({f}); see klayout.out and klayout.err\n", .{ mode, term });
        return error.Failed;
    }
    const peak = child.resource_usage_statistics.getMaxRss();
    const report = try dir.readFileAlloc(io, "klayout.lyrdb", found_arena, .unlimited);
    return .{
        .ms = @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms,
        .peak_rss = if (peak) |p| @intCast(p) else null,
        .found = try synth.scripts.readLyrdb(found_arena, report),
    };
}
