//! The debug options of a check (report E41, E42): `--whatif FILE` runs
//! the checks again with the side file's edits (gpurify/whatif.zig) and
//! reports that run, with each rule's findings before and after;
//! `--floorplan` refuses a grid or ESD rule over a layer with no shapes
//! (RunOptions.floorplan, set by the parser); `--write-waivers FILE`
//! writes a waiver file keying every finding of the run
//! (gpurify/waiver_keys.zig). In: the parsed command line and the run.
//! Out: the edited run and its rows, the waiver file, and a refusal on
//! stderr for what they cannot do.
//!
//! Contents:
//! - `pub const Files = struct { whatif, waivers }`, `pub const Error = error{ Reported, OutOfMemory, WriteFailed }`
//! - `pub fn usageOf(cli_: *const args.Cli) ?[]const u8`
//! - `pub const Edited = struct { run, rows }`
//! - `pub fn whatIf(gpa: Allocator, io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, before: *const gpurify.Run, err: *Writer) Error!?Edited`
//! - `pub fn writeWaivers(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted: ?*const gpurify.Extracted, outputs: *const gpurify.Outputs, err: *Writer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const gpurify = @import("gpurify");
const whatif = gpurify.whatif;
const args = @import("args.zig");
const errors = @import("errors.zig");

/// `--whatif FILE` and `--write-waivers FILE`; null when not given.
pub const Files = struct { whatif: ?[]const u8 = null, waivers: ?[]const u8 = null };

/// `Reported`: the refusal is already on stderr.
pub const Error = error{ Reported, OutOfMemory, WriteFailed };

/// The edited run and, per rule of the unedited one, its findings in both.
pub const Edited = struct { run: gpurify.Run, rows: []const whatif.Row };

/// The largest edit file read.
const max_edit_bytes = 16 << 20;

/// Why the command line cannot run `--whatif` as given, or null. The
/// edited run is the whole layout's, every option as the first run had
/// it: the selection the first run resolves against its own load, a
/// checkpoint and an incremental state are one run's, and a parasitic
/// format writes one network.
pub fn usageOf(cli_: *const args.Cli) ?[]const u8 {
    if (cli_.debug.whatif == null) return null;
    const s = cli_.selection;
    if (s.rules.len > 0 or s.skip_rules.len > 0 or s.area_um != null) return "--whatif runs every rule the deck or --recipe selects, on the whole layout: drop --rule, --skip-rule and --area";
    if (cli_.checkpoint != null or cli_.incremental != null) return "--whatif runs the checks twice, and --checkpoint, --resume and --incremental keep one run's state";
    if (cli_.format != .text and cli_.format != .json) return "--whatif reports the edited run as text or json";
    return null;
}

/// The run of `cli_`'s inputs with `--whatif`'s edits, and each rule's
/// findings before and after; null without `--whatif`. Refused on stderr:
/// an unreadable or malformed edit file, an edit the run cannot make
/// (whatif.zig), or a failed run.
pub fn whatIf(gpa: Allocator, io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, before: *const gpurify.Run, err: *Writer) Error!?Edited {
    const path = cli_.debug.whatif orelse return null;
    assert(usageOf(cli_) == null);
    const text = dir.readFileAlloc(io, path, arena, .limited(max_edit_bytes)) catch |e| return refuse(err, "--whatif {s}: {t}", .{ path, e });
    var why: []const u8 = "";
    const edits = whatif.parseEdits(arena, text, before.loaded.grid.dbu_per_um, &why) catch |e| switch (e) {
        error.Refused => return refuse(err, "--whatif {s}: {s}", .{ path, why }),
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable, // parsing runs nothing
    };
    var options = cli_.options;
    options.simulator = .{ .io = io, .dir = dir, .models = cli_.sim_models };
    var diag: gpurify.RunDiagnostic = .{};
    const run = whatif.editedRun(gpa, arena, io, dir, cli_.inputs, options, &gpurify.pdks.decks, edits, &why, &diag) catch |e| switch (e) {
        error.Refused => return refuse(err, "--whatif {s}: {s}", .{ path, why }),
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try errors.writeRun(err, e, &diag);
            return error.Reported;
        },
    };
    // The same deck and options select the same rules; a run that did not
    // is refused here rather than compared row by row.
    const a = before.outputs.runs.items;
    const b = run.outputs.runs.items;
    const same = a.len == b.len and for (a, b) |x, y| {
        if (x.rule != y.rule) break false;
    } else true;
    if (!same) return refuse(err, "--whatif {s}: the edited run checked other rules than the run it edits", .{path});
    var rows: std.ArrayList(whatif.Row) = .empty;
    try whatif.compareInto(arena, &before.outputs, &run.outputs, &rows);
    return .{ .run = run, .rows = rows.items };
}

/// Writes `--write-waivers`' file: one keyed `waive` line per finding of
/// the run (waiver_keys.writeLines), which waives them all when the deck
/// includes it; a note on stderr counts the findings no key names.
/// Nothing without the option.
pub fn writeWaivers(io: std.Io, dir: std.Io.Dir, arena: Allocator, cli_: *const args.Cli, loaded: *const gpurify.Loaded, extracted: ?*const gpurify.Extracted, outputs: *const gpurify.Outputs, err: *Writer) Error!void {
    const path = cli_.debug.waivers orelse return;
    assert(path.len > 0);
    const none: gpurify.Extracted = .{};
    var keys: gpurify.waiver_keys.Keys = .{ .loaded = loaded, .extracted = extracted orelse &none };
    var bytes: Writer.Allocating = .init(arena);
    const left = try gpurify.waiver_keys.writeLines(&bytes.writer, arena, &keys, &outputs.violations);
    var file = dir.createFileAtomic(io, path, .{ .replace = true }) catch |e| return refuse(err, "--write-waivers {s}: {t}", .{ path, e });
    defer file.deinit(io);
    file.file.writePositionalAll(io, bytes.written(), 0) catch |e| return refuse(err, "--write-waivers {s}: {t}", .{ path, e });
    file.replace(io) catch |e| return refuse(err, "--write-waivers {s}: {t}", .{ path, e });
    try err.print("wrote {s}\n", .{path});
    if (left > 0) try err.print("note: --write-waivers: {d} findings name no net or device a waiver can key, and are left out\n", .{left});
}

// ---- private ----

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) Error {
    err.print("error: " ++ fmt ++ "\n", a) catch return error.WriteFailed;
    return error.Reported;
}
