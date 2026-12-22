//! Which Ruby blocks a statement opens and closes, so the reader pairs
//! every `end` with what it ends even in text it does not read. A word
//! opens a block where Ruby reads it so: `if` and its kin only where a
//! value starts (`x = 1 if y` opens none), `do` unless it belongs to the
//! loop before it, `def` unless its body follows an `=`. In: a
//! statement's tokens. Out: `Shape`. Cites
//! docs/src/reference/deck/klayout.md (Statements).
//!
//! Contents:
//! - `pub const Kind = enum(u8)`, `pub const Open`, `pub const Shape`
//! - `pub fn shape(arena: Allocator, toks: *const Tokens, span: Span) Allocator.Error!Shape`
//! - `pub fn callee(toks: *const Tokens, start: u32, at: u32) []const u8`
//! - `pub fn afterDot(toks: *const Tokens, start: u32, at: u32) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const Span = lex.Span;

pub const Kind = enum(u8) {
    /// `if`, `unless`.
    branch,
    /// `while`, `until`, `for`, `case`, `begin`: its lines run where they
    /// stand, any number of times.
    run,
    /// `def`, `class`, `module`: its names are its own.
    scope,
    /// `do`: a block, which the call before it runs now or keeps.
    block,
};

/// A block opened and not closed by the statement: the token opening it.
pub const Open = struct { at: u32, kind: Kind };

pub const Shape = struct {
    /// How many blocks opened by earlier statements it closes.
    closes: u32,
    opens: []const Open,
    /// It opens a block and closes it too.
    whole: bool,
};

/// The blocks `span` opens and closes.
pub fn shape(arena: Allocator, toks: *const Tokens, span: Span) Allocator.Error!Shape {
    assert(span.end > span.start);
    var opens: std.ArrayList(Open) = .empty;
    var closes: u32 = 0;
    var whole = false;
    // A loop's own `do` is still to come.
    var loop = false;
    var k = span.start;
    while (k < span.end) : (k += 1) {
        if (toks.tags.items[k] == .soft) loop = false;
        if (toks.tags.items[k] != .word or afterDot(toks, span.start, k)) continue;
        // `{ end: 1 }`: a hash's key.
        if (k + 1 < span.end and toks.tags.items[k + 1] == .punct and eql(toks.text(k + 1), ":") and !eql(toks.text(k), "else")) continue;
        if (k > span.start and toks.tags.items[k - 1] == .word and eql(toks.text(k - 1), "def")) continue;
        const w = toks.text(k);
        if (eql(w, "end")) {
            if (opens.pop() != null) whole = true else closes += 1;
            continue;
        }
        const kind: Kind = if (eql(w, "if") or eql(w, "unless"))
            if (startsValue(toks, span.start, k)) .branch else continue
        else if (eql(w, "while") or eql(w, "until"))
            if (startsValue(toks, span.start, k)) .run else continue
        else if (eql(w, "for") or eql(w, "case") or eql(w, "begin"))
            .run
        else if (eql(w, "class") or eql(w, "module") or eql(w, "def"))
            if (eql(w, "def") and endless(toks, span, k)) continue else .scope
        else if (eql(w, "do"))
            .block
        else
            continue;
        if (kind == .block and loop) {
            loop = false;
            continue;
        }
        if (eql(w, "while") or eql(w, "until") or eql(w, "for")) loop = true;
        try opens.append(arena, .{ .at = k, .kind = kind });
    }
    assert(opens.items.len <= span.end - span.start);
    return .{ .closes = closes, .opens = opens.items, .whole = whole };
}

/// The name of the call a block at `at` (`do` or `{`) is passed to, "" for none.
pub fn callee(toks: *const Tokens, start: u32, at: u32) []const u8 {
    assert(at >= start);
    var k = at;
    if (k > start and eql(toks.text(k - 1), ")")) {
        var depth: u32 = 0;
        while (k > start) {
            k -= 1;
            if (toks.tags.items[k] != .punct) continue;
            if (eql(toks.text(k), ")")) depth += 1;
            if (eql(toks.text(k), "(")) depth -= 1;
            if (depth == 0) break;
        }
    }
    if (k == start or toks.tags.items[k - 1] != .word) return "";
    return toks.text(k - 1);
}

/// Whether the word at `at` names a method or constant of what is before it.
pub fn afterDot(toks: *const Tokens, start: u32, at: u32) bool {
    if (at == start or toks.tags.items[at - 1] != .punct) return false;
    const t = toks.text(at - 1);
    return eql(t, ".") or eql(t, "&.") or eql(t, "::");
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether a value starts at `at`, so an `if` there is a block's.
fn startsValue(toks: *const Tokens, start: u32, at: u32) bool {
    if (at == start) return true;
    const t = toks.text(at - 1);
    return switch (toks.tags.items[at - 1]) {
        .newline, .soft => true,
        .punct => !(eql(t, ")") or eql(t, "]") or eql(t, "}")),
        .word => {
            if (afterDot(toks, start, at - 1)) return false;
            const before = [_][]const u8{ "then", "do", "else", "and", "or", "not", "return", "in", "when", "begin", "ensure", "elsif", "if", "unless" };
            for (before) |w| if (eql(t, w)) return true;
            return false;
        },
        .number, .string, .dstring, .interp, .literal, .global, .ivar, .symbol, .bad => false,
    };
}

/// Whether the `def` at `at` is `def name(...) = body`, which no `end` closes.
fn endless(toks: *const Tokens, span: Span, at: u32) bool {
    var k = at + 1;
    while (k + 1 < span.end and eql(toks.text(k + 1), ".")) k += 2;
    k += 1;
    if (k < span.end and eql(toks.text(k), "(")) {
        var depth: u32 = 0;
        while (k < span.end) : (k += 1) {
            if (toks.tags.items[k] != .punct) continue;
            if (eql(toks.text(k), "(")) depth += 1;
            if (eql(toks.text(k), ")")) depth -= 1;
            if (depth == 0) break;
        }
        return k + 1 < span.end and eql(toks.text(k + 1), "=");
    }
    // `def name=(v)` is a setter, `def name = 1` a body.
    return k + 1 < span.end and eql(toks.text(k), "=") and !eql(toks.text(k + 1), "(");
}

// ---- tests ----

test "an end pairs with the word that opened it, a modifier opens nothing" {
    // Oracle: hand-derived from Ruby's grammar, one row per form: blocks
    // left open, blocks of earlier statements closed.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { []const u8, usize, u32 }{
        .{ "if a", 1, 0 },
        .{ "x = 1 if a", 0, 0 },
        .{ "x = if a", 1, 0 },
        .{ "x = if a then b else c end", 0, 0 },
        .{ "while a do", 1, 0 },
        .{ "x += 1 while a", 0, 0 },
        .{ "a.each do |k|", 1, 0 },
        .{ "end.each do |k|", 1, 1 },
        .{ "end if a", 0, 1 },
        .{ "def f(a, b)", 1, 0 },
        .{ "def f(a) = a + 1", 0, 0 },
        .{ "def self.f=(v)", 1, 0 },
        .{ "x.class.name", 0, 0 },
        .{ "a.map { |k| k if b\n if c\n d\n end }", 0, 0 },
        .{ "h = { end: 1, if: 2 }", 0, 0 },
    };
    for (rows) |row| {
        var t: Tokens = .{};
        try lex.lex(a, row[0], &t);
        const spans = try lex.statements(a, &t);
        try std.testing.expectEqual(1, spans.len);
        const s = try shape(a, &t, spans[0]);
        errdefer std.debug.print("{s}\n", .{row[0]});
        try std.testing.expectEqual(row[1], s.opens.len);
        try std.testing.expectEqual(row[2], s.closes);
    }
}
