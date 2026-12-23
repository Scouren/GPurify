//! A `measure` rule's expressions: tokens → typed nodes appended to
//! `p.out.measures.exprs`, children before parents. Precedence climbing,
//! loosest first: `or`, `and`, `not`, the comparisons, `+ -`, `* /`, unary
//! `-`; atoms are numbers with their units, the source's columns, `let`
//! names bound to numbers, `min max abs sqrt` calls, parentheses and
//! `if c then a else b`. Every node is typed as it is made, so a dimension
//! error is reported where it is written, with its code. The language:
//! docs/src/reference/deck/measure.md. A device property program
//! (parse/props.zig) reads the same language in its own scope: its names
//! are its properties, its calls also the geometry functions, its nodes
//! go to `p.out.programs.exprs`, and a division by a constant zero is
//! refused where it is written (E3903).
//!
//! Contents:
//! - `pub const Typed = struct { node: u32, ty: Ty, span: Span }`, `pub const Scope = union(enum)`
//! - `pub fn expression(p: *Parser, scope: Scope) PErr!Typed`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Val = parser.Val;
const convert = @import("../convert.zig");
const kinds = @import("../kinds.zig");
const Dec = @import("../units.zig").Dec;
const expr = @import("../expr.zig");
const Tag = expr.Tag;
const Ty = expr.Ty;
const measure = @import("../measure.zig");
const Shape = measure.Shape;
const parse_props = @import("props.zig");

/// A node, its type, and the text it was read from.
pub const Typed = struct { node: u32, ty: Ty, span: Span };

/// What an expression's names read: a `measure` rule's source columns, or
/// the program being read (its properties, the geometry functions).
pub const Scope = union(enum) {
    measure: Shape,
    program: *parse_props.Reading,
};

/// Binding power: `or` 1, `and` 2, `not` 3, comparisons 4, `+ -` 5, `* /` 6.
const not_power = 3;

const Infix = struct { tag: Tag, power: u8 };

/// One whole expression; stops before a token no operator takes (`,` `)`
/// `then` `else`, the end of the line).
pub fn expression(p: *Parser, scope: Scope) PErr!Typed {
    const before = exprsOf(p, scope).len();
    const out = try binary(p, scope, 0, 0);
    assert(out.node >= before);
    assert(out.node + 1 == exprsOf(p, scope).len());
    return out;
}

// ---- private ----

/// The node table `scope`'s expressions grow.
fn exprsOf(p: *Parser, scope: Scope) *expr.Exprs {
    return switch (scope) {
        .measure => &p.out.measures.exprs,
        .program => &p.out.programs.exprs,
    };
}

/// The infix operator at the current token, if any.
fn infix(p: *const Parser) ?Infix {
    const ops = [_]struct { []const u8, Tag, u8 }{
        .{ "or", .@"or", 1 }, .{ "and", .@"and", 2 },
        .{ "<", .lt, 4 },     .{ "<=", .le, 4 },
        .{ ">", .gt, 4 },     .{ ">=", .ge, 4 },
        .{ "==", .eq, 4 },    .{ "!=", .ne, 4 },
        .{ "+", .add, 5 },    .{ "-", .sub, 5 },
        .{ "*", .mul, 6 },    .{ "/", .div, 6 },
    };
    for (ops) |op| if (p.is(op[0])) return .{ .tag = op[1], .power = op[2] };
    return null;
}

/// Operators of power at least `min`, left to right.
fn binary(p: *Parser, scope: Scope, min: u8, depth: u32) PErr!Typed {
    try deep(p, depth);
    var lhs = try prefix(p, scope, depth + 1);
    var steps: u32 = 0;
    while (infix(p)) |op| : (steps += 1) {
        assert(steps < expr.max_nodes);
        if (op.power < min) break;
        _ = p.bump();
        const rhs = try binary(p, scope, op.power + 1, depth + 1);
        lhs = try combine(p, scope, op.tag, lhs, rhs);
    }
    return lhs;
}

/// `-x`, `not c`, or an atom.
fn prefix(p: *Parser, scope: Scope, depth: u32) PErr!Typed {
    try deep(p, depth);
    const t = p.peek();
    if (p.eat("-")) {
        const operand = try prefix(p, scope, depth + 1);
        return unary(p, scope, .neg, .{ .start = t.start, .end = operand.span.end }, operand);
    }
    if (p.eat("not")) {
        const operand = try binary(p, scope, not_power + 1, depth + 1);
        return unary(p, scope, .not, .{ .start = t.start, .end = operand.span.end }, operand);
    }
    return atom(p, scope, depth);
}

fn atom(p: *Parser, scope: Scope, depth: u32) PErr!Typed {
    const t = p.peek();
    const span: Span = .{ .start = t.start, .end = t.end };
    switch (t.tok) {
        .num => {
            _ = p.bump();
            return literal(p, scope, .{ .num = .{ .text = p.src[t.start..t.unit_at], .unit = p.src[t.unit_at..t.end], .neg = false, .span = span } });
        },
        .ident => {
            _ = p.bump();
            const name = p.text(t);
            if (std.mem.eql(u8, name, "if")) return select(p, scope, t.start, depth);
            if (p.is("(")) return call(p, scope, name, span, depth);
            switch (scope) {
                .measure => |shape| if (measure.column(shape.source, name)) |at| {
                    const c = measure.columns[at];
                    if (!shape.fits(c)) return p.failCode(span, .E3109, "`{s}` of {s} needs {s}", .{ name, @tagName(shape.source), if (c.manhattan and !shape.manhattan) "a `manhattan` source" else if (c.two_layers) "a source over two layers" else "a source over one layer" });
                    return push(p, scope, .{ .tag = .column, .ty = c.ty, .lhs = at, .rhs = 0 }, span);
                },
                .program => |reading| if (try parse_props.property(p, reading, name, span)) |leaf| return push(p, scope, leaf, span),
            }
            const what = switch (scope) {
                .measure => |shape| try std.fmt.allocPrint(p.scratch, "a column of {s}", .{@tagName(shape.source)}),
                .program => "a property of the program",
            };
            const bound = p.bound(name) orelse return p.failCode(span, .E3101, "unknown name `{s}`: not {s} nor a `let` name", .{ name, what });
            if (bound != .num) return p.failCode(span, .E3101, "`{s}` is bound to {s}, not a number", .{ name, try bound.shown(p.scratch) });
            return literal(p, scope, bound.at(span));
        },
        .punct => if (p.eat("(")) {
            const inner = try binary(p, scope, 0, depth + 1);
            const close = try p.expect(")");
            return .{ .node = inner.node, .ty = inner.ty, .span = .{ .start = t.start, .end = close.end } };
        },
        .str, .rule_id, .newline, .eof => {},
    }
    return p.failTok(t, "expected a number, a name or `(`, found {s}", .{try p.found(t)});
}

/// A number and its unit: a length or area on the grid, a voltage in mV
/// (an ERC source's rule only), or a bare number (a whole one is a count),
/// `%` a hundredth.
fn literal(p: *Parser, scope: Scope, v: Val) PErr!Typed {
    assert(v == .num);
    const n = v.num;
    const span = n.span;
    var ty: Ty = .number(0);
    const value: f64 = if (n.unit.len == 0 or std.mem.eql(u8, n.unit, "%")) blk: {
        const d = Dec.parse(n.text, n.neg) orelse return p.fail(span, "number too long", .{});
        const scaled = if (n.unit.len == 0) d else d.shifted(-2);
        ty.count = n.unit.len == 0 and scaled.integer() != null and !n.neg;
        break :blk scaled.toF64();
    } else for (kinds.units) |u| {
        if (!std.mem.eql(u8, u.name, n.unit)) continue;
        switch (u.dim) {
            .length => {
                ty = .number(1);
                break @floatFromInt(try convert.length(p, v, "a length in an expression"));
            },
            .area => {
                ty = .number(2);
                break @floatFromInt(try convert.area(p, v, "an area in an expression"));
            },
            // Only a rule over nets or devices reads a voltage.
            .voltage => if (scope == .measure and scope.measure.source.isErc()) {
                ty = expr.voltage;
                const d = Dec.parse(n.text, n.neg) orelse return p.fail(span, "number too long", .{});
                break d.shifted(u.shift).toF64();
            } else return p.failCode(span, .E3105, "{s} is a voltage; only a rule over nets or devices reads voltages", .{try v.shown(p.scratch)}),
            else => return p.failCode(span, .E3105, "{s} is {s}; an expression reads lengths, areas and bare numbers{s}", .{ try v.shown(p.scratch), kinds.dimName(u.dim), if (scope == .measure and scope.measure.source.isErc()) ", and voltages" else "" }),
        }
    } else return p.failCode(span, .E3105, "unknown unit `{s}` (write a blank around `/`: `100nm / 2`)", .{n.unit});
    if (!(@abs(value) < 0x1p53)) return p.failCode(span, .E3111, "{s} is past 2^53 grid units, where a number stops being exact", .{try v.shown(p.scratch)});
    const ex = exprsOf(p, scope);
    const at: u32 = @intCast(ex.numbers.items.len);
    try ex.numbers.append(p.arena, value);
    return push(p, scope, .{ .tag = .number, .ty = ty, .lhs = at, .rhs = 0 }, span);
}

/// `min(a, b, ..)`, `max(a, b, ..)`, `abs(x)`, `sqrt(x)`; `min` and `max`
/// fold left. In a program, also a geometry function (parse/props.zig).
fn call(p: *Parser, scope: Scope, name: []const u8, span: Span, depth: u32) PErr!Typed {
    const functions = [_]struct { []const u8, Tag }{ .{ "min", .min }, .{ "max", .max }, .{ "abs", .abs }, .{ "sqrt", .sqrt } };
    const tag = for (functions) |f| {
        if (std.mem.eql(u8, f[0], name)) break f[1];
    } else switch (scope) {
        .measure => return p.failCode(span, .E3106, "unknown function `{s}`; expected min, max, abs or sqrt", .{name}),
        .program => |reading| {
            const leaf = try parse_props.geometry(p, reading, name, span);
            return push(p, scope, leaf, .{ .start = span.start, .end = p.toks[p.pos - 1].end });
        },
    };
    _ = try p.expect("(");
    const one = tag.arity() == 1;
    // `min` and `max` fold as they read, so the nodes are in the order
    // `min(min(a, b), c)` writes them.
    var acc = try binary(p, scope, 0, depth + 1);
    var n: usize = 1;
    while (p.eat(",")) : (n += 1) {
        if (n == expr.max_depth) return p.failCode(span, .E3112, "`{s}` takes at most {d} arguments", .{ name, expr.max_depth });
        const b = try binary(p, scope, 0, depth + 1);
        if (!one) acc = try combine(p, scope, tag, acc, b);
    }
    const close = try p.expect(")");
    const whole: Span = .{ .start = span.start, .end = close.end };
    if (one != (n == 1)) return p.failCode(whole, .E3106, "`{s}` takes {s} argument{s}, got {d}", .{ name, if (one) "one" else "two or more", if (one) "" else "s", n });
    if (one) return unary(p, scope, tag, whole, acc);
    return .{ .node = acc.node, .ty = acc.ty, .span = whole };
}

/// `if c then a else b`, `start` at the `if`.
fn select(p: *Parser, scope: Scope, start: u32, depth: u32) PErr!Typed {
    const c = try binary(p, scope, 0, depth + 1);
    if (!c.ty.condition) return p.failCode(c.span, .E3103, "`if` needs a condition, got a number", .{});
    _ = try p.expect("then");
    const a = try binary(p, scope, 0, depth + 1);
    _ = try p.expect("else");
    const b = try binary(p, scope, 0, depth + 1);
    const span: Span = .{ .start = start, .end = b.span.end };
    const ty = try typed(p, .select, a.ty, b.ty, span);
    const node = try exprsOf(p, scope).select(p.arena, c.node, a.node, b.node, ty);
    try capped(p, scope, span);
    return .{ .node = node, .ty = ty, .span = span };
}

fn unary(p: *Parser, scope: Scope, tag: Tag, span: Span, x: Typed) PErr!Typed {
    const ty = try typed(p, tag, x.ty, x.ty, span);
    return push(p, scope, .{ .tag = tag, .ty = ty, .lhs = x.node, .rhs = 0 }, span);
}

fn combine(p: *Parser, scope: Scope, tag: Tag, a: Typed, b: Typed) PErr!Typed {
    const span: Span = .{ .start = a.span.start, .end = b.span.end };
    const ty = try typed(p, tag, a.ty, b.ty, span);
    if (tag == .div and scope == .program) {
        if (parse_props.constant(exprsOf(p, scope).slice(), b.node, 0)) |v| if (v == 0) return p.failCode(b.span, .E3903, "`/` divides by a constant zero", .{});
    }
    return push(p, scope, .{ .tag = tag, .ty = ty, .lhs = a.node, .rhs = b.node }, span);
}

/// `tag`'s type over `a` and `b`, or its coded error at `span`.
fn typed(p: *Parser, tag: Tag, a: Ty, b: Ty, span: Span) PErr!Ty {
    return switch (expr.resultOf(tag, a, b)) {
        .ok => |ty| ty,
        .wants_condition => p.failCode(span, .E3103, "`{s}` needs conditions, got a number", .{tag.symbol()}),
        .wants_number => p.failCode(span, .E3104, "`{s}` needs numbers, got a condition", .{if (tag == .select) "if" else tag.symbol()}),
        .mismatch => p.failCode(span, .E3102, "`{s}` needs one dimension on both sides, got {s} and {s}", .{ if (tag == .select) "if" else tag.symbol(), dimension(a), dimension(b) }),
        .beyond => p.failCode(span, .E3111, "`{s}` gives {s}; an expression holds lengths up to the power {d}, and a root of an even power", .{ tag.symbol(), if (tag == .sqrt) "the root of an odd power of length" else "too high a power of length", expr.max_length_power }),
    };
}

fn dimension(ty: Ty) []const u8 {
    if (ty.volt) return "a voltage";
    return switch (ty.length) {
        0 => "a bare number",
        1 => "a length",
        2 => "an area",
        -1 => "one over a length",
        else => "a power of length",
    };
}

fn push(p: *Parser, scope: Scope, n: expr.Node, span: Span) PErr!Typed {
    const node = try exprsOf(p, scope).push(p.arena, n);
    try capped(p, scope, span);
    return .{ .node = node, .ty = n.ty, .span = span };
}

fn capped(p: *Parser, scope: Scope, span: Span) PErr!void {
    if (exprsOf(p, scope).len() > expr.max_nodes) return p.failCode(span, .E3112, "a deck's expressions hold at most {d} operations", .{expr.max_nodes});
}

fn deep(p: *Parser, depth: u32) PErr!void {
    if (depth <= expr.max_depth) return;
    const t = p.peek();
    return p.failCode(.{ .start = t.start, .end = t.end }, .E3112, "an expression nests at most {d} deep", .{expr.max_depth});
}
