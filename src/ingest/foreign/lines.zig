//! A foreign deck's files → its logical lines: comments blanked, the
//! preprocessor applied (`#define`, `#undef`, `#ifdef`, `#ifndef`, `#else`,
//! `#endif`), every include spliced where it stands, each line keeping its
//! file and line number. The caller reads the files (a request loop: `run`
//! answers the path it needs next). A directive the front end cannot
//! evaluate (`#if` over an expression), an encrypted block, an include that
//! cannot be read and an unknown directive are `not_lowered` rows of the
//! program, never skipped in silence, and the text of a block or an include
//! not read is a row of `Program.unread`; the lines of a branch it cannot
//! evaluate are handed on as not read, for what they could set. Cites
//! docs/src/reference/deck/svrf.md (Preprocessor and includes).
//!
//! Contents:
//! - `pub const Dialect`, `pub const File`, `pub const Line`, `pub const max_depth`, `pub const max_files`
//! - `pub const Result = union(enum)`
//! - `pub fn run(arena: Allocator, dialect: Dialect, files: []const File, defines: []const []const u8, prog: *Program, out: *std.ArrayList(Line)) Allocator.Error!Result`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("program.zig");
const Program = program.Program;
const Where = program.Where;
const Code = @import("code.zig").Code;

/// The rule languages the front end reads.
pub const Dialect = enum(u8) {
    /// Calibre SVRF: keywords in any case, `INCLUDE path` a statement.
    svrf,
    /// Pegasus PVL: `include "path"` a statement.
    pvl,
    /// IC Validator PXL: C-preprocessed, `#include` only.
    pxl,
};

/// One file of a deck: the path as its includer names it, joined to the
/// includer's directory, and its text, or null when it could not be read.
pub const File = struct { name: []const u8, text: ?[]const u8 };

/// One logical line: its file (index into the files) and 1-based line
/// number. Not `read`: in a branch whose condition the front end cannot
/// evaluate, so it states nothing, and what it could set is refused.
pub const Line = struct { file: u16, line: u32, text: []const u8, read: bool = true };

/// How many includes deep a chain may go.
pub const max_depth = 16;
/// How many files one deck may read.
pub const max_files = 256;
/// What `run` needs: every line read, or the path of a file to read first.
pub const Result = union(enum) {
    done,
    /// Read this path (relative to the working directory, as the deck file's
    /// own name is) and call `run` again with it appended to the files.
    need: []const u8,
};

/// How deep conditionals may nest.
const max_nesting = 64;

/// Whether lines are read: yes, no, or the front end cannot tell.
const Reading = enum { yes, no, maybe };

/// One open conditional: the state of its lines and of those around it,
/// whether a branch was taken, and whether one could not be evaluated.
const Cond = struct { reading: Reading, taken: bool, outer: Reading, unsure: bool };

const State = struct {
    arena: Allocator,
    dialect: Dialect,
    files: []const File,
    prog: *Program,
    out: *std.ArrayList(Line),
    defined: std.StringHashMapUnmanaged(void) = .empty,
    /// Names a line not read may define or undefine; `opaque_text`: a file
    /// or block could not be read, so any name not defined may be.
    unsure: std.StringHashMapUnmanaged(void) = .empty,
    opaque_text: bool = false,
    /// The files on the current include chain, outermost first.
    chain: [max_depth + 1]u16 = undefined,

    /// Reads file `index` at include depth `depth`, its lines in the state
    /// `around` the include; a path to read first, or null.
    fn file(s: *State, index: u16, depth: u8, around: Reading) Allocator.Error!?[]const u8 {
        assert(depth <= max_depth);
        s.chain[depth] = index;
        const text = try blankComments(s.arena, s.files[index].text.?);
        var conds: [max_nesting]Cond = undefined;
        var depth_c: u8 = 0;
        var reading = around;
        var crypt = false;
        var it = std.mem.splitScalar(u8, text, '\n');
        var number: u32 = 0;
        while (it.next()) |raw| {
            number += 1;
            const at: Where = .{ .file = index, .line = number };
            const line = std.mem.trim(u8, raw, " \t\r");
            if (crypt) {
                if (directive(line, "endcrypt") or directive(line, "endencrypt")) crypt = false;
                continue;
            }
            if (line.len > 0 and line[0] == '#') {
                var words = std.mem.tokenizeAny(u8, line[1..], " \t");
                const word = words.next() orelse "";
                const arg = words.next() orelse "";
                if (eqlAny(word, &.{ "ifdef", "ifndef", "if" })) {
                    if (depth_c == max_nesting) {
                        // The rest of the file is not read.
                        return s.unreadable(at, "#if nested too deep", .E3812);
                    }
                    const evaluable = !std.ascii.eqlIgnoreCase(word, "if") and words.next() == null and arg.len > 0 and std.mem.indexOfAny(u8, arg, "()!|&") == null;
                    const holds = if (evaluable) s.isDefined(arg) else null;
                    if (holds == null and reading == .yes) try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s} {s}", .{ word, std.mem.trim(u8, line[1 + word.len ..], " \t") }), .E3809);
                    const taken = if (holds) |h| h == std.ascii.eqlIgnoreCase(word, "ifdef") else false;
                    conds[depth_c] = .{ .reading = if (reading != .yes) reading else if (holds == null) .maybe else if (taken) .yes else .no, .taken = taken, .outer = reading, .unsure = holds == null };
                    reading = conds[depth_c].reading;
                    depth_c += 1;
                } else if (eqlAny(word, &.{ "else", "elif", "elseif", "elsif", "elsifdef", "elifdef" })) {
                    if (depth_c == 0) {
                        try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3802);
                        continue;
                    }
                    const c = &conds[depth_c - 1];
                    const last = std.ascii.eqlIgnoreCase(word, "else");
                    if (c.outer == .yes and !c.unsure) {
                        // A second condition is not evaluated: from it on, any branch may be read.
                        c.unsure = !last and !c.taken;
                        c.reading = if (c.taken) .no else if (last) .yes else .maybe;
                        if (c.unsure) try s.prog.refuse(s.arena, at, line, .E3809);
                        if (last) c.taken = true;
                    }
                    reading = c.reading;
                } else if (std.ascii.eqlIgnoreCase(word, "endif")) {
                    if (depth_c == 0) {
                        try s.prog.refuse(s.arena, at, "#endif", .E3802);
                        continue;
                    }
                    depth_c -= 1;
                    reading = conds[depth_c].outer;
                } else if (reading == .no) {
                    continue;
                } else if (eqlAny(word, &.{ "define", "undef", "undefine" })) {
                    if (arg.len == 0) {
                        try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3802);
                    } else try s.define(arg, at, std.ascii.eqlIgnoreCase(word, "define"), reading == .yes);
                } else if (eqlAny(word, &.{ "encrypt", "decrypt" })) {
                    _ = try s.unreadable(at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3810);
                    crypt = true;
                } else if (std.ascii.eqlIgnoreCase(word, "include")) {
                    if (try s.include(line[1 + word.len ..], at, depth, reading)) |need| return need;
                } else if (reading == .yes) {
                    try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3803);
                }
                continue;
            }
            if (reading == .no) continue;
            if (s.dialect != .pxl) {
                var words = std.mem.tokenizeAny(u8, line, " \t;");
                const first = words.next() orelse "";
                const is_include = if (s.dialect == .svrf) std.ascii.eqlIgnoreCase(first, "include") else std.mem.eql(u8, first, "include");
                if (is_include) {
                    if (try s.include(line[first.len..], at, depth, reading)) |need| return need;
                    continue;
                }
            }
            if (line.len > 0) try s.out.append(s.arena, .{ .file = index, .line = number, .text = line, .read = reading == .yes });
        }
        if (depth_c > 0) try s.prog.refuse(s.arena, .{ .file = index, .line = number }, "#if without #endif", .E3802);
        if (crypt) try s.prog.refuse(s.arena, .{ .file = index, .line = number }, "encrypted block without its end", .E3810);
        return null;
    }

    /// Whether `name` is defined; null when a line not read may say.
    fn isDefined(s: *const State, name: []const u8) ?bool {
        if (s.unsure.contains(name)) return null;
        if (s.defined.contains(name)) return true;
        return if (s.opaque_text) null else false;
    }

    /// `#define` (`on`) or `#undef` of `name`, on a line read or not. PXL's
    /// is a text replacement: the word is lost to the reader.
    fn define(s: *State, name: []const u8, at: Where, on: bool, read: bool) Allocator.Error!void {
        assert(name.len > 0);
        if (s.dialect == .pxl) try s.prog.lose(s.arena, at, .word, std.mem.sliceTo(name, '('));
        if (!read) return s.unsure.put(s.arena, name, {});
        _ = s.unsure.remove(name);
        if (on) try s.defined.put(s.arena, name, {}) else _ = s.defined.remove(name);
    }

    /// Splices the file an include names; the path to read first, or null.
    fn include(s: *State, rest: []const u8, at: Where, depth: u8, reading: Reading) Allocator.Error!?[]const u8 {
        const arg = std.mem.trim(u8, rest, " \t;");
        const quoted = arg.len >= 2 and ((arg[0] == '"' and arg[arg.len - 1] == '"') or (arg[0] == '<' and arg[arg.len - 1] == '>'));
        const path = if (quoted) arg[1 .. arg.len - 1] else arg;
        const shown = try std.fmt.allocPrint(s.arena, "include {s}", .{arg});
        if (path.len == 0) return s.unreadable(at, shown, .E3802);
        if (arg[0] == '<') return s.unreadable(at, shown, .E3808);
        if (std.mem.indexOfScalar(u8, path, '$') != null) return s.unreadable(at, shown, .E3808);
        if (depth == max_depth) return s.unreadable(at, shown, .E3808);
        const includer = s.files[s.chain[depth]].name;
        const full = if (std.fs.path.isAbsolute(path)) path else blk: {
            const dir = std.fs.path.dirname(includer) orelse break :blk path;
            break :blk try std.fs.path.join(s.arena, &.{ dir, path });
        };
        const index = for (s.files, 0..) |f, i| {
            if (std.mem.eql(u8, f.name, full)) break i;
        } else {
            if (s.files.len == max_files) return s.unreadable(at, shown, .E3808);
            return full;
        };
        if (s.files[index].text == null) return s.unreadable(at, shown, .E3808);
        for (s.chain[0 .. depth + 1]) |c| if (c == index) return s.unreadable(at, shown, .E3808);
        return s.file(@intCast(index), depth + 1, reading);
    }

    /// Refuses an include or a block whose lines are never seen.
    fn unreadable(s: *State, at: Where, shown: []const u8, code: Code) Allocator.Error!?[]const u8 {
        s.opaque_text = true;
        const what = try std.fmt.allocPrint(s.arena, "{s} at {s}:{d}", .{ shown, s.files[at.file].name, at.line });
        try s.prog.unread.append(s.arena, .{ .at = at, .what = what, .text = shown, .line = @intCast(s.out.items.len) });
        try s.prog.refuse(s.arena, at, shown, code);
        return null;
    }
};

/// Appends the lines of `files[0]` and everything it includes to `out`, and
/// each directive it does not apply to `prog` as a `not_lowered` row; a
/// name in `defines` is defined before the first line. Answers `.need`
/// with a path none of `files` names, `out` and `prog` then to be thrown
/// away. Asserts `files` holds the deck file and at most `max_files`.
pub fn run(arena: Allocator, dialect: Dialect, files: []const File, defines: []const []const u8, prog: *Program, out: *std.ArrayList(Line)) Allocator.Error!Result {
    assert(files.len >= 1 and files.len <= max_files);
    var s: State = .{ .arena = arena, .dialect = dialect, .files = files, .prog = prog, .out = out };
    for (defines) |d| try s.define(d, .{ .file = 0, .line = 1 }, true, true);
    const lines_before = out.items.len;
    if (try s.file(0, 0, .yes)) |need| return .{ .need = need };
    assert(out.items.len >= lines_before);
    return .done;
}

// ---- private ----

/// `#word` with `word` any case, alone or followed by blanks.
fn directive(line: []const u8, word: []const u8) bool {
    if (line.len < word.len + 1 or line[0] != '#') return false;
    if (!std.ascii.eqlIgnoreCase(line[1 .. 1 + word.len], word)) return false;
    return line.len == word.len + 1 or line[word.len + 1] == ' ' or line[word.len + 1] == '\t';
}

fn eqlAny(word: []const u8, options: []const []const u8) bool {
    for (options) |o| if (std.ascii.eqlIgnoreCase(word, o)) return true;
    return false;
}

/// A copy of `text` with `//` and `/* */` comments outside strings turned
/// to blanks, newlines kept so every line keeps its number.
fn blankComments(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const out = try arena.dupe(u8, text);
    var i: usize = 0;
    var in_string = false;
    var steps: usize = 0;
    while (i < out.len) : (steps += 1) {
        assert(steps <= out.len);
        const c = out[i];
        if (in_string) {
            if (c == '"' or c == '\n') in_string = false;
            i += 1;
        } else if (c == '"') {
            in_string = true;
            i += 1;
        } else if (c == '/' and i + 1 < out.len and out[i + 1] == '/') {
            while (i < out.len and out[i] != '\n') : (i += 1) out[i] = ' ';
        } else if (c == '/' and i + 1 < out.len and out[i + 1] == '*') {
            while (i < out.len and !(out[i] == '*' and i + 1 < out.len and out[i + 1] == '/')) : (i += 1) {
                if (out[i] != '\n') out[i] = ' ';
            }
            if (i < out.len) {
                out[i] = ' ';
                out[i + 1] = ' ';
                i += 2;
            }
        } else i += 1;
    }
    assert(out.len == text.len);
    return out;
}

// ---- tests ----

test "comments blank to spaces, lines keep their numbers, strings keep their slashes" {
    // Oracle: hand-derived. The block comment spans lines 2 and 3, so line 4
    // is still line 4; `"a//b"` holds no comment.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "LAYER m1 1 // the first metal\n/* gone\n   gone */ LAYER m2 2\nTITLE \"a//b\"\n";
    var prog: Program = .{};
    var out: std.ArrayList(Line) = .empty;
    try std.testing.expectEqual(Result.done, try run(a, .svrf, &.{.{ .name = "d", .text = text }}, &.{}, &prog, &out));
    try std.testing.expectEqual(3, out.items.len);
    try std.testing.expectEqualStrings("LAYER m1 1", out.items[0].text);
    try std.testing.expectEqual(3, out.items[1].line);
    try std.testing.expectEqualStrings("LAYER m2 2", out.items[1].text);
    try std.testing.expectEqualStrings("TITLE \"a//b\"", out.items[2].text);
}

test "a define picks its branch; an #if over an expression reads neither and is refused" {
    // Oracle: hand-derived from the directive rules: with A defined, the
    // #ifdef A branch is read and its #else is not; the #if branch is
    // refused by name with E3809 and its lines are not read.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "#IFDEF A\nyes\n#ELSE\nno\n#ENDIF\n#if X == Y\nmaybe\n#else\nother\n#endif\nlast\n";
    var prog: Program = .{};
    var out: std.ArrayList(Line) = .empty;
    _ = try run(a, .svrf, &.{.{ .name = "d", .text = text }}, &.{"A"}, &prog, &out);
    var read: std.ArrayList(u8) = .empty;
    for (out.items) |l| try read.print(a, "{s} {}\n", .{ l.text, l.read });
    try std.testing.expectEqualStrings("yes true\nmaybe false\nother false\nlast true\n", read.items);
    try std.testing.expectEqual(1, prog.stmts.len);
    try std.testing.expectEqual(@backingInt(Code.E3809), prog.stmts.items(.b)[0]);
}

test "a name a line not read may define is not evaluated, nor any after a file not read" {
    // Oracle: hand-derived: whether A and C are defined on line 6 and after
    // depends on a condition and a file the front end cannot read, so both
    // are refused (E3809); D is defined on a line that is read. The #elif
    // branch of a true #ifdef is not read; after a false one it may be.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "#define D\n#if X\n#define A\n#endif\nstart\n#ifdef A\na\n#endif\n#ifdef B\nb\n#elif Y\ny\n#endif\n" ++
        "#ifdef D\nd\n#elif Y\nnever\n#endif\nINCLUDE none\n#ifndef C\nc\n#else\ne\n#endif\n#ifdef D\nd2\n#endif\n";
    var prog: Program = .{};
    var out: std.ArrayList(Line) = .empty;
    _ = try run(a, .svrf, &.{ .{ .name = "d", .text = text }, .{ .name = "none", .text = null } }, &.{}, &prog, &out);
    var read: std.ArrayList(u8) = .empty;
    for (out.items) |l| try read.print(a, "{s}{s} ", .{ l.text, if (l.read) "" else "?" });
    try std.testing.expectEqualStrings("start a? y? d c? e? d2 ", read.items);
    try std.testing.expectEqual(5, prog.stmts.len);
}

test "an include asks for its file, then splices it; a missing one is refused" {
    // Oracle: the request loop's contract: the first call names the path
    // relative to the includer's directory; given the text, its lines stand
    // where the include stood; given null, the include is refused (E3808).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root: File = .{ .name = "dir/main.rul", .text = "LAYER a 1\nINCLUDE \"sub.rul\"\nLAYER c 3\n" };
    var prog: Program = .{};
    var out: std.ArrayList(Line) = .empty;
    const first = try run(a, .svrf, &.{root}, &.{}, &prog, &out);
    try std.testing.expectEqualStrings("dir/sub.rul", first.need);
    prog = .{};
    out = .empty;
    _ = try run(a, .svrf, &.{ root, .{ .name = "dir/sub.rul", .text = "LAYER b 2" } }, &.{}, &prog, &out);
    try std.testing.expectEqual(3, out.items.len);
    try std.testing.expectEqualStrings("LAYER b 2", out.items[1].text);
    try std.testing.expectEqual(1, out.items[1].file);
    prog = .{};
    out = .empty;
    _ = try run(a, .svrf, &.{ root, .{ .name = "dir/sub.rul", .text = null } }, &.{}, &prog, &out);
    try std.testing.expectEqual(2, out.items.len);
    try std.testing.expectEqual(@backingInt(Code.E3808), prog.stmts.items(.b)[0]);
}
