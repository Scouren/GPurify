//! The foreign-deck front end (reports F09, F10): an unencrypted SVRF
//! (Calibre), PVL (Pegasus) or PXL (IC Validator) rule deck, a KLayout
//! DRC or LVS script, or a Magic technology file → GPurify deck text, every statement it does not
//! carry named with its file and line. The caller reads the files:
//! `translate` answers the path it needs next until it has them all. In:
//! the deck's files. Out: `Translation`. One spine: the dialect's reader
//! (after lines.zig's preprocessor and includes for the three rule-deck
//! languages) → rows → lower/root.zig → text the GPurify deck parser
//! accepts. Cites docs/src/reference/deck/svrf.md,
//! docs/src/reference/deck/klayout.md and docs/src/reference/deck/magic.md.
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
const klayout = @import("klayout/root.zig");
const magic = @import("magic/root.zig");

pub const Code = @import("code.zig").Code;
/// An exact decimal, as `Options.precision` takes it.
pub const Dec = @import("../deck/units.zig").Dec;
/// The language of the deck: the three rule-deck languages, and KLayout's
/// DRC and LVS scripts (Ruby, read as the DSL's call chains), and Magic's
/// technology file (its `cifinput` and `drc` sections).
pub const Dialect = enum(u8) {
    svrf,
    pvl,
    pxl,
    @"klayout-drc",
    @"klayout-lvs",
    magic,
};
pub const File = lines.File;
/// The most files one deck may read, includes counted.
pub const max_files = lines.max_files;

/// What the caller adds to the deck's own text.
pub const Options = struct {
    /// Database units per micrometre, for a deck that states none.
    precision: ?Dec = null,
    /// Names defined before the first line, as `#define NAME` would; for a
    /// KLayout script `name=value`, the global `$name` as `-rd` sets it;
    /// for a Magic file `cifinput=<style>` and `variant=<drc variant>`.
    defines: []const []const u8 = &.{},
    /// SVRF, PVL and PXL: an include or an encrypted block that cannot be
    /// read sets nothing the rest of the deck reads. Not assumed, every
    /// statement that might read what it sets is refused; assumed, the
    /// deck's first lines and the notes say so.
    assume_unread_unrelated: bool = false,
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
    var precision = options.precision;
    switch (dialect) {
        .svrf, .pvl, .pxl => {
            var out: std.ArrayList(lines.Line) = .empty;
            const as: lines.Dialect = switch (dialect) {
                .svrf => .svrf,
                .pvl => .pvl,
                else => .pxl,
            };
            switch (try lines.run(arena, as, files, options.defines, &prog, &out)) {
                .need => |path| return .{ .need = path },
                .done => {},
            }
            // SVRF and PVL read their settings and layers in any order, so
            // unread text reaches the statements before it too; PXL runs in order.
            if (!options.assume_unread_unrelated and as != .pxl and prog.unread.items.len > 0) {
                const u = prog.unread.items[0];
                try prog.lose(arena, u.at, .everything, u.what);
            }
            if (options.assume_unread_unrelated) for (prog.unread.items) |u| {
                try prog.refuse(arena, u.at, try std.fmt.allocPrint(arena, "{s}: not read, assumed to set nothing the rest of the deck reads", .{u.text}), .N3857);
            };
            switch (as) {
                .svrf => try svrf.read(arena, out.items, &prog),
                .pvl => try pvl.read(arena, out.items, &prog),
                .pxl => try pxl.read(arena, out.items, &prog, options.assume_unread_unrelated),
            }
        },
        .@"klayout-drc", .@"klayout-lvs" => {
            // KLayout's own default: a database unit of 1 nm.
            precision = precision orelse Dec{ .m = 1000, .e = 0 };
            if (files[0].text == null) try prog.refuse(arena, .{ .file = 0, .line = 1 }, "the script cannot be read", .E3808);
            const need = try klayout.read(arena, files, &prog, .{ .mode = if (dialect == .@"klayout-drc") .drc else .lvs, .precision = precision.?, .defines = options.defines });
            if (need) |path| return .{ .need = path };
        },
        .magic => {
            // The layouts Magic's own GDS output writes: a database unit of 1 nm.
            precision = precision orelse Dec{ .m = 1000, .e = 0 };
            const text = files[0].text orelse "";
            if (files[0].text == null) try prog.refuse(arena, .{ .file = 0, .line = 1 }, "the technology file cannot be read", .E3808);
            try magic.read(arena, text, &prog, .{ .precision = precision.?, .defines = options.defines });
        },
    }
    const lowered = try lower.lower(arena, gpa, &prog, .{ .precision = precision, .assumed = if (options.assume_unread_unrelated) prog.unread.items else &.{} });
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

/// How many of `notes` say a statement is not fully translated: refused, or
/// a rule written that can report fewer places (the rest note one).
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
    _ = @import("svrf/taint.zig");
    _ = @import("lower/num.zig");
    _ = @import("lower/root.zig");
    _ = @import("klayout/root.zig");
    _ = @import("klayout/include.zig");
    _ = @import("klayout/lex.zig");
    _ = @import("klayout/blocks.zig");
    _ = @import("klayout/taint.zig");
    _ = @import("klayout/state.zig");
    _ = @import("klayout/eval.zig");
    _ = @import("klayout/layer.zig");
    _ = @import("klayout/lvs.zig");
    _ = @import("magic/root.zig");
}
