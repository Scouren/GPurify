//! `--help`, `-h` and `--version`: argv → whether it asks for help or the
//! version, and the text that answers, written from the option table
//! (options.zig), so the help cannot name an option the parser refuses or
//! miss one it takes. Help goes to stdout with exit 0, before anything else
//! on the command line is read.
//!
//! Contents:
//! - `pub const Request = union(enum) { top, command: Command, version }`
//! - `pub fn requestOf(argv: []const []const u8) ?Request`
//! - `pub fn write(w: *std.Io.Writer, request: Request, version: []const u8) std.Io.Writer.Error!void`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const options = @import("options.zig");
const Command = options.Command;
const Flag = options.Flag;

/// What a command line asked to be told.
pub const Request = union(enum) {
    /// Every command, one line each.
    top,
    /// One command's synopsis and options.
    command: Command,
    /// The version the build carries.
    version,
};

/// The longest left column an option prints: its spelling, a space, its
/// placeholder.
const max_left = 64;

/// The request argv makes, or null for a run: `--help` or `-h` first, or
/// after a known command (before `--`), asks for help; `--version` first
/// asks for the version. Help after an unknown command is the parser's to
/// refuse.
pub fn requestOf(argv: []const []const u8) ?Request {
    if (argv.len == 0) return null;
    if (isHelp(argv[0])) return .top;
    if (std.mem.eql(u8, argv[0], "--version")) return .version;
    const command = std.meta.stringToEnum(Command, argv[0]) orelse return null;
    for (argv[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--")) return null;
        if (isHelp(arg)) return .{ .command = command };
    }
    return null;
}

/// The help text, or `gpurify <version>`, each line ending in a newline.
pub fn write(w: *Writer, request: Request, version: []const u8) Writer.Error!void {
    switch (request) {
        .version => try w.print("gpurify {s}\n", .{version}),
        .top => {
            try w.writeAll("usage: gpurify <command> [arguments] [options]\n\ncommands:\n");
            for (std.enums.values(Command)) |c| try w.print("  {s:<9} {s}\n", .{ @tagName(c), options.commands.get(c).about });
            try w.writeAll("\nRun gpurify <command> --help for a command's options, gpurify --version for the version.\n");
        },
        .command => |c| {
            const about = options.commands.get(c);
            try w.print("usage: gpurify {s}\n\n{s}\n\noptions:\n", .{ about.usage, about.about });
            var listed: u32 = 0;
            for (std.enums.values(Flag)) |f| {
                const row = options.rows.get(f);
                if (!row.takes.contains(c)) continue;
                // A switch has no value; every other option shows its placeholder.
                var left: [max_left]u8 = undefined;
                const shown = std.fmt.bufPrint(&left, "{s}{s}{s}", .{ options.spelling(f), if (row.value != null) " " else "", row.value orelse "" }) catch unreachable; // the table's longest fits
                try w.print("  {s:<36} {s}\n", .{ shown, row.help });
                listed += 1;
            }
            assert(listed > 0); // every command takes --help
            try w.writeAll("\nAn option's value follows it (--deck sky130) or an = (--deck=sky130); -- ends the options.\n");
        },
    }
}

// ---- private ----

fn isHelp(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
}

// ---- tests ----

test "help is asked for first or after a command, and never after --" {
    // Oracle: construct-from-answer, against docs/src/reference/cli.md
    // (Help and version): each line's request is the one the page states.
    const cases = [_]struct { []const []const u8, ?Request }{
        .{ &.{"--help"}, .top },
        .{ &.{"-h"}, .top },
        .{ &.{"--version"}, .version },
        .{ &.{ "drc", "t.gds", "--help" }, .{ .command = .drc } },
        .{ &.{ "deck", "-h" }, .{ .command = .deck } },
        .{ &.{ "compare", "a", "b", "--help" }, .{ .command = .compare } },
        .{ &.{ "drc", "--", "--help" }, null },
        .{ &.{ "dcr", "--help" }, null },
        .{ &.{ "drc", "t.gds", "--deck", "d" }, null },
        .{ &.{}, null },
    };
    for (cases) |c| try std.testing.expectEqualDeep(c[1], requestOf(c[0]));
}
