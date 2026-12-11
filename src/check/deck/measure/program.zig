//! A `measure` rule's program over one batch of rows: each node once per
//! batch, as a plain loop over `lanes` rows, so the dispatch on a node's tag
//! is per batch, never per row. In: the deck's node table, one rule's node
//! range, the batch's columns. Out: every node's value per row, conditions
//! as 1 and 0. Values are `f64` in grid units; `checkExact` says whether a
//! batch stayed where `f64` is exact.
//!
//! Contents:
//! - `pub const lanes`, `pub const Batch`, `pub const Columns`
//! - `pub fn evaluate(t: ExprTable, first: u32, last: u32, cols: *const Columns, vals: []Batch) void`
//! - `pub fn checkExact(vals: []const Batch, rows: u32) bool`
//! - `pub fn scalar(t: ExprTable, i: u32, row: []const f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const ingest_deck = @import("ingest").deck;
const expr = ingest_deck.expr;
const ExprTable = expr.ExprTable;
const measure = ingest_deck.measure;

/// Rows per batch: a whole number of AVX-512 vectors, small enough that a
/// rule's values stay in L2.
pub const lanes = 128;

/// One node's (or one column's) values over a batch.
pub const Batch = [lanes]f64;

/// Every column's values over a batch, by column index; a column the rule
/// does not read is left as it is.
pub const Columns = [measure.columns.len]Batch;

comptime {
    assert(@sizeOf(Batch) == lanes * 8);
    assert(lanes % 8 == 0);
}

/// Nodes `first..last` (inclusive) of `t` into `vals[node - first]`, every
/// lane, the batch's rows first and padding after them.
pub fn evaluate(t: ExprTable, first: u32, last: u32, cols: *const Columns, vals: []Batch) void {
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

/// Whether every value of the first `rows` lanes is finite and below
/// 2^53 in magnitude, where `f64` holds every grid unit exactly.
pub fn checkExact(vals: []const Batch, rows: u32) bool {
    assert(rows <= lanes);
    for (vals) |*node| for (node[0..rows]) |v| {
        if (!(@abs(v) < 0x1p53)) return false;
    };
    return true;
}

/// Node `i` of `t` for one row, by recursion over the tree: the oracle
/// `evaluate` is tested against. `row` holds the row's columns by index.
pub fn scalar(t: ExprTable, i: u32, row: []const f64) f64 {
    assert(i < t.tag.len);
    assert(row.len == measure.columns.len);
    const n = t.node(i);
    return switch (n.tag) {
        .number => t.numbers[n.lhs],
        .column => row[n.lhs],
        .neg => -scalar(t, n.lhs, row),
        .abs => @abs(scalar(t, n.lhs, row)),
        .sqrt => @sqrt(scalar(t, n.lhs, row)),
        .not => flag(scalar(t, n.lhs, row) == 0),
        .select => if (scalar(t, n.lhs, row) != 0) scalar(t, t.extra[n.rhs], row) else scalar(t, t.extra[n.rhs + 1], row),
        inline .add, .sub, .mul, .div, .min, .max, .lt, .le, .gt, .ge, .eq, .ne, .@"and", .@"or" => |tag| binary(tag, scalar(t, n.lhs, row), scalar(t, n.rhs, row)),
    };
}

// ---- private ----

/// 1 or 0. A select of constants, which vectorises to a mask and an `and`;
/// `@floatFromInt(@intFromBool(b))` left a widening convert per lane
/// (probe: RESIDUE against the hand loop, 263 instructions to 167).
fn flag(b: bool) f64 {
    return if (b) 1 else 0;
}

/// One lane of a two-operand node; `tag` comptime, so each loop is one op.
inline fn binary(comptime tag: expr.Tag, x: f64, y: f64) f64 {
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
