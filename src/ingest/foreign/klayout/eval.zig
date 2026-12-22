//! One Ruby expression of a KLayout script → its value: literals, globals
//! and variables, operators with Ruby's precedence, the DSL's functions
//! (`input`, `polygons`, `labels`, `extent`, metrics, units) and the
//! methods of numbers and strings; a method on a layer goes to layer.zig.
//! Operators short-circuit as Ruby's do: the side not taken is read
//! `dry`, its words checked and nothing appended. A word, method or form
//! outside the subset refuses the statement by name (E3820, E3821). In:
//! a statement's token range. Out: a `Value`. Cites
//! docs/src/reference/deck/klayout.md (Expressions).
//!
//! Contents:
//! - `pub const Eval`, `Eval.expression`, `Eval.truthy`, `Eval.args`, `Eval.expect`, `Eval.peek`, `Eval.isAt`
//! - `pub const max_args`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const lex = @import("lex.zig");
const Tokens = lex.Tokens;
const state = @import("state.zig");
const Reader = state.Reader;
const Value = state.Value;
const Num = state.Num;
const Fail = state.Fail;
const Dec = @import("../../deck/units.zig").Dec;
const num = @import("../lower/num.zig");
const layer = @import("layer.zig");
const lvs = @import("lvs.zig");

/// The most arguments one call reads.
pub const max_args = 16;

/// One expression's reading over the tokens `at..end`.
pub const Eval = struct {
    r: *Reader,
    toks: *const Tokens,
    at: u32,
    end: u32,
    /// Reading a branch Ruby does not take: parse only, append nothing.
    dry: bool = false,
    depth: u32 = 0,

    pub fn expression(e: *Eval) Fail!Value {
        return e.binary(0);
    }

    /// Ruby's truth: everything but `nil` and `false`; a value only Ruby
    /// computes is refused, as its truth decides what the script does.
    pub fn truthy(e: *Eval, v: Value) Fail!bool {
        return switch (v) {
            .nil => false,
            .boolean => |b| b,
            .ruby => |what| e.r.refuse("a condition on {s}", .{what}, .E3822),
            .refused => |name| e.r.refuse("a condition on {s}, whose assignment is refused", .{name}, .E3807),
            .pairs => e.r.refuse("a condition on a check's edge pairs", .{}, .E3823),
            else => true,
        };
    }

    pub fn peek(e: *const Eval) []const u8 {
        return if (e.at < e.end) e.toks.text(e.at) else "";
    }

    /// Whether the token `k` ahead is punctuation or a word spelled `t`.
    pub fn isAt(e: *const Eval, k: u32, t: []const u8) bool {
        if (e.at + k >= e.end) return false;
        const tag = e.toks.tags.items[e.at + k];
        return (tag == .punct or tag == .word) and std.mem.eql(u8, e.toks.text(e.at + k), t);
    }

    pub fn expect(e: *Eval, t: []const u8) Fail!void {
        if (!e.isAt(0, t)) return e.r.refuse("expected `{s}` before `{s}`", .{ t, e.peek() }, .E3802);
        e.at += 1;
    }

    /// The arguments of a call, its `(` next or absent (no arguments).
    /// Named arguments and splats are refused.
    pub fn args(e: *Eval, out: *[max_args]Value) Fail![]Value {
        if (!e.isAt(0, "(")) return out[0..0];
        e.at += 1;
        var n: usize = 0;
        while (!e.isAt(0, ")")) {
            if (e.at >= e.end) return e.r.refuse("an unclosed `(`", .{}, .E3802);
            if (n == max_args) return e.r.refuse("a call with more than {d} arguments", .{max_args}, .E3802);
            if (e.isAt(0, "*") or e.isAt(0, "**") or e.isAt(0, "&")) return e.r.refuse("a splat argument", .{}, .E3820);
            if (e.at + 1 < e.end and e.toks.tags.items[e.at] == .word and std.mem.eql(u8, e.toks.text(e.at + 1), ":")) return e.r.refuse("a named argument `{s}:`", .{e.peek()}, .E3820);
            out[n] = try e.binary(3);
            if (out[n] == .refused and !e.dry) return e.r.refuse("{s}, whose assignment is refused", .{out[n].refused}, .E3807);
            if (e.isAt(0, "=>")) return e.r.refuse("a hash argument", .{}, .E3820);
            n += 1;
            if (!e.isAt(0, ",")) break;
            e.at += 1;
        }
        try e.expect(")");
        return out[0..n];
    }

    // ---- private ----

    fn binary(e: *Eval, min: u8) Fail!Value {
        e.depth += 1;
        defer e.depth -= 1;
        if (e.depth > max_depth) return e.r.refuse("an expression nested deeper than {d}", .{max_depth}, .E3812);
        var left = try e.unary();
        while (e.at < e.end) {
            const op = e.peek();
            const bp = binding(op) orelse break;
            if (bp < min or e.toks.tags.items[e.at] == .string or e.toks.tags.items[e.at] == .dstring) break;
            e.at += 1;
            left = try e.infix(op, bp, left);
        }
        return left;
    }

    fn infix(e: *Eval, op: []const u8, bp: u8, left: Value) Fail!Value {
        if (eql(op, "?")) {
            const take = if (e.dry) false else try e.truthy(left);
            const yes = try e.branch(take, 3);
            try e.expect(":");
            const no = try e.branch(!take, 3);
            return if (take) yes else no;
        }
        if (eql(op, "||") or eql(op, "or") or eql(op, "&&") or eql(op, "and")) {
            const left_true = if (e.dry) false else try e.truthy(left);
            const either = eql(op, "||") or eql(op, "or");
            // `a || b` reads `b` only when `a` is false; `a && b` only when true.
            const decided = either == left_true;
            const right = try e.branch(!decided, bp + 1);
            return if (decided) left else right;
        }
        const right = try e.binary(bp + 1);
        if (e.dry) return .nil;
        return e.operate(op, left, right);
    }

    /// Reads an operand; dry unless `taken`.
    fn branch(e: *Eval, taken: bool, bp: u8) Fail!Value {
        const was = e.dry;
        e.dry = was or !taken;
        defer e.dry = was;
        return e.binary(bp);
    }

    fn operate(e: *Eval, op: []const u8, left: Value, right: Value) Fail!Value {
        const r = e.r;
        if (r.redefined.contains(op)) return r.refuse("`{s}`, which the script defines itself", .{op}, .E3820);
        for ([2]Value{ left, right }) |v| if (v == .refused) return r.refuse("{s}, whose assignment is refused", .{v.refused}, .E3807);
        if (eql(op, "==") or eql(op, "!=")) {
            const same = try e.equal(left, right);
            return .{ .boolean = same == eql(op, "==") };
        }
        if (left == .layer or right == .layer) return layer.operator(r, op, left, right);
        if (left == .number and right == .number) {
            const a = left.number;
            const b = right.number;
            const float = a.float or b.float;
            if (eql(op, "+") or eql(op, "-")) {
                const nb: Dec = if (eql(op, "-")) num.negated(b.d) else b.d;
                return .{ .number = .{ .d = state.add(a.d, nb) orelse return r.refuse("a number too large", .{}, .E3801), .float = float, .exact = !float } };
            }
            if (eql(op, "*")) return .{ .number = .{ .d = state.mul(a.d, b.d) orelse return r.refuse("a number too large", .{}, .E3801), .float = float, .exact = !float } };
            if (eql(op, "/")) return .{ .number = .{ .d = if (float) try e.divide(a.d, b.d) else try e.floorDivide(a.d, b.d), .float = float, .exact = !float } };
            if (eql(op, "<") or eql(op, "<=") or eql(op, ">") or eql(op, ">=")) {
                const c = try e.order(a, b);
                const holds = if (eql(op, "<")) c < 0 else if (eql(op, "<=")) c <= 0 else if (eql(op, ">")) c > 0 else c >= 0;
                return .{ .boolean = holds };
            }
        }
        if (left == .string and right == .string and eql(op, "+")) {
            return .{ .string = .{ .text = try std.mem.concat(r.arena, u8, &.{ left.string.text, right.string.text }), .interp = left.string.interp or right.string.interp } };
        }
        if (left == .pairs or right == .pairs) return r.refuse("`{s}` on a check's edge pairs", .{op}, .E3823);
        if (eql(op, "..") and left == .number and right == .number) return .{ .range = .{ .lo = left.number, .hi = right.number } };
        if (eql(op, "..") or eql(op, "...")) return .{ .ruby = "a range" };
        return r.refuse("`{s}` on {s} and {s}", .{ op, @tagName(left), @tagName(right) }, .E3821);
    }

    fn equal(e: *Eval, a: Value, b: Value) Fail!bool {
        if (e.dry) return false;
        if (a == .ruby) return e.r.refuse("a comparison with {s}", .{a.ruby}, .E3822);
        if (b == .ruby) return e.r.refuse("a comparison with {s}", .{b.ruby}, .E3822);
        if (a == .string and a.string.interp or b == .string and b.string.interp) return e.r.refuse("a comparison with an interpolated string", .{}, .E3822);
        return switch (a) {
            .nil => b == .nil,
            .boolean => |x| b == .boolean and b.boolean == x,
            .number => |x| b == .number and try e.order(x, b.number) == 0,
            .string => |x| b == .string and eql(x.text, b.string.text),
            .word => |x| b == .word and eql(x, b.word),
            else => e.r.refuse("a comparison of {s} values", .{@tagName(a)}, .E3822),
        };
    }

    /// -1, 0 or 1 as `a` is below, equal to or above `b`. Two numbers equal
    /// as decimals, one of them computed in floats, Ruby may order either way.
    fn order(e: *Eval, a: Num, b: Num) Fail!i2 {
        const c = compare(a.d, b.d) orelse return e.r.refuse("a comparison of numbers too large", .{}, .E3801);
        if (c == 0 and !(a.exact and b.exact)) return e.r.refuse("a comparison float rounding decides", .{}, .E3822);
        return c;
    }

    /// Ruby's quotient of two integers, rounded down.
    fn floorDivide(e: *Eval, a: Dec, b: Dec) Fail!Dec {
        const x = a.integer() orelse return e.r.refuse("a division of a fraction", .{}, .E3804);
        const y = b.integer() orelse return e.r.refuse("a division by a fraction", .{}, .E3804);
        if (y == 0) return e.r.refuse("a division by zero", .{}, .E3801);
        return .{ .m = @divFloor(x, y), .e = 0 };
    }

    fn divide(e: *Eval, a: Dec, b: Dec) Fail!Dec {
        // Exact only by a divisor whose reciprocal is a finite decimal.
        const whole = b.integer() orelse return e.r.refuse("a division by a fraction", .{}, .E3804);
        if (whole == 0) return e.r.refuse("a division by zero", .{}, .E3801);
        const inv = num.gridOf(.{ .m = @intCast(@abs(whole)), .e = 0 }) orelse return e.r.refuse("a division by {d}, no finite decimal", .{whole}, .E3804);
        const q = state.mul(a, inv) orelse return e.r.refuse("a number too large", .{}, .E3801);
        return if (whole < 0) num.negated(q) else q;
    }

    fn unary(e: *Eval) Fail!Value {
        if (e.at >= e.end) return e.r.refuse("an expression ends early", .{}, .E3802);
        const t = e.peek();
        const tag = e.toks.tags.items[e.at];
        if (tag == .word and eql(t, "not")) {
            e.at += 1;
            const v = try e.binary(3);
            return if (e.dry) .nil else .{ .boolean = !try e.truthy(v) };
        }
        if (tag == .punct and eql(t, "!")) {
            e.at += 1;
            const v = try e.postfix(try e.primary());
            return if (e.dry) .nil else .{ .boolean = !try e.truthy(v) };
        }
        if (tag == .punct and eql(t, "-")) {
            e.at += 1;
            const v = try e.binary(13);
            if (e.dry) return .nil;
            if (v != .number) return e.r.refuse("`-` on {s}", .{@tagName(v)}, .E3821);
            return .{ .number = .{ .d = num.negated(v.number.d), .float = v.number.float, .exact = v.number.exact } };
        }
        if (tag == .word and eql(t, "defined?")) {
            e.at += 1;
            const paren = e.isAt(0, "(");
            if (paren) e.at += 1;
            if (e.at >= e.end) return e.r.refuse("defined? with nothing after it", .{}, .E3802);
            const name = e.peek();
            const kind = e.toks.tags.items[e.at];
            e.at += 1;
            if (paren) try e.expect(")");
            const known = switch (kind) {
                .global => e.r.globals.get(name[1..]),
                .word => e.r.vars.get(name),
                else => return e.r.refuse("defined? on `{s}`", .{name}, .E3822),
            };
            if (known != null and known.? == .refused) return e.r.refuse("defined? on {s}, whose assignment is refused", .{name}, .E3807);
            // A function's name is defined too, and only Ruby knows them all.
            if (known == null and kind == .word) return e.r.refuse("defined? on `{s}`", .{name}, .E3822);
            return .{ .boolean = known != null };
        }
        return e.postfix(try e.primary());
    }

    fn primary(e: *Eval) Fail!Value {
        const r = e.r;
        const t = e.peek();
        const tag = e.toks.tags.items[e.at];
        e.at += 1;
        switch (tag) {
            .number => {
                var digits: std.ArrayList(u8) = .empty;
                for (t) |c| if (c != '_') try digits.append(r.arena, c);
                const d = Dec.parse(digits.items, false) orelse return r.refuse("the number {s}", .{t}, .E3801);
                return .{ .number = .{ .d = d, .float = std.mem.indexOfAny(u8, t, ".eE") != null } };
            },
            .string, .dstring => return .{ .string = .{ .text = try unescape(r.arena, t), .interp = false } },
            .interp => return .{ .string = .{ .text = t, .interp = true } },
            .global => return r.globals.get(t[1..]) orelse if (rubys(t[1..])) .{ .ruby = try std.fmt.allocPrint(r.arena, "the global {s}", .{t}) } else .nil,
            .symbol => return .{ .ruby = try std.fmt.allocPrint(r.arena, "the symbol {s}", .{t}) },
            .ivar => return .{ .ruby = try std.fmt.allocPrint(r.arena, "the variable {s}", .{t}) },
            .literal => return .{ .ruby = "a literal only Ruby computes" },
            .bad => return r.refuse("`{s}`", .{t}, .E3801),
            .soft => return r.refuse("a block of several statements", .{}, .E3820),
            .newline => unreachable,
            .punct => {
                if (eql(t, "(")) {
                    const v = try e.binary(0);
                    try e.expect(")");
                    return v;
                }
                if (eql(t, "[")) {
                    // An array: its elements read, the array itself only Ruby's.
                    while (!e.isAt(0, "]")) {
                        if (e.at >= e.end) return r.refuse("an unclosed `[`", .{}, .E3802);
                        _ = try e.branch(false, 3);
                        if (!e.isAt(0, ",")) break;
                        e.at += 1;
                    }
                    try e.expect("]");
                    return .{ .ruby = "an array" };
                }
                if (eql(t, "{")) return r.refuse("a hash", .{}, .E3820);
                if (eql(t, "->")) return r.refuse("a lambda", .{}, .E3820);
                return r.refuse("`{s}`", .{t}, .E3801);
            },
            .word => return e.word(t),
        }
    }

    fn word(e: *Eval, t: []const u8) Fail!Value {
        const r = e.r;
        if (eql(t, "nil")) return .nil;
        if (eql(t, "true")) return .{ .boolean = true };
        if (eql(t, "false")) return .{ .boolean = false };
        const constructs = [_][]const u8{ "if", "unless", "case", "while", "until", "begin", "def", "class", "module", "lambda", "proc", "for", "yield", "self", "super", "return", "break", "next" };
        for (constructs) |c| if (eql(t, c)) return r.refuse("`{s}` inside an expression", .{t}, .E3820);
        if (!e.isAt(0, "(")) if (r.vars.get(t)) |v| return v;
        if (r.redefined.contains(t)) return r.refuse("{s}, which the script defines itself", .{t}, .E3820);
        if (r.mode == .lvs) if (try lvs.function(e, t)) |v| return v;
        if (!e.isAt(0, "(") and !e.dry and std.ascii.isLower(t[0]) and std.mem.indexOfAny(u8, t, "?!") == null and !isFunction(t)) {
            return r.refuse("{s}, which no earlier statement assigns", .{t}, .E3807);
        }
        if (std.ascii.isUpper(t[0])) {
            // `RBA::Region`, `Time`, `File`: Ruby's own classes.
            while (e.isAt(0, "::")) e.at += if (e.at + 1 < e.end) 2 else 1;
            return .{ .ruby = try std.fmt.allocPrint(r.arena, "the constant {s}", .{t}) };
        }
        var buf: [max_args]Value = undefined;
        const a = try e.args(&buf);
        if (e.dry) return .nil;
        for (words) |w| if (eql(t, w)) return .{ .word = w };
        for (state.control) |c| if (eql(t, c)) {
            try r.note(try std.fmt.allocPrint(r.arena, "`{s}`", .{t}), .N3851);
            return .nil;
        };
        if (eql(t, "angle_limit")) {
            if (a.len != 1 or a[0] != .number) return r.refuse("angle_limit wants one number", .{}, .E3802);
            return .{ .angle = a[0].number };
        }
        if (eql(t, "input") or eql(t, "polygons") or eql(t, "labels")) return layer.input(r, t, a);
        if (eql(t, "extent")) {
            if (a.len != 0) return r.refuse("extent of named cells", .{}, .E3821);
            return .{ .layer = .{ .node = try r.prog.node(r.arena, .{ .tag = .extent, .a = 0, .b = 0 }), .edges = false } };
        }
        if (eql(t, "source")) {
            if (a.len == 0) return .source;
            return .nil;
        }
        if (eql(t, "um") or eql(t, "micron") or eql(t, "nm") or eql(t, "mm")) {
            if (a.len != 1 or a[0] != .number) return r.refuse("{s} wants one number", .{t}, .E3802);
            return unit(r, t, a[0].number);
        }
        if (e.isAt(0, "{") or e.isAt(0, "do")) return r.refuse("a block passed to {s}", .{t}, .E3820);
        return r.refuse("the function {s}", .{t}, .E3821);
    }

    /// Method calls and constant paths after a value.
    fn postfix(e: *Eval, start: Value) Fail!Value {
        var v = start;
        var chain: u32 = 0;
        while (e.isAt(0, ".") or e.isAt(0, "&.")) : (chain += 1) {
            if (chain > max_depth) return e.r.refuse("a chain longer than {d}", .{max_depth}, .E3812);
            e.at += 1;
            if (e.isAt(0, "(")) return e.r.refuse("a call of a lambda (`.()`)", .{}, .E3820);
            if (e.at >= e.end or e.toks.tags.items[e.at] != .word) return e.r.refuse("a method name after `.`", .{}, .E3802);
            const name = e.peek();
            e.at += 1;
            if (e.isAt(0, "=") and !e.isAt(0, "==")) return e.r.refuse("an assignment to `.{s}`", .{name}, .E3820);
            v = try e.method(v, name);
            if (e.isAt(0, "{") or e.isAt(0, "do")) return e.r.refuse("a block passed to .{s}", .{name}, .E3820);
        }
        if (e.isAt(0, "[")) return e.r.refuse("an index `[..]`", .{}, .E3820);
        return v;
    }

    fn method(e: *Eval, recv: Value, name: []const u8) Fail!Value {
        const r = e.r;
        var buf: [max_args]Value = undefined;
        // `drc(...)`: the universal DRC's expression is no value of this reader.
        if (recv == .layer and eql(name, "drc")) return r.refuse("the universal DRC, .drc(...)", .{}, .E3821);
        const a = try e.args(&buf);
        if (e.dry) return .nil;
        if (recv == .refused) return r.refuse("{s}, whose assignment is refused", .{recv.refused}, .E3807);
        if (r.redefined.contains(name)) return r.refuse(".{s}, which the script defines itself", .{name}, .E3820);
        if (eql(name, "nil?")) return .{ .boolean = recv == .nil };
        switch (recv) {
            .layer => |l| return layer.method(r, l, name, a),
            .pairs => |p| return layer.pairsMethod(r, p, name, a),
            .source => {
                if (eql(name, "polygons") or eql(name, "input") or eql(name, "labels")) return layer.input(r, name, a);
                if (eql(name, "extent") and a.len == 0) return .{ .layer = .{ .node = try r.prog.node(r.arena, .{ .tag = .extent, .a = 0, .b = 0 }), .edges = false } };
                return .{ .ruby = try std.fmt.allocPrint(r.arena, "source.{s}", .{name}) };
            },
            .number => |n| {
                if (eql(name, "um") or eql(name, "micron") or eql(name, "nm") or eql(name, "mm")) return unit(r, name, n);
                if (eql(name, "dbu")) return .{ .number = .{ .d = try r.lengthOf(.{ .d = n.d, .float = false }), .float = true, .exact = false } };
                if (eql(name, "to_f")) return .{ .number = .{ .d = n.d, .float = true, .exact = n.exact } };
                if (eql(name, "to_i") and n.exact and n.d.integer() != null) return .{ .number = .{ .d = n.d, .float = false } };
                if (eql(name, "abs")) return .{ .number = .{ .d = .{ .m = @intCast(@abs(n.d.m)), .e = n.d.e }, .float = n.float, .exact = n.exact } };
            },
            .string => |s| if (!s.interp) {
                if (eql(name, "to_s") or eql(name, "strip")) return recv;
                if (eql(name, "downcase") or eql(name, "upcase")) {
                    const out = if (eql(name, "downcase")) try std.ascii.allocLowerString(r.arena, s.text) else try std.ascii.allocUpperString(r.arena, s.text);
                    return .{ .string = .{ .text = out, .interp = false } };
                }
                if (eql(name, "to_f") or eql(name, "to_i")) {
                    const d = Dec.parse(std.mem.trim(u8, s.text, " "), false) orelse return r.refuse("\"{s}\".{s}", .{ s.text, name }, .E3801);
                    return .{ .number = .{ .d = d, .float = eql(name, "to_f") } };
                }
                if (eql(name, "include?") and a.len == 1 and a[0] == .string and !a[0].string.interp) return .{ .boolean = std.mem.indexOf(u8, s.text, a[0].string.text) != null };
            },
            .nil => if (eql(name, "to_s")) return .{ .string = .{ .text = "", .interp = false } },
            .boolean => |b| if (eql(name, "to_s")) return .{ .string = .{ .text = if (b) "true" else "false", .interp = false } },
            .ruby => |what| return .{ .ruby = try std.fmt.allocPrint(r.arena, "{s}.{s}", .{ what, name }) },
            .word, .angle, .refused, .range, .split => {},
        }
        return r.refuse("the method .{s} on {s}", .{ name, @tagName(recv) }, .E3821);
    }
};

/// How deep an expression may nest (brackets, operators, chains).
const max_depth = 128;

/// The DSL's options and metrics: a check reads them by name.
const words = [_][]const u8{
    "euclidian",           "euclidean",              "square",                     "projection",
    "whole_edges",         "without_touching_edges", "without_touching_corners",   "shielded",
    "transparent",         "props_eq",               "props_ne",                   "props_copy",
    "negative",            "one_side_allowed",       "two_sides_allowed",          "two_connected_sides_allowed",
    "three_sides_allowed", "four_sides_allowed",     "two_opposite_sides_allowed", "not_opposite",
    "only_opposite",       "not_adjacent",           "only_adjacent",              "padding_zero",
    "padding_ignore",      "projection_limits",      "ignore_angle",               "min_projection",
    "max_projection",      "rectangles_only",        "not_rectangles",             "intra_polygon",
    "inter_polygon",
};

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether global `name` is one Ruby or KLayout sets, not the script.
fn rubys(name: []const u8) bool {
    const own = [_][]const u8{ "DEBUG", "FILENAME", "LOADED_FEATURES", "LOAD_PATH", "PROGRAM_NAME", "VERBOSE", "_", "stderr", "stdin", "stdout", "app", "drc_force_gc" };
    for (own) |o| if (eql(name, o)) return true;
    return name.len > 0 and std.ascii.isDigit(name[0]);
}

/// The DSL's functions and words an argument-free call may name.
fn isFunction(t: []const u8) bool {
    const known = [_][]const u8{ "extent", "source", "angle_limit", "input", "polygons", "labels", "um", "micron", "nm", "mm" };
    for (known) |k| if (eql(t, k)) return true;
    for (words) |w| if (eql(t, w)) return true;
    for (state.control) |c| if (eql(t, c)) return true;
    return false;
}

/// Ruby's binary operators by binding power; null for a token that is none.
fn binding(op: []const u8) ?u8 {
    const table = [_]struct { []const u8, u8 }{
        .{ "and", 1 }, .{ "or", 1 }, .{ "?", 3 },  .{ "..", 4 }, .{ "...", 4 }, .{ "||", 5 }, .{ "&&", 6 },
        .{ "==", 7 },  .{ "!=", 7 }, .{ "<", 8 },  .{ "<=", 8 }, .{ ">", 8 },   .{ ">=", 8 }, .{ "|", 9 },
        .{ "^", 9 },   .{ "&", 10 }, .{ "+", 11 }, .{ "-", 11 }, .{ "*", 12 },  .{ "/", 12 }, .{ "%", 12 },
        .{ "**", 14 },
    };
    for (table) |row| if (eql(op, row[0])) return row[1];
    return null;
}

/// -1, 0 or 1 as `a` is below, equal to or above `b`; null when they do not fit one exponent.
fn compare(a: Dec, b: Dec) ?i2 {
    const e = @min(a.e, b.e);
    const x = a.at(e) orelse return null;
    const y = b.at(e) orelse return null;
    return if (x < y) -1 else if (x > y) 1 else 0;
}

/// `x.um`, `x.nm`, `x.mm`: micrometres, as a float.
fn unit(r: *Reader, name: []const u8, n: Num) Fail!Value {
    const shift: i32 = if (eql(name, "nm")) -3 else if (eql(name, "mm")) 3 else 0;
    _ = r;
    return .{ .number = .{ .d = n.d.shifted(shift), .float = true, .exact = n.exact and shift == 0 } };
}

/// A string's text with `\\`, `\'` and `\"` decoded.
fn unescape(arena: Allocator, t: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, t, '\\') == null) return t;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < t.len) : (i += 1) {
        if (t[i] == '\\' and i + 1 < t.len) i += 1;
        try out.append(arena, t[i]);
    }
    assert(out.items.len <= t.len);
    return out.items;
}
