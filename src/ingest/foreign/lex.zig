//! Logical lines → tokens, for the three dialects: words, numbers, strings
//! and punctuation, each with its line. A character no dialect has is a
//! `bad` token; the statement holding it is refused (E3801), never read
//! past. In: `lines.Line` rows. Out: `Tokens`. Cites
//! docs/src/reference/deck/svrf.md (Words and numbers).
//!
//! Contents:
//! - `pub const Tag = enum(u8)`, `pub const Tokens`, `Tokens.text`, `Tokens.len`
//! - `pub fn lex(arena: Allocator, dialect: Dialect, lines: []const Line, out: *Tokens) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lines_ = @import("lines.zig");
const Dialect = lines_.Dialect;
const Line = lines_.Line;

pub const Tag = enum(u8) {
    /// A name or keyword; in PVL also an option (`-by`).
    word,
    number,
    /// With its quotes.
    string,
    /// `{ } ( ) [ ] , ; = < > + - * / ! @ : &` and `@= == != <= >= && ||`.
    punct,
    /// SVRF: a line that starts with `@`, the text after it.
    comment,
    /// A character the dialect does not have.
    bad,
};

/// Tokens as three columns; `lines[i]` indexes the lines `lex` was given.
pub const Tokens = struct {
    tags: std.ArrayList(Tag) = .empty,
    lines: std.ArrayList(u32) = .empty,
    texts: std.ArrayList([]const u8) = .empty,

    pub fn len(t: *const Tokens) u32 {
        assert(t.tags.items.len == t.texts.items.len);
        return @intCast(t.tags.items.len);
    }

    pub fn text(t: *const Tokens, i: u32) []const u8 {
        return t.texts.items[i];
    }
};

/// Appends every token of `lines` to `out`, in order.
pub fn lex(arena: Allocator, dialect: Dialect, lines: []const Line, out: *Tokens) Allocator.Error!void {
    for (lines, 0..) |line, li| {
        const s = line.text;
        const index: u32 = @intCast(li);
        if (dialect == .svrf and s.len > 0 and s[0] == '@') {
            try push(arena, out, .comment, index, std.mem.trim(u8, s[1..], " \t"));
            continue;
        }
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            const start = i;
            const tag: Tag = switch (c) {
                ' ', '\t', '\r' => {
                    i += 1;
                    continue;
                },
                '"' => blk: {
                    i += 1;
                    while (i < s.len and s[i] != '"') i += if (s[i] == '\\' and i + 1 < s.len) 2 else 1;
                    if (i == s.len) break :blk .bad;
                    i += 1;
                    break :blk .string;
                },
                '0'...'9' => blk: {
                    i = numberEnd(s, i);
                    break :blk .number;
                },
                '.' => if (i + 1 < s.len and std.ascii.isDigit(s[i + 1])) blk: {
                    i = numberEnd(s, i);
                    break :blk .number;
                } else blk: {
                    i += 1;
                    break :blk .bad;
                },
                'a'...'z', 'A'...'Z', '_', '$' => blk: {
                    i += 1;
                    while (i < s.len and isWord(s[i])) i += 1;
                    break :blk .word;
                },
                '-' => if (dialect == .pvl and i + 1 < s.len and std.ascii.isAlphabetic(s[i + 1])) blk: {
                    i += 1;
                    while (i < s.len and isWord(s[i])) i += 1;
                    break :blk .word;
                } else blk: {
                    i += 1;
                    break :blk .punct;
                },
                '@', '=', '!', '<', '>', '&', '|' => blk: {
                    i += 1;
                    if (i < s.len and isPair(c, s[i])) i += 1;
                    break :blk if (c == '|' and i == start + 1) .bad else .punct;
                },
                '{', '}', '(', ')', '[', ']', ',', ';', '+', '*', '/', ':' => blk: {
                    i += 1;
                    break :blk .punct;
                },
                else => blk: {
                    i += 1;
                    break :blk .bad;
                },
            };
            try push(arena, out, tag, index, s[start..i]);
        }
    }
}

// ---- private ----

fn push(arena: Allocator, out: *Tokens, tag: Tag, line: u32, text: []const u8) Allocator.Error!void {
    try out.tags.append(arena, tag);
    try out.lines.append(arena, line);
    try out.texts.append(arena, text);
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '$' or c == '!';
}

fn isPair(first: u8, second: u8) bool {
    return switch (first) {
        '@', '=', '!', '<', '>' => second == '=',
        '&' => second == '&',
        '|' => second == '|',
        else => false,
    };
}

/// Digits, a fraction, an exponent: `12`, `0.035`, `.5`, `4e-9`.
fn numberEnd(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
    if (i < s.len and s[i] == '.') {
        i += 1;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
    }
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        var j = i + 1;
        if (j < s.len and (s[j] == '-' or s[j] == '+')) j += 1;
        if (j < s.len and std.ascii.isDigit(s[j])) {
            i = j;
            while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        }
    }
    return i;
}

// ---- tests ----

test "words, numbers, strings and pairs of punctuation lex as one token each" {
    // Oracle: hand-derived token lists for three lines, one per dialect habit.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tokens = .{};
    try lex(a, .svrf, &.{
        .{ .file = 0, .line = 1, .text = "L1 = SIZE metal1 BY .045 UNDEROVER" },
        .{ .file = 0, .line = 2, .text = "@Min width = 0.05" },
        .{ .file = 0, .line = 3, .text = "LENGTH x >= 4e-9 \"q\" ~" },
    }, &t);
    const want = [_][]const u8{ "L1", "=", "SIZE", "metal1", "BY", ".045", "UNDEROVER", "Min width = 0.05", "LENGTH", "x", ">=", "4e-9", "\"q\"", "~" };
    try std.testing.expectEqual(want.len, t.len());
    for (want, t.texts.items) |w, g| try std.testing.expectEqualStrings(w, g);
    try std.testing.expectEqual(Tag.comment, t.tags.items[7]);
    try std.testing.expectEqual(Tag.bad, t.tags.items[13]);
    var p: Tokens = .{};
    try lex(a, .pvl, &.{.{ .file = 0, .line = 1, .text = "connect M0 M1 -by V0;" }}, &p);
    try std.testing.expectEqualStrings("-by", p.text(3));
    try std.testing.expectEqual(Tag.word, p.tags.items[3]);
}
