//! A cursor over one statement's tokens, shared by the three dialect
//! readers: keyword tests in the dialect's case, numbers read exactly,
//! comparisons and ranges. In: a token range. Out: the values the reader
//! asks for, or null where the words do not fit (the reader refuses the
//! statement, E3802). No clause cited: the readers cite theirs.
//!
//! Contents:
//! - `pub const Vars`, `pub const Cursor`, `Cursor.done`, `Cursor.peek`, `Cursor.is`, `Cursor.isAt`, `Cursor.eat`, `Cursor.eatPunct`,
//!   `Cursor.word`, `Cursor.number`, `Cursor.cmp`, `Cursor.bounds`, `Cursor.where`, `Cursor.rest`, `Cursor.bad`, `pub const max_rest`, `pub fn firstBound`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const program = @import("program.zig");
const Program = program.Program;
const NumId = program.NumId;
const Bound = program.Bound;
const Cmp = program.Cmp;
const Where = program.Where;
const Line = @import("lines.zig").Line;
const Dec = @import("../deck/units.zig").Dec;

/// How long a refusal's quoted statement may grow before it is cut.
pub const max_rest = 80;

/// The deck's named numbers. A null value: more than one statement, or one
/// refused, may set the name, so nothing may read it.
pub const Vars = struct {
    map: std.StringHashMapUnmanaged(?Dec) = .empty,
    /// The last such name a number was asked for; the reader then refuses
    /// the whole statement.
    lost: ?[]const u8 = null,
};

/// The tokens `at..end` of one statement; keywords compare in any case
/// when `fold`.
pub const Cursor = struct {
    toks: *const Tokens,
    lines: []const Line,
    at: u32,
    end: u32,
    fold: bool,
    /// Named numbers (`VARIABLE`), looked up by a word where a number goes.
    vars: *Vars,

    pub fn done(c: *const Cursor) bool {
        assert(c.at <= c.end);
        return c.at == c.end;
    }

    /// The next token's text, or "" at the end.
    pub fn peek(c: *const Cursor) []const u8 {
        return if (c.done()) "" else c.toks.text(c.at);
    }

    /// Whether the token `k` ahead is `word` (a word, in the dialect's case).
    pub fn isAt(c: *const Cursor, k: u32, w: []const u8) bool {
        if (c.at + k >= c.end) return false;
        const t = c.toks.text(c.at + k);
        return if (c.fold) std.ascii.eqlIgnoreCase(t, w) else std.mem.eql(u8, t, w);
    }

    pub fn is(c: *const Cursor, w: []const u8) bool {
        return c.isAt(0, w);
    }

    /// Consumes `word` if it is next.
    pub fn eat(c: *Cursor, w: []const u8) bool {
        if (!c.is(w)) return false;
        c.at += 1;
        return true;
    }

    /// Consumes punctuation `p` if it is next.
    pub fn eatPunct(c: *Cursor, p: []const u8) bool {
        if (c.done() or c.toks.tags.items[c.at] != .punct or !std.mem.eql(u8, c.toks.text(c.at), p)) return false;
        c.at += 1;
        return true;
    }

    /// The next token if it is a word.
    pub fn word(c: *Cursor) ?[]const u8 {
        if (c.done() or c.toks.tags.items[c.at] != .word) return null;
        c.at += 1;
        return c.toks.text(c.at - 1);
    }

    /// A number, a leading `-` or `+` allowed, or a named one.
    pub fn number(c: *Cursor, arena: Allocator, p: *Program) Allocator.Error!?NumId {
        const save = c.at;
        const neg = c.eatPunct("-");
        if (!neg) _ = c.eatPunct("+");
        if (c.done()) {
            c.at = save;
            return null;
        }
        const t = c.toks.text(c.at);
        const d: Dec = switch (c.toks.tags.items[c.at]) {
            .number => Dec.parse(t, neg) orelse {
                c.at = save;
                return null;
            },
            .word => blk: {
                const known = c.vars.map.get(if (c.fold) try std.ascii.allocLowerString(arena, t) else t);
                if (known) |value| if (value) |v| break :blk if (neg) Dec{ .m = -v.m, .e = v.e } else v else {
                    c.vars.lost = t;
                };
                c.at = save;
                return null;
            },
            else => {
                c.at = save;
                return null;
            },
        };
        c.at += 1;
        return try p.number(arena, d);
    }

    /// `<`, `<=`, `>`, `>=`, `==` or `!=`.
    pub fn cmp(c: *Cursor) ?Cmp {
        const table = [_]struct { []const u8, Cmp }{ .{ "<", .lt }, .{ "<=", .le }, .{ ">", .gt }, .{ ">=", .ge }, .{ "==", .eq }, .{ "!=", .ne } };
        for (table) |row| if (c.eatPunct(row[0])) return row[1];
        return null;
    }

    /// One or two comparisons with their numbers, as `> 0.1 <= 0.5`; null
    /// when none is next. The result lives in `p.extra` as `[n, (Cmp, NumId) * n]`.
    pub fn bounds(c: *Cursor, arena: Allocator, p: *Program) Allocator.Error!?u32 {
        var row: [4]u32 = undefined;
        var n: u32 = 0;
        while (n < 2) : (n += 1) {
            const save = c.at;
            const op = c.cmp() orelse break;
            const v = try c.number(arena, p) orelse {
                c.at = save;
                break;
            };
            row[2 * n] = @backingInt(op);
            row[2 * n + 1] = @backingInt(v);
        }
        if (n == 0) return null;
        return try p.list(arena, row[0 .. 2 * n]);
    }

    /// Where the token at `i` is.
    pub fn where(c: *const Cursor, i: u32) Where {
        const l = c.lines[c.toks.lines.items[@min(i, c.toks.len() - 1)]];
        return .{ .file = l.file, .line = l.line };
    }

    /// The text of the tokens left, joined by blanks, for a refusal's name:
    /// at most `max_rest` bytes, then `...`.
    pub fn rest(c: *const Cursor, arena: Allocator) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (c.at..c.end) |i| {
            if (out.items.len >= max_rest) {
                try out.appendSlice(arena, " ...");
                break;
            }
            if (i > c.at) try out.append(arena, ' ');
            try out.appendSlice(arena, c.toks.text(@intCast(i)));
        }
        return out.items;
    }

    /// The first token the language does not have, as a refusal's name.
    pub fn bad(c: *const Cursor, arena: Allocator) Allocator.Error!?[]const u8 {
        for (c.at..c.end) |i| if (c.toks.tags.items[i] == .bad) {
            const head = c.toks.text(c.at);
            return try std.fmt.allocPrint(arena, "{s} (character `{s}`)", .{ head, c.toks.text(@intCast(i)) });
        };
        return null;
    }
};

/// The first of `row`'s bounds, as `Bound`.
pub fn firstBound(p: *const Program, offset: u32) Bound {
    const r = p.items(offset);
    assert(r.len >= 2);
    return .{ .cmp = @fromBackingInt(@intCast(r[0])), .num = @fromBackingInt(@intCast(r[1])) };
}

// ---- tests ----

test "a range reads one or two comparisons, a named number and a sign" {
    // Oracle: hand-derived: `> 0.1 <= w` with w = 0.5 is two bounds, the
    // second through the name; `< -2` is one, negative.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var toks: Tokens = .{};
    const lines = [_]Line{.{ .file = 0, .line = 1, .text = "> 0.1 <= W < -2" }};
    try lex.lex(a, .svrf, &lines, &toks);
    var vars: Vars = .{};
    try vars.map.put(a, "w", .{ .m = 5, .e = -1 });
    var p: Program = .{};
    var c: Cursor = .{ .toks = &toks, .lines = &lines, .at = 0, .end = toks.len(), .fold = true, .vars = &vars };
    const two = (try c.bounds(a, &p)).?;
    try std.testing.expectEqual(4, p.items(two).len);
    try std.testing.expectEqual(Dec{ .m = 5, .e = -1 }, p.num(@fromBackingInt(@intCast(p.items(two)[3]))));
    const one = (try c.bounds(a, &p)).?;
    try std.testing.expectEqual(Dec{ .m = -2, .e = 0 }, p.num(firstBound(&p, one).num));
    try std.testing.expect(c.done());
}
