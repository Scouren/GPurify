//! `gpurify deck <deck file | shipped deck name> [--format json | --from ...]`: one deck
//! compiled with no layout and written as the deck dump
//! (gpurify/export/deck/root.zig) on stdout. In: the arguments after `deck`.
//! Out: the dump and exit 0, or on stderr the refusal `drc` gives for the
//! same deck and exit 1, stdout empty.
//!
//! The deck compiles on a 1 nm grid, as against a layout whose database
//! unit is 1 nm, so every length in the dump is a whole nm; a deck whose
//! own grid is finer than 1 nm is refused, as that layout's run refuses it.
//!
//! With `--from svrf|pvl|pxl|klayout-drc|klayout-lvs|magic` the deck is a
//! foreign one (reports F09, F10), `--rd name=value` setting a KLayout
//! script's globals and `--rd NAME` a Magic file's `#ifdef` names: its
//! translation (ingest/foreign/root.zig) goes to stdout and each statement
//! left out to stderr as `file:line: code: what`. Any statement refused
//! exits 1 with stdout empty, unless `--partial`. An SVRF, PVL or PXL deck
//! with text that cannot be read is refused wherever that text may reach,
//! unless `--assume-unread-unrelated`.
//!
//! Contents:
//! - `pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) std.Io.Writer.Error!u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const errors = @import("errors.zig");
const options = @import("options.zig");

const usage_line = "deck <deck file | shipped deck name> [--format json | --from <svrf|pvl|pxl|klayout-drc|klayout-lvs|magic> [--precision <units>] [--rd <name=value>]... [--assume-unread-unrelated] [--partial]]";

/// The `--from` options.
const Foreign = struct {
    dialect: ?gpurify.foreign_deck.Dialect = null,
    precision: ?u32 = null,
    partial: bool = false,
    assume_unread_unrelated: bool = false,
    /// `--rd name=value`, in order.
    defines: std.ArrayList([]const u8) = .empty,
};

/// The most bytes one foreign deck file may hold.
const max_file_bytes = 64 << 20;

/// Compiles the deck `argv` names and writes its dump to `out`, or the
/// refusal to `err`; returns the exit code. Nothing reaches `out` unless
/// the whole dump was written.
pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv_given: []const []const u8, out: *Writer, err: *Writer) Writer.Error!u8 {
    var deck: ?[]const u8 = null;
    var message: []const u8 = "";
    const argv = options.conventional(arena, argv_given, &message) catch |e| switch (e) {
        error.Usage => return fail(err, "{s}", .{message}),
        error.OutOfMemory => return fail(err, "out of memory", .{}),
    };
    var i: usize = 0;
    var ended = false;
    var foreign: Foreign = .{};
    var format_given = false;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!ended and std.mem.eql(u8, arg, "--")) {
            ended = true;
        } else if (!ended and std.mem.eql(u8, arg, "--format")) {
            i += 1;
            if (i == argv.len) return fail(err, "--format wants a value", .{});
            if (!std.mem.eql(u8, argv[i], "json")) return fail(err, "unknown --format {s}; deck writes json", .{argv[i]});
            format_given = true;
        } else if (!ended and std.mem.eql(u8, arg, "--from")) {
            i += 1;
            if (i == argv.len) return fail(err, "--from wants a value: svrf, pvl, pxl, klayout-drc, klayout-lvs or magic", .{});
            foreign.dialect = std.meta.stringToEnum(gpurify.foreign_deck.Dialect, argv[i]) orelse return fail(err, "unknown --from {s}; deck reads svrf, pvl, pxl, klayout-drc, klayout-lvs or magic", .{argv[i]});
        } else if (!ended and std.mem.eql(u8, arg, "--rd")) {
            i += 1;
            if (i == argv.len or argv[i].len == 0 or argv[i][0] == '=') return fail(err, "--rd wants name=value, or a name for --from magic", .{});
            foreign.defines.append(arena, argv[i]) catch return fail(err, "out of memory", .{});
        } else if (!ended and std.mem.eql(u8, arg, "--precision")) {
            i += 1;
            if (i == argv.len) return fail(err, "--precision wants a value", .{});
            const units = std.fmt.parseInt(u32, argv[i], 10) catch 0;
            if (units == 0) return fail(err, "--precision {s}: want a whole number of database units per um, 1 or more", .{argv[i]});
            foreign.precision = units;
        } else if (!ended and std.mem.eql(u8, arg, "--partial")) {
            foreign.partial = true;
        } else if (!ended and std.mem.eql(u8, arg, "--assume-unread-unrelated")) {
            foreign.assume_unread_unrelated = true;
        } else if (!ended and std.mem.startsWith(u8, arg, "-")) {
            return fail(err, "unknown option {s}", .{arg});
        } else if (deck != null or arg.len == 0) {
            return fail(err, "deck takes one deck: " ++ usage_line, .{});
        } else deck = arg;
    }
    const name = deck orelse return fail(err, "deck takes one deck: " ++ usage_line, .{});
    if (foreign.dialect) |dialect| {
        if (format_given) return fail(err, "--from writes a GPurify deck; it takes no --format", .{});
        const rows = dialect == .svrf or dialect == .pvl or dialect == .pxl;
        if (foreign.assume_unread_unrelated and !rows) return fail(err, "--assume-unread-unrelated goes with --from svrf, pvl or pxl", .{});
        const named = dialect == .@"klayout-drc" or dialect == .@"klayout-lvs" or dialect == .magic;
        if (foreign.defines.items.len > 0 and !named) return fail(err, "--rd goes with --from klayout-drc, klayout-lvs or magic", .{});
        // A KLayout global needs a value; a Magic `#ifdef` name stands alone.
        if (dialect != .magic) for (foreign.defines.items) |d| if (std.mem.indexOfScalar(u8, d, '=') == null) return fail(err, "--rd {s}: --from {t} wants name=value", .{ d, dialect });
        return translate(arena, io, dir, name, dialect, foreign, out, err);
    }
    if (foreign.precision != null or foreign.partial or foreign.assume_unread_unrelated or foreign.defines.items.len > 0) return fail(err, "--precision, --rd, --assume-unread-unrelated and --partial go with --from", .{});
    var strings: @FieldType(gpurify.Loaded, "strings") = .empty;
    var diag: gpurify.LoadDiagnostic = .{};
    const cd = gpurify.loadDeck(arena, io, dir, name, .{ .dbu_per_um = 1000 }, &gpurify.pdks.decks, &strings, &diag) catch |e| {
        try errors.writeLoad(err, e, &diag);
        return 1;
    };
    var text: Writer.Allocating = .init(arena);
    gpurify.@"export".deck.writeDeck(&text.writer, arena, &cd, &strings, name) catch |e| switch (e) {
        error.Unrepresentable => {
            const what = gpurify.@"export".deck.unrepresented(&cd) orelse return fail(err, "deck {s}: a value the dump cannot represent (non-finite, or a parameter of no stated unit)", .{name});
            return fail(err, "deck {s}: the dump has no place for {s}", .{ name, what });
        },
        error.OutOfMemory => return fail(err, "out of memory", .{}),
        error.WriteFailed => return fail(err, "out of memory", .{}),
    };
    try out.writeAll(text.written());
    return 0;
}

// ---- private ----

/// Reads the foreign deck `name` and the files it includes, translates it,
/// and writes the GPurify deck to `out` and each statement left out to `err`.
fn translate(arena: Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8, dialect: gpurify.foreign_deck.Dialect, how: Foreign, out: *Writer, err: *Writer) Writer.Error!u8 {
    const foreign = gpurify.foreign_deck;
    var files: std.ArrayList(foreign.File) = .empty;
    const first = dir.readFileAlloc(io, name, arena, .limited(max_file_bytes)) catch |e| return fail(err, "deck {s}: {t}", .{ name, e });
    files.append(arena, .{ .name = name, .text = first }) catch return fail(err, "out of memory", .{});
    const opts: foreign.Options = .{ .precision = if (how.precision) |p| .{ .m = p, .e = 0 } else null, .defines = how.defines.items, .assume_unread_unrelated = how.assume_unread_unrelated };
    // Each answer asks for a file not yet read; the front end reads at most `max_files`.
    const result = while (files.items.len <= foreign.max_files) {
        const r = foreign.translate(arena, arena, dialect, files.items, opts) catch return fail(err, "out of memory", .{});
        switch (r) {
            .done => |t| break t,
            .need => |path| {
                const text = dir.readFileAlloc(io, path, arena, .limited(max_file_bytes)) catch null;
                files.append(arena, .{ .name = path, .text = text }) catch return fail(err, "out of memory", .{});
            },
        }
    } else return fail(err, "deck {s}: more than {d} files", .{ name, foreign.max_files });
    for (result.notes) |n| try err.print("{s}:{d}: {t}: {s}\n", .{ n.file, n.line, n.code, n.what });
    const text = result.text orelse return fail(err, "deck {s}: nothing translated", .{name});
    const left_out = foreign.refused(result.notes);
    if (left_out > 0 and !how.partial) return fail(err, "deck {s}: {d} statements not fully translated; --partial writes the rest", .{ name, left_out });
    try out.writeAll(text);
    return 0;
}

fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) Writer.Error!u8 {
    try err.print("error: " ++ fmt ++ "\n", a);
    return 1;
}
