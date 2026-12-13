//! A foreign deck's files → its logical lines: comments blanked, the
//! preprocessor applied (`#define`, `#undef`, `#ifdef`, `#ifndef`, `#else`,
//! `#endif`), every include spliced where it stands, each line keeping its
//! file and line number. The caller reads the files (a request loop: `run`
//! answers the path it needs next). A directive the front end cannot
//! evaluate (`#if` over an expression), an encrypted block, an include that
//! cannot be read and an unknown directive are `not_lowered` rows of the
//! program, never skipped in silence. Cites docs/src/reference/deck/svrf.md
//! (Preprocessor and includes).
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

/// One logical line: its file (index into the files) and 1-based line number.
pub const Line = struct { file: u16, line: u32, text: []const u8 };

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

const State = struct {
    arena: Allocator,
    dialect: Dialect,
    files: []const File,
    prog: *Program,
    out: *std.ArrayList(Line),
    defined: std.StringHashMapUnmanaged(void) = .empty,
    /// The files on the current include chain, outermost first.
    chain: [max_depth + 1]u16 = undefined,

    /// Reads file `index` at include depth `depth`; a path to read first, or null.
    fn file(s: *State, index: u16, depth: u8) Allocator.Error!?[]const u8 {
        assert(depth <= max_depth);
        s.chain[depth] = index;
        const text = try blankComments(s.arena, s.files[index].text.?);
        // Each open conditional: whether its lines are read, and whether its
        // condition was evaluated at all (an unevaluated one reads nothing).
        var conds: [max_nesting]struct { reading: bool, taken: bool, outer: bool } = undefined;
        var depth_c: u8 = 0;
        var reading = true;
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
                        try s.prog.refuse(s.arena, at, "#if nested too deep", .E3812);
                        return null;
                    }
                    const evaluable = !std.ascii.eqlIgnoreCase(word, "if") and words.next() == null and arg.len > 0;
                    if (!evaluable and reading) try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s} {s}", .{ word, std.mem.trim(u8, line[1 + word.len ..], " \t") }), .E3809);
                    const holds = evaluable and (s.defined.contains(arg) == std.ascii.eqlIgnoreCase(word, "ifdef"));
                    conds[depth_c] = .{ .reading = holds, .taken = holds or !evaluable, .outer = reading };
                    depth_c += 1;
                    reading = reading and holds;
                } else if (std.ascii.eqlIgnoreCase(word, "else")) {
                    if (depth_c == 0) {
                        try s.prog.refuse(s.arena, at, "#else", .E3802);
                        continue;
                    }
                    const c = &conds[depth_c - 1];
                    c.reading = !c.taken;
                    c.taken = true;
                    reading = c.outer and c.reading;
                } else if (std.ascii.eqlIgnoreCase(word, "endif")) {
                    if (depth_c == 0) {
                        try s.prog.refuse(s.arena, at, "#endif", .E3802);
                        continue;
                    }
                    depth_c -= 1;
                    reading = conds[depth_c].outer;
                } else if (!reading) {
                    continue;
                } else if (std.ascii.eqlIgnoreCase(word, "define")) {
                    if (arg.len == 0) try s.prog.refuse(s.arena, at, "#define", .E3802) else try s.defined.put(s.arena, arg, {});
                } else if (eqlAny(word, &.{ "undef", "undefine" })) {
                    _ = s.defined.remove(arg);
                } else if (eqlAny(word, &.{ "encrypt", "decrypt" })) {
                    try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3810);
                    crypt = true;
                } else if (std.ascii.eqlIgnoreCase(word, "include")) {
                    if (try s.include(line[1 + word.len ..], at, depth)) |need| return need;
                } else {
                    try s.prog.refuse(s.arena, at, try std.fmt.allocPrint(s.arena, "#{s}", .{word}), .E3803);
                }
                continue;
            }
            if (!reading) continue;
            if (s.dialect != .pxl) {
                var words = std.mem.tokenizeAny(u8, line, " \t;");
                const first = words.next() orelse "";
                const is_include = if (s.dialect == .svrf) std.ascii.eqlIgnoreCase(first, "include") else std.mem.eql(u8, first, "include");
                if (is_include) {
                    if (try s.include(line[first.len..], at, depth)) |need| return need;
                    continue;
                }
            }
            if (line.len > 0) try s.out.append(s.arena, .{ .file = index, .line = number, .text = line });
        }
        if (depth_c > 0) try s.prog.refuse(s.arena, .{ .file = index, .line = number }, "#if without #endif", .E3802);
        if (crypt) try s.prog.refuse(s.arena, .{ .file = index, .line = number }, "encrypted block without its end", .E3810);
        return null;
    }

    /// Splices the file an include names; the path to read first, or null.
    fn include(s: *State, rest: []const u8, at: Where, depth: u8) Allocator.Error!?[]const u8 {
        const arg = std.mem.trim(u8, rest, " \t;");
        const quoted = arg.len >= 2 and ((arg[0] == '"' and arg[arg.len - 1] == '"') or (arg[0] == '<' and arg[arg.len - 1] == '>'));
        const path = if (quoted) arg[1 .. arg.len - 1] else arg;
        const shown = try std.fmt.allocPrint(s.arena, "include {s}", .{arg});
        if (path.len == 0) return refuse(s, at, shown, .E3802);
        if (arg[0] == '<') return refuse(s, at, shown, .E3808);
        if (std.mem.indexOfScalar(u8, path, '$') != null) return refuse(s, at, shown, .E3808);
        if (depth == max_depth) return refuse(s, at, shown, .E3808);
        const includer = s.files[s.chain[depth]].name;
        const full = if (std.fs.path.isAbsolute(path)) path else blk: {
            const dir = std.fs.path.dirname(includer) orelse break :blk path;
            break :blk try std.fs.path.join(s.arena, &.{ dir, path });
        };
        const index = for (s.files, 0..) |f, i| {
            if (std.mem.eql(u8, f.name, full)) break i;
        } else {
            if (s.files.len == max_files) return refuse(s, at, shown, .E3808);
            return full;
        };
        if (s.files[index].text == null) return refuse(s, at, shown, .E3808);
        for (s.chain[0 .. depth + 1]) |c| if (c == index) return refuse(s, at, shown, .E3808);
        return s.file(@intCast(index), depth + 1);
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
    for (defines) |d| try s.defined.put(arena, d, {});
    const lines_before = out.items.len;
    if (try s.file(0, 0)) |need| return .{ .need = need };
    assert(out.items.len >= lines_before);
    return .done;
}

// ---- private ----

fn refuse(s: *State, at: Where, what: []const u8, code: Code) Allocator.Error!?[]const u8 {
    try s.prog.refuse(s.arena, at, what, code);
    return null;
}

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
    try std.testing.expectEqual(2, out.items.len);
    try std.testing.expectEqualStrings("yes", out.items[0].text);
    try std.testing.expectEqualStrings("last", out.items[1].text);
    try std.testing.expectEqual(1, prog.stmts.len);
    try std.testing.expectEqual(@backingInt(Code.E3809), prog.stmts.items(.b)[0]);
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
