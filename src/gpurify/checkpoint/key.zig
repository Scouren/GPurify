//! A run's checkpoint key: what its units were computed from, as content
//! hashes, so a resume refuses a directory written for anything else. In:
//! the inputs as the caller named them, the loaded design, the options.
//! Out: a `file.Key`.
//!
//! - deck: every file the deck reads (the deck file, its includes, the
//!   layer maps its `layermap` lines read), found the way load finds them
//!   (`ingest.deck.Files`); a shipped deck by its name (the tool version
//!   in the key covers its text).
//! - layout: the layout file's bytes and each LEF file's.
//! - inputs: what load read from the other files (the reference netlists
//!   with their includes, the intent, currents, power, activity, windows
//!   and labels) through the codec, and each simulator model file's bytes.
//! - options: every run option and input setting that can change a
//!   finding, through the codec: the device (where a kernel runs never
//!   changes its answer), the schedule (the report does not depend on it),
//!   the simulator's directory and the checkpoint itself are left out, and
//!   so are the inputs' file paths (their contents are hashed above).
//!
//! A field added to `RunOptions` or `Inputs` is in the key with no edit
//! here: the codec walks every field, and a type it cannot encode stops
//! the build.
//!
//! Contents:
//! - `pub const Error = error{Unreadable} || Allocator.Error`
//! - `pub fn keyOf(arena: Allocator, io: Io, dir: Dir, tool: []const u8, inputs: Inputs, decks: []const NamedDeck, loaded: *const Loaded, options: *const RunOptions, why: *[]const u8) Error!Key`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const Sha256 = std.crypto.hash.sha2.Sha256;
const ingest = @import("ingest");
const codec = @import("codec.zig");
const Digest = codec.Digest;
const Key = @import("file.zig").Key;
const load = @import("../load.zig");
const Inputs = load.Inputs;
const Loaded = load.Loaded;
const NamedDeck = load.NamedDeck;
const RunOptions = @import("../run.zig").RunOptions;

/// `Unreadable`: a file the run read cannot be read again; `why` names it.
pub const Error = error{Unreadable} || Allocator.Error;

/// The key of a run of `inputs` (as loaded into `loaded`) under `options`,
/// by `tool` (module doc).
pub fn keyOf(arena: Allocator, io: Io, dir: Dir, tool: []const u8, inputs: Inputs, decks: []const NamedDeck, loaded: *const Loaded, options: *const RunOptions, why: *[]const u8) Error!Key {
    assert(tool.len != 0);
    // The deck: its files in reading order, or the shipped deck's name.
    const deck = blk: {
        for (decks) |d| if (std.mem.eql(u8, d.name, inputs.deck)) break :blk try codec.digest(arena, []const u8, &d.name);
        var files = try ingest.deck.Files.init(arena, inputs.deck, try readAll(arena, io, dir, inputs.deck, why));
        // Each pass provides one file; `Files` stops at its own bound.
        for (0..ingest.deck.include.max_files + 1) |_| {
            const path = try files.next(arena) orelse break;
            const text = dir.readFileAlloc(io, path, arena, .unlimited) catch |e| if (e == error.OutOfMemory) return error.OutOfMemory else null;
            try files.provide(arena, path, text);
        } else unreachable;
        const texts = try arena.alloc(?[]const u8, files.list.items.len);
        for (texts, files.list.items) |*t, f| t.* = f.text;
        break :blk try codec.digest(arena, []const ?[]const u8, &texts);
    };
    // The layout and its LEF files, by content.
    const layout = blk: {
        var sums: std.ArrayList(Digest) = .empty;
        if (inputs.layout.len != 0) try sums.append(arena, try fileDigest(arena, io, dir, inputs.layout, why));
        for (inputs.lef) |path| try sums.append(arena, try fileDigest(arena, io, dir, path, why));
        break :blk try codec.digest(arena, []const Digest, &sums.items);
    };
    // What load read from the other files, and the simulator's models.
    const read = .{ loaded.reference, loaded.reference_cells, loaded.reference_top, loaded.intent, loaded.currents, loaded.power, loaded.vcd, loaded.windows, loaded.short_labels };
    const models = if (options.simulator) |s| s.models else &.{};
    const model_sums = try arena.alloc(Digest, models.len);
    for (model_sums, models) |*m, path| m.* = try fileDigest(arena, io, dir, path, why);
    // A named value: the address of an anonymous literal may not outlive
    // the coercion.
    const both: struct { @TypeOf(read), []const Digest } = .{ read, model_sums };
    const inputs_sum = try codec.digest(arena, @TypeOf(both), &both);
    return .{ .tool = tool, .deck = deck, .layout = layout, .inputs = inputs_sum, .options = try optionsDigest(arena, inputs, options) };
}

// ---- private ----

/// The input settings that are not file paths, and the run options but
/// the device, the schedule, the simulator's handles and the checkpoint.
fn optionsDigest(gpa: Allocator, inputs: Inputs, options: *const RunOptions) Allocator.Error!Digest {
    var d: codec.Digesting = .init();
    const w = &d.writer;
    // `Digesting` never fails to write, so memory is the one way out.
    encodeExcept(gpa, w, Inputs, &inputs, &.{ "layout", "lef", "deck", "reference", "intent", "currents", "power", "vcd", "windows", "short_labels" }) catch |e| return oom(e);
    encodeExcept(gpa, w, RunOptions, options, &.{ "device", "schedule", "simulator", "checkpoint" }) catch |e| return oom(e);
    const program: ?[]const u8 = if (options.simulator) |s| s.program else null;
    codec.encode(gpa, w, ?[]const u8, &program) catch |e| return oom(e);
    return d.final();
}

fn oom(e: codec.EncodeError) Allocator.Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.WriteFailed => unreachable,
    };
}

/// Every field of `value` but those named in `skip`, in declaration order.
fn encodeExcept(gpa: Allocator, w: *Writer, comptime T: type, value: *const T, comptime skip: []const []const u8) codec.EncodeError!void {
    const s = @typeInfo(T).@"struct";
    inline for (skip) |name| comptime assert(@hasField(T, name));
    inline for (s.field_names, s.field_types) |name, F| {
        const skipped = comptime for (skip) |k| {
            if (std.mem.eql(u8, k, name)) break true;
        } else false;
        if (!skipped) try codec.encode(gpa, w, F, &@field(value.*, name));
    }
}

/// The SHA-256 of a file's bytes, read in 64 KiB pieces.
fn fileDigest(arena: Allocator, io: Io, dir: Dir, path: []const u8, why: *[]const u8) Error!Digest {
    assert(path.len != 0);
    var file = dir.openFile(io, path, .{}) catch |e| return unreadable(arena, path, e, why);
    defer file.close(io);
    var reader = file.reader(io, &.{});
    const size = reader.getSize() catch |e| return unreadable(arena, path, e, why);
    var chunk: [64 * 1024]u8 = undefined;
    var sha: Sha256 = .init(.{});
    // Each pass reads one piece; a file that grows past its size stops at it.
    for (0..size / chunk.len + 2) |_| {
        const n = reader.interface.readSliceShort(&chunk) catch return unreadable(arena, path, reader.err.?, why);
        if (n == 0) break;
        sha.update(chunk[0..n]);
    }
    return sha.finalResult();
}

fn readAll(arena: Allocator, io: Io, dir: Dir, path: []const u8, why: *[]const u8) Error![]const u8 {
    return dir.readFileAlloc(io, path, arena, .unlimited) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else unreadable(arena, path, e, why);
}

fn unreadable(arena: Allocator, path: []const u8, e: anyerror, why: *[]const u8) Error {
    why.* = try std.fmt.allocPrint(arena, "checkpoint: cannot read {s} again to hash it: {t}", .{ path, e });
    return error.Unreadable;
}
