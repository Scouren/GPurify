//! A KLayout DRC or LVS script's text → tokens and statements. The
//! script is Ruby: this reads the words, numbers, strings and operators
//! the DSL's call chains are written with, and splits them into
//! statements as Ruby does: a line ends a statement unless a bracket is
//! open, the line ends in an operator, `.` or `,`, or the next line starts
//! with `.`, `&&` or `||` (the leading-dot chains the sky130 deck writes).
//! A `.lydrc`/`.lylvs` macro's script is the text of its `<text>` element,
//! its XML entities decoded, its lines numbered as in the file. A
//! character Ruby has and this reader does not is a `bad` token; the
//! statement holding it is refused (E3801). In: one file's text. Out:
//! `Tokens` and the statements as token ranges. Cites
//! docs/src/reference/deck/klayout.md (Reading the script).
//!
//! A regular expression, a `%w[...]`, a `` `...` `` and a here-document
//! are one `literal` token, so their text is never read as statements.
//!
//! Contents:
//! - `pub const Tag = enum(u8)`, `pub const Tokens`, `Tokens.text`, `Tokens.len`, `pub const Span`
//! - `pub fn script(arena: Allocator, text: []const u8) Allocator.Error![]const u8`
//! - `pub fn lex(arena: Allocator, text: []const u8, out: *Tokens) Allocator.Error!void`
//! - `pub fn statements(arena: Allocator, toks: *const Tokens) Allocator.Error![]const Span`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const Tag = enum(u8) {
    /// A name or keyword, with a trailing `?` or `!` when written on it.
    word,
    /// `$name`: a global, as `-rd name=value` sets it.
    global,
    /// `@name`, `@@name`: an instance or class variable.
    ivar,
    /// `:name`: a symbol.
    symbol,
    number,
    /// `'...'`: its text between the quotes, escapes not decoded.
    string,
    /// `"..."` without `#{`: its text between the quotes.
    dstring,
    /// `"..."` holding `#{...}`: a value only Ruby can compute.
    interp,
    punct,
    /// `/.../`, `%w[...]`, a here-document, `` `...` ``: a literal only Ruby
    /// computes, its text as written.
    literal,
    /// The end of a line that ends a statement, or `;`.
    newline,
    /// The end of a line, or `;`, inside a `{ ... }` block: a statement of
    /// the block ends there, the statement holding the block goes on.
    soft,
    /// A character, or an unterminated string, this reader does not read.
    bad,
};

/// Tokens as columns; `lines` are 1-based line numbers of the file whose
/// index is in `files` (filled by include.zig).
pub const Tokens = struct {
    files: std.ArrayList(u16) = .empty,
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

/// The tokens `start..end` of one statement, newlines excluded.
pub const Span = struct { start: u32, end: u32 };

/// The script of a file: a KLayout macro's `<text>` element decoded, with
/// a blank line for each line before it so line numbers stay the file's;
/// any other file as it is.
pub fn script(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOf(u8, text, "<klayout-macro>") == null) return text;
    const open = std.mem.indexOf(u8, text, "<text>") orelse return text;
    const body_start = open + "<text>".len;
    const close = std.mem.lastIndexOf(u8, text, "</text>") orelse return text;
    if (close < body_start) return text;
    var out: std.ArrayList(u8) = .empty;
    try out.appendNTimes(arena, '\n', std.mem.count(u8, text[0..body_start], "\n"));
    const body = text[body_start..close];
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        if (body[i] != '&') {
            try out.append(arena, body[i]);
            continue;
        }
        const entities = [_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' } };
        const hit = for (entities) |e| {
            if (std.mem.startsWith(u8, body[i..], e[0])) break e;
        } else null;
        if (hit) |e| {
            try out.append(arena, e[1]);
            i += e[0].len - 1;
        } else try out.append(arena, '&');
    }
    assert(std.mem.count(u8, out.items, "\n") >= std.mem.count(u8, text[0..body_start], "\n"));
    return out.items;
}

/// Appends every token of `text` to `out`. A line break is a `newline`
/// token only where it ends a statement.
pub fn lex(arena: Allocator, text: []const u8, out: *Tokens) Allocator.Error!void {
    var open: std.ArrayList(u8) = .empty;
    // The here-documents this line starts, whose bodies follow it.
    var here: std.ArrayList([]const u8) = .empty;
    var line: u32 = 1;
    var i: usize = 0;
    var line_start = true;
    while (i < text.len) {
        const c = text[i];
        const start = i;
        // `=begin` .. `=end` at the start of a line is a comment block.
        if (line_start and std.mem.startsWith(u8, text[i..], "=begin")) {
            const stop = std.mem.indexOfPos(u8, text, i, "\n=end") orelse text.len;
            line += @intCast(std.mem.count(u8, text[i..stop], "\n"));
            i = std.mem.indexOfScalarPos(u8, text, @min(stop + 1, text.len), '\n') orelse text.len;
            continue;
        }
        if (line_start and std.mem.startsWith(u8, text[i..], "__END__") and (i + 7 == text.len or text[i + 7] == '\n' or text[i + 7] == '\r')) break;
        line_start = false;
        // Where a value starts, `/`, `%`, `<<` and `` ` `` open a literal.
        if (literalEnd(text, i, valueNext(out, text, i))) |stop| {
            if (c == '<') try here.append(arena, hereName(text[i..stop]));
            try push(arena, out, .literal, line, text[i..stop]);
            line += @intCast(std.mem.count(u8, text[i..stop], "\n"));
            i = stop;
            continue;
        }
        const tag: Tag = switch (c) {
            ' ', '\t', '\r' => {
                i += 1;
                continue;
            },
            '#' => {
                while (i < text.len and text[i] != '\n') i += 1;
                continue;
            },
            '\\' => {
                // A backslash at the end of a line joins the next.
                if (i + 1 < text.len and text[i + 1] == '\n') {
                    i += 2;
                    line += 1;
                    continue;
                }
                i += 1;
                try push(arena, out, .bad, line, text[start..i]);
                continue;
            },
            '\n' => {
                i += 1;
                line += 1;
                line_start = true;
                const ended = line - 1;
                for (here.items) |name| {
                    const stop = hereEnd(text, i, name);
                    // A `#{...}` in the body runs: the reader sees it.
                    if (std.mem.indexOf(u8, text[i..stop], "#{") != null) try push(arena, out, .interp, line, text[i..stop]);
                    line += @intCast(std.mem.count(u8, text[i..stop], "\n"));
                    i = stop;
                }
                here.clearRetainingCapacity();
                const last = if (out.len() == 0) Tag.newline else out.tags.items[out.len() - 1];
                const tag = ender(open.items) orelse continue;
                if (last != .newline and last != .soft and !continues(out) and !leadsOn(text, i, tag == .soft)) try push(arena, out, tag, ended, "");
                continue;
            },
            ';' => blk: {
                i += 1;
                break :blk ender(open.items) orelse .soft;
            },
            '\'', '"' => blk: {
                i = stringEnd(text, i) orelse {
                    i = text.len;
                    break :blk .bad;
                };
                const body = text[start + 1 .. i - 1];
                line += @intCast(std.mem.count(u8, body, "\n"));
                const interp = c == '"' and std.mem.indexOf(u8, body, "#{") != null;
                try push(arena, out, if (c == '\'') .string else if (interp) .interp else .dstring, line, body);
                continue;
            },
            '0'...'9' => blk: {
                i = numberEnd(text, i);
                break :blk .number;
            },
            'a'...'z', 'A'...'Z', '_' => blk: {
                i = wordEnd(text, i);
                break :blk .word;
            },
            '$' => blk: {
                i = wordEnd(text, i + 1);
                break :blk if (i == start + 1) .bad else .global;
            },
            '@' => blk: {
                i += 1;
                if (i < text.len and text[i] == '@') i += 1;
                i = wordEnd(text, i);
                break :blk .ivar;
            },
            ':' => if (i + 1 < text.len and (std.ascii.isAlphabetic(text[i + 1]) or text[i + 1] == '_')) blk: {
                i = wordEnd(text, i + 1);
                break :blk .symbol;
            } else blk: {
                i += if (i + 1 < text.len and text[i + 1] == ':') 2 else 1;
                break :blk .punct;
            },
            '(', '[', '{' => blk: {
                try open.append(arena, c);
                i += 1;
                break :blk .punct;
            },
            ')', ']', '}' => blk: {
                _ = open.pop();
                i += 1;
                break :blk .punct;
            },
            '.', '=', '!', '<', '>', '&', '|', '+', '-', '*', '/', '%', '^', '?', ',', '~' => blk: {
                i += punctLen(text[i..]);
                break :blk .punct;
            },
            else => blk: {
                i += 1;
                break :blk .bad;
            },
        };
        try push(arena, out, tag, line, text[start..i]);
    }
    if (out.len() > 0 and out.tags.items[out.len() - 1] != .newline) try push(arena, out, .newline, line, "");
}

/// The statements of `toks`, in order: the runs between `newline` tokens.
pub fn statements(arena: Allocator, toks: *const Tokens) Allocator.Error![]const Span {
    var out: std.ArrayList(Span) = .empty;
    var start: u32 = 0;
    for (toks.tags.items, 0..) |tag, k| {
        if (tag != .newline) continue;
        const end: u32 = @intCast(k);
        if (end > start) try out.append(arena, .{ .start = start, .end = end });
        start = end + 1;
    }
    assert(start == toks.len() or toks.len() == 0);
    return out.items;
}

// ---- private ----

fn push(arena: Allocator, out: *Tokens, tag: Tag, line: u32, text: []const u8) Allocator.Error!void {
    try out.tags.append(arena, tag);
    try out.lines.append(arena, line);
    try out.texts.append(arena, text);
}

/// Whether the last token leaves the statement open across a line break:
/// an operator, `.`, `,`, or a block's `|x|` parameters.
fn continues(out: *const Tokens) bool {
    const n = out.len();
    if (n == 0) return false;
    const tag = out.tags.items[n - 1];
    if (tag != .punct) return false;
    const t = out.text(n - 1);
    const closers = [_][]const u8{ ")", "]", "}" };
    for (closers) |cl| if (std.mem.eql(u8, t, cl)) return false;
    if (!std.mem.eql(u8, t, "|")) return true;
    // `do |x|` and `{ |x|` close a block's parameters: the body follows.
    var k = n - 1;
    var seen: u32 = 0;
    while (k > 0 and seen < 32) : (seen += 1) {
        k -= 1;
        if (out.tags.items[k] == .newline) return true;
        if (std.mem.eql(u8, out.text(k), "|")) return !(k > 0 and (std.mem.eql(u8, out.text(k - 1), "do") or std.mem.eql(u8, out.text(k - 1), "{")));
    }
    return true;
}

/// What a line's end is inside the brackets `open`: a statement's end, a
/// block statement's end, or nothing.
fn ender(open: []const u8) ?Tag {
    if (open.len == 0) return .newline;
    return if (open[open.len - 1] == '{') .soft else null;
}

/// Whether the token after `out` at `text[i]` starts a value rather than
/// following one: after an operator, an open bracket or a keyword, or
/// after a name when a blank stands before it and none after (`f /x/`).
fn valueNext(out: *const Tokens, text: []const u8, i: usize) bool {
    const n = out.len();
    if (n == 0) return true;
    const t = out.text(n - 1);
    switch (out.tags.items[n - 1]) {
        .newline, .soft => return true,
        .punct => return !(std.mem.eql(u8, t, ")") or std.mem.eql(u8, t, "]") or std.mem.eql(u8, t, "}")),
        .word => {
            if (n > 1 and std.mem.eql(u8, out.text(n - 2), ".")) return false;
            const before = [_][]const u8{ "if", "unless", "while", "until", "and", "or", "not", "when", "in", "then", "do", "else", "elsif", "return", "case", "puts" };
            for (before) |w| if (std.mem.eql(u8, t, w)) return true;
            if (i == 0 or i + 1 >= text.len) return false;
            const blank = " \t";
            return std.mem.indexOfScalar(u8, blank, text[i - 1]) != null and std.mem.indexOfAny(u8, text[i + 1 ..][0..1], " \t=\n") == null;
        },
        .number, .string, .dstring, .interp, .literal, .global, .ivar, .symbol, .bad => return false,
    }
}

/// Where the literal at `i` ends, or null when none starts there: a
/// regular expression, `%w[...]` and its kin, `` `...` ``, and a
/// here-document's `<<~NAME`, whose body the next line starts.
fn literalEnd(text: []const u8, i: usize, value: bool) ?usize {
    const c = text[i];
    const next: u8 = if (i + 1 < text.len) text[i + 1] else 0;
    if (c == '`') return until(text, i + 1, '`');
    if (!value) return null;
    if (c == '/') {
        var k = until(text, i + 1, '/') orelse return null;
        while (k < text.len and std.mem.indexOfScalar(u8, "imxounse", text[k]) != null) k += 1;
        return k;
    }
    if (c == '%') {
        const lead: usize = if (std.mem.indexOfScalar(u8, "wWiIqQrsx", next) != null) 2 else 1;
        if (i + lead >= text.len) return null;
        const o = text[i + lead];
        const close: u8 = switch (o) {
            '(' => ')',
            '[' => ']',
            '{' => '}',
            '<' => '>',
            '|', '!', '/' => o,
            else => return null,
        };
        return until(text, i + lead + 1, close);
    }
    if (c == '<' and next == '<') {
        var k = i + 2;
        if (k < text.len and (text[k] == '~' or text[k] == '-')) k += 1;
        const quoted = k < text.len and (text[k] == '"' or text[k] == '\'');
        if (quoted) k += 1;
        if (k >= text.len or !(std.ascii.isUpper(text[k]) or text[k] == '_' or quoted)) return null;
        const start = k;
        while (k < text.len and (std.ascii.isAlphanumeric(text[k]) or text[k] == '_')) k += 1;
        if (k == start) return null;
        return if (quoted) k + 1 else k;
    }
    return null;
}

/// The name that ends the here-document `<<~NAME` starts.
fn hereName(head: []const u8) []const u8 {
    return std.mem.trim(u8, head, "<~-\"'");
}

/// Past the line holding only `name`, from `at`: a here-document's body.
fn hereEnd(text: []const u8, at: usize, name: []const u8) usize {
    var i = at;
    while (i < text.len) {
        const stop = std.mem.indexOfScalarPos(u8, text, i, '\n') orelse text.len;
        const line = std.mem.trim(u8, text[i..stop], " \t\r");
        i = @min(stop + 1, text.len);
        if (std.mem.eql(u8, line, name)) break;
    }
    return i;
}

/// Past the next `close` from `at`, escapes stepped over.
fn until(text: []const u8, at: usize, close: u8) ?usize {
    var i = at;
    while (i < text.len and text[i] != close) i += if (text[i] == '\\' and i + 1 < text.len) 2 else 1;
    return if (i < text.len) i + 1 else null;
}

/// Past the string that opens at `at`; a `#{...}` in a double-quoted one
/// may hold strings of its own.
fn stringEnd(text: []const u8, at: usize) ?usize {
    const quote = text[at];
    var i = at + 1;
    var braces: u32 = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (braces == 0) {
            if (c == quote) return i + 1;
            if (quote == '"' and c == '#' and i + 1 < text.len and text[i + 1] == '{') {
                braces = 1;
                i += 1;
            }
        } else if (c == '{') {
            braces += 1;
        } else if (c == '}') {
            braces -= 1;
        } else if (c == '"' or c == '\'') {
            i = until(text, i + 1, c) orelse return null;
            continue;
        }
        i += 1;
    }
    return null;
}

/// Whether the next line that holds code starts a continuation: `.x`
/// (not `..`), `&&` or `||`, or, inside braces, their close.
fn leadsOn(text: []const u8, from: usize, braces: bool) bool {
    var i = from;
    while (i < text.len) {
        while (i < text.len and (text[i] == ' ' or text[i] == '\t' or text[i] == '\r')) i += 1;
        if (i < text.len and text[i] == '#') {
            while (i < text.len and text[i] != '\n') i += 1;
        }
        if (i < text.len and text[i] == '\n') {
            i += 1;
            continue;
        }
        break;
    }
    const rest = text[i..];
    if (braces and rest.len > 0 and rest[0] == '}') return true;
    if (std.mem.startsWith(u8, rest, "&&") or std.mem.startsWith(u8, rest, "||")) return true;
    return rest.len >= 2 and rest[0] == '.' and rest[1] != '.';
}

fn wordEnd(text: []const u8, from: usize) usize {
    var i = from;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
    // `include?`, `merge!`: the mark belongs to the name unless `=` follows (`x != y`).
    if (i > from and i < text.len and (text[i] == '?' or text[i] == '!') and !(i + 1 < text.len and text[i + 1] == '=')) i += 1;
    return i;
}

/// Digits, a fraction, an exponent; `0.3.um` stops before `.um`, `10.um` before `.um`.
fn numberEnd(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == '_')) i += 1;
    if (i + 1 < s.len and s[i] == '.' and std.ascii.isDigit(s[i + 1])) {
        i += 1;
        while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == '_')) i += 1;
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

/// The length of the operator at the start of `s`: the longest of Ruby's.
fn punctLen(s: []const u8) usize {
    const long = [_][]const u8{ "...", "**=", "||=", "&&=", "<<=", ">>=", "<=>", "==", "!=", ">=", "<=", "&&", "||", "..", "=>", "->", "+=", "-=", "*=", "/=", "|=", "&=", "%=", "^=", "=~", "!~", "**", "<<", ">>" };
    for (long) |op| if (std.mem.startsWith(u8, s, op)) return op.len;
    return 1;
}

// ---- tests ----

test "a chain split over lines with leading dots is one statement" {
    // Oracle: hand-derived token lists of the sky130 deck's own forms:
    // a leading-dot chain, a number with a unit method, and a postfix `if`.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tokens = .{};
    try lex(a,
        \\dnwell
        \\    .width(3.0, euclidian) # comment
        \\    .output("MRW_dnwell.WID.1")
        \\x = 0.3.um
        \\source($input) if $input
    , &t);
    const spans = try statements(a, &t);
    try std.testing.expectEqual(@as(usize, 3), spans.len);
    const first = [_][]const u8{ "dnwell", ".", "width", "(", "3.0", ",", "euclidian", ")", ".", "output", "(", "MRW_dnwell.WID.1", ")" };
    try std.testing.expectEqual(first.len, spans[0].end - spans[0].start);
    for (first, spans[0].start..) |w, k| try std.testing.expectEqualStrings(w, t.text(@intCast(k)));
    try std.testing.expectEqualStrings("0.3", t.text(spans[1].start + 2));
    try std.testing.expectEqualStrings("um", t.text(spans[1].start + 4));
    try std.testing.expectEqual(Tag.global, t.tags.items[spans[2].start + 2]);
    try std.testing.expectEqual(@as(u32, 5), t.lines.items[spans[2].start]);
}

test "a macro's text element decodes its entities and keeps the file's line numbers" {
    // Oracle: hand-derived: `&amp;` is `&`, and the script's first line is
    // the file's line 3.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const s = try script(arena.allocator(), "<?xml version=\"1.0\"?>\n<klayout-macro>\n <text>gate = poly &amp; active\n</text>\n</klayout-macro>\n");
    var t: Tokens = .{};
    try lex(arena.allocator(), s, &t);
    try std.testing.expectEqualStrings("&", t.text(3));
    try std.testing.expectEqual(@as(u32, 3), t.lines.items[0]);
}
