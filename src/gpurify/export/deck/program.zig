//! A `measure` rule's program in the deck dump: the rule's row of
//! `Deck.measures` → `"measure":{"source","where","require","message",
//! "properties"}`, each expression a tree. No spec clause: the format is
//! GPurify's own. The language: docs/src/reference/deck/measure.md.
//!
//! An expression is one of: `{"column": name}`, a measured value of the
//! source (a length in nm, an area in nm2, a voltage in mV); `{"value": n,
//! "unit": u}`, a literal (`nm`, `nm2`, `mV`, or `1` for a bare number);
//! `{"op": o, "args": [...]}`, `o` as the deck spells it (`-` with one
//! argument negates, `if` takes the condition and its two branches).
//!
//! Contents:
//! - `pub fn writeProgram(w: *std.Io.Writer, measures: *const Measures, rule: []const u8) Error!void`
//! - `pub fn isErc(measures: *const Measures, rule: []const u8) bool`

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const ingest_deck = @import("ingest").deck;
const expr = ingest_deck.expr;
const measure = ingest_deck.measure;
const Measures = measure.Measures;
const answers = @import("answers.zig");
const Error = answers.Error;
const number = answers.number;
const writeString = @import("../json.zig").writeString;

/// The program of the `measure` rule `rule`, which `measures` holds.
/// `Unrepresentable`: an expression nested past four times the depth the
/// language reads, or a literal of a power of length past an area.
pub fn writeProgram(w: *Writer, measures: *const Measures, rule: []const u8) Error!void {
    const row = measures.rules.items[measures.find(rule).?];
    const e = measures.exprs.slice();
    assert(row.require < e.tag.len);
    try w.print("{{\"source\":\"{t}\",\"where\":", .{row.source});
    if (row.where == measure.no_node) try w.writeAll("null") else try node(w, e, row.where, 0);
    try w.writeAll(",\"require\":");
    try node(w, e, row.require, 0);
    try w.writeAll(",\"message\":");
    if (row.message.len == 0) try w.writeAll("null") else try writeString(w, row.message);
    try w.writeAll(",\"properties\":[");
    for (measures.propertiesOf(row), 0..) |p, k| {
        try w.writeAll(if (k > 0) ",{\"name\":" else "{\"name\":");
        try writeString(w, p.name);
        try w.writeAll(",\"value\":");
        try node(w, e, p.node, 0);
        try w.writeByte('}');
    }
    try w.writeAll("]}");
}

/// Whether the `measure` rule `rule` reads nets or devices, not shapes.
pub fn isErc(measures: *const Measures, rule: []const u8) bool {
    return measures.rules.items[measures.find(rule).?].source.isErc();
}

// ---- private ----

fn node(w: *Writer, e: expr.ExprTable, i: u32, depth: u32) Error!void {
    if (depth > 4 * expr.max_depth) return error.Unrepresentable;
    const n = e.node(i);
    const args: []const u32 = switch (n.tag.arity()) {
        0 => &.{},
        1 => &.{n.lhs},
        2 => &.{ n.lhs, n.rhs },
        3 => &.{ n.lhs, e.extra[n.rhs], e.extra[n.rhs + 1] },
    };
    switch (n.tag) {
        .column => return w.print("{{\"column\":\"{s}\"}}", .{measure.columns[n.lhs].name}),
        .number => {
            const unit = if (n.ty.volt) "mV" else switch (n.ty.length) {
                0 => "1",
                1 => "nm",
                2 => "nm2",
                else => return error.Unrepresentable,
            };
            try w.writeAll("{\"value\":");
            try number(w, e.numbers[n.lhs]);
            return w.print(",\"unit\":\"{s}\"}}", .{unit});
        },
        else => {}, // else: an operation over `args`
    }
    try w.print("{{\"op\":\"{s}\",\"args\":[", .{if (n.tag == .select) "if" else n.tag.symbol()});
    for (args, 0..) |a, k| {
        assert(a < i);
        if (k > 0) try w.writeByte(',');
        try node(w, e, a, depth + 1);
    }
    try w.writeAll("]}");
}
