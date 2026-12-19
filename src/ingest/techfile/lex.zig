//! The technology files' tokens: text → one token at a time, on demand.
//! ITF and ICT share the shape (words, quoted strings, braces, `=`,
//! parentheses, commas) and differ in their comment character. In: the
//! text and its comment character. Out: `Token`s with their line. No
//! citation: the two formats' surface syntax.
//!
//! Contents:
//! - `pub const Tag = enum(u8)`, `pub const Token = struct { tag, text, line }`
//! - `pub const Cursor = struct`, `Cursor.next(c: *Cursor) Token`, `Cursor.peek(c: *const Cursor) Token`
//! - `pub fn binaryAt(text: []const u8) ?usize`

const std = @import("std");
const assert = std.debug.assert;

/// What a token is: a word (a keyword, a name or a number), a quoted
/// string (its text without the quotes), punctuation, or the end.
pub const Tag = enum(u8) { word, string, open, close, equals, lparen, rparen, comma, end };

/// One token: its tag, its text in the source, and its 1-based line.
pub const Token = struct { tag: Tag, text: []const u8, line: u32 };

/// Reads `src` a token at a time; a `comment` character runs to the end
/// of its line. A string that does not close ends at the end of the text.
pub const Cursor = struct {
    src: []const u8,
    comment: u8,
    at: usize = 0,
    line: u32 = 1,

    /// The next token, past it.
    pub fn next(c: *Cursor) Token {
        c.skipBlank();
        if (c.at >= c.src.len) return .{ .tag = .end, .text = "", .line = c.line };
        const start = c.at;
        const tag: Tag = switch (c.src[start]) {
            '{' => .open,
            '}' => .close,
            '=' => .equals,
            '(' => .lparen,
            ')' => .rparen,
            ',' => .comma,
            '"' => return c.string(),
            else => return c.word(),
        };
        c.at += 1;
        return .{ .tag = tag, .text = c.src[start..c.at], .line = c.line };
    }

    /// The next token, not consumed.
    pub fn peek(c: *const Cursor) Token {
        var copy = c.*;
        return copy.next();
    }

    // ---- private ----

    fn skipBlank(c: *Cursor) void {
        while (c.at < c.src.len) {
            const ch = c.src[c.at];
            if (ch == c.comment) {
                while (c.at < c.src.len and c.src[c.at] != '\n') c.at += 1;
                continue;
            }
            if (!std.ascii.isWhitespace(ch)) return;
            if (ch == '\n') c.line += 1;
            c.at += 1;
        }
    }

    fn string(c: *Cursor) Token {
        const line = c.line;
        c.at += 1;
        const start = c.at;
        while (c.at < c.src.len and c.src[c.at] != '"') : (c.at += 1) {
            if (c.src[c.at] == '\n') c.line += 1;
        }
        const end = c.at;
        if (c.at < c.src.len) c.at += 1;
        return .{ .tag = .string, .text = c.src[start..end], .line = line };
    }

    fn word(c: *Cursor) Token {
        const start = c.at;
        while (c.at < c.src.len) : (c.at += 1) {
            const ch = c.src[c.at];
            if (std.ascii.isWhitespace(ch) or ch == c.comment) break;
            if (std.mem.findScalar(u8, "{}=(),\"", ch) != null) break;
        }
        assert(c.at > start);
        return .{ .tag = .word, .text = c.src[start..c.at], .line = c.line };
    }
};

/// The offset of the first byte that is not printable ASCII or white
/// space: a compiled or encrypted file's mark. Null for plain text.
pub fn binaryAt(text: []const u8) ?usize {
    for (text, 0..) |ch, i| {
        if (std.ascii.isPrint(ch) or ch == '\n' or ch == '\r' or ch == '\t') continue;
        return i;
    }
    return null;
}

// ---- tests ----

test "the cursor splits words, strings and punctuation, skipping comments" {
    // Oracle: a hand-tokenized line. `$` comments run to the line's end;
    // a string keeps its inner text; `=` and braces stand alone.
    var c: Cursor = .{ .src = "CONDUCTOR M1 {THICKNESS=0.2 $ note\n name \"a b\" (1,2)}", .comment = '$' };
    const want = [_]struct { Tag, []const u8, u32 }{
        .{ .word, "CONDUCTOR", 1 }, .{ .word, "M1", 1 },  .{ .open, "{", 1 },    .{ .word, "THICKNESS", 1 },
        .{ .equals, "=", 1 },       .{ .word, "0.2", 1 }, .{ .word, "name", 2 }, .{ .string, "a b", 2 },
        .{ .lparen, "(", 2 },       .{ .word, "1", 2 },   .{ .comma, ",", 2 },   .{ .word, "2", 2 },
        .{ .rparen, ")", 2 },       .{ .close, "}", 2 },  .{ .end, "", 2 },
    };
    for (want) |w| {
        const t = c.next();
        try std.testing.expectEqual(w[0], t.tag);
        try std.testing.expectEqualStrings(w[1], t.text);
        try std.testing.expectEqual(w[2], t.line);
    }
}

test "binaryAt finds the first byte a text file does not hold" {
    // Oracle: construct-from-answer: a NUL planted at offset 3.
    try std.testing.expectEqual(@as(?usize, null), binaryAt("DIELECTRIC D {\n}\t"));
    try std.testing.expectEqual(@as(?usize, 3), binaryAt("ITF\x00x"));
    try std.testing.expectEqual(@as(?usize, 0), binaryAt("\xff"));
}
