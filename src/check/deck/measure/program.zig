//! A `measure` rule's program over one batch of rows: each node once per
//! batch, as a plain loop over `lanes` rows, so the dispatch on a node's tag
//! is per batch, never per row. In: the deck's node table, one rule's node
//! range, the batch's columns. Out: every node's value per row, conditions
//! as 1 and 0. Values are `f64` in grid units; `checkExact` says whether a
//! batch stayed where `f64` is exact.
//!
//! Contents:
//! - `pub const lanes`, `pub const Batch`, `pub const evaluate` (topology/props/eval.zig), `pub const Columns`
//! - `pub fn checkExact(vals: []const Batch, rows: u32) bool`
//! - `pub fn scalar(t: ExprTable, i: u32, row: []const f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const ingest_deck = @import("ingest").deck;
const expr = ingest_deck.expr;
const ExprTable = expr.ExprTable;
const measure = ingest_deck.measure;
const eval = @import("../../topology/props/eval.zig");

/// Rows per batch (props/eval.zig).
pub const lanes = eval.lanes;

/// One node's (or one column's) values over a batch.
pub const Batch = eval.Batch;

/// Every column's values over a batch, by column index; a column the rule
/// does not read is left as it is.
pub const Columns = [measure.columns.len]Batch;

/// Nodes `first..last` (inclusive) of `t` into `vals[node - first]`, every
/// lane (topology/props/eval.zig, shared with property programs).
pub const evaluate = eval.evaluate;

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
        .not => eval.flag(scalar(t, n.lhs, row) == 0),
        .select => if (scalar(t, n.lhs, row) != 0) scalar(t, t.extra[n.rhs], row) else scalar(t, t.extra[n.rhs + 1], row),
        inline .add, .sub, .mul, .div, .min, .max, .lt, .le, .gt, .ge, .eq, .ne, .@"and", .@"or" => |tag| eval.binary(tag, scalar(t, n.lhs, row), scalar(t, n.rhs, row)),
    };
}
