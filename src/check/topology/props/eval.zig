//! The measure language's batch evaluator: a node range of an expression
//! table over one batch of rows, each node once per batch as a plain loop
//! over `lanes` rows, so the dispatch on a node's tag is per batch, never
//! per row. Two users: `measure` rules (deck/measure/program.zig, which
//! re-exports it) and device property programs (props/root.zig, L11); it
//! sits here, at the lower of their two levels, so both import it along
//! the order. Values are `f64` in grid units, conditions 1 and 0.
//!
//! Contents:
//! - `pub const lanes`, `pub const Batch`
//! - `pub fn evaluate(t: ExprTable, first: u32, last: u32, cols: []const Batch, vals: []Batch) void`
//! - `pub fn flag(b: bool) f64`, `pub inline fn binary(comptime tag: expr.Tag, x: f64, y: f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const expr = @import("ingest").deck.expr;
const ExprTable = expr.ExprTable;

/// Rows per batch: a whole number of AVX-512 vectors, small enough that a
/// rule's values stay in L2.
pub const lanes = 128;

/// One node's (or one column's) values over a batch.
pub const Batch = [lanes]f64;

comptime {
    assert(@sizeOf(Batch) == lanes * 8);
    assert(lanes % 8 == 0);
}

/// Nodes `first..last` (inclusive) of `t` into `vals[node - first]`, every
/// lane, the batch's rows first and padding after them. `cols` by a
/// `column` node's index: a `measure` rule's columns, or a property
/// program's loads.
pub fn evaluate(t: ExprTable, first: u32, last: u32, cols: []const Batch, vals: []Batch) void {
    assert(first <= last and last < t.tag.len);
    assert(vals.len == last - first + 1);
    for (first..last + 1) |at| {
        const i: u32 = @intCast(at);
        const out = &vals[i - first];
        const n = t.node(i);
        switch (n.tag) {
            .number => @memset(out, t.numbers[n.lhs]),
            .column => out.* = cols[n.lhs],
            .neg => for (out, &vals[n.lhs - first]) |*o, x| {
                o.* = -x;
            },
            .abs => for (out, &vals[n.lhs - first]) |*o, x| {
                o.* = @abs(x);
            },
            .sqrt => for (out, &vals[n.lhs - first]) |*o, x| {
                o.* = @sqrt(x);
            },
            .not => for (out, &vals[n.lhs - first]) |*o, x| {
                o.* = flag(x == 0);
            },
            .select => {
                const a = &vals[t.extra[n.rhs] - first];
                const b = &vals[t.extra[n.rhs + 1] - first];
                for (out, &vals[n.lhs - first], a, b) |*o, c, x, y| o.* = if (c != 0) x else y;
            },
            inline .add, .sub, .mul, .div, .min, .max, .lt, .le, .gt, .ge, .eq, .ne, .@"and", .@"or" => |tag| {
                for (out, &vals[n.lhs - first], &vals[n.rhs - first]) |*o, x, y| o.* = binary(tag, x, y);
            },
        }
    }
}

/// 1 or 0. A select of constants, which vectorises to a mask and an `and`;
/// `@floatFromInt(@intFromBool(b))` left a widening convert per lane
/// (probe: RESIDUE against the hand loop, 263 instructions to 167).
pub fn flag(b: bool) f64 {
    return if (b) 1 else 0;
}

/// One lane of a two-operand node; `tag` comptime, so each loop is one op.
pub inline fn binary(comptime tag: expr.Tag, x: f64, y: f64) f64 {
    return switch (tag) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => x / y,
        .min => @min(x, y),
        .max => @max(x, y),
        .lt => flag(x < y),
        .le => flag(x <= y),
        .gt => flag(x > y),
        .ge => flag(x >= y),
        .eq => flag(x == y),
        .ne => flag(x != y),
        // Branch-free: a product and a max of flags, never a short circuit.
        .@"and" => flag(x != 0) * flag(y != 0),
        .@"or" => @max(flag(x != 0), flag(y != 0)),
        else => comptime unreachable,
    };
}
