//! A Magic technology file's shared state: its lines as words, its
//! planes and types, contacts and aliases, and the type lists rules name
//! (`a,b`, `*a`, `a/plane`, `~(a,b)/plane`) read as sets of types. In: the
//! file's text. Out: `Line`s, and `Tech` filled by `root.zig`'s passes.
//! Cites docs/src/reference/deck/magic.md.
//!
//! Contents:
//! - `pub const Line`, `pub fn lines(arena: Allocator, text: []const u8, defines: []const []const u8) Allocator.Error![]Line`
//! - `pub const Set`, `pub const Def`, `pub const Fail`, `pub const max_types`
//! - `pub const Tech = struct`, `Tech.refuse`, `Tech.note`, `Tech.where`, `Tech.fresh`, `Tech.lose`, `Tech.typeSet`, `Tech.samePlane`, `Tech.onPlane`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const NodeId = program.NodeId;
const StrId = program.StrId;
const Where = program.Where;
const Code = @import("../code.zig").Code;
const Dec = @import("../../deck/units.zig").Dec;

/// One statement: its first line and its words, a quoted string one word
/// without its quotes. Continuation lines (`\` at the end) are joined.
pub const Line = struct { line: u32, words: []const []const u8 };

/// A set of types, one bit per type index.
pub const Set = std.DynamicBitSetUnmanaged;

/// What a type or CIF layer reads from the layout: nothing, a layer
/// expression, or a refusal naming why.
pub const Def = union(enum) { empty, node: NodeId, refused: []const u8 };

/// A refusal: `Tech.why` holds the statement's reason and code.
pub const Fail = error{Refused} || Allocator.Error;

/// The most types a technology file may declare.
pub const max_types = 4096;

/// What every pass reads and writes.
pub const Tech = struct {
    arena: Allocator,
    prog: *Program,
    file: u16 = 0,
    line: u32 = 1,
    /// Database units per micrometre.
    precision: Dec,
    defines: []const []const u8 = &.{},
    planes: std.StringHashMapUnmanaged(u8) = .empty,
    /// Every type's names, its first the one rules print.
    type_names: std.ArrayList([]const u8) = .empty,
    type_plane: std.ArrayList(u8) = .empty,
    types: std.StringHashMapUnmanaged(u16) = .empty,
    /// Per type: the types a contact joins (empty for a plain type).
    residues: std.ArrayList([]const u16) = .empty,
    /// Per type: whether Magic makes it where it paints two others, both
    /// with a GDS layer, over each other.
    composed: std.DynamicBitSetUnmanaged = .{},
    aliases: std.StringHashMapUnmanaged(Set) = .empty,
    /// Names (`met1`, `*met1`) a refused line may set, or two lines do: no
    /// list may read them.
    lost: std.StringHashMapUnmanaged(void) = .empty,
    /// A plane, a type or a contact was refused: which types are "every
    /// other" or lie on a plane is not known.
    types_lost: bool = false,
    /// Per type: what the chosen `cifinput` style reads into it.
    defs: std.ArrayList(Def) = .empty,
    /// Per type: its derived layer, once a rule names it.
    layer: std.ArrayList(?StrId) = .empty,
    /// Per plane: the layer all its types cover, once an `overhang` reads it.
    covered: std.AutoHashMapUnmanaged(u8, NodeId) = .empty,
    /// Micrometres per Magic unit, from the `cifinput` style's `scalefactor`.
    lambda: ?Dec = null,
    taken: std.StringHashMapUnmanaged(void) = .empty,
    rules: std.StringHashMapUnmanaged(u32) = .empty,
    why: struct { what: []const u8, code: Code } = .{ .what = "", .code = .E3802 },

    pub fn refuse(t: *Tech, comptime fmt: []const u8, args: anytype, code: Code) Fail {
        assert(code.refuses());
        t.why = .{ .what = try std.fmt.allocPrint(t.arena, fmt, args), .code = code };
        return error.Refused;
    }

    /// Appends a `not_lowered` row for the statement at `t.line`.
    pub fn note(t: *Tech, what: []const u8, code: Code) Allocator.Error!void {
        try t.prog.refuse(t.arena, t.where(), what, code);
    }

    pub fn where(t: *const Tech) Where {
        assert(t.line > 0);
        return .{ .file = t.file, .line = t.line };
    }

    /// A layer name built from `base` that no row declares yet.
    pub fn fresh(t: *Tech, base: []const u8) Allocator.Error!StrId {
        var name = base;
        var k: u32 = 2;
        while (t.taken.contains(name)) : (k += 1) {
            assert(k < 1 << 20);
            name = try std.fmt.allocPrint(t.arena, "{s}_{d}", .{ base, k });
        }
        try t.taken.put(t.arena, name, {});
        return t.prog.intern(t.arena, name);
    }

    /// Refuses every later use of `name`.
    pub fn lose(t: *Tech, name: []const u8) Allocator.Error!void {
        try t.lost.put(t.arena, name, {});
        assert(t.lost.contains(name));
    }

    /// The set of types `list` names: comma-separated items, each a type
    /// or alias name, `*name` (with every contact joining it), `name/plane`,
    /// `~(items)` or `~(items)/plane` (every other type, on that plane).
    pub fn typeSet(t: *Tech, list: []const u8) Fail!Set {
        var out = try Set.initEmpty(t.arena, t.type_names.items.len);
        var depth: u32 = 0;
        var start: usize = 0;
        for (list, 0..) |c, i| {
            if (c == '(') depth += 1;
            if (c == ')') depth -|= 1;
            if (c == ',' and depth == 0) {
                try t.item(list[start..i], &out);
                start = i + 1;
            }
        }
        try t.item(list[start..], &out);
        return out;
    }

    /// The first plane that holds an image of every type of `set`, or null.
    pub fn samePlane(t: *const Tech, set: Set) ?u8 {
        assert(set.bit_length == t.type_names.items.len);
        for (0..t.planes.count()) |p| {
            var it = set.iterator(.{});
            while (it.next()) |k| {
                if (!t.onPlane(@intCast(k), @intCast(p))) break;
            } else return @intCast(p);
        }
        return null;
    }

    /// Whether type `k` has an image on plane `p`: its own plane, or a
    /// plane one of its residues lies on.
    pub fn onPlane(t: *const Tech, k: u16, p: u8) bool {
        if (t.type_plane.items[k] == p) return true;
        for (t.residues.items[k]) |r| if (t.type_plane.items[r] == p) return true;
        return false;
    }

    // ---- private ----

    fn item(t: *Tech, text: []const u8, out: *Set) Fail!void {
        if (text.len == 0) return t.refuse("an empty item in the type list", .{}, .E3802);
        var body = text;
        var plane: ?u8 = null;
        if (std.mem.lastIndexOfScalar(u8, body, '/')) |s| {
            const close = std.mem.lastIndexOfScalar(u8, body, ')') orelse 0;
            if (close <= s) {
                plane = t.planes.get(body[s + 1 ..]) orelse return t.refuse("the plane {s}", .{body[s + 1 ..]}, .E3807);
                body = body[0..s];
            }
        }
        const negate = body.len > 0 and body[0] == '~';
        if (t.types_lost and (negate or plane != null)) return t.refuse("{s}: the types it picks from, one of them refused", .{text}, .E3807);
        if (negate) body = body[1..];
        var set = if (body.len > 1 and body[0] == '(' and body[body.len - 1] == ')')
            try t.typeSet(body[1 .. body.len - 1])
        else
            try t.named(body);
        if (negate) set.toggleAll();
        if (plane) |p| for (0..set.bit_length) |k| {
            if (set.isSet(k) and !t.onPlane(@intCast(k), p)) set.unset(k);
        };
        out.setUnion(set);
    }

    /// One name: a type, an alias, or `*type`.
    fn named(t: *Tech, name: []const u8) Fail!Set {
        if (std.mem.eql(u8, name, "0") or std.mem.eql(u8, name, "space")) return t.refuse("the space type", .{}, .E3804);
        if (t.lost.contains(name)) return t.refuse("{s}, which a refused line or more than one line sets", .{name}, .E3807);
        if (t.aliases.get(name)) |s| return s.clone(t.arena);
        var set = try Set.initEmpty(t.arena, t.type_names.items.len);
        const star = name.len > 1 and name[0] == '*';
        const base = if (star) name[1..] else name;
        if (star and t.lost.contains(base)) return t.refuse("{s}, which a refused line or more than one line sets", .{base}, .E3807);
        const k = t.types.get(base) orelse if (star) (if (t.aliases.get(base)) |s| {
            // `*alias`: each of its types with its contacts.
            var all = try Set.initEmpty(t.arena, t.type_names.items.len);
            var it = s.iterator(.{});
            while (it.next()) |j| all.setUnion(try t.named(try std.fmt.allocPrint(t.arena, "*{s}", .{t.type_names.items[j]})));
            return all;
        } else return t.refuse("the type {s}", .{base}, .E3807)) else return t.refuse("the type {s}", .{base}, .E3807);
        set.set(k);
        if (star) for (t.residues.items, 0..) |rs, c| {
            if (std.mem.indexOfScalar(u16, rs, k) != null) set.set(c);
        };
        return set;
    }
};

/// The deepest `#ifdef` nesting read.
const max_if_depth = 64;

/// One the reader does not evaluate: `open` starts a block, `elseif` is
/// another branch of one, `other` stands alone.
const Directive = struct { kind: enum { ifdef, ifndef, @"else", endif, define, undef, open, elseif, other }, name: []const u8 };

/// The statements of `text`: `#` comment lines dropped, `\\` continuations
/// joined, words split at blanks, a `"..."` string one word. The
/// preprocessor lines open_pdks writes its sources with (`#ifdef NAME`,
/// `#ifndef`, `#else`, `#endif`, `#define NAME`, `#undef`, a name in
/// brackets the name itself) are obeyed as its `preproc.py` obeys them,
/// `defines` (`NAME` or `NAME=value`) defined before the first line. At
/// one it does not evaluate (`#if`, `#include`, a `#define` with a value)
/// no line of the file can be trusted: its number goes to `stop`.
pub fn lines(arena: Allocator, text: []const u8, defines: []const []const u8, stop: *?u32) Allocator.Error![]Line {
    stop.* = null;
    var out: std.ArrayList(Line) = .empty;
    var words: std.ArrayList([]const u8) = .empty;
    var defined: std.StringHashMapUnmanaged(void) = .empty;
    for (defines) |d| try defined.put(arena, std.mem.sliceTo(d, '='), {});
    // Per open `#if`: whether its lines are read, and whether its first branch was.
    var stack: [max_if_depth]struct { on: bool, taken: bool } = undefined;
    var depth: u32 = 0;
    var first: u32 = 0;
    var n: u32 = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        n += 1;
        const on = depth == 0 or stack[depth - 1].on;
        if (directive(raw)) |d| {
            const opens = d.kind == .ifdef or d.kind == .ifndef or d.kind == .open;
            const unread = switch (d.kind) {
                .open, .other => on,
                // Its condition counts where no branch before it was read.
                .elseif => depth == 0 or ((depth == 1 or stack[depth - 2].on) and !stack[depth - 1].taken),
                else => false,
            };
            if (unread or (opens and depth == max_if_depth)) {
                stop.* = n;
                return &.{};
            }
            switch (d.kind) {
                .other => {},
                // Inside a branch not read: a block of its own, none of it read.
                .open => if (depth < max_if_depth) {
                    stack[depth] = .{ .on = false, .taken = true };
                    depth += 1;
                },
                .elseif => if (depth > 0) {
                    stack[depth - 1].on = false;
                },
                .ifdef, .ifndef => if (depth < max_if_depth) {
                    const has = defined.contains(d.name);
                    const take = on and (has == (d.kind == .ifdef));
                    stack[depth] = .{ .on = take, .taken = take };
                    depth += 1;
                },
                .@"else" => if (depth > 0) {
                    const outer = depth == 1 or stack[depth - 2].on;
                    stack[depth - 1].on = outer and !stack[depth - 1].taken;
                },
                .endif => depth -|= 1,
                .define => if (on) try defined.put(arena, d.name, {}),
                .undef => if (on) {
                    _ = defined.remove(d.name);
                },
            }
            continue;
        }
        if (!on) continue;
        var l = std.mem.trimEnd(u8, raw, " \t\r");
        const more = l.len > 0 and l[l.len - 1] == '\\';
        if (more) l = l[0 .. l.len - 1];
        const body = std.mem.trimStart(u8, l, " \t");
        if (words.items.len == 0) first = n;
        if (body.len > 0 and body[0] != '#') try split(arena, body, &words);
        if (more) continue;
        if (words.items.len > 0) try out.append(arena, .{ .line = first, .words = try words.toOwnedSlice(arena) });
    }
    if (words.items.len > 0) try out.append(arena, .{ .line = first, .words = try words.toOwnedSlice(arena) });
    assert(depth <= max_if_depth);
    return out.items;
}

// ---- private ----

/// The preprocessor line `raw` is, if it is one.
fn directive(raw: []const u8) ?Directive {
    const l = std.mem.trimStart(u8, raw, " \t");
    if (l.len < 2 or l[0] != '#' or l[1] == ' ' or l[1] == '\t') return null;
    var f = std.mem.tokenizeAny(u8, l[1..], " \t\r");
    const word = f.next() orelse return null;
    if (std.mem.eql(u8, word, "if")) return .{ .kind = .open, .name = "" };
    if (std.mem.eql(u8, word, "elif") or std.mem.eql(u8, word, "elseif")) return .{ .kind = .elseif, .name = "" };
    if (std.mem.eql(u8, word, "include")) return .{ .kind = .other, .name = "" };
    const kind = std.meta.stringToEnum(enum { ifdef, ifndef, @"else", endif, define, undef }, word) orelse return null;
    // `#endif (NAME)` is only a remark.
    if (kind == .@"else" or kind == .endif) return .{ .kind = if (kind == .endif) .endif else .@"else", .name = "" };
    var name = f.next() orelse "";
    // Any other word, or a sign in this one: a condition over names, or a
    // value every later line reads in the name's place.
    var one = f.next() == null;
    const block = kind == .ifdef or kind == .ifndef;
    if (block) while (name.len > 2 and name[0] == '(' and name[name.len - 1] == ')') {
        name = name[1 .. name.len - 1];
    };
    for (name) |c| one = one and (std.ascii.isAlphanumeric(c) or c == '_');
    if (!one or name.len == 0) return .{ .kind = if (block) .open else .other, .name = "" };
    return .{ .kind = switch (kind) {
        .ifdef => .ifdef,
        .ifndef => .ifndef,
        .define => .define,
        .undef => .undef,
        .@"else", .endif => unreachable,
    }, .name = name };
}

fn split(arena: Allocator, body: []const u8, words: *std.ArrayList([]const u8)) Allocator.Error!void {
    var i: usize = 0;
    while (i < body.len) {
        while (i < body.len and (body[i] == ' ' or body[i] == '\t')) i += 1;
        if (i == body.len) break;
        if (body[i] == '"') {
            const end = std.mem.indexOfScalarPos(u8, body, i + 1, '"') orelse body.len;
            try words.append(arena, body[i + 1 .. end]);
            i = @min(end + 1, body.len);
            continue;
        }
        const s = i;
        while (i < body.len and body[i] != ' ' and body[i] != '\t') i += 1;
        try words.append(arena, body[s..i]);
    }
}

// ---- tests ----

test "continuation lines join and a quoted reason is one word" {
    // Oracle: hand-derived from Magic's tech file format: `\` continues a
    // statement, `#` starts a comment line, a reason is in double quotes.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var stop: ?u32 = null;
    const ls = try lines(arena.allocator(), "# c\n width m1 3 \\\n \"Metal1 width < 3 (7.1)\"\n\nend\n", &.{}, &stop);
    try std.testing.expectEqual(@as(usize, 2), ls.len);
    try std.testing.expectEqual(@as(u32, 2), ls[0].line);
    try std.testing.expectEqualStrings("Metal1 width < 3 (7.1)", ls[0].words[3]);
    try std.testing.expectEqualStrings("end", ls[1].words[0]);
}

test "an #ifdef reads its branch only when the name is defined, #else the other" {
    // Oracle: hand-derived from the C preprocessor's rules, which
    // open_pdks' preproc.py follows: A is defined, B is not, and
    // `#define B` inside the taken branch defines it for what follows.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "#ifdef A\na1\n#ifdef B\nb1\n#else (!B)\nb2\n#endif\n#define B\n#else\na2\n#endif\n#ifndef B\nb3\n#endif (B)\n#ifdef B\nb4\n#endif\n";
    var stop: ?u32 = null;
    const ls = try lines(arena.allocator(), text, &.{"A=1"}, &stop);
    var got: std.ArrayList(u8) = .empty;
    for (ls) |l| try got.appendSlice(arena.allocator(), l.words[0]);
    try std.testing.expectEqualStrings("a1b2b4", got.items);
    // One it does not evaluate where lines are read ends the reading; `# if`
    // is a remark.
    for ([_][]const u8{ "a\n # if it\n #if A == 1\nb\n", "a\n\n#ifdef A || B\n", "a\n\n#define W 3\n", "a\n\n#include x\n", "#ifdef A\na\n#elseif B\nb\n#endif\n", "a\n\n#ifndef !A\n", "a\n\n#ifdef A||B\n" }) |t| {
        try std.testing.expectEqual(@as(usize, 0), (try lines(arena.allocator(), t, &.{}, &stop)).len);
        try std.testing.expectEqual(@as(?u32, 3), stop);
    }
    // In a branch not read it is a block of its own: `c` is still in `C`'s.
    const kept = try lines(arena.allocator(), "#ifdef C\n#if A == 1\nb\n#endif\nc\n#endif\nd\n", &.{}, &stop);
    try std.testing.expectEqual(null, stop);
    try std.testing.expectEqual(@as(usize, 1), kept.len);
    try std.testing.expectEqualStrings("d", kept[0].words[0]);
}

test "a condition in brackets is the name in them, as preproc.py solves it" {
    // Oracle: open_pdks' preproc.py (`solve_statement` replaces `(X)` by X)
    // on sky130.tech's own line `#ifdef (METAL5)`, which holds every
    // `cifinput` layer of metal4, via4 and metal5.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "#ifdef (METAL5)\nm4\n#endif (METAL5)\n#ifndef (MIM)\nplain\n#endif\n#ifdef METAL5 \nm5\n#elseif X\nx\n#endif\n";
    var stop: ?u32 = null;
    const ls = try lines(arena.allocator(), text, &.{ "METAL5", "MIM" }, &stop);
    try std.testing.expectEqual(null, stop);
    try std.testing.expectEqual(@as(usize, 2), ls.len);
    try std.testing.expectEqualStrings("m4", ls[0].words[0]);
    try std.testing.expectEqualStrings("m5", ls[1].words[0]);
}
