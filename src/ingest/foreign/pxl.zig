//! IC Validator PXL tokens → `Program` rows. A statement ends at `;`
//! outside brackets; a rule block is `name @= { @ "comment"; ... }`; a
//! function definition (`name : function ... { ... }`) is one statement,
//! refused whole. Read: `assign({{layer, datatype}, ...})`, number
//! variables, the Boolean operators infix (`a and b`) and as calls
//! (`and(a, b)`), `interacting`, `not_interacting`, `area(l, < v)`,
//! `copy(l)`, the bare `internal1(l, < v)`, `external1(l, < v)` and
//! `external2(a, b, < v)`, and `incremental_connect` with no mode words.
//! Any option (`name = value`) and any other function refuses the
//! statement under the function's name. Names are case-sensitive and kept
//! as written. Cites docs/src/reference/deck/svrf.md (PXL).
//!
//! Contents:
//! - `pub fn read(arena: Allocator, lines: []const Line, prog: *Program, assumed: bool) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("program.zig");
const Program = program.Program;
const Where = program.Where;
const NodeId = program.NodeId;
const Node = program.Node;
const Check = program.Check;
const none = program.none;
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const Line = @import("lines.zig").Line;
const cursor = @import("cursor.zig");
const Cursor = cursor.Cursor;

const Reader = struct {
    arena: Allocator,
    p: *Program,
    toks: *const Tokens,
    lines: []const Line,
    vars: *cursor.Vars,
    /// Names more than one statement may set, or one not read as a value.
    lost: std.StringHashMapUnmanaged(void) = .empty,
    /// Words the preprocessor replaces.
    words: std.StringHashMapUnmanaged(void) = .empty,
    in_rule: bool = false,
    /// The first text not read, until the rows it reaches begin.
    unread: ?program.Unread = null,

    fn punct(r: *const Reader, i: u32, s: []const u8) bool {
        return i < r.toks.len() and r.toks.tags.items[i] == .punct and std.mem.eql(u8, r.toks.text(i), s);
    }

    fn where(r: *const Reader, i: u32) Where {
        const l = r.lines[r.toks.lines.items[i]];
        return .{ .file = l.file, .line = l.line };
    }

    /// Reads the statement at `i`; returns where the next one starts.
    fn next(r: *Reader, i: u32) Allocator.Error!u32 {
        const p = r.p;
        const at = r.where(i);
        const block = r.toks.tags.items[i] == .word and r.punct(i + 1, "@=") and r.punct(i + 2, "{");
        const end = if (block) r.blockEnd(i) else r.statementEnd(i);
        // Every statement or block that ends after it: it may set what they read.
        if (r.unread) |u| if (end > i and r.toks.lines.items[end - 1] >= u.line) {
            try p.lose(r.arena, u.at, .everything, u.what);
            r.unread = null;
        };
        var seen: u32 = 0;
        for (r.toks.lines.items[i..end]) |l| seen += @intFromBool(r.lines[l].read);
        // A block with any of its braces in a branch not read is read as nothing.
        const cut = block and !(r.lines[r.toks.lines.items[i + 2]].read and r.lines[r.toks.lines.items[end - 1]].read);
        if (seen < end - i and (!block or cut) and end > i) {
            const c: Cursor = .{ .toks = r.toks, .lines = r.lines, .at = i, .end = end, .fold = false, .vars = r.vars };
            const noted = std.mem.eql(u8, r.toks.text(i), "error_options");
            if (seen > 0) try p.refuse(r.arena, at, if (noted) "error_options" else try std.fmt.allocPrint(r.arena, "`{s}`: part of it in a branch not read", .{try c.rest(r.arena)}), if (noted) .N3851 else .E3809);
            if (block) try p.lose(r.arena, at, .rule, r.toks.text(i));
            return end;
        }
        if (r.punct(i, "}")) {
            if (!r.in_rule) {
                try p.refuse(r.arena, at, "}", .E3802);
                return i + 1;
            }
            r.in_rule = false;
            try p.stmt(r.arena, .rule_end, at, 0, 0);
            return i + 1;
        }
        if (block) {
            if (r.in_rule) {
                try p.refuse(r.arena, at, "a rule block inside a rule block", .E3802);
                return i + 3;
            }
            r.in_rule = true;
            var comment: u32 = none;
            var k = i + 3;
            if (r.punct(k, "@") and k + 1 < r.toks.len() and r.toks.tags.items[k + 1] == .string) {
                const s = r.toks.text(k + 1);
                comment = @backingInt(try p.intern(r.arena, s[1 .. s.len - 1]));
                k += 2;
                if (r.punct(k, ";")) k += 1;
            }
            try p.stmt(r.arena, .rule_begin, at, @backingInt(try p.intern(r.arena, r.toks.text(i))), comment);
            return k;
        }
        var last = end;
        if (r.punct(last - 1, ";")) last -= 1;
        var c: Cursor = .{ .toks = r.toks, .lines = r.lines, .at = i, .end = last, .fold = false, .vars = r.vars };
        const before = p.stmts.len;
        r.vars.lost = null;
        if (last > i) try r.statement(&c, at);
        const word = r.vars.lost orelse for (r.toks.tags.items[i..last], i..) |tag, k| {
            if (tag == .word and r.words.contains(r.toks.text(@intCast(k)))) break r.toks.text(@intCast(k));
        } else {
            const refused = for (p.stmts.items(.tag)[before..]) |tag| {
                if (tag == .not_lowered) break true;
            } else false;
            // A layer of the block's own an `if` or `x += y` may set.
            if (refused and r.in_rule) for (i..last) |k| {
                const op: u32 = @intCast(k + 1);
                const sets = r.punct(op, "=") or (r.punct(op + 1, "=") and !r.punct(op, "(") and !r.punct(op, ",") and r.toks.tags.items[@min(op, r.toks.len() - 1)] == .punct);
                if (r.toks.tags.items[k] == .word and sets) try p.lose(r.arena, at, .layer, r.toks.text(@intCast(k)));
            };
            return end;
        };
        c.at = i;
        p.stmts.shrinkRetainingCapacity(before);
        try p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "`{s}`: {s}, whose value no one read statement sets", .{ try c.rest(r.arena), word }), .E3807);
        return end;
    }

    /// After the `}` that closes the rule block at `i`.
    fn blockEnd(r: *const Reader, i: u32) u32 {
        var depth: i32 = 0;
        var k = i + 2;
        while (k < r.toks.len()) : (k += 1) {
            if (r.punct(k, "{")) depth += 1;
            if (r.punct(k, "}")) depth -= 1;
            if (depth == 0) return k + 1;
        }
        return k;
    }

    /// Finds every name the deck sets, read or not: PXL may set a name
    /// again, in a function or an `if` too, so one set twice has no value
    /// here. A name only rule blocks set is each block's own. The names in
    /// a call of a function the deck writes are lost with it: it may set
    /// them.
    fn setters(r: *Reader) Allocator.Error!void {
        var outside: std.StringHashMapUnmanaged(u32) = .empty;
        var inside: std.StringHashMapUnmanaged(void) = .empty;
        var round: i32 = 0;
        var block: u32 = 0;
        const n = r.toks.len();
        for (0..n) |j| {
            const k: u32 = @intCast(j);
            if (r.punct(k, "(") or r.punct(k, "[")) round += 1;
            if (r.punct(k, ")") or r.punct(k, "]")) round -= 1;
            if (r.toks.tags.items[k] != .word) continue;
            const w = r.toks.text(k);
            if (round <= 0 and r.punct(k + 1, "@=") and r.punct(k + 2, "{")) block = r.blockEnd(k);
            const function = r.punct(k + 1, ":") and k + 2 < n and std.mem.eql(u8, r.toks.text(k + 2), "function");
            if (function) try r.called(w);
            if (round > 0) continue;
            // `x = v`, `x : type = v`, `x += v`, `x++`.
            const step = r.punct(k + 1, "+") or r.punct(k + 1, "-") or r.punct(k + 1, "*") or r.punct(k + 1, "/");
            const twice = step and (r.punct(k + 2, "=") or (r.punct(k + 2, "+") and r.punct(k + 1, "+")) or (r.punct(k + 2, "-") and r.punct(k + 1, "-")));
            if (!(r.punct(k + 1, "=") or r.punct(k + 1, ":") or twice)) continue;
            if (k < block) {
                try inside.put(r.arena, w, {});
                if (!r.lines[r.toks.lines.items[k]].read) try r.p.lose(r.arena, r.where(k), .layer, w);
                continue;
            }
            const got = try outside.getOrPutValue(r.arena, w, 0);
            got.value_ptr.* += if (twice or !r.lines[r.toks.lines.items[k]].read) 2 else 1;
        }
        var it = outside.iterator();
        while (it.next()) |e| if (e.value_ptr.* > 1 or inside.contains(e.key_ptr.*)) try r.lost.put(r.arena, e.key_ptr.*, {});
        var names = r.lost.keyIterator();
        while (names.next()) |w| {
            try r.p.lose(r.arena, .{ .file = 0, .line = 1 }, .layer, w.*);
            try r.vars.map.put(r.arena, w.*, null);
        }
    }

    /// Loses every name in a call of the function `name`.
    fn called(r: *Reader, name: []const u8) Allocator.Error!void {
        const n = r.toks.len();
        for (0..n) |j| {
            var k: u32 = @intCast(j);
            if (r.toks.tags.items[k] != .word or !std.mem.eql(u8, r.toks.text(k), name) or !r.punct(k + 1, "(")) continue;
            var depth: i32 = 0;
            k += 1;
            while (k < n) : (k += 1) {
                if (r.punct(k, "(")) depth += 1;
                if (r.punct(k, ")")) depth -= 1;
                if (depth == 0) break;
                if (r.toks.tags.items[k] == .word and !r.punct(k + 1, "=")) try r.lost.put(r.arena, r.toks.text(k), {});
            }
        }
    }

    /// After the `;` that ends the statement at `i`, or after the `}` that
    /// closes a body opened outside brackets.
    fn statementEnd(r: *const Reader, i: u32) u32 {
        var depth: i32 = 0;
        var k = i;
        while (k < r.toks.len()) : (k += 1) {
            if (depth == 0 and r.punct(k, ";")) return k + 1;
            if (depth == 0 and r.punct(k, "}")) return k;
            if (r.punct(k, "(") or r.punct(k, "[") or r.punct(k, "{")) depth += 1;
            if (r.punct(k, ")") or r.punct(k, "]") or r.punct(k, "}")) {
                depth -= 1;
                if (depth == 0 and r.punct(k, "}") and !r.punct(k + 1, ")") and !r.punct(k + 1, ",")) {
                    if (r.punct(k + 1, ";")) return k + 2;
                    return k + 1;
                }
            }
        }
        return k;
    }

    fn statement(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const p = r.p;
        if (try c.bad(r.arena)) |what| return p.refuse(r.arena, at, what, .E3801);
        const head = c.word() orelse return p.refuse(r.arena, at, try c.rest(r.arena), .E3802);
        if (c.eatPunct(":")) {
            const kind = c.word() orelse "?";
            // A connect database is the statements that grow it: nothing here.
            if (std.mem.eql(u8, kind, "connect_database") and c.eatPunct("=") and c.eat("NULL_CONNECT_DATABASE") and c.done()) return;
            return p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} : {s}", .{ head, kind }), .E3803);
        }
        if (c.eatPunct("(")) {
            if (std.mem.eql(u8, head, "error_options")) return p.refuse(r.arena, at, head, .N3851);
            c.at -= 2;
            if (!r.in_rule) return p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s}(...) outside a rule block", .{head}), .E3803);
            return r.ruleCall(c, at);
        }
        if (!c.eatPunct("=")) {
            c.at -= 1;
            if (!r.in_rule) return p.refuse(r.arena, at, try c.rest(r.arena), .E3802);
            const n = try r.expr(c, at) orelse return;
            return p.stmt(r.arena, .output, at, @backingInt(n), 0);
        }
        if (c.isAt(0, "assign") and c.isAt(1, "(")) return r.assign(c, at, head);
        if (c.isAt(0, "incremental_connect")) return r.connect(c, at);
        if (!r.in_rule) {
            if (try c.number(r.arena, p)) |v| {
                if (!c.done()) return p.refuse(r.arena, at, head, .E3802);
                return if (r.lost.contains(head)) p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} (set more than once)", .{head}), .E3811) else r.vars.map.put(r.arena, head, p.num(v));
            }
        }
        const n = try r.expr(c, at) orelse return;
        return p.stmt(r.arena, .derived, at, @backingInt(try p.intern(r.arena, head)), @backingInt(n));
    }

    /// `assign({ {layer, datatype}, ... })`.
    fn assign(r: *Reader, c: *Cursor, at: Where, name: []const u8) Allocator.Error!void {
        const p = r.p;
        c.at += 2;
        if (!c.eatPunct("{")) return p.refuse(r.arena, at, "assign", .E3804);
        var flat: std.ArrayList(u32) = .empty;
        while (c.eatPunct("{")) {
            const g = whole(c) orelse return p.refuse(r.arena, at, "assign", .E3804);
            // `{layer}` alone reads as datatype 0, as SVRF's `LAYER x n` does:
            // a shape on another datatype then refuses the layout, never slips by.
            const d = if (c.eatPunct(",")) whole(c) orelse return p.refuse(r.arena, at, "assign", .E3804) else 0;
            if (!c.eatPunct("}")) return p.refuse(r.arena, at, "assign", .E3804);
            try flat.appendSlice(r.arena, &.{ g, d });
            _ = c.eatPunct(",");
        }
        if (!(c.eatPunct("}") and c.eatPunct(")") and c.done()) or flat.items.len == 0) return p.refuse(r.arena, at, "assign (with options)", .E3804);
        return p.stmt(r.arena, .assign, at, @backingInt(try p.intern(r.arena, name)), try p.list(r.arena, flat.items));
    }

    /// `db = incremental_connect(db, {{{a, b}, via}})` or `{{{a, b}}}`.
    fn connect(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const p = r.p;
        const name = "incremental_connect";
        c.at += 1;
        if (!(c.eatPunct("(") and c.word() != null and c.eatPunct(",") and c.eatPunct("{") and c.eatPunct("{") and c.eatPunct("{"))) return p.refuse(r.arena, at, name, .E3804);
        const a = c.word() orelse return p.refuse(r.arena, at, name, .E3804);
        if (!c.eatPunct(",")) return p.refuse(r.arena, at, name, .E3804);
        const b = c.word() orelse return p.refuse(r.arena, at, name, .E3804);
        if (!c.eatPunct("}")) return p.refuse(r.arena, at, name, .E3804);
        var via: u32 = none;
        if (c.eatPunct(",")) via = @backingInt(try p.intern(r.arena, c.word() orelse return p.refuse(r.arena, at, name, .E3804)));
        if (c.eatPunct(",")) return p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} ... {s}", .{ name, try c.rest(r.arena) }), .E3804);
        if (!(c.eatPunct("}") and c.eatPunct("}") and c.eatPunct(")") and c.done())) return p.refuse(r.arena, at, name, .E3804);
        const layers = [_]u32{ @backingInt(try p.intern(r.arena, a)), @backingInt(try p.intern(r.arena, b)) };
        return p.stmt(r.arena, .connect, at, via, try p.list(r.arena, &layers));
    }

    /// A check or an output call in a rule block.
    fn ruleCall(r: *Reader, c: *Cursor, at: Where) Allocator.Error!void {
        const p = r.p;
        const head = c.toks.text(c.at);
        const table = [_]struct { []const u8, Check, u8 }{ .{ "internal1", .width, 1 }, .{ "external1", .space, 1 }, .{ "external2", .space2, 2 } };
        for (table) |row| if (std.mem.eql(u8, head, row[0])) {
            c.at += 2;
            var layers: [2]u32 = .{ none, none };
            for (0..row[2]) |k| {
                layers[k] = @backingInt(try r.expr(c, at) orelse return);
                if (!c.eatPunct(",")) return p.refuse(r.arena, at, head, .E3802);
            }
            _ = c.eat("distance");
            if (!c.eatPunct("<")) return p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} (other than < value)", .{head}), .E3804);
            const v = try c.number(r.arena, p) orelse return p.refuse(r.arena, at, head, .E3802);
            if (c.eatPunct(",")) {
                const option = c.word() orelse "?";
                return p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} ... {s}", .{ head, option }), .E3804);
            }
            if (!(c.eatPunct(")") and c.done())) return p.refuse(r.arena, at, head, .E3802);
            return p.stmt(r.arena, .check, at, @backingInt(row[1]), try p.list(r.arena, &.{ layers[0], layers[1], @backingInt(v) }));
        };
        // A window function is a program over each window's areas: what
        // it flags is its code's, which no density row states.
        if (std.mem.eql(u8, head, "density")) {
            var k = c.at;
            while (k < c.end) : (k += 1) if (c.toks.tags.items[k] == .word and std.mem.eql(u8, c.toks.text(k), "window_function")) {
                return p.refuse(r.arena, at, "density (a window_function)", .E3804);
            };
        }
        const n = try r.expr(c, at) orelse return;
        if (!c.done()) return p.refuse(r.arena, at, head, .E3802);
        return p.stmt(r.arena, .output, at, @backingInt(n), 0);
    }

    /// An expression, or null after refusing the statement. Two infix
    /// operators need parentheses between them: the reading of a chain is
    /// not stated publicly, so a chain is refused rather than guessed.
    fn expr(r: *Reader, c: *Cursor, at: Where) Allocator.Error!?NodeId {
        const left = try r.term(c, at, 0) orelse return null;
        const ops = [_]struct { []const u8, Node.Tag }{ .{ "and", .@"and" }, .{ "or", .@"or" }, .{ "not", .not }, .{ "xor", .xor } };
        for (ops) |op| if (c.eat(op[0])) {
            const right = try r.term(c, at, 0) orelse return null;
            for (ops) |o| if (c.is(o[0])) {
                try r.p.refuse(r.arena, at, "two operators without parentheses", .E3804);
                return null;
            };
            return try r.p.node(r.arena, .{ .tag = op[1], .a = @backingInt(left), .b = @backingInt(right) });
        };
        return left;
    }

    fn term(r: *Reader, c: *Cursor, at: Where, depth: u8) Allocator.Error!?NodeId {
        const p = r.p;
        if (depth > 32) {
            try p.refuse(r.arena, at, "nested too deep", .E3812);
            return null;
        }
        if (c.eatPunct("(")) {
            const inner = try r.expr(c, at) orelse return null;
            if (c.eatPunct(")")) return inner;
            try p.refuse(r.arena, at, try c.rest(r.arena), .E3802);
            return null;
        }
        const word = c.word() orelse {
            try p.refuse(r.arena, at, try c.rest(r.arena), .E3802);
            return null;
        };
        if (!c.eatPunct("(")) return try p.node(r.arena, .{ .tag = .layer, .a = @backingInt(try p.intern(r.arena, word)), .b = 0 });
        const calls = [_]struct { []const u8, ?Node.Tag }{ .{ "and", .@"and" }, .{ "or", .@"or" }, .{ "not", .not }, .{ "interacting", .select }, .{ "not_interacting", .select }, .{ "copy", null }, .{ "area", .with_area } };
        const call = for (calls) |row| {
            if (std.mem.eql(u8, row[0], word)) break row;
        } else {
            try p.refuse(r.arena, at, word, .E3803);
            return null;
        };
        const a = try r.expr(c, at) orelse return null;
        var result = a;
        if (call[1]) |tag| switch (tag) {
            .with_area => {
                if (!c.eatPunct(",")) return r.badCall(c, at, word);
                const range = try c.bounds(r.arena, p) orelse return r.badCall(c, at, word);
                result = try p.node(r.arena, .{ .tag = .with_area, .a = @backingInt(a), .b = range });
            },
            else => {
                if (!c.eatPunct(",")) return r.badCall(c, at, word);
                const b = try r.expr(c, at) orelse return null;
                const negate = word[0] == 'n' and word.len > 3;
                const node: Node = if (tag == .select)
                    .{ .tag = .select, .a = @backingInt(a), .b = try p.list(r.arena, &.{ @backingInt(program.Select.interact), @intFromBool(negate), @backingInt(b) }) }
                else
                    .{ .tag = tag, .a = @backingInt(a), .b = @backingInt(b) };
                result = try p.node(r.arena, node);
            },
        };
        if (!c.eatPunct(")")) return r.badCall(c, at, word);
        return result;
    }

    fn badCall(r: *Reader, c: *Cursor, at: Where, word: []const u8) Allocator.Error!?NodeId {
        const option = if (c.eatPunct(",")) c.word() orelse "?" else c.peek();
        try r.p.refuse(r.arena, at, try std.fmt.allocPrint(r.arena, "{s} ... {s}", .{ word, option }), .E3804);
        return null;
    }
};

/// Reads every statement of `lines` into `prog`; unless `assumed`, those
/// after text not read are lost to what it may set.
pub fn read(arena: Allocator, lines: []const Line, prog: *Program, assumed: bool) Allocator.Error!void {
    var toks: Tokens = .{};
    try lex.lex(arena, .pxl, lines, &toks);
    var vars: cursor.Vars = .{};
    var r: Reader = .{ .arena = arena, .p = prog, .toks = &toks, .lines = lines, .vars = &vars };
    if (!assumed and prog.unread.items.len > 0) r.unread = prog.unread.items[0];
    for (prog.stmts.items(.tag), prog.stmts.items(.a), prog.stmts.items(.b)) |tag, a, b| {
        if (tag == .lost and b == @backingInt(program.Lost.word)) try r.words.put(arena, prog.name(@fromBackingInt(@intCast(a))), {});
    }
    try r.setters();
    var at: u32 = 0;
    var steps: u32 = 0;
    while (at < toks.len()) : (steps += 1) {
        assert(steps <= toks.len());
        const before = at;
        at = try r.next(at);
        assert(at > before);
    }
}

// ---- private ----

fn whole(c: *Cursor) ?u32 {
    if (c.done() or c.toks.tags.items[c.at] != .number) return null;
    const v = std.fmt.parseInt(u32, c.toks.text(c.at), 10) catch return null;
    c.at += 1;
    return v;
}
