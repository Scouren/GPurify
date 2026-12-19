//! `gpurify characterise <deck file | shipped deck name> [--threads <count>]`:
//! one deck's pattern capacitance tables (P02), measured by field solves
//! over its stack, written on stdout as the deck lines a deck `include`s
//! (gpurify/characterise.zig). In: the arguments after `characterise`.
//! Out: the tables and exit 0, or on stderr the refusal and exit 1,
//! stdout empty.
//!
//! The deck compiles on a 1 nm grid, as `gpurify deck` compiles it. The
//! tables are the same bytes on one thread or many.
//!
//! Contents:
//! - `pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, threads: u16, out: *std.Io.Writer, err: *std.Io.Writer) std.Io.Writer.Error!u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const errors = @import("errors.zig");
const options = @import("options.zig");

const usage_line = "characterise <deck> [--threads <count>]";

/// Characterises the deck `argv` names on `threads` CPU threads (unless
/// `--threads` says otherwise) and writes its tables to `out`, or the
/// refusal to `err`; returns the exit code. Nothing reaches `out` unless
/// every table was solved.
pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv_given: []const []const u8, threads: u16, out: *Writer, err: *Writer) Writer.Error!u8 {
    var deck: ?[]const u8 = null;
    var message: []const u8 = "";
    var count = threads;
    const argv = options.conventional(arena, argv_given, &message) catch |e| switch (e) {
        error.Usage => return fail(err, "{s}", .{message}),
        error.OutOfMemory => return fail(err, "out of memory", .{}),
    };
    var i: usize = 0;
    var ended = false;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!ended and std.mem.eql(u8, arg, "--")) {
            ended = true;
        } else if (!ended and std.mem.eql(u8, arg, "--threads")) {
            i += 1;
            if (i == argv.len) return fail(err, "--threads wants a count from 1 to 65535", .{});
            count = std.fmt.parseInt(u16, argv[i], 10) catch 0;
            if (count == 0) return fail(err, "--threads wants a count from 1 to 65535, got {s}", .{argv[i]});
        } else if (!ended and std.mem.startsWith(u8, arg, "-")) {
            return fail(err, "unknown option {s}", .{arg});
        } else if (deck != null or arg.len == 0) {
            return fail(err, "characterise takes one deck: " ++ usage_line, .{});
        } else deck = arg;
    }
    const name = deck orelse return fail(err, "characterise takes one deck: " ++ usage_line, .{});
    var strings: @FieldType(gpurify.Loaded, "strings") = .empty;
    var diag: gpurify.LoadDiagnostic = .{};
    const cd = gpurify.loadDeck(arena, io, dir, name, .{ .dbu_per_um = 1000 }, &gpurify.pdks.decks, &strings, &diag) catch |e| {
        try errors.writeLoad(err, e, &diag);
        return 1;
    };
    var choices: std.ArrayList(gpurify.characterise.Choice) = .empty;
    gpurify.characterise.choicesInto(arena, &cd, &choices) catch return fail(err, "out of memory", .{});
    if (choices.items.len == 0) return fail(err, "deck {s}: no `connect conductors` layer has a pex row with a positive thickness and height, so there is nothing to characterise", .{name});
    var text: Writer.Allocating = .init(arena);
    var solve: gpurify.characterise.Diagnostic = .{};
    const device: gpurify.Device = .{ .backend = .cpu, .min_work = .never, .threads = count };
    gpurify.characterise.writeTables(arena, device, &cd, &strings, choices.items, .{}, &text.writer, &solve) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return fail(err, "out of memory", .{}),
        else => return fail(err, "deck {s}: layer {s}: the field solve refused a pattern: {t}", .{ name, strings.resolve(cd.deck.layers.name(solve.layer)), e }),
    };
    try out.writeAll(text.written());
    return 0;
}

// ---- private ----

fn fail(err: *Writer, comptime fmt: []const u8, a: anytype) Writer.Error!u8 {
    try err.print("error: " ++ fmt ++ "\n", a);
    return 1;
}
