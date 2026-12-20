//! The measure language's expressions as rows: one node per operation, the
//! children of a node always before it, so the rows in order are an
//! evaluation order (a program). In: what `parse/expr.zig` appends. Out:
//! the node columns every later stage reads (lowering copies them, the
//! printer writes them back, the check module evaluates them per batch),
//! and the typing rules that give each node its dimension. The language:
//! docs/src/reference/deck/measure.md.
//!
//! A type is a number of some power of length (`length` the exponent: 1 a
//! length in grid units, 2 an area in square grid units, 0 a bare number) or
//! a condition. Lengths and areas are stored as `f64` grid units, exact
//! below 2^53. A rule over the extracted netlist (an ERC source) also reads
//! voltages: a bare power of length carrying `volt`, stored in millivolts.
//!
//! Contents:
//! - `pub const Tag = enum(u8)`, `Tag.arity(t: Tag) u2`, `Tag.symbol(t: Tag) []const u8`
//! - `pub const Ty = packed struct(u16)`, `Ty.number(length: i8) Ty`, `pub const condition: Ty`, `pub const voltage: Ty`, `Ty.eql(a: Ty, b: Ty) bool`
//! - `pub const Node = struct`, `pub const Exprs = struct`, `Exprs.len`, `Exprs.node`, `Exprs.push`, `Exprs.select`,
//!   `Exprs.slice(e: *const Exprs) ExprTable`
//! - `pub const ExprTable = struct`, `ExprTable.node(t: ExprTable, i: u32) Node`
//! - `pub const max_length_power`, `pub const max_nodes`, `pub const max_depth`
//! - `pub fn resultOf(tag: Tag, a: Ty, b: Ty) Typing`, `pub const Typing = union(enum)`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// What a node computes. `lhs` and `rhs` are child node indices unless the
/// tag's doc says otherwise; a child always has a lower index.
pub const Tag = enum(u8) {
    /// `lhs` indexes `numbers`: a literal in its engine unit.
    number,
    /// `lhs` is the column's index in its source's column table.
    column,
    /// `-lhs`.
    neg,
    add,
    sub,
    mul,
    div,
    /// `min(lhs, rhs)`; `min(a, b, c)` is `min(min(a, b), c)`.
    min,
    max,
    /// `abs(lhs)`.
    abs,
    /// `sqrt(lhs)`: an area's side, a bare number's root.
    sqrt,
    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    @"and",
    @"or",
    /// `not lhs`.
    not,
    /// `if lhs then extra[rhs] else extra[rhs + 1]`.
    select,

    /// How many child nodes the tag reads (`select` reads three).
    pub fn arity(t: Tag) u2 {
        return switch (t) {
            .number, .column => 0,
            .neg, .abs, .sqrt, .not => 1,
            .add, .sub, .mul, .div, .min, .max, .lt, .le, .gt, .ge, .eq, .ne, .@"and", .@"or" => 2,
            .select => 3,
        };
    }

    /// The deck spelling of an infix or prefix operator, or a function's name.
    pub fn symbol(t: Tag) []const u8 {
        return switch (t) {
            .number, .column, .select => "",
            .neg => "-",
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .min => "min",
            .max => "max",
            .abs => "abs",
            .sqrt => "sqrt",
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
            .eq => "==",
            .ne => "!=",
            .@"and" => "and",
            .@"or" => "or",
            .not => "not",
        };
    }
};

/// A node's type: a condition, or a number carrying a power of length; a
/// `count` number is a whole number of things (a column such as `holes`, a
/// bare whole literal), reported as a count.
pub const Ty = packed struct(u16) {
    /// Power of length: 1 a length, 2 an area, 0 a bare number.
    length: i8 = 0,
    condition: bool = false,
    count: bool = false,
    /// A voltage in mV; only with `length` 0. Added to, compared with and
    /// divided by voltages only; scaled by bare numbers.
    volt: bool = false,
    _pad: u5 = 0,

    /// A number of length power `length`.
    pub fn number(length: i8) Ty {
        return .{ .length = length };
    }

    /// Same type, ignoring `count`.
    pub fn eql(a: Ty, b: Ty) bool {
        return a.condition == b.condition and a.length == b.length and a.volt == b.volt;
    }
};

/// The type of a comparison, `and`, `or` and `not`.
pub const condition: Ty = .{ .condition = true };

/// The type of a voltage, in mV.
pub const voltage: Ty = .{ .volt = true };

/// The largest power of length a node may carry: an area times an area is
/// the most any rule needs.
pub const max_length_power = 4;

/// Nodes one deck holds, over all its `measure` rules.
pub const max_nodes = 1 << 16;

/// How deep parentheses and operators may nest in one expression.
pub const max_depth = 64;

/// One node, read whole.
pub const Node = struct { tag: Tag, ty: Ty, lhs: u32, rhs: u32 };

/// The nodes, column by column, as the parser grows them in an arena.
pub const Exprs = struct {
    tag: std.ArrayList(Tag) = .empty,
    ty: std.ArrayList(Ty) = .empty,
    lhs: std.ArrayList(u32) = .empty,
    rhs: std.ArrayList(u32) = .empty,
    /// Literals, by `number` nodes' `lhs`.
    numbers: std.ArrayList(f64) = .empty,
    /// `select`'s then and else nodes, by its `rhs`.
    extra: std.ArrayList(u32) = .empty,

    pub fn len(e: *const Exprs) u32 {
        return @intCast(e.tag.items.len);
    }

    pub fn node(e: *const Exprs, i: u32) Node {
        return .{ .tag = e.tag.items[i], .ty = e.ty.items[i], .lhs = e.lhs.items[i], .rhs = e.rhs.items[i] };
    }

    /// Appends `n` and returns its index. Asserts its children come before it.
    pub fn push(e: *Exprs, arena: Allocator, n: Node) Allocator.Error!u32 {
        const at = e.len();
        if (n.tag.arity() >= 1 and n.tag != .number and n.tag != .column) assert(n.lhs < at);
        if (n.tag.arity() == 2) assert(n.rhs < at);
        try e.tag.append(arena, n.tag);
        try e.ty.append(arena, n.ty);
        try e.lhs.append(arena, n.lhs);
        try e.rhs.append(arena, n.rhs);
        assert(e.tag.items.len == e.rhs.items.len);
        return at;
    }

    /// Appends `if c then a else b` of type `ty`.
    pub fn select(e: *Exprs, arena: Allocator, c: u32, a: u32, b: u32, ty: Ty) Allocator.Error!u32 {
        const at: u32 = @intCast(e.extra.items.len);
        try e.extra.appendSlice(arena, &.{ a, b });
        return e.push(arena, .{ .tag = .select, .ty = ty, .lhs = c, .rhs = at });
    }

    /// The columns as slices, valid while the lists do not grow.
    pub fn slice(e: *const Exprs) ExprTable {
        return .{ .tag = e.tag.items, .ty = e.ty.items, .lhs = e.lhs.items, .rhs = e.rhs.items, .numbers = e.numbers.items, .extra = e.extra.items };
    }
};

/// The nodes of a lowered deck: `Exprs` frozen.
pub const ExprTable = struct {
    tag: []const Tag = &.{},
    ty: []const Ty = &.{},
    lhs: []const u32 = &.{},
    rhs: []const u32 = &.{},
    numbers: []const f64 = &.{},
    extra: []const u32 = &.{},

    pub fn node(t: ExprTable, i: u32) Node {
        return .{ .tag = t.tag[i], .ty = t.ty[i], .lhs = t.lhs[i], .rhs = t.rhs[i] };
    }
};

/// A node's type from its operands', or why the operands do not fit.
pub const Typing = union(enum) {
    ok: Ty,
    /// A number where a condition goes (E3103).
    wants_condition,
    /// A condition where a number goes (E3104).
    wants_number,
    /// Two numbers of different dimensions summed or compared (E3102).
    mismatch,
    /// A power of length past `max_length_power`, or the root of an odd one (E3111).
    beyond,
};

/// The type of `tag` over operand types `a` and `b` (`b` unread for a
/// one-operand tag). `select` is typed over its two branches; its condition
/// is checked by the parser.
pub fn resultOf(tag: Tag, a: Ty, b: Ty) Typing {
    switch (tag) {
        .number, .column => unreachable, // leaves carry their own type
        .@"and", .@"or" => return if (a.condition and b.condition) .{ .ok = condition } else .wants_condition,
        .not => return if (a.condition) .{ .ok = condition } else .wants_condition,
        .neg, .abs => return if (a.condition) .wants_number else .{ .ok = a },
        .sqrt => {
            if (a.condition) return .wants_number;
            if (@rem(a.length, 2) != 0 or a.volt) return .beyond;
            return .{ .ok = .number(@divExact(a.length, 2)) };
        },
        .add, .sub, .min, .max, .select => {
            if (tag == .select and a.condition and b.condition) return .{ .ok = condition };
            if (a.condition or b.condition) return .wants_number;
            if (a.length != b.length or a.volt != b.volt) return .mismatch;
            return .{ .ok = .{ .length = a.length, .count = a.count and b.count, .volt = a.volt } };
        },
        .lt, .le, .gt, .ge, .eq, .ne => {
            if (a.condition or b.condition) return .wants_number;
            return if (a.length == b.length and a.volt == b.volt) .{ .ok = condition } else .mismatch;
        },
        .mul, .div => {
            if (a.condition or b.condition) return .wants_number;
            if (a.volt or b.volt) return voltScaled(tag, a, b);
            const power = if (tag == .mul) @as(i16, a.length) + b.length else @as(i16, a.length) - b.length;
            if (@abs(power) > max_length_power) return .beyond;
            return .{ .ok = .{ .length = @intCast(power), .count = tag == .mul and a.count and b.count } };
        },
    }
}

// ---- private ----

/// `a * b` or `a / b` where one side is a voltage: a voltage scaled by a
/// bare number, or the bare ratio of two voltages; anything else is past
/// what a report can show.
fn voltScaled(tag: Tag, a: Ty, b: Ty) Typing {
    assert(tag == .mul or tag == .div);
    assert(a.volt or b.volt);
    if (a.length != 0 or b.length != 0) return .beyond;
    if (a.volt and b.volt) return if (tag == .div) .{ .ok = .number(0) } else .beyond;
    if (b.volt and tag == .div) return .beyond;
    return .{ .ok = voltage };
}

// ---- tests ----

test "voltages add to voltages and scale by bare numbers" {
    // Oracle: dimensional analysis by hand: mV + mV is mV, mV / mV a bare
    // ratio, mV * mV and 1 / mV no quantity a report shows, mV + nm nothing.
    const v = voltage;
    const bare: Ty = .number(0);
    try std.testing.expect(resultOf(.add, v, v).ok.volt);
    try std.testing.expectEqual(Typing.mismatch, resultOf(.add, v, bare));
    try std.testing.expectEqual(Typing.mismatch, resultOf(.ge, v, .number(1)));
    try std.testing.expect(resultOf(.le, v, v).ok.condition);
    try std.testing.expect(!resultOf(.div, v, v).ok.volt);
    try std.testing.expect(resultOf(.mul, bare, v).ok.volt);
    try std.testing.expect(resultOf(.div, v, bare).ok.volt);
    try std.testing.expectEqual(Typing.beyond, resultOf(.mul, v, v));
    try std.testing.expectEqual(Typing.beyond, resultOf(.div, bare, v));
    try std.testing.expectEqual(Typing.beyond, resultOf(.mul, v, .number(1)));
    try std.testing.expectEqual(Typing.beyond, resultOf(.sqrt, v, v));
    try std.testing.expect(!voltage.eql(bare));
}

test "types follow the dimensions" {
    // Oracle: dimensional analysis by hand: a length times a length is an
    // area, an area over a length a length, a length plus an area nothing,
    // the root of an area a length and of a length nothing exact.
    const len: Ty = .number(1);
    const area: Ty = .number(2);
    try std.testing.expectEqual(@as(i8, 2), resultOf(.mul, len, len).ok.length);
    try std.testing.expectEqual(@as(i8, 1), resultOf(.div, area, len).ok.length);
    try std.testing.expectEqual(Typing.mismatch, resultOf(.add, len, area));
    try std.testing.expectEqual(@as(i8, 1), resultOf(.sqrt, area, area).ok.length);
    try std.testing.expectEqual(Typing.beyond, resultOf(.sqrt, len, len));
    try std.testing.expect(resultOf(.ge, len, len).ok.condition);
    try std.testing.expectEqual(Typing.wants_condition, resultOf(.@"and", len, condition));
    try std.testing.expectEqual(Typing.wants_number, resultOf(.add, condition, len));
    try std.testing.expectEqual(Typing.beyond, resultOf(.mul, area, .number(3)));
}

test "node rows hold a byte tag and a two-byte type" {
    // Oracle: compiler-construction rule 1: tags are a byte; the type packs
    // the power, the condition and the count bits into two.
    try std.testing.expectEqual(1, @sizeOf(Tag));
    try std.testing.expectEqual(2, @sizeOf(Ty));
}
