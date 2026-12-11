//! A parameter expression's text → its value in SI units: numbers with
//! their dialect's scale suffixes, parameters by name, `+ - * /`, `**` and
//! `^` (right-associative), unary signs, parentheses and the HSPICE and
//! ngspice functions below. The value carries whether it is bare, so a
//! deck's `netlist_scale` scales `w=wn` exactly when it would scale the
//! number `wn` stands for. Cites: ngspice manual §2.10 (.param, the
//! functions of B sources), HSPICE's `'...'` and `{...}` expression quotes,
//! Spectre's scale factors.
//!
//! Contents:
//! - `pub const Suffixes`, `pub const Value`, `pub const Env`, `Env.lookup(env: *const Env, name: StrId) ?Value`
//! - `pub const max_nesting`
//! - `pub fn number(text: []const u8, suffixes: Suffixes) ?Value`
//! - `pub fn eval(text: []const u8, suffixes: Suffixes, fold: bool, env: *const Env, strings: *const StrTable) EvalError!Value`
//! - `pub const EvalError`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;

/// How a number's scale suffix reads: SPICE's case-blind table (`meg`,
/// `mil`, then one letter, letters after it ignored), the same with `m` as
/// mega (CDL's `*.MEGA`), or Spectre's case-sensitive one-letter table
/// (`M` mega, `m` milli).
pub const Suffixes = enum { spice, spice_mega, spectre };

/// A value and whether it was written with no scale suffix anywhere.
pub const Value = struct { value: f64, bare: bool };

/// Parameters in scope: rows searched from the last, so an inner
/// definition shadows an outer one. Names are interned as compared (SPICE
/// lower case, Spectre as written).
pub const Env = struct {
    names: []const StrId,
    values: []const Value,

    /// The innermost value of `name`, or null.
    pub fn lookup(env: *const Env, name: StrId) ?Value {
        assert(env.names.len == env.values.len);
        var at = env.names.len;
        while (at > 0) {
            at -= 1;
            if (env.names[at] == name) return env.values[at];
        }
        return null;
    }
};

/// The deepest parenthesis or function nesting an expression may have:
/// the evaluator recurses once per level.
pub const max_nesting: u32 = 64;

/// Why an expression has no value; `where` in `eval`'s report names the
/// offending text.
pub const EvalError = error{
    /// Text that is not an expression, a value that is not finite at any
    /// step (division by zero, the root of a negative, an overflow inside
    /// `min` or a denominator), an unknown function or
    /// nesting past `max_nesting`.
    BadExpression,
    /// A name no parameter in scope has.
    UndefinedParam,
};

/// A recursive-descent cursor; `depth` is bounded by `max_nesting`.
const Parser = struct {
    text: []const u8,
    at: usize = 0,
    suffixes: Suffixes,
    fold: bool,
    env: *const Env,
    strings: *const StrTable,

    fn skipSpace(p: *Parser) void {
        while (p.at < p.text.len and std.ascii.isWhitespace(p.text[p.at])) p.at += 1;
    }

    fn eat(p: *Parser, c: u8) bool {
        p.skipSpace();
        if (p.at < p.text.len and p.text[p.at] == c) {
            p.at += 1;
            return true;
        }
        return false;
    }

    /// `product (('+'|'-') product)*`
    fn sum(p: *Parser, depth: u32) EvalError!Value {
        if (depth > max_nesting) return error.BadExpression;
        var left = try p.product(depth);
        while (true) {
            if (p.eat('+')) {
                const right = try p.product(depth);
                left = try join(left, right, left.value + right.value);
            } else if (p.eat('-')) {
                const right = try p.product(depth);
                left = try join(left, right, left.value - right.value);
            } else return left;
        }
    }

    /// `unary (('*'|'/') unary)*`
    fn product(p: *Parser, depth: u32) EvalError!Value {
        var left = try p.unary(depth);
        while (true) {
            p.skipSpace();
            const two_stars = p.at + 1 < p.text.len and p.text[p.at] == '*' and p.text[p.at + 1] == '*';
            if (!two_stars and p.eat('*')) {
                const right = try p.unary(depth);
                left = try join(left, right, left.value * right.value);
            } else if (p.eat('/')) {
                const right = try p.unary(depth);
                if (right.value == 0) return error.BadExpression;
                left = try join(left, right, left.value / right.value);
            } else return left;
        }
    }

    /// A signed power: a sign binds looser than `**`, so `-x**2` is
    /// `-(x**2)`.
    fn unary(p: *Parser, depth: u32) EvalError!Value {
        if (depth > max_nesting) return error.BadExpression;
        if (p.eat('-')) {
            const v = try p.unary(depth + 1);
            return .{ .value = -v.value, .bare = v.bare };
        }
        if (p.eat('+')) return p.unary(depth + 1);
        return p.power(depth);
    }

    /// `primary (('**'|'^') unary)?`, right-associative.
    fn power(p: *Parser, depth: u32) EvalError!Value {
        const base = try p.primary(depth);
        p.skipSpace();
        const op_len: usize = if (std.mem.startsWith(u8, p.text[p.at..], "**")) 2 else if (p.at < p.text.len and p.text[p.at] == '^') 1 else 0;
        if (op_len == 0) return base;
        p.at += op_len;
        const exponent = try p.unary(depth + 1);
        return join(base, exponent, std.math.pow(f64, base.value, exponent.value));
    }

    /// A number, a parenthesised sum, a parameter or a function call.
    fn primary(p: *Parser, depth: u32) EvalError!Value {
        p.skipSpace();
        if (p.at >= p.text.len) return error.BadExpression;
        if (p.eat('(')) {
            const v = try p.sum(depth + 1);
            if (!p.eat(')')) return error.BadExpression;
            return v;
        }
        const c = p.text[p.at];
        if (std.ascii.isDigit(c) or c == '.') {
            const begin = p.at;
            p.at = digitsEnd(p.text, p.at);
            if (p.at < p.text.len and p.text[p.at] == '.') p.at = digitsEnd(p.text, p.at + 1);
            if (p.at < p.text.len and (p.text[p.at] == 'e' or p.text[p.at] == 'E')) {
                var exponent = p.at + 1;
                exponent += @intFromBool(exponent < p.text.len and (p.text[exponent] == '+' or p.text[exponent] == '-'));
                if (exponent < p.text.len and std.ascii.isDigit(p.text[exponent])) p.at = digitsEnd(p.text, exponent);
            }
            while (p.at < p.text.len and std.ascii.isAlphabetic(p.text[p.at])) p.at += 1;
            return number(p.text[begin..p.at], p.suffixes) orelse error.BadExpression;
        }
        if (!(std.ascii.isAlphabetic(c) or c == '_')) return error.BadExpression;
        const begin = p.at;
        while (p.at < p.text.len and (std.ascii.isAlphanumeric(p.text[p.at]) or p.text[p.at] == '_')) p.at += 1;
        const name = p.text[begin..p.at];
        if (p.eat('(')) return p.call(name, depth + 1);
        var buf: [256]u8 = undefined;
        if (name.len > buf.len) return error.UndefinedParam;
        const key = if (p.fold) std.ascii.lowerString(&buf, name) else name;
        const id = p.strings.get(key) orelse return error.UndefinedParam;
        return p.env.lookup(id) orelse error.UndefinedParam;
    }

    /// `name(args)`, the open parenthesis eaten.
    fn call(p: *Parser, name: []const u8, depth: u32) EvalError!Value {
        if (depth > max_nesting) return error.BadExpression;
        var args: [2]Value = undefined;
        var n: usize = 0;
        while (true) {
            if (n == args.len) return error.BadExpression;
            args[n] = try p.sum(depth + 1);
            n += 1;
            if (p.eat(')')) break;
            if (!p.eat(',')) return error.BadExpression;
        }
        var buf: [16]u8 = undefined;
        if (name.len > buf.len) return error.BadExpression;
        const f = functionOf(std.ascii.lowerString(&buf, name)) orelse return error.BadExpression;
        if (n != f.arity) return error.BadExpression;
        const a = args[0].value;
        const b = if (n == 2) args[1].value else 0;
        const bare = args[0].bare and (n == 1 or args[1].bare);
        const value: f64 = switch (f.op) {
            .sqrt => if (a < 0) return error.BadExpression else @sqrt(a),
            .abs => @abs(a),
            .exp => @exp(a),
            .ln => if (a <= 0) return error.BadExpression else @log(a),
            .log10 => if (a <= 0) return error.BadExpression else @log10(a),
            .pow => std.math.pow(f64, a, b),
            .min => @min(a, b),
            .max => @max(a, b),
            .floor => @floor(a),
            .ceil => @ceil(a),
            .int => @trunc(a),
            .sin => @sin(a),
            .cos => @cos(a),
            .tan => @tan(a),
            .atan => std.math.atan(a),
        };
        if (!std.math.isFinite(value)) return error.BadExpression;
        return .{ .value = value, .bare = bare };
    }
};

const Op = enum { sqrt, abs, exp, ln, log10, pow, min, max, floor, ceil, int, sin, cos, tan, atan };

/// A numeric literal: digits, an optional fraction and exponent, then the
/// scale suffix. Null when not a number or the suffix is unknown, never a
/// silent factor of one.
pub fn number(text: []const u8, suffixes: Suffixes) ?Value {
    var at: usize = @intFromBool(text.len > 0 and (text[0] == '+' or text[0] == '-'));
    const digits = at;
    at = digitsEnd(text, at);
    if (at < text.len and text[at] == '.') at = digitsEnd(text, at + 1);
    if (at == digits or (at == digits + 1 and text[digits] == '.')) return null;
    // An `e` is an exponent only when a digit follows, with or without a sign.
    if (at < text.len and (text[at] == 'e' or text[at] == 'E')) {
        var exponent = at + 1;
        exponent += @intFromBool(exponent < text.len and (text[exponent] == '+' or text[exponent] == '-'));
        if (exponent < text.len and std.ascii.isDigit(text[exponent])) at = digitsEnd(text, exponent);
    }
    const scale = scaleOf(text[at..], suffixes) orelse return null;
    const value = (std.fmt.parseFloat(f64, text[0..at]) catch return null) * scale;
    if (!std.math.isFinite(value)) return null;
    return .{ .value = value, .bare = at == text.len };
}

/// The value of `text`, its parameters looked up in `env` after folding
/// to lower case when `fold` (SPICE) or as written (Spectre). One pair of
/// enclosing `'...'` or `{...}` quotes is dropped.
pub fn eval(text: []const u8, suffixes: Suffixes, fold: bool, env: *const Env, strings: *const StrTable) EvalError!Value {
    var p: Parser = .{ .text = unquote(text), .suffixes = suffixes, .fold = fold, .env = env, .strings = strings };
    const v = try p.sum(0);
    p.skipSpace();
    if (p.at != p.text.len) return error.BadExpression;
    if (!std.math.isFinite(v.value)) return error.BadExpression;
    return v;
}

// ---- private ----

/// Each function a name calls, with its arity: ngspice's `log` is the
/// natural logarithm, as `ln`; `pwr` is `pow`.
fn functionOf(name: []const u8) ?struct { op: Op, arity: usize } {
    const table = [_]struct { []const u8, Op, usize }{
        .{ "sqrt", .sqrt, 1 }, .{ "abs", .abs, 1 },     .{ "exp", .exp, 1 },
        .{ "ln", .ln, 1 },     .{ "log", .ln, 1 },      .{ "log10", .log10, 1 },
        .{ "pow", .pow, 2 },   .{ "pwr", .pow, 2 },     .{ "min", .min, 2 },
        .{ "max", .max, 2 },   .{ "floor", .floor, 1 }, .{ "ceil", .ceil, 1 },
        .{ "int", .int, 1 },   .{ "sin", .sin, 1 },     .{ "cos", .cos, 1 },
        .{ "tan", .tan, 1 },   .{ "atan", .atan, 1 },
    };
    for (table) |row| if (std.mem.eql(u8, row[0], name)) return .{ .op = row[1], .arity = row[2] };
    return null;
}

/// A binary result: bare only when both operands were. A result that is
/// not finite is refused here, where it arises: a later `min`, `max`,
/// division or function could turn it into a finite wrong number.
fn join(a: Value, b: Value, value: f64) EvalError!Value {
    if (!std.math.isFinite(value)) return error.BadExpression;
    return .{ .value = value, .bare = a.bare and b.bare };
}

/// `text` without one pair of enclosing `'...'`, `"..."` or `{...}`.
fn unquote(text: []const u8) []const u8 {
    if (text.len >= 2) {
        const open = text[0];
        const close = text[text.len - 1];
        if ((open == '\'' and close == '\'') or (open == '"' and close == '"') or (open == '{' and close == '}')) return text[1 .. text.len - 1];
    }
    return text;
}

fn digitsEnd(text: []const u8, from: usize) usize {
    var at = from;
    while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
    return at;
}

/// The factor a suffix scales by, or null for an unknown one.
fn scaleOf(suffix: []const u8, suffixes: Suffixes) ?f64 {
    if (suffix.len == 0) return 1.0;
    switch (suffixes) {
        .spectre => {
            if (suffix.len != 1) return null;
            return switch (suffix[0]) {
                'T' => 1e12,
                'G' => 1e9,
                'M' => 1e6,
                'K', 'k' => 1e3,
                '_' => 1.0,
                '%', 'c' => 1e-2,
                'm' => 1e-3,
                'u' => 1e-6,
                'n' => 1e-9,
                'p' => 1e-12,
                'f' => 1e-15,
                'a' => 1e-18,
                else => null,
            };
        },
        .spice, .spice_mega => {
            const head = suffix[0..@min(suffix.len, 3)];
            // `meg` and `mil` before `m`: a megohm read as a milliohm is out by 1e9.
            if (std.ascii.eqlIgnoreCase(head, "meg")) return 1e6;
            if (std.ascii.eqlIgnoreCase(head, "mil")) return 25.4e-6;
            return switch (std.ascii.toLower(suffix[0])) {
                't' => 1e12,
                'g' => 1e9,
                'x' => 1e6,
                'k' => 1e3,
                'm' => if (suffixes == .spice_mega) 1e6 else 1e-3,
                'u' => 1e-6,
                'n' => 1e-9,
                'p' => 1e-12,
                'f' => 1e-15,
                'a' => 1e-18,
                else => null,
            };
        },
    }
}

// ---- tests ----

test "an expression evaluates by the usual precedence, its parameters looked up" {
    // Oracle: hand-worked arithmetic. 2*wn+1u with wn = 0.5u is 2e-6;
    // `2**3**2` is 2^9 = 512 (right-associative); sqrt(16)/4 is 1;
    // max(1, -3) is 1; a quoted and a braced form read as the bare one.
    var strings: StrTable = .empty;
    defer strings.deinit(std.testing.allocator);
    const wn = try strings.intern(std.testing.allocator, "wn");
    const env: Env = .{ .names = &.{wn}, .values = &.{.{ .value = 0.5e-6, .bare = false }} };
    const cases = [_]struct { []const u8, f64, bool }{
        .{ "2*wn+1u", 2e-6, false },  .{ "'2*WN + 1u'", 2e-6, false }, .{ "2**3**2", 512, true },
        .{ "{sqrt(16)/4}", 1, true }, .{ "max(1, -3)", 1, true },      .{ "-(2-5)^2", -9, true },
        .{ "3", 3, true },            .{ "1.5k", 1500, false },
    };
    for (cases) |c| {
        const got = try eval(c[0], .spice, true, &env, &strings);
        try std.testing.expectApproxEqRel(c[1], got.value, 1e-12);
        try std.testing.expectEqual(c[2], got.bare);
    }
    try std.testing.expectError(error.UndefinedParam, eval("w2*2", .spice, true, &env, &strings));
    try std.testing.expectError(error.BadExpression, eval("1/0", .spice, true, &env, &strings));
    try std.testing.expectError(error.BadExpression, eval("sqrt(-1)", .spice, true, &env, &strings));
    try std.testing.expectError(error.BadExpression, eval("2*(3", .spice, true, &env, &strings));
    try std.testing.expectError(error.BadExpression, eval("frob(1)", .spice, true, &env, &strings));
}

test "a non-finite intermediate value is refused where it arises, never folded into a finite one" {
    // Oracle: IEEE 754 by hand. 1e200*1e200 overflows to +inf, 0*inf is
    // NaN; min/max drop a NaN operand, 1/inf is 0, atan(inf) is pi/2,
    // exp(-inf) is 0 and inf**0 is 1, so each of these would come out
    // finite and wrong unless refused at the operation that overflowed.
    var strings: StrTable = .empty;
    defer strings.deinit(std.testing.allocator);
    const env: Env = .{ .names = &.{}, .values = &.{} };
    const refused = [_][]const u8{
        "min(1, 0*(1e200*1e200))", "max(0, 0*(1e200*1e200))", "1/(1e200*1e200)",
        "atan(1e200*1e200)",       "exp(-(1e200*1e200))",     "(1e200*1e200)**0",
        "pow(1e200*1e200, 0)",     "1/(10**400)",             "(1e308+1e308)-(1e308+1e308)",
        "atan(2**2000)",
    };
    for (refused) |text| {
        std.testing.expectError(error.BadExpression, eval(text, .spice, true, &env, &strings)) catch |err| {
            std.debug.print("expression {s} was not refused\n", .{text});
            return err;
        };
    }
    // A large finite product still reads.
    try std.testing.expectApproxEqRel(1e300, (try eval("1e150*1e150", .spice, true, &env, &strings)).value, 1e-15);
}

test "scale suffixes follow the dialect: SPICE case-blind, CDL mega, Spectre case-sensitive" {
    // Oracle: the ngspice manual's scale factors (m milli, meg mega) and
    // Spectre's (M mega, m milli, single letters only); CDL's `*.MEGA`
    // reads `m` as mega.
    try std.testing.expectEqual(1e-3, number("1M", .spice).?.value);
    try std.testing.expectEqual(1e6, number("1meg", .spice).?.value);
    try std.testing.expectEqual(1e6, number("1M", .spice_mega).?.value);
    try std.testing.expectEqual(1e6, number("1M", .spectre).?.value);
    try std.testing.expectEqual(1e-3, number("1m", .spectre).?.value);
    try std.testing.expectEqual(null, number("1meg", .spectre));
    try std.testing.expectEqual(null, number("1uF", .spectre));
    try std.testing.expectEqual(1e-6, number("1uF", .spice).?.value);
    try std.testing.expectEqual(null, number(".", .spice));
}

test "nesting past the cap is refused, at the cap it reads" {
    // Oracle: construct-from-answer: `max_nesting` parentheses read; one
    // more is refused, never a stack overflow.
    var strings: StrTable = .empty;
    defer strings.deinit(std.testing.allocator);
    const env: Env = .{ .names = &.{}, .values = &.{} };
    var buf: [2 * max_nesting + 8]u8 = undefined;
    for ([_]struct { u32, bool }{ .{ max_nesting, true }, .{ max_nesting + 1, false } }) |c| {
        var w: std.Io.Writer = .fixed(&buf);
        for (0..c[0]) |_| try w.writeByte('(');
        try w.writeByte('1');
        for (0..c[0]) |_| try w.writeByte(')');
        const got = eval(w.buffered(), .spice, true, &env, &strings);
        if (c[1]) try std.testing.expectEqual(1, (try got).value) else try std.testing.expectError(error.BadExpression, got);
    }
}
