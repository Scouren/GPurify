//! `--incremental <dir>` (catalog FLOW-008): the state a check leaves in
//! `<dir>/state` for the next run of the same deck, read before the load
//! and written after the checks, before the report's first byte. In: the
//! parsed command line and the files it names. Out: a session for
//! `RunOptions.incremental`, then the state file; on stderr, why a state
//! was refused or set aside, and what the recheck reused.
//!
//! The state is keyed on contents (gpurify/incremental/keys.zig): the
//! deck's text and every file it includes, the option text (`optionsText`)
//! and the layout's bytes with its LEF files. A state written for another
//! deck, or with other options, is refused by name before anything runs:
//! running over it would be a wrong answer's recipe, and keeping it would
//! hide the mistake. A state that is truncated, corrupt or from another
//! version is set aside with a note, and the run is whole. No state yet is
//! a first run. A deck or layout that cannot be read is left to the load,
//! which says so as it would without `--incremental`.
//!
//! The options a state depends on are the ones that change what a cached
//! region holds: whether findings carry markers (`--rdb`, `--area`). Every
//! other option leaves a cached region's findings as they are: the cache
//! holds them per rule name and per row's contents, so a selection, a
//! recipe, another top cell or a hierarchy mode (the cache runs only on
//! the flat route) at most leaves some regions unused.
//!
//! The file is written whole beside the old one and renamed over it, so a
//! run stopped midway leaves the last whole state.
//!
//! Contents:
//! - `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub const Opened = struct { session, keys, dir }`
//! - `pub fn open(arena: Allocator, io: std.Io, dir: std.Io.Dir, cli: *const args.Cli, tool_version: []const u8, err: *Writer) Error!?Opened`
//! - `pub fn save(arena: Allocator, io: std.Io, dir: std.Io.Dir, opened: *const Opened, tool_version: []const u8, err: *Writer) Error!void`
//! - `pub fn optionsText(options: *const gpurify.RunOptions) []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const incremental = gpurify.incremental;
const keys = incremental.keys;
const state = incremental.state;
const args = @import("args.zig");

/// `Reported`: the error is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// An open state directory: the session the run fills, the keys of this
/// run's inputs, and the directory.
pub const Opened = struct { session: *incremental.Session, keys: state.Keys, dir: []const u8 };

/// Reads `<cli.incremental>/state` (module doc). Null when the deck or
/// layout cannot be read: the load reports it. `Reported` when the state
/// is another deck's or another option set's, or cannot be read.
pub fn open(arena: Allocator, io: std.Io, dir: std.Io.Dir, cli: *const args.Cli, tool_version: []const u8, err: *Writer) Error!?Opened {
    const state_dir = cli.incremental.?;
    assert(cli.inputs.layout.len > 0);
    // The keys of this run's inputs.
    var builtin: [gpurify.pdks.all.len + 1]keys.NamedText = undefined;
    for (builtin[0..gpurify.pdks.all.len], gpurify.pdks.all) |*b, d| b.* = .{ .name = d.name, .text = d.text };
    builtin[gpurify.pdks.all.len] = .{ .name = "generic_finfet", .text = gpurify.pdks.asap7 };
    const run_keys: state.Keys = .{
        .deck = keys.deck(arena, io, dir, cli.inputs.deck, &builtin) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return null;
        },
        .options = keys.ofBytes(optionsText(&cli.options)),
        .layout = keys.layout(io, dir, cli.inputs.layout, cli.inputs.lef) catch return null,
    };
    const path = try std.fs.path.join(arena, &.{ state_dir, "state" });
    const previous: ?*const state.State = blk: {
        const bytes = dir.readFileAlloc(io, path, arena, .unlimited) catch |e| switch (e) {
            error.FileNotFound => {
                try err.print("note: incremental: no state in {s} yet; this run checks everything and writes one\n", .{state_dir});
                break :blk null;
            },
            error.OutOfMemory => return error.OutOfMemory,
            else => return refuse(err, "--incremental {s}: the state cannot be read: {t}", .{ state_dir, e }),
        };
        switch (try state.decode(arena, bytes, tool_version)) {
            .ok => |s| {
                if (!std.mem.eql(u8, &s.keys.deck, &run_keys.deck)) return refuse(err, "--incremental {s}: the state there was written for another deck (or other files it includes); give another directory, or remove {s}", .{ state_dir, path });
                if (!std.mem.eql(u8, &s.keys.options, &run_keys.options)) return refuse(err, "--incremental {s}: the state there was written with other options ({s}; this run is {s}); give another directory, or remove {s}", .{ state_dir, otherMarkers(cli.options.markers), optionsText(&cli.options), path });
                const held = try arena.create(state.State);
                held.* = s;
                break :blk held;
            },
            .truncated => try err.print("note: incremental: the state in {s} is truncated; this run checks everything and replaces it\n", .{state_dir}),
            .corrupt => |why| try err.print("note: incremental: the state in {s} is corrupt ({s}); this run checks everything and replaces it\n", .{ state_dir, why }),
            .stale => |why| try err.print("note: incremental: the state in {s} cannot be used ({s}); this run checks everything and replaces it\n", .{ state_dir, why }),
        }
        break :blk null;
    };
    const session = try arena.create(incremental.Session);
    session.* = .init(arena, previous, .{});
    return .{ .session = session, .keys = run_keys, .dir = state_dir };
}

/// Writes the session's state to `<opened.dir>/state` through a temporary
/// file renamed over it, the directory made if missing, and says on stderr
/// what the run reused. `Reported` when it cannot be written.
pub fn save(arena: Allocator, io: std.Io, dir: std.Io.Dir, opened: *const Opened, tool_version: []const u8, err: *Writer) Error!void {
    const session = opened.session;
    session.next.keys = opened.keys;
    const bytes = try state.encode(arena, &session.next, tool_version);
    const path = try std.fs.path.join(arena, &.{ opened.dir, "state" });
    const temporary = try std.fs.path.join(arena, &.{ opened.dir, "state.new" });
    dir.createDirPath(io, opened.dir) catch |e| return refuse(err, "--incremental {s}: the directory cannot be made: {t}", .{ opened.dir, e });
    dir.writeFile(io, .{ .sub_path = temporary, .data = bytes }) catch |e| return refuse(err, "--incremental {s}: the state cannot be written: {t}", .{ opened.dir, e });
    std.Io.Dir.rename(dir, temporary, dir, path, io) catch |e| return refuse(err, "--incremental {s}: the state cannot be written: {t}", .{ opened.dir, e });
    // What the recheck did, rule by rule summed.
    var by_region: u32 = 0;
    var kept: u64 = 0;
    var ran: u64 = 0;
    var rows: u64 = 0;
    for (session.trace.items) |t| if (t.whole == null) {
        by_region += 1;
        kept += t.kept;
        ran += t.ran;
        rows += t.rows_ran;
    };
    try err.print("note: incremental: {d} of {d} DRC rules by region, {d} regions reused, {d} checked again over {d} shapes\n", .{ by_region, session.trace.items.len, kept, ran, rows });
}

/// The options a state depends on (module doc), as text.
pub fn optionsText(options: *const gpurify.RunOptions) []const u8 {
    return if (options.markers) "findings with markers" else "findings without markers";
}

// ---- private ----

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    try err.print("error: " ++ fmt ++ "\n", a);
    return error.Reported;
}

/// The option text a state of the other marker choice holds.
fn otherMarkers(markers: bool) []const u8 {
    return if (markers) "findings without markers: no --rdb or --area" else "findings with markers: --rdb or --area";
}
