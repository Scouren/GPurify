//! Tcl text → commands of words, for the power-intent readers. In: one
//! file's bytes and the variables earlier files set. Out: `Script` rows
//! (per command its words and line) with every substitution done, or the
//! first refusal. The surface (Tcl 8 `Tcl(n)` rules 1-11, as UPF and CPF
//! files use it): commands end at a newline or `;`; `#` at a command's
//! start comments to the line's end; words split on blanks; `{...}` nests
//! and substitutes nothing but backslash-newline; `"..."` and bare words
//! substitute `$name` and `${name}` and `\c`; backslash-newline is a
//! blank. Read and refused: `[...]` command substitution, a variable no
//! earlier `set` gave a literal, `$a(i)` array elements, and the commands
//! that run Tcl rather than state intent (`proc`, `if`, `foreach`, ...).
//! `set name value` is taken here and never reaches the reader.
//!
//! Contents:
//! - `pub const Script = struct`, `deinit(s: *Script, arena: Allocator) void`, `count(s: *const Script) u32`,
//!   `words(s: *const Script, cmd: u32) []const []const u8`
//! - `pub const Vars`, `pub const Refusal = struct { code: Code, line: u32, what: []const u8 }`
//! - `pub fn lex(arena: Allocator, source: []const u8, vars: *Vars, out: *Script, refusal: *Refusal) error{ Refused, OutOfMemory }!void`
//! - `pub fn list(arena: Allocator, text: []const u8) error{ BadList, OutOfMemory }![]const []const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Code = @import("root.zig").Code;

/// A file's commands. Invariant: `first`, `len`, `line` are parallel, and
/// command `c`'s words are `word[first[c]..][0..len[c]]`, at least one.
pub const Script = struct {
    first: std.ArrayList(u32) = .empty,
    len: std.ArrayList(u32) = .empty,
    /// The 1-based line of the command's first word.
    line: std.ArrayList(u32) = .empty,
    word: std.ArrayList([]const u8) = .empty,

    pub fn deinit(s: *Script, arena: Allocator) void {
        s.first.deinit(arena);
        s.len.deinit(arena);
        s.line.deinit(arena);
        s.word.deinit(arena);
    }

    pub fn count(s: *const Script) u32 {
        return @intCast(s.first.items.len);
    }

    /// Command `cmd`'s words, its name first. Asserts `cmd < count()`.
    pub fn words(s: *const Script, cmd: u32) []const []const u8 {
        assert(cmd < s.count());
        const w = s.word.items[s.first.items[cmd]..][0..s.len.items[cmd]];
        assert(w.len > 0);
        return w;
    }
};

/// Variables `set` gave a literal, by name; shared by the files one read
/// loads (Tcl's global scope).
pub const Vars = std.StringHashMapUnmanaged([]const u8);

/// Why `lex` stopped: the code, the line, and the text at fault.
pub const Refusal = struct { code: Code = .unbalanced, line: u32 = 0, what: []const u8 = "" };

/// The Tcl commands that compute rather than state, refused by name.
const tcl_commands = [_][]const u8{
    "proc",   "if",        "else",     "elseif", "foreach", "for",   "while",    "switch", "source", "eval",    "expr",
    "global", "upvar",     "uplevel",  "catch",  "return",  "break", "continue", "incr",   "append", "lappend", "unset",
    "array",  "namespace", "variable", "info",   "puts",    "error", "subst",    "rename", "interp",
};

/// The cursor over one file.
const Lexer = struct {
    arena: Allocator,
    src: []const u8,
    vars: *Vars,
    refusal: *Refusal,
    at: usize = 0,
    line: u32 = 1,

    fn refuse(l: *Lexer, code: Code, line: u32, what: []const u8) error{Refused} {
        l.refusal.* = .{ .code = code, .line = line, .what = what };
        return error.Refused;
    }

    /// Steps one byte, counting lines.
    fn bump(l: *Lexer) void {
        if (l.src[l.at] == '\n') l.line += 1;
        l.at += 1;
    }

    /// Past blanks, newlines, `;` and backslash-newlines.
    fn skipBetweenCommands(l: *Lexer) void {
        while (l.at < l.src.len) {
            const c = l.src[l.at];
            if (isBlank(c) or c == ';') {
                l.bump();
            } else if (c == '\\' and l.at + 1 < l.src.len and l.src[l.at + 1] == '\n') {
                l.bump();
                l.bump();
            } else break;
        }
    }

    /// A comment runs to the first newline no backslash escapes.
    fn skipComment(l: *Lexer) void {
        while (l.at < l.src.len and l.src[l.at] != '\n') {
            if (l.src[l.at] == '\\' and l.at + 1 < l.src.len) l.bump();
            l.bump();
        }
    }

    /// The next word of the current command, or null at its end (a
    /// newline, `;` or the end of the text, which it leaves unconsumed).
    fn nextWord(l: *Lexer) error{ Refused, OutOfMemory }!?[]const u8 {
        while (l.at < l.src.len) {
            const c = l.src[l.at];
            if (c == ' ' or c == '\t' or c == '\r') {
                l.bump();
            } else if (c == '\\' and l.at + 1 < l.src.len and l.src[l.at + 1] == '\n') {
                l.bump();
                l.bump();
            } else break;
        }
        if (l.at >= l.src.len or l.src[l.at] == '\n' or l.src[l.at] == ';') return null;
        const word = switch (l.src[l.at]) {
            '{' => try l.braced(),
            '"' => try l.quoted(),
            else => try l.bare(),
        };
        return word;
    }

    /// `{...}`: the inner text, a backslash-newline and the blanks after
    /// it read as one space.
    fn braced(l: *Lexer) error{ Refused, OutOfMemory }![]const u8 {
        const line = l.line;
        const close = matchBrace(l.src, l.at) orelse return l.refuse(.unbalanced, line, "{");
        const inner = l.src[l.at + 1 .. close];
        while (l.at <= close) l.bump();
        try l.endOfWord(line, "}");
        if (std.mem.indexOf(u8, inner, "\\\n") == null) return inner;
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < inner.len) : (i += 1) {
            if (inner[i] == '\\' and i + 1 < inner.len and inner[i + 1] == '\n') {
                try out.append(l.arena, ' ');
                i += 1;
                while (i + 1 < inner.len and (inner[i + 1] == ' ' or inner[i + 1] == '\t')) i += 1;
            } else try out.append(l.arena, inner[i]);
        }
        return out.items;
    }

    /// `"..."`: substituted up to the closing quote.
    fn quoted(l: *Lexer) error{ Refused, OutOfMemory }![]const u8 {
        const line = l.line;
        l.bump();
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (l.at >= l.src.len) return l.refuse(.unbalanced, line, "\"");
            if (l.src[l.at] == '"') break;
            try l.substituteOne(&out);
        }
        l.bump();
        try l.endOfWord(line, "\"");
        return out.items;
    }

    /// A bare word: substituted up to a blank, newline or `;`.
    fn bare(l: *Lexer) error{ Refused, OutOfMemory }![]const u8 {
        const start = l.at;
        var plain = true;
        while (l.at < l.src.len) : (l.at += 1) {
            const c = l.src[l.at];
            if (isBlank(c) or c == ';') break;
            if (c == '$' or c == '[' or c == '\\') plain = false;
        }
        if (plain) return l.src[start..l.at];
        l.at = start;
        var out: std.ArrayList(u8) = .empty;
        while (l.at < l.src.len) {
            const c = l.src[l.at];
            if (isBlank(c) or c == ';') break;
            if (c == '\\' and l.at + 1 < l.src.len and l.src[l.at + 1] == '\n') break;
            try l.substituteOne(&out);
        }
        return out.items;
    }

    /// One byte, escape or variable of a quoted or bare word onto `out`.
    fn substituteOne(l: *Lexer, out: *std.ArrayList(u8)) error{ Refused, OutOfMemory }!void {
        const c = l.src[l.at];
        switch (c) {
            '[' => return l.refuse(.command_substitution, l.line, l.src[l.at..@min(l.src.len, l.at + 32)]),
            '\\' => {
                l.bump();
                if (l.at >= l.src.len) return;
                if (l.src[l.at] == '\n') {
                    try out.append(l.arena, ' ');
                } else try out.append(l.arena, l.src[l.at]);
                l.bump();
            },
            '$' => try l.variable(out),
            else => {
                try out.append(l.arena, c);
                l.bump();
            },
        }
    }

    /// `$name` or `${name}`; a `$` before anything else is itself.
    fn variable(l: *Lexer, out: *std.ArrayList(u8)) error{ Refused, OutOfMemory }!void {
        assert(l.src[l.at] == '$');
        const line = l.line;
        l.bump();
        var name: []const u8 = undefined;
        if (l.at < l.src.len and l.src[l.at] == '{') {
            const close = std.mem.indexOfScalarPos(u8, l.src, l.at, '}') orelse return l.refuse(.unbalanced, line, "${");
            name = l.src[l.at + 1 .. close];
            while (l.at <= close) l.bump();
        } else {
            const start = l.at;
            while (l.at < l.src.len and (std.ascii.isAlphanumeric(l.src[l.at]) or l.src[l.at] == '_' or l.src[l.at] == ':')) l.bump();
            name = l.src[start..l.at];
            if (name.len == 0) return out.append(l.arena, '$');
            if (l.at < l.src.len and l.src[l.at] == '(') return l.refuse(.unset_variable, line, name);
        }
        const value = l.vars.get(name) orelse return l.refuse(.unset_variable, line, name);
        try out.appendSlice(l.arena, value);
    }

    /// A braced or quoted word must end at a blank, newline, `;` or the end.
    fn endOfWord(l: *Lexer, line: u32, what: []const u8) error{Refused}!void {
        if (l.at >= l.src.len) return;
        const c = l.src[l.at];
        if (isBlank(c) or c == ';') return;
        if (c == '\\' and l.at + 1 < l.src.len and l.src[l.at + 1] == '\n') return;
        return l.refuse(.extra_after_close, line, what);
    }
};

/// Splits `source` into commands appended to `out`, substituting `$name`
/// from `vars` and recording `set name value` there. Words are slices of
/// `source` or, where a substitution changed them, of `arena`. On
/// `error.Refused`, `refusal` names the code, line and text.
pub fn lex(arena: Allocator, source: []const u8, vars: *Vars, out: *Script, refusal: *Refusal) error{ Refused, OutOfMemory }!void {
    var l: Lexer = .{ .arena = arena, .src = source, .vars = vars, .refusal = refusal };
    const before = out.count();
    var cmd_words: std.ArrayList([]const u8) = .empty;
    defer cmd_words.deinit(arena);
    while (true) {
        l.skipBetweenCommands();
        if (l.at >= l.src.len) break;
        if (l.src[l.at] == '#') {
            l.skipComment();
            continue;
        }
        const line = l.line;
        cmd_words.clearRetainingCapacity();
        while (try l.nextWord()) |w| try cmd_words.append(arena, w);
        if (cmd_words.items.len == 0) continue;
        const name = cmd_words.items[0];
        for (tcl_commands) |c| if (std.mem.eql(u8, c, name)) return l.refuse(.tcl_command, line, name);
        if (std.mem.eql(u8, name, "set")) {
            if (cmd_words.items.len != 3) return l.refuse(.tcl_command, line, "set with other than a name and a literal");
            try vars.put(arena, cmd_words.items[1], cmd_words.items[2]);
            continue;
        }
        try out.first.append(arena, @intCast(out.word.items.len));
        try out.len.append(arena, @intCast(cmd_words.items.len));
        try out.line.append(arena, line);
        try out.word.appendSlice(arena, cmd_words.items);
    }
    assert(out.first.items.len == out.line.items.len and out.count() >= before);
}

/// Splits a Tcl list into its elements: blank-separated, `{...}` (its
/// inner text, nested braces kept) and `"..."` grouping. `error.BadList`
/// for an unbalanced brace or quote.
pub fn list(arena: Allocator, text: []const u8) error{ BadList, OutOfMemory }![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        while (i < text.len and isBlank(text[i])) i += 1;
        if (i >= text.len) break;
        switch (text[i]) {
            '{' => {
                const close = matchBrace(text, i) orelse return error.BadList;
                try out.append(arena, text[i + 1 .. close]);
                i = close + 1;
            },
            '"' => {
                const close = std.mem.indexOfScalarPos(u8, text, i + 1, '"') orelse return error.BadList;
                try out.append(arena, text[i + 1 .. close]);
                i = close + 1;
            },
            else => {
                const start = i;
                while (i < text.len and !isBlank(text[i])) i += 1;
                try out.append(arena, text[start..i]);
            },
        }
        if (i < text.len and !isBlank(text[i])) return error.BadList;
    }
    return out.items;
}

// ---- private ----

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\x0b' or c == '\x0c';
}

/// The index of the `}` closing the `{` at `open`, nesting counted and
/// backslash-escaped braces skipped; null when it never closes.
fn matchBrace(text: []const u8, open: usize) ?usize {
    assert(text[open] == '{');
    var depth: usize = 0;
    var i = open;
    while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '\\' => i += 1,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) return i;
            },
            else => {},
        }
    }
    return null;
}

// ---- tests ----

test "words, braces, quotes, comments and continuations split as Tcl does" {
    // Oracle: Tcl(n) rules 2-6 and 10, applied by hand to each line.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var vars: Vars = .empty;
    var s: Script = .{};
    var r: Refusal = .{};
    try lex(arena,
        \\# a comment \
        \\  still the comment
        \\create_power_domain PD -elements {u1 {u2 x}} ; set v VDD
        \\cmd "a $v" b\
        \\  c ${v}x
    , &vars, &s, &r);
    try std.testing.expectEqual(2, s.count());
    const one = s.words(0);
    try std.testing.expectEqual(4, one.len);
    try std.testing.expectEqualStrings("u1 {u2 x}", one[3]);
    try std.testing.expectEqual(3, s.line.items[0]);
    const two = s.words(1);
    try std.testing.expectEqual(5, two.len);
    try std.testing.expectEqualStrings("a VDD", two[1]);
    try std.testing.expectEqualStrings("b", two[2]);
    try std.testing.expectEqualStrings("c", two[3]);
    try std.testing.expectEqualStrings("VDDx", two[4]);
    const elements = try list(arena, one[3]);
    try std.testing.expectEqual(2, elements.len);
    try std.testing.expectEqualStrings("u2 x", elements[1]);
}

test "substitutions the readers cannot do are refused with their code" {
    // Oracle: construct-from-answer, the refusals the header lists.
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { []const u8, Code }{
        .{ "a [b]", .command_substitution },
        .{ "a $nope", .unset_variable },
        .{ "a {b", .unbalanced },
        .{ "a \"b", .unbalanced },
        .{ "a {b}c", .extra_after_close },
        .{ "proc f {} {}", .tcl_command },
        .{ "foreach x {a} {b}", .tcl_command },
        .{ "set x", .tcl_command },
    };
    for (cases) |c| {
        var vars: Vars = .empty;
        var s: Script = .{};
        var r: Refusal = .{};
        try std.testing.expectError(error.Refused, lex(arena, c[0], &vars, &s, &r));
        try std.testing.expectEqual(c[1], r.code);
    }
}
