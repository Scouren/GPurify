//! Checkpoint and resume (report S10, catalog FLOW-014). In: a directory,
//! the run's `Key` (key.zig: the content hashes of the deck, the layout,
//! the other inputs and the options), and whether the run starts fresh or
//! resumes. Out: a `Session` the run spine hands every unit to as it
//! finishes (`store`) and asks for every unit before it runs it
//! (`restore`), and the notes a resumed run prints.
//!
//! A unit is one DRC rule (a deck rule, a custom rule or a measure rule;
//! drc.zig) or one ERC, LVS or PEX stage (stage.zig). Each is a file of its
//! own (file.zig), written atomically the moment the unit finishes, so a
//! run killed at any instant leaves only whole units, and a resume runs
//! the units that are missing and keeps the rest: its report is the
//! uninterrupted run's, byte for byte, for 1 job and N jobs.
//!
//! Fail closed: a unit file whose checksum fails, that is cut short, or
//! whose bytes do not decode, is run again and named in a note. A whole
//! unit written for another deck, layout, input or option set, or by
//! another version of the tool, refuses the run by name and code
//! (`Code`) before any check runs. A unit that cannot be written is named
//! in a note and the run goes on; its result is in the report either way.
//!
//! Threads: `store` may be called from any worker; `restore`, `failUnit`
//! and the notes belong to the caller's thread.
//!
//! Contents:
//! - `pub const Mode = enum { fresh, @"resume" }`, `pub const Code = enum`, `pub const Refusal = struct { code, text }`
//! - `pub const OpenError`, `pub const Key` (file.zig's)
//! - `pub fn refuseIncremental(arena: Allocator, path: []const u8, refusal: *Refusal) OpenError!void` (always refuses)
//! - `pub fn begin(arena: Allocator, io: Io, dir: Dir, path: []const u8, mode: Mode, tool: []const u8, inputs: Inputs, decks: []const NamedDeck, loaded: *const Loaded, options: *const RunOptions, refusal: *Refusal) OpenError!Session`
//! - `pub const Session = struct`, `Session.open`, `Session.close`, `Session.restore`, `Session.reject`,
//!   `Session.store`, `Session.failUnit`, `Session.writtenCount`, `Session.writeNotes`
//! - `codec`: the unit codec; `file`: one unit file; `key`: the run's content hashes;
//!   `drc`: DRC rules as units; `stage`: ERC, LVS and PEX stages as units

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const Reader = Io.Reader;
pub const codec = @import("codec.zig");
pub const file = @import("file.zig");
pub const key = @import("key.zig");
pub const drc = @import("drc.zig");
pub const stage = @import("stage.zig");
const load = @import("../load.zig");
const Inputs = load.Inputs;
const Loaded = load.Loaded;
const NamedDeck = load.NamedDeck;
const RunOptions = @import("../run.zig").RunOptions;

pub const Key = file.Key;

/// How a run uses its checkpoint directory.
pub const Mode = enum {
    /// `--checkpoint`: an empty or new directory; every unit runs.
    fresh,
    /// `--resume`: the units already there are kept, the rest run.
    @"resume",
};

/// Why a checkpoint directory refused a run.
pub const Code = enum {
    /// A unit was written for another deck.
    E4601,
    /// A unit was written for another layout.
    E4602,
    /// A unit was written for other inputs (reference, intent, currents,
    /// power, activity, windows, labels, simulator models).
    E4603,
    /// A unit was written under other options.
    E4604,
    /// A unit was written by another tool version or file format.
    E4605,
    /// `--checkpoint` named a directory that already holds units.
    E4606,
    /// The directory cannot be created, listed or read, or an input
    /// cannot be read again to hash it.
    E4607,
    /// `--incremental` was given with `--checkpoint` or `--resume`: each
    /// would answer rules from its own store, so a run takes one.
    E4608,
};

/// A refusal: its code and the line that says it, naming the directory
/// and, for a mismatch, the unit file.
pub const Refusal = struct { code: Code, text: []const u8 };

/// `Refused`: the refusal is in `refusal`.
pub const OpenError = error{Refused} || Allocator.Error;

/// One run's checkpoint directory (module doc). Lives as long as the run
/// arena it was opened with.
pub const Session = struct {
    io: Io,
    dir: Dir,
    key: Key,
    /// The session's arena: the units read at open, the notes.
    arena: Allocator,
    /// Verified units read at open, by name: label and payload.
    units: std.StringHashMapUnmanaged(Kept) = .empty,
    /// Unit files that failed verification at open, by name.
    damaged: std.StringHashMapUnmanaged(file.Damage) = .empty,
    /// What a resumed run prints on stderr, in the order the run met it.
    notes: std.ArrayList([]const u8) = .empty,
    /// Test hook: units stored past this many are dropped, as a run
    /// killed after that many would leave the directory. Null keeps all.
    stop_after: ?u32 = null,
    /// Units stored (or dropped past `stop_after`) so far.
    written: std.atomic.Value(u32) = .init(0),
    /// Set by the first `store` that cannot write its unit.
    lost: std.atomic.Value(bool) = .init(false),
    lost_text: [160]u8 = undefined,
    lost_len: usize = 0,
    /// The unit whose computation failed, if one did: its label.
    failed: ?[]const u8 = null,

    const Kept = struct { label: []const u8, payload: []const u8 };

    /// Opens (creating it if need be) `path` under `parent` for a run with
    /// `key`: under `.fresh` the directory must hold no unit; under
    /// `.@"resume"` every unit file in it is read and checked now, so a
    /// mismatch refuses before any check runs. Refuses with `refusal` set.
    pub fn open(arena: Allocator, io: Io, parent: Dir, path: []const u8, mode: Mode, run_key: Key, refusal: *Refusal) OpenError!Session {
        assert(path.len != 0);
        parent.createDirPath(io, path) catch |e| return refuse(arena, refusal, .E4607, "checkpoint {s}: cannot create the directory: {t}", .{ path, e });
        const dir = parent.openDir(io, path, .{ .iterate = true }) catch |e| return refuse(arena, refusal, .E4607, "checkpoint {s}: cannot open the directory: {t}", .{ path, e });
        var s: Session = .{ .io = io, .dir = dir, .key = run_key, .arena = arena };
        errdefer s.dir.close(io);
        const names = s.unitFiles(path, refusal) catch |e| return e;
        if (mode == .fresh and names.len != 0) return refuse(arena, refusal, .E4606, "checkpoint {s}: the directory already holds {d} unit files; resume it with --resume, or name an empty directory", .{ path, names.len });
        for (names) |name| try s.read(path, name, refusal);
        if (mode == .@"resume" and names.len == 0) try s.note("checkpoint {s}: no unit to resume; every unit runs", .{path});
        assert(s.units.count() + s.damaged.count() == names.len);
        return s;
    }

    /// Closes the directory.
    pub fn close(s: *Session) void {
        s.dir.close(s.io);
    }

    /// Unit `name`'s value, decoded into `arena`, when the directory holds
    /// it whole; null when it must run, with a note when its file was
    /// damaged. Caller's thread.
    pub fn restore(s: *Session, arena: Allocator, name: []const u8, label: []const u8, comptime T: type) Allocator.Error!?T {
        if (s.damaged.get(name)) |why| {
            try s.note("checkpoint: unit {s} (`{s}`) was damaged ({t}); it runs again", .{ name, label, why });
            return null;
        }
        const kept = s.units.get(name) orelse return null;
        var r: Reader = .fixed(kept.payload);
        const value = codec.decode(arena, &r, T) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => null,
        };
        if (value == null or r.bufferedLen() != 0 or !std.mem.eql(u8, kept.label, label)) {
            try s.reject(name, label);
            return null;
        }
        return value.?;
    }

    /// Notes that unit `name`, restored, is not what its unit holds (the
    /// caller's own check): it runs again. Caller's thread.
    pub fn reject(s: *Session, name: []const u8, label: []const u8) Allocator.Error!void {
        try s.note("checkpoint: unit {s} (`{s}`) does not decode as its unit; it runs again", .{ name, label });
    }

    /// Writes unit `name` holding `value`, atomically, unless the test hook
    /// says the run stopped. A unit that cannot be written is noted (the
    /// first one) and the run goes on. Any thread.
    pub fn store(s: *Session, gpa: Allocator, name: []const u8, label: []const u8, comptime T: type, value: *const T) void {
        const k = s.written.fetchAdd(1, .monotonic);
        if (s.stop_after) |limit| if (k >= limit) return;
        s.storeOrLose(gpa, name, label, T, value) catch |e| s.lose(name, e);
    }

    /// Records that unit `label` failed to compute; the run then stops with
    /// its error, the units before it kept. Caller's thread.
    pub fn failUnit(s: *Session, label: []const u8) Allocator.Error!void {
        if (s.failed == null) s.failed = try s.arena.dupe(u8, label);
    }

    /// Units stored so far (dropped ones included); once the run's workers
    /// have joined.
    pub fn writtenCount(s: *const Session) u32 {
        return s.written.load(.monotonic);
    }

    /// The notes and the lost unit, if any, one line each, for stderr.
    pub fn writeNotes(s: *const Session, w: *Writer) Writer.Error!void {
        for (s.notes.items) |line| try w.print("note: {s}\n", .{line});
        if (s.lost.load(.acquire)) try w.print("note: {s}\n", .{s.lost_text[0..s.lost_len]});
        if (s.failed) |label| try w.print("note: checkpoint: unit `{s}` failed; the units finished before it are kept, and a resume runs it again\n", .{label});
    }

    // ---- private ----

    /// The unit files in the directory, sorted by name, each as its unit
    /// name; a leftover `.tmp` file is ignored (its unit runs again).
    fn unitFiles(s: *Session, path: []const u8, refusal: *Refusal) OpenError![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        var it = s.dir.iterate();
        // One entry per pass; a directory holds at most `maxInt(u32)` of them.
        for (0..std.math.maxInt(u32)) |_| {
            const next = it.next(s.io) catch |e| return refuse(s.arena, refusal, .E4607, "checkpoint {s}: cannot list the directory: {t}", .{ path, e });
            const entry = next orelse break;
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, file.suffix)) continue;
            try names.append(s.arena, try s.arena.dupe(u8, entry.name[0 .. entry.name.len - file.suffix.len]));
        } else unreachable;
        std.mem.sortUnstable([]const u8, names.items, {}, lessName);
        return names.items;
    }

    /// Reads and checks one unit file: damaged, kept, or a refusal.
    fn read(s: *Session, path: []const u8, name: []const u8, refusal: *Refusal) OpenError!void {
        const file_name = try std.mem.concat(s.arena, u8, &.{ name, file.suffix });
        const bytes = s.dir.readFileAlloc(s.io, file_name, s.arena, .unlimited) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return refuse(s.arena, refusal, .E4607, "checkpoint {s}: cannot read {s}: {t}", .{ path, file_name, e }),
        };
        switch (try file.verify(s.arena, bytes)) {
            .damaged => |why| try s.damaged.put(s.arena, name, why),
            .unit => |u| {
                const h = u.header;
                const k = h.key;
                const own = s.key;
                if (!std.mem.eql(u8, &h.magic, &file.magic) or h.format != file.format or !std.mem.eql(u8, k.tool, own.tool))
                    return refuse(s.arena, refusal, .E4605, "checkpoint {s}: {s} was written by gpurify {s}, file format {d}; this is {s}, format {d}", .{ path, file_name, k.tool, h.format, own.tool, file.format });
                const parts = [_]struct { Code, []const u8, bool }{
                    .{ .E4601, "deck", std.mem.eql(u8, &k.deck, &own.deck) },
                    .{ .E4602, "layout", std.mem.eql(u8, &k.layout, &own.layout) },
                    .{ .E4603, "inputs (reference, intent, currents, power, activity, windows, labels or models)", std.mem.eql(u8, &k.inputs, &own.inputs) },
                    .{ .E4604, "options", std.mem.eql(u8, &k.options, &own.options) },
                };
                for (parts) |p| if (!p[2]) return refuse(s.arena, refusal, p[0], "checkpoint {s}: {s} was written for another {s}; resume with what it was written for, or name another directory", .{ path, file_name, p[1] });
                if (!std.mem.eql(u8, h.name, name)) return s.damaged.put(s.arena, name, .layout);
                try s.units.put(s.arena, name, .{ .label = h.label, .payload = u.payload });
            },
        }
    }

    fn note(s: *Session, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try s.notes.append(s.arena, try std.fmt.allocPrint(s.arena, fmt, args));
    }

    fn storeOrLose(s: *Session, gpa: Allocator, name: []const u8, label: []const u8, comptime T: type, value: *const T) file.WriteError!void {
        var payload: Writer.Allocating = .init(gpa);
        defer payload.deinit();
        try codec.encode(gpa, &payload.writer, T, value);
        const header: file.Header = .{ .key = s.key, .name = name, .label = label };
        try file.write(gpa, s.io, s.dir, &header, payload.written());
    }

    /// Records the first unit that could not be written; later ones are
    /// lost silently behind it (the note says a resume runs them again).
    fn lose(s: *Session, name: []const u8, e: anyerror) void {
        if (s.lost.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return;
        const text = std.fmt.bufPrint(&s.lost_text, "checkpoint: unit {s} could not be written ({t}); a resume runs every unit the directory lacks", .{ name, e }) catch s.lost_text[0..];
        s.lost_len = text.len;
        assert(s.lost_len <= s.lost_text.len);
    }
};

/// The run's key (key.zig), then its session on `path` under `dir`: the
/// command line's one call, after the load and before the checks. An
/// input the key cannot read again refuses with E4607, an incremental
/// session with E4608.
pub fn begin(arena: Allocator, io: Io, dir: Dir, path: []const u8, mode: Mode, tool: []const u8, inputs: Inputs, decks: []const NamedDeck, loaded: *const Loaded, options: *const RunOptions, refusal: *Refusal) OpenError!Session {
    assert(path.len != 0);
    assert(options.checkpoint == null);
    // The units hold shape ids, so no rule ran in a group (rule_groups.zig).
    assert(loaded.early == null);
    if (options.incremental != null) try refuseIncremental(arena, path, refusal);
    var why: []const u8 = "";
    const run_key = key.keyOf(arena, io, dir, tool, inputs, decks, loaded, options, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unreadable => return refuse(arena, refusal, .E4607, "{s}", .{why}),
    };
    return Session.open(arena, io, dir, path, mode, run_key, refusal);
}

/// The E4608 refusal of a run given `--incremental` with checkpoint
/// directory `path`; the command line asks it before opening either.
pub fn refuseIncremental(arena: Allocator, path: []const u8, refusal: *Refusal) OpenError!void {
    assert(path.len != 0);
    return refuse(arena, refusal, .E4608, "checkpoint {s}: --incremental cannot be given with --checkpoint or --resume; a run keeps one of the two", .{path});
}

// ---- private ----

fn refuse(arena: Allocator, refusal: *Refusal, code: Code, comptime fmt: []const u8, args: anytype) OpenError {
    refusal.* = .{ .code = code, .text = try std.fmt.allocPrint(arena, "{t}: " ++ fmt, .{code} ++ args) };
    return error.Refused;
}

fn lessName(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

// ---- tests ----

test {
    _ = codec;
    _ = file;
    _ = key;
    _ = drc;
    _ = stage;
}
