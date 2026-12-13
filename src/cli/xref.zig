//! `gpurify lvs --xref <file> [--xref-net <net>].. [--xref-device <name>]..
//! [--xref-shapes <net>].. [--format text|json]`: the cross-probe without a
//! GUI (gap report L32, catalog LVS-083). Reads a `.lvsdb` (or a `.l2n`,
//! which answers `--xref-shapes` alone) and answers from it, running
//! nothing: no layout, deck or reference is read. In: the command line
//! after `lvs`. Out: the answers on stdout; exit 1 when a name is not in
//! the database, or on a refusal.
//!
//! Contents:
//! - `pub fn asked(argv: []const []const u8) bool`
//! - `pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv: []const []const u8, out: *std.Io.Writer, err: *std.Io.Writer) error{ OutOfMemory, WriteFailed }!u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const gpurify = @import("gpurify");
const xref = gpurify.xref;
const options = @import("options.zig");

/// The largest database read: a design a hundred times the largest
/// fixture's shape count still fits.
const max_bytes = 1 << 30;

/// Whether `argv` (after the subcommand) asks the query: `--xref` or
/// `--xref=` before any `--`.
pub fn asked(argv: []const []const u8) bool {
    for (argv) |token| {
        if (std.mem.eql(u8, token, "--")) return false;
        if (std.mem.eql(u8, token, "--xref") or std.mem.startsWith(u8, token, "--xref=")) return true;
    }
    return false;
}

/// Answers the query `argv` (after `lvs`) asks; returns the exit code.
pub fn run(arena: Allocator, io: std.Io, dir: std.Io.Dir, argv_given: []const []const u8, out: *Writer, err: *Writer) error{ OutOfMemory, WriteFailed }!u8 {
    assert(asked(argv_given));
    var message: []const u8 = "";
    const argv = options.conventional(arena, argv_given, &message) catch |e| switch (e) {
        error.Usage => return refuse(err, "{s}", .{message}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var path: ?[]const u8 = null;
    var json = false;
    var nets: std.ArrayList([]const u8) = .empty;
    var devices: std.ArrayList([]const u8) = .empty;
    var shapes: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const f = options.flagOf(argv[i]) orelse return refuse(err, "the --xref query reads the database alone and takes only --xref-net, --xref-device, --xref-shapes and --format; {s} is about a run", .{argv[i]});
        const takes = f == .xref or f == .@"xref-net" or f == .@"xref-device" or f == .@"xref-shapes" or f == .format;
        if (!takes) return refuse(err, "the --xref query reads the database alone and takes only --xref-net, --xref-device, --xref-shapes and --format; {s} is about a run", .{argv[i]});
        i += 1;
        if (i == argv.len or argv[i].len == 0) return refuse(err, "{s} wants a value", .{options.spelling(f)});
        const v = argv[i];
        switch (f) {
            .xref => path = v,
            .@"xref-net" => try nets.append(arena, v),
            .@"xref-device" => try devices.append(arena, v),
            .@"xref-shapes" => try shapes.append(arena, v),
            .format => json = if (std.mem.eql(u8, v, "json")) true else if (std.mem.eql(u8, v, "text")) false else return refuse(err, "the --xref query writes --format text or json, not {s}", .{v}),
            else => unreachable,
        }
    }
    const file = path.?;
    if (nets.items.len + devices.items.len + shapes.items.len == 0) return refuse(err, "--xref {s}: ask it something: --xref-net <net>, --xref-device <name> or --xref-shapes <net>", .{file});
    const text = dir.readFileAlloc(io, file, arena, .limited(max_bytes)) catch |e| return refuse(err, "{s}: {t}", .{ file, e });
    const db = xref.read.read(arena, text) catch |e| switch (e) {
        error.Malformed => return refuse(err, "{s} is not a KLayout .lvsdb or .l2n database as gpurify writes them", .{file}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    const pairs_asked = nets.items.len + devices.items.len > 0;
    if (pairs_asked and !db.lvsdb) return refuse(err, "{s} is an .l2n: it holds the layout alone, so it answers --xref-shapes and not --xref-net or --xref-device; write an .lvsdb with --lvsdb", .{file});
    const q: xref.query.Asked = .{ .nets = nets.items, .devices = devices.items, .shapes = shapes.items };
    const missing = if (json) try xref.query.writeJson(out, &db, q) else try xref.query.writeText(out, &db, q);
    return @intFromBool(missing > 0);
}

// ---- private ----

fn refuse(err: *Writer, comptime fmt: []const u8, a: anytype) error{WriteFailed}!u8 {
    try err.print("error: " ++ fmt ++ "\n", a);
    return 1;
}
