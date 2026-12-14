//! SVRF layer expressions → `Node` rows: the Boolean operators infix
//! (`a AND b`) and prefix (`AND a b`), the selections with and without
//! `NOT`, `SIZE ... BY`, `HOLES`, `EXTENTS`, `EXTENT`, `RECTANGLE`, `AREA` and
//! `LENGTH` with their constraints, and the edge operations `COINCIDENT
//! EDGE`, `INSIDE EDGE`, `OUTSIDE EDGE` and `EXPAND EDGE ... OUTSIDE BY`.
//! Names are folded to lower case (SVRF names are case-insensitive).
//! Anything else is no expression: the caller refuses the statement by
//! name. Cites docs/src/reference/deck/svrf.md (Layer operations), whose
//! rows each name the public deck that writes the form.
//!
//! Contents:
//! - `pub const max_nesting`
//! - `pub fn expr(arena: Allocator, c: *Cursor, p: *Program, depth: u8) Allocator.Error!?NodeId`
//! - `pub fn term(arena: Allocator, c: *Cursor, p: *Program, depth: u8) Allocator.Error!?NodeId`
//! - `pub fn layerName(arena: Allocator, p: *Program, text: []const u8) Allocator.Error!StrId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const NodeId = program.NodeId;
const StrId = program.StrId;
const Node = program.Node;
const Select = program.Select;
const SizeMode = program.SizeMode;
const Cursor = @import("../cursor.zig").Cursor;

/// How deep parentheses and operations may nest in one expression.
pub const max_nesting = 64;

/// The words that start an operation, which no layer reference may be.
const operation_words = [_][]const u8{
    "AND",    "OR",      "NOT",       "XOR",  "SIZE",   "INTERACT",   "INSIDE", "OUTSIDE", "ENCLOSE", "HOLES",
    "EXTENT", "EXTENTS", "RECTANGLE", "AREA", "LENGTH", "COINCIDENT", "EXPAND", "COPY",    "BY",      "EDGE",
};

/// An expression: a term, then infix operators applied left to right.
/// Null when the words make no expression; `c` is then anywhere.
pub fn expr(arena: Allocator, c: *Cursor, p: *Program, depth: u8) Allocator.Error!?NodeId {
    if (depth >= max_nesting) return null;
    var left = try term(arena, c, p, depth + 1) orelse return null;
    var steps: u32 = 0;
    while (!c.done()) : (steps += 1) {
        assert(steps < c.end);
        const op: Node.Tag, const sel: ?Select, const negate: bool = if (c.eat("AND"))
            .{ .@"and", null, false }
        else if (c.eat("OR"))
            .{ .@"or", null, false }
        else if (c.eat("XOR"))
            .{ .xor, null, false }
        else if (selectWord(c, 0)) |s| blk: {
            c.at += 1;
            break :blk .{ .select, s, false };
        } else if (c.is("NOT") and selectWord(c, 1) != null) blk: {
            const s = selectWord(c, 1).?;
            c.at += 2;
            break :blk .{ .select, s, true };
        } else if (c.eat("NOT"))
            .{ .not, null, false }
        else
            break;
        const right = try term(arena, c, p, depth + 1) orelse return null;
        left = try combine(arena, p, op, sel, negate, left, right);
    }
    return left;
}

/// A name, a parenthesised expression or a prefix operation.
pub fn term(arena: Allocator, c: *Cursor, p: *Program, depth: u8) Allocator.Error!?NodeId {
    if (depth >= max_nesting or c.done()) return null;
    if (c.eatPunct("(")) {
        const inner = try expr(arena, c, p, depth + 1) orelse return null;
        return if (c.eatPunct(")")) inner else null;
    }
    inline for (.{ .{ "AND", Node.Tag.@"and" }, .{ "OR", Node.Tag.@"or" }, .{ "XOR", Node.Tag.xor } }) |row| {
        if (c.eat(row[0])) return binary(arena, c, p, depth, row[1], null, false);
    }
    if (selectWord(c, 0)) |s| {
        c.at += 1;
        return binary(arena, c, p, depth, .select, s, false);
    }
    if (c.is("NOT") and selectWord(c, 1) != null) {
        const s = selectWord(c, 1).?;
        c.at += 2;
        return binary(arena, c, p, depth, .select, s, true);
    }
    if (c.eat("NOT")) return binary(arena, c, p, depth, .not, null, false);
    if (c.eat("SIZE")) {
        const a = try term(arena, c, p, depth + 1) orelse return null;
        if (!c.eat("BY")) return null;
        const amount = try c.number(arena, p) orelse return null;
        const mode: SizeMode = if (c.eat("UNDEROVER")) .underover else if (c.eat("OVERUNDER")) .overunder else .plain;
        return try p.node(arena, .{ .tag = .size, .a = @backingInt(a), .b = try p.list(arena, &.{ @backingInt(amount), @backingInt(mode) }) });
    }
    inline for (.{ .{ "HOLES", Node.Tag.holes }, .{ "EXTENTS", Node.Tag.extents }, .{ "RECTANGLE", Node.Tag.rectangles } }) |row| {
        if (c.is(row[0]) and !c.isAt(1, "ENCLOSURE")) {
            c.at += 1;
            const a = try term(arena, c, p, depth + 1) orelse return null;
            return try p.node(arena, .{ .tag = row[1], .a = @backingInt(a), .b = 0 });
        }
    }
    inline for (.{ .{ "AREA", Node.Tag.with_area }, .{ "LENGTH", Node.Tag.with_length } }) |row| {
        if (c.eat(row[0])) {
            const a = try term(arena, c, p, depth + 1) orelse return null;
            const range = try c.bounds(arena, p) orelse return null;
            return try p.node(arena, .{ .tag = row[1], .a = @backingInt(a), .b = range });
        }
    }
    if (c.eat("COINCIDENT")) {
        if (!c.eat("EDGE")) return null;
        return binary(arena, c, p, depth, .coincident, null, false);
    }
    inline for (.{ .{ "INSIDE", Node.Tag.inside_part }, .{ "OUTSIDE", Node.Tag.outside_part } }) |row| {
        if (c.is(row[0]) and c.isAt(1, "EDGE")) {
            c.at += 2;
            return binary(arena, c, p, depth, row[1], null, false);
        }
    }
    if (c.eat("EXPAND")) {
        if (!c.eat("EDGE")) return null;
        const a = try term(arena, c, p, depth + 1) orelse return null;
        if (!(c.eat("OUTSIDE") and c.eat("BY"))) return null;
        const amount = try c.number(arena, p) orelse return null;
        return try p.node(arena, .{ .tag = .expand_out, .a = @backingInt(a), .b = @backingInt(amount) });
    }
    if (c.eat("COPY")) return term(arena, c, p, depth + 1);
    // `EXTENT` alone: the layout's extent. With a layer it is no term.
    if (c.is("EXTENT") and (c.at + 1 == c.end or c.toks.tags.items[c.at + 1] != .word or operationAt(c, 1))) {
        c.at += 1;
        return try p.node(arena, .{ .tag = .extent, .a = 0, .b = 0 });
    }
    for (operation_words) |w| if (c.is(w)) return null;
    if (c.done() or c.toks.tags.items[c.at] != .word) return null;
    const name = try layerName(arena, p, c.word().?);
    return try p.node(arena, .{ .tag = .layer, .a = @backingInt(name), .b = 0 });
}

/// The interned, lower-cased name of a layer.
pub fn layerName(arena: Allocator, p: *Program, text: []const u8) Allocator.Error!StrId {
    assert(text.len > 0);
    return p.intern(arena, try std.ascii.allocLowerString(arena, text));
}

// ---- private ----

/// Whether the word `k` ahead is an operator, so no layer operand.
fn operationAt(c: *const Cursor, k: u32) bool {
    for (operation_words) |w| if (c.isAt(k, w)) return true;
    return false;
}

fn selectWord(c: *const Cursor, k: u32) ?Select {
    if (c.isAt(k, "INTERACT")) return .interact;
    if (c.isAt(k, "INSIDE") and !c.isAt(k + 1, "EDGE")) return .inside;
    if (c.isAt(k, "OUTSIDE") and !c.isAt(k + 1, "EDGE")) return .outside;
    if (c.isAt(k, "ENCLOSE")) return .enclose;
    return null;
}

/// A prefix operation's two operands, then the node.
fn binary(arena: Allocator, c: *Cursor, p: *Program, depth: u8, op: Node.Tag, sel: ?Select, negate: bool) Allocator.Error!?NodeId {
    const a = try term(arena, c, p, depth + 1) orelse return null;
    const b = try term(arena, c, p, depth + 1) orelse return null;
    return try combine(arena, p, op, sel, negate, a, b);
}

fn combine(arena: Allocator, p: *Program, op: Node.Tag, sel: ?Select, negate: bool, a: NodeId, b: NodeId) Allocator.Error!NodeId {
    if (op == .select) {
        const extra = try p.list(arena, &.{ @backingInt(sel.?), @intFromBool(negate), @backingInt(b) });
        return p.node(arena, .{ .tag = .select, .a = @backingInt(a), .b = extra });
    }
    assert(sel == null and !negate);
    return p.node(arena, .{ .tag = op, .a = @backingInt(a), .b = @backingInt(b) });
}

// ---- tests ----

test "infix and prefix forms give the same rows; NOT INTERACT is a negated selection" {
    // Oracle: hand-derived trees. `(bulk NOT pwell) AND nwell` and `AND (NOT
    // bulk pwell) nwell` are both and(not(bulk, pwell), nwell);
    // `g NOT INTERACT vth` is select(g, interact, negated, vth).
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lex = @import("../lex.zig");
    const Line = @import("../lines.zig").Line;
    const vars: std.StringHashMapUnmanaged(@import("../../deck/units.zig").Dec) = .empty;
    const texts = [_][]const u8{ "(bulk NOT pwell) AND nwell", "AND (NOT Bulk pwell) NWELL", "g NOT INTERACT vth" };
    var shapes: [3][]const Node.Tag = undefined;
    var p: Program = .{};
    for (texts, 0..) |t, i| {
        var toks: lex.Tokens = .{};
        const lines = [_]Line{.{ .file = 0, .line = 1, .text = t }};
        try lex.lex(a, .svrf, &lines, &toks);
        var c: Cursor = .{ .toks = &toks, .lines = &lines, .at = 0, .end = toks.len(), .fold = true, .vars = &vars };
        const first: u32 = @intCast(p.nodes.len);
        _ = (try expr(a, &c, &p, 0)).?;
        try std.testing.expect(c.done());
        shapes[i] = try a.dupe(Node.Tag, p.nodes.items(.tag)[first..]);
    }
    try std.testing.expectEqualSlices(Node.Tag, &.{ .layer, .layer, .not, .layer, .@"and" }, shapes[0]);
    try std.testing.expectEqualSlices(Node.Tag, shapes[0], shapes[1]);
    try std.testing.expectEqualSlices(Node.Tag, &.{ .layer, .layer, .select }, shapes[2]);
    const sel = p.items(p.nodes.items(.b)[p.nodes.len - 1]);
    try std.testing.expectEqualSlices(u32, &.{ @backingInt(Select.interact), 1, @intCast(p.nodes.len - 2) }, sel);
    // Names fold: `Bulk` and `bulk` are one name.
    try std.testing.expectEqual(p.nodes.items(.a)[0], p.nodes.items(.a)[5]);
}
