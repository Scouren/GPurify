//! A KLayout script and the files its `# %include path` lines name → one
//! run of tokens, each keeping its own file and line. KLayout splices an
//! included file where the line stands, before Ruby reads anything, its
//! path relative to the file that names it. In: the files read so far,
//! the script first. Out: tokens, or the path of a file to read first.
//! Cites docs/src/reference/deck/klayout.md (Reading the script).
//!
//! Contents:
//! - `pub fn gather(arena: Allocator, files: []const File, prog: *Program, toks: *Tokens) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const lines = @import("../lines.zig");
const File = lines.File;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;

const State = struct {
    arena: Allocator,
    files: []const File,
    prog: *Program,
    toks: *Tokens,
    /// The files on the current include chain, outermost first.
    chain: [lines.max_depth]u16 = undefined,

    fn file(s: *State, index: u16, depth: u8) Allocator.Error!?[]const u8 {
        assert(depth < lines.max_depth);
        s.chain[depth] = index;
        const text = try lex.script(s.arena, s.files[index].text orelse "");
        // The text since the last include, and the line it starts at.
        var start: usize = 0;
        var first: u32 = 1;
        var line: u32 = 1;
        var at: usize = 0;
        while (at < text.len) : (line += 1) {
            const stop = std.mem.indexOfScalarPos(u8, text, at, '\n') orelse text.len;
            defer at = @min(stop + 1, text.len);
            const path = named(text[at..stop]) orelse continue;
            try s.piece(text[start..at], index, first);
            if (try s.include(path, .{ .file = index, .line = line }, depth)) |need| return need;
            start = stop;
            first = line;
        }
        try s.piece(text[start..], index, first);
        return null;
    }

    /// Splices the file `path` names; the path to read first, or null.
    fn include(s: *State, path: []const u8, at: Where, depth: u8) Allocator.Error!?[]const u8 {
        const shown = try std.fmt.allocPrint(s.arena, "%include {s}", .{path});
        if (path.len == 0 or std.mem.indexOfAny(u8, path, "$#{") != null) return s.refuse(at, shown);
        const dir = std.fs.path.dirname(s.files[s.chain[depth]].name);
        const full = if (dir == null or std.fs.path.isAbsolute(path)) path else try std.fs.path.join(s.arena, &.{ dir.?, path });
        const index: u16 = for (s.files, 0..) |f, k| {
            if (std.mem.eql(u8, f.name, full)) break @intCast(k);
        } else return if (s.files.len < lines.max_files) full else s.refuse(at, shown);
        const cycle = std.mem.indexOfScalar(u16, s.chain[0 .. depth + 1], index) != null;
        if (s.files[index].text == null or cycle or depth + 1 == lines.max_depth) return s.refuse(at, shown);
        return s.file(index, depth + 1);
    }

    fn refuse(s: *State, at: Where, shown: []const u8) Allocator.Error!?[]const u8 {
        try s.prog.refuse(s.arena, at, shown, .E3808);
        // Its lines may set any name again: where Ruby would run them, the
        // reading ends, as at a `load`.
        try s.piece("load\n", at.file, at.line);
        return null;
    }

    /// Lexes `text`, which starts at line `first` of file `index`.
    fn piece(s: *State, text: []const u8, index: u16, first: u32) Allocator.Error!void {
        const before = s.toks.len();
        try lex.lex(s.arena, text, s.toks);
        for (s.toks.lines.items[before..]) |*l| l.* += first - 1;
        try s.toks.files.appendNTimes(s.arena, index, s.toks.len() - before);
        assert(s.toks.files.items.len == s.toks.len());
    }
};

/// The tokens of `files[0]` with every include spliced, appended to
/// `toks`; or the path of an included file not yet in `files`.
pub fn gather(arena: Allocator, files: []const File, prog: *Program, toks: *Tokens) Allocator.Error!?[]const u8 {
    assert(files.len >= 1);
    var s: State = .{ .arena = arena, .files = files, .prog = prog, .toks = toks };
    return s.file(0, 0);
}

// ---- private ----

/// The path a `# %include path` line names, quotes dropped.
fn named(line: []const u8) ?[]const u8 {
    const hash = std.mem.trimStart(u8, line, " \t");
    if (hash.len == 0 or hash[0] != '#') return null;
    const body = std.mem.trimStart(u8, hash[1..], " \t");
    const word = "%include";
    if (!std.mem.startsWith(u8, body, word)) return null;
    const rest = body[word.len..];
    if (rest.len > 0 and std.mem.indexOfScalar(u8, " \t\r", rest[0]) == null) return null;
    return std.mem.trim(u8, rest, " \t\r\"'");
}

// ---- tests ----

test "an include line names its path and a comment about includes does not" {
    // Oracle: spec example (KLayout's DRC manual, "%include": a comment
    // line holding only `%include path`).
    try std.testing.expectEqualStrings("rule_decks/a.drc", named("  # %include rule_decks/a.drc\r").?);
    try std.testing.expectEqualStrings("a b.drc", named("#%include \"a b.drc\"").?);
    try std.testing.expectEqual(null, named("# %includes a"));
    try std.testing.expectEqual(null, named("# see %include a"));
    try std.testing.expectEqual(null, named("x = 1 # %include a"));
}
