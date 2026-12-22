//! A Magic technology file → program rows. The file's sections are read
//! in the order Magic needs them: `planes`, `types`, `contact` and
//! `aliases` name the types; one `cifinput` style says what each type
//! reads from the GDS layers (cif.zig); the `drc` section's rules over
//! those types become rules (drc.zig). Every other section is noted or
//! refused by name at its first line. In: one file's text and the `--rd`
//! choices (`cifinput=<style>`, `variant=<drc variant>`, and names for
//! the file's `#ifdef`s). Out: rows
//! appended to a `Program`. Cites docs/src/reference/deck/magic.md.
//!
//! Contents:
//! - `pub const Options`
//! - `pub fn read(arena: Allocator, text: []const u8, prog: *Program, options: Options) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;
const tech_ = @import("tech.zig");
const Tech = tech_.Tech;
const Line = tech_.Line;
const Fail = tech_.Fail;
const cif = @import("cif.zig");
const drc = @import("drc.zig");

/// What the caller gives the reader beyond the text.
pub const Options = struct {
    /// Database units per micrometre of the layouts the deck will read.
    precision: Dec,
    /// `cifinput=<style>` and `variant=<drc variant>` (the first of each
    /// otherwise), and the names `#ifdef` tests (`METAL5`).
    defines: []const []const u8 = &.{},
    file: u16 = 0,
};

/// A section's name and what it holds.
const Named = struct { []const u8, []const u8 };

/// Sections that change no check, and why.
const noted = [_]Named{
    .{ "tech", "the technology's name" },
    .{ "version", "the file's version" },
    .{ "styles", "display styles" },
    .{ "compose", "paint rules for editing" },
    .{ "cifoutput", "GDS output styles" },
    .{ "mzrouter", "router settings" },
    .{ "wiring", "router settings" },
    .{ "router", "router settings" },
    .{ "plowing", "plowing settings" },
    .{ "plot", "plot styles" },
};

/// Sections that hold no DRC rule but are not carried over.
const unlowered = [_]Named{
    .{ "connect", "the connectivity Magic extracts with: a DRC deck holds none" },
    .{ "extract", "device and parasitic extraction: a DRC deck holds none" },
    .{ "lef", "LEF layer names: a DRC deck holds none" },
};

const Section = struct { name: []const u8, line: u32, body: []const Line };

/// Reads the technology file `text` into rows of `prog`.
pub fn read(arena: Allocator, text: []const u8, prog: *Program, options: Options) Allocator.Error!void {
    var stop: ?u32 = null;
    const all = try tech_.lines(arena, text, options.defines, &stop);
    if (stop) |n| return prog.refuse(arena, .{ .file = options.file, .line = n }, "a preprocessor line the reader does not evaluate: no line of the file is read; run open_pdks' preproc.py on it first", .E3809);
    var sections: std.ArrayList(Section) = .empty;
    var i: usize = 0;
    while (i < all.len) : (i += 1) {
        const head = all[i];
        var j = i + 1;
        while (j < all.len and !(all[j].words.len == 1 and eql(all[j].words[0], "end"))) j += 1;
        try sections.append(arena, .{ .name = head.words[0], .line = head.line, .body = all[i + 1 .. j] });
        if (head.words.len > 1 or j == all.len) try prog.refuse(arena, .{ .file = options.file, .line = head.line }, try std.fmt.allocPrint(arena, "section {s}: {s}", .{ head.words[0], if (j == all.len) "no `end`" else "words after its name" }), .E3802);
        i = j;
    }
    var t: Tech = .{ .arena = arena, .prog = prog, .file = options.file, .precision = options.precision, .defines = options.defines };
    const order = [_][]const u8{ "planes", "types", "contact", "aliases", "cifinput", "drc" };
    for (order) |want| for (sections.items) |s| if (eql(s.name, want)) {
        if (eql(want, "drc")) try composed(&t, sections.items);
        try section(&t, s);
    };
    for (sections.items) |s| {
        t.line = s.line;
        if (for (order) |o| {
            if (eql(s.name, o)) break true;
        } else false) continue;
        for (noted) |n| if (eql(s.name, n[0])) try t.note(try std.fmt.allocPrint(arena, "section {s}: {s}", .{ n[0], n[1] }), .N3851);
        for (unlowered) |n| if (eql(s.name, n[0])) try t.note(try std.fmt.allocPrint(arena, "section {s}: {s}", .{ n[0], n[1] }), .E3803);
        const known = for (noted ++ unlowered) |n| {
            if (eql(s.name, n[0])) break true;
        } else false;
        if (!known) try t.note(try std.fmt.allocPrint(arena, "section {s}", .{s.name}), .E3821);
    }
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn section(t: *Tech, s: Section) Allocator.Error!void {
    if (eql(s.name, "cifinput")) return cif.read(t, s.line, s.body);
    if (eql(s.name, "drc")) return drc.read(t, s.line, s.body);
    for (s.body) |l| {
        t.line = l.line;
        const result = if (eql(s.name, "planes"))
            plane(t, l)
        else if (eql(s.name, "types"))
            typeLine(t, l)
        else if (eql(s.name, "contact"))
            contact(t, l)
        else
            alias(t, l);
        result catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try t.note(try std.fmt.allocPrint(t.arena, "{s}: {s}", .{ l.words[0], t.why.what }), t.why.code);
                try spoil(t, s.name, l);
            },
        };
    }
}

/// Loses every name the refused line `l` of section `name` may set.
fn spoil(t: *Tech, name: []const u8, l: Line) Allocator.Error!void {
    if (eql(name, "aliases")) return t.lose(l.words[0]);
    t.types_lost = true;
    for (l.words) |w| {
        var it = std.mem.splitScalar(u8, w, ',');
        while (it.next()) |n| {
            try t.lose(n);
            // A contact joins each of its types: `*type` holds it.
            if (eql(name, "contact")) try t.lose(try std.fmt.allocPrint(t.arena, "*{s}", .{n}));
        }
    }
}

/// `name,alias...`: a plane.
fn plane(t: *Tech, l: Line) Fail!void {
    if (l.words.len != 1) return t.refuse("a plane line of {d} words", .{l.words.len}, .E3802);
    var twice = std.mem.splitScalar(u8, l.words[0], ',');
    while (twice.next()) |n| if (t.planes.contains(n)) return t.refuse("the plane {s} twice", .{n}, .E3811);
    const k: u8 = @intCast(t.planes.count());
    if (k == std.math.maxInt(u8)) return t.refuse("more than 254 planes", .{}, .E3804);
    var it = std.mem.splitScalar(u8, l.words[0], ',');
    while (it.next()) |n| try t.planes.put(t.arena, n, k);
}

/// `compose type a b ...`, once each type's GDS layers are read: a line
/// naming a type not declared makes none.
fn composed(t: *Tech, sections: []const Section) Allocator.Error!void {
    t.composed = try .initEmpty(t.arena, t.type_names.items.len);
    for (sections) |s| if (eql(s.name, "compose")) for (s.body) |l| {
        if (l.words.len < 4 or !eql(l.words[0], "compose")) continue;
        for (l.words[1..], 0..) |w, i| {
            const k = t.types.get(w) orelse break;
            if (i > 0 and t.defs.items[k] == .empty) break;
        } else t.composed.set(t.types.get(l.words[1]).?);
    };
}

/// `plane name,alias...`: a type on a plane (`-plane`: one never painted
/// by hand, read the same).
fn typeLine(t: *Tech, l: Line) Fail!void {
    if (l.words.len != 2) return t.refuse("a type line of {d} words", .{l.words.len}, .E3802);
    const pname = std.mem.trimStart(u8, l.words[0], "-");
    const p = t.planes.get(pname) orelse return t.refuse("the plane {s}", .{pname}, .E3807);
    if (t.type_names.items.len == tech_.max_types) return t.refuse("more than {d} types", .{tech_.max_types}, .E3804);
    const k: u16 = @intCast(t.type_names.items.len);
    var twice = std.mem.splitScalar(u8, l.words[1], ',');
    while (twice.next()) |n| if (t.types.contains(n)) return t.refuse("the type {s} twice", .{n}, .E3811);
    var it = std.mem.splitScalar(u8, l.words[1], ',');
    const first = it.first();
    try t.type_names.append(t.arena, first);
    try t.type_plane.append(t.arena, p);
    try t.residues.append(t.arena, &.{});
    try t.defs.append(t.arena, .empty);
    try t.layer.append(t.arena, null);
    try t.types.put(t.arena, first, k);
    while (it.next()) |n| try t.types.put(t.arena, n, k);
    assert(t.defs.items.len == t.type_names.items.len);
}

/// `contact residue residue...` (or `stackable`, `image`-free forms only).
fn contact(t: *Tech, l: Line) Fail!void {
    if (eql(l.words[0], "stackable")) return;
    if (l.words.len < 3) return t.refuse("a contact of {d} words", .{l.words.len}, .E3802);
    const k = t.types.get(l.words[0]) orelse return t.refuse("the type {s}", .{l.words[0]}, .E3807);
    if (t.residues.items[k].len > 0) return t.refuse("the contact {s} twice", .{l.words[0]}, .E3811);
    const rs = try t.arena.alloc(u16, l.words.len - 1);
    for (l.words[1..], rs) |w, *r| r.* = t.types.get(w) orelse return t.refuse("the type {s}", .{w}, .E3807);
    t.residues.items[k] = rs;
}

/// `name types`: an alias for a type list.
fn alias(t: *Tech, l: Line) Fail!void {
    if (l.words.len != 2) return t.refuse("an alias of {d} words", .{l.words.len}, .E3802);
    const name = l.words[0];
    if (t.aliases.contains(name) or t.types.contains(name)) return t.refuse("the name {s} twice", .{name}, .E3811);
    const set = try t.typeSet(l.words[1]);
    try t.aliases.put(t.arena, l.words[0], set);
}

// ---- tests ----

test {
    _ = @import("tech.zig");
    _ = @import("cif.zig");
    _ = @import("drc.zig");
}
