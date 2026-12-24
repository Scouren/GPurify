//! A run's checkpoint key: what its units were computed from, as content
//! hashes, so a resume refuses a directory written for anything else. In:
//! the inputs as the caller named them, the loaded design, the options.
//! Out: a `file.Key`.
//!
//! Every hash is incremental state's (incremental/keys.zig: BLAKE3,
//! length-prefixed parts), so the two features key the same inputs alike.
//!
//! - deck: `keys.deck`: every file the deck reads (the deck file, its
//!   includes, the layer maps its `layermap` lines read), or a shipped
//!   deck's text; a deck a caller builds in code (`NamedDeck` with no
//!   shipped text) by its name.
//! - layout: `keys.layout`: the layout file's bytes and each LEF file's.
//! - inputs: what load read from the other files (the reference netlists
//!   with their includes, the intent, currents, power, activity, windows
//!   and labels) through the codec, and each simulator model file's bytes.
//! - options: every run option and input setting that can change a
//!   finding, through the codec: the device (where a kernel runs never
//!   changes its answer), the schedule (the report does not depend on it),
//!   the rule groups (a run with a checkpoint keeps one, rule_groups.zig),
//!   the simulator's directory, the checkpoint itself and the incremental
//!   session (refused with a checkpoint, E4608) are left out, and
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
const keys = @import("../incremental/keys.zig");
const pdks = @import("../pdks.zig");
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
    // The deck: a shipped deck's text, a coded deck's name, else its files.
    const builtin = try arena.alloc(keys.NamedText, decks.len);
    for (builtin, decks) |*b, d| b.* = .{ .name = d.name, .text = shippedText(d.name) orelse d.name };
    const deck = keys.deck(arena, io, dir, inputs.deck, builtin) catch |e| return unreadable(arena, inputs.deck, e, why);
    // The layout and its LEF files, by content; none for a netlist alone.
    const layout = if (inputs.layout.len == 0) keys.ofBytes("") else keys.layout(io, dir, inputs.layout, inputs.lef) catch |e| return unreadable(arena, inputs.layout, e, why);
    // What load read from the other files, and the simulator's models.
    const read = .{ loaded.reference, loaded.reference_cells, loaded.reference_top, loaded.intent, loaded.currents, loaded.power, loaded.vcd, loaded.windows, loaded.short_labels };
    const models = if (options.simulator) |s| s.models else &.{};
    const model_sums = try arena.alloc(Digest, models.len);
    for (model_sums, models) |*m, path| m.* = keys.layout(io, dir, path, &.{}) catch |e| return unreadable(arena, path, e, why);
    // A named value: the address of an anonymous literal may not outlive
    // the coercion.
    const both: struct { @TypeOf(read), []const Digest } = .{ read, model_sums };
    const inputs_sum = try codec.digest(arena, @TypeOf(both), &both);
    return .{ .tool = tool, .deck = deck, .layout = layout, .inputs = inputs_sum, .options = try optionsDigest(arena, inputs, options) };
}

// ---- private ----

/// The input settings that are not file paths, and the run options but
/// the device, the schedule, the rule groups, the simulator's handles, the
/// checkpoint and the incremental session.
fn optionsDigest(gpa: Allocator, inputs: Inputs, options: *const RunOptions) Allocator.Error!Digest {
    var bytes: Writer.Allocating = .init(gpa);
    defer bytes.deinit();
    const w = &bytes.writer;
    // An allocating writer fails only for memory.
    encodeExcept(gpa, w, Inputs, &inputs, &.{ "layout", "lef", "deck", "reference", "intent", "currents", "power", "vcd", "windows", "short_labels", "groups" }) catch return error.OutOfMemory;
    encodeExcept(gpa, w, RunOptions, options, &.{ "device", "schedule", "stage", "simulator", "checkpoint", "incremental", "groups" }) catch return error.OutOfMemory;
    const program: ?[]const u8 = if (options.simulator) |s| s.program else null;
    codec.encode(gpa, w, ?[]const u8, &program) catch return error.OutOfMemory;
    assert(bytes.written().len != 0);
    return keys.ofBytes(bytes.written());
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

/// The text of the shipped deck `name` (`generic_finfet` is asap7's old
/// name), or null.
fn shippedText(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "generic_finfet")) return pdks.asap7;
    for (pdks.all) |d| if (std.mem.eql(u8, d.name, name)) return d.text;
    return null;
}

fn unreadable(arena: Allocator, path: []const u8, e: anyerror, why: *[]const u8) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    why.* = try std.fmt.allocPrint(arena, "checkpoint: cannot read {s} again to hash it: {t}", .{ path, e });
    return error.Unreadable;
}
