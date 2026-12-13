//! The foreign-deck front end (report F10): an unencrypted SVRF (Calibre),
//! PVL (Pegasus) or PXL (IC Validator) rule deck → GPurify deck text,
//! every statement it does not carry named with its file and line. The
//! caller reads the files: `translate` answers the path it needs next
//! until it has them all. In: the deck's files. Out: `Translation`. One
//! spine: lines (preprocessor, includes) → the dialect's reader → rows →
//! lower/root.zig → text the GPurify deck parser accepts. Cites
//! docs/src/reference/deck/svrf.md.
//!
//! Contents:
//! - `pub const Dialect`, `pub const File`, `pub const Code`, `pub const Dec`, `pub const max_files`, `pub const Options`, `pub const Note`,
//!   `pub const Translation`, `pub const Result`
//! - `pub fn translate(arena: Allocator, gpa: Allocator, dialect: Dialect, files: []const File, options: Options) Allocator.Error!Result`
//! - `pub fn refused(notes: []const Note) usize`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lines = @import("lines.zig");
const Program = @import("program.zig").Program;
const lower = @import("lower/root.zig");
const svrf = @import("svrf/root.zig");
const pvl = @import("pvl.zig");
const pxl = @import("pxl.zig");

pub const Code = @import("code.zig").Code;
/// An exact decimal, as `Options.precision` takes it.
pub const Dec = @import("../deck/units.zig").Dec;
pub const Dialect = lines.Dialect;
pub const File = lines.File;
/// The most files one deck may read, includes counted.
pub const max_files = lines.max_files;

/// What the caller adds to the deck's own text.
pub const Options = struct {
    /// Database units per micrometre, for a deck that states none.
    precision: ?Dec = null,
    /// Names defined before the first line, as `#define NAME` would.
    defines: []const []const u8 = &.{},
};

/// A statement the translation does not carry: refused (`E` code) or
/// noted as changing no check (`N` code).
pub const Note = struct { file: []const u8, line: u32, what: []const u8, code: Code };

pub const Translation = struct {
    /// The GPurify deck, or null when none could be written (`notes` says why).
    text: ?[]const u8,
    /// Sorted by file (in the order first read) and line.
    notes: []const Note,
    /// Database units per micrometre the text was written for.
    precision: ?Dec,
};

pub const Result = union(enum) {
    /// Read this path and call again with it appended to `files`, its
    /// text null if it cannot be read.
    need: []const u8,
    done: Translation,
};

/// Translates the deck whose first file is `files[0]`.
pub fn translate(arena: Allocator, gpa: Allocator, dialect: Dialect, files: []const File, options: Options) Allocator.Error!Result {
    assert(files.len >= 1);
    var prog: Program = .{};
    var out: std.ArrayList(lines.Line) = .empty;
    switch (try lines.run(arena, dialect, files, options.defines, &prog, &out)) {
        .need => |path| return .{ .need = path },
        .done => {},
    }
    switch (dialect) {
        .svrf => try svrf.read(arena, out.items, &prog),
        .pvl => try pvl.read(arena, out.items, &prog),
        .pxl => try pxl.read(arena, out.items, &prog),
    }
    const lowered = try lower.lower(arena, gpa, &prog, .{ .precision = options.precision });
    const notes = try arena.alloc(Note, lowered.notes.len);
    const order = try arena.alloc(usize, notes.len);
    for (order, 0..) |*o, k| o.* = k;
    std.mem.sort(usize, order, lowered.notes, struct {
        fn less(ns: []const lower.Note, x: usize, y: usize) bool {
            const a = ns[x];
            const b = ns[y];
            return a.file < b.file or (a.file == b.file and (a.line < b.line or (a.line == b.line and x < y)));
        }
    }.less);
    for (order, notes) |k, *n| {
        const src = lowered.notes[k];
        n.* = .{ .file = files[src.file].name, .line = src.line, .what = src.what, .code = src.code };
    }
    return .{ .done = .{ .text = lowered.text, .notes = notes, .precision = lowered.precision } };
}

/// How many of `notes` refuse a statement (the rest note one).
pub fn refused(notes: []const Note) usize {
    var k: usize = 0;
    for (notes) |n| k += @intFromBool(n.code.refuses());
    assert(k <= notes.len);
    return k;
}

// ---- tests ----

test {
    _ = @import("code.zig");
    _ = @import("program.zig");
    _ = @import("lines.zig");
    _ = @import("lex.zig");
    _ = @import("cursor.zig");
    _ = @import("svrf/expr.zig");
    _ = @import("svrf/root.zig");
    _ = @import("lower/num.zig");
    _ = @import("lower/root.zig");
}
