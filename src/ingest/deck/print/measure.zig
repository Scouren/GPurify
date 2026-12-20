//! A `measure` rule back to text: its `RuleSource` row (layers, the
//! source's parameters, `manhattan`, `warning`; an ERC source's models)
//! and its program, each expression written with
//! the fewest parentheses that read back to the same nodes. A literal is
//! written in its dimension's deck unit (`nm`, `nm2`, a bare number, `%`
//! for a fraction that is no count), so it reads back to the same value and
//! type. The language: docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub fn measureRule(p: *const Printer, r: RuleSource, warning: bool) PrintError![]const u8`

const std = @import("std");
const assert = std.debug.assert;
const source = @import("../source.zig");
const RuleSource = source.RuleSource;
const expr = @import("../expr.zig");
const Tag = expr.Tag;
const ExprTable = expr.ExprTable;
const measure = @import("../measure.zig");
const print_layers = @import("layers.zig");
const Printer = print_layers.Printer;
const PrintError = print_layers.PrintError;

/// The `rule` statement of the `measure` rule `r`.
pub fn measureRule(p: *const Printer, r: RuleSource, warning: bool) PrintError![]const u8 {
    assert(std.mem.eql(u8, r.kind, "measure"));
    const m = &p.source.measures;
    const row = m.rules.items[m.find(r.id) orelse return p.unprintable("rule {s}: a measure rule without its program", .{r.id})];
    const e = m.exprs.slice();
    if (row.require >= e.tag.len) return p.unprintable("rule {s}: its program has no `require`", .{r.id});
    var layers: std.ArrayList([]const u8) = .empty;
    for (r.layers) |layer| try layers.append(p.arena, if (print_layers.hidden(layer)) try p.expr(try p.row(layer)) else layer);
    var lengths: std.ArrayList([]const u8) = .empty;
    var models: std.ArrayList([]const u8) = .empty;
    for (r.params) |prm| {
        if (row.source == .devices and std.mem.eql(u8, prm.name, "model") and prm.value == .model) {
            try models.append(p.arena, prm.value.model);
            continue;
        }
        if (prm.value != .value) return p.unprintable("rule {s}: parameter {s} is no value", .{ r.id, prm.name });
        const v = prm.value.value;
        if (std.mem.eql(u8, prm.name, "manhattan") and v == .flag and v.flag) {
            try layers.append(p.arena, "manhattan");
        } else if (measure.param(row.source, prm.name) != null and v == .length) {
            try lengths.append(p.arena, try std.fmt.allocPrint(p.arena, "{s}: {s}", .{ prm.name, try p.dbu(v.length) }));
        } else if (!(std.mem.eql(u8, prm.name, "warning") and v == .flag)) return p.unprintable("rule {s}: a measure takes no parameter {s}", .{ r.id, prm.name });
    }
    var text: std.ArrayList(u8) = .empty;
    try text.print(p.arena, "rule {s}{s} measure(", .{ r.id, if (warning) " warning" else "" });
    switch (row.source) {
        .nets => try text.appendSlice(p.arena, "nets"),
        .devices => {
            if (models.items.len == 0) return p.unprintable("rule {s}: devices names no model", .{r.id});
            try text.print(p.arena, "devices({s})", .{try p.quotedAll(models.items, ", ")});
        },
        else => {
            try text.print(p.arena, "{s}({s}", .{ @tagName(row.source), try std.mem.join(p.arena, ", ", layers.items) });
            if (lengths.items.len > 0) try text.print(p.arena, "; {s}", .{try std.mem.join(p.arena, ", ", lengths.items)});
            try text.appendSlice(p.arena, ")");
        },
    }
    if (row.where != measure.no_node) try text.print(p.arena, ", where: {s}", .{try node(p, e, row.where, 0, 0)});
    try text.print(p.arena, ", require: {s}", .{try node(p, e, row.require, 0, 0)});
    if (row.message.len > 0) try text.print(p.arena, ", message: {s}", .{try p.quoted(row.message)});
    for (m.propertiesOf(row), 0..) |prop, k| try text.print(p.arena, "{s}{s} = {s}", .{ if (k == 0) ", property: " else ", ", prop.name, try node(p, e, prop.node, 0, 0) });
    try text.append(p.arena, ')');
    return text.items;
}

// ---- private ----

/// How tightly a node binds: the parser's binding powers, atoms 8.
fn power(tag: Tag) u8 {
    return switch (tag) {
        .select => 0,
        .@"or" => 1,
        .@"and" => 2,
        .not => 3,
        .lt, .le, .gt, .ge, .eq, .ne => 4,
        .add, .sub => 5,
        .mul, .div => 6,
        .neg => 7,
        .number, .column, .min, .max, .abs, .sqrt => 8,
    };
}

/// Node `i` as text, in parentheses when it binds looser than `min`.
fn node(p: *const Printer, e: ExprTable, i: u32, min: u8, depth: u32) PrintError![]const u8 {
    if (depth > 4 * expr.max_depth) return p.unprintable("an expression nests deeper than {d}", .{4 * expr.max_depth});
    const n = e.node(i);
    const a = p.arena;
    const text: []const u8 = switch (n.tag) {
        .number => try literal(p, e.numbers[n.lhs], n.ty),
        .column => measure.columns[n.lhs].name,
        .neg => try std.fmt.allocPrint(a, "-{s}", .{try node(p, e, n.lhs, 7, depth + 1)}),
        .not => try std.fmt.allocPrint(a, "not {s}", .{try node(p, e, n.lhs, 4, depth + 1)}),
        .abs, .sqrt => try std.fmt.allocPrint(a, "{s}({s})", .{ n.tag.symbol(), try node(p, e, n.lhs, 0, depth + 1) }),
        .min, .max => try std.fmt.allocPrint(a, "{s}({s}, {s})", .{ n.tag.symbol(), try node(p, e, n.lhs, 0, depth + 1), try node(p, e, n.rhs, 0, depth + 1) }),
        .select => try std.fmt.allocPrint(a, "if {s} then {s} else {s}", .{ try node(p, e, n.lhs, 0, depth + 1), try node(p, e, e.extra[n.rhs], 0, depth + 1), try node(p, e, e.extra[n.rhs + 1], 0, depth + 1) }),
        else => blk: {
            const k = power(n.tag);
            break :blk try std.fmt.allocPrint(a, "{s} {s} {s}", .{ try node(p, e, n.lhs, k, depth + 1), n.tag.symbol(), try node(p, e, n.rhs, k + 1, depth + 1) });
        },
    };
    return if (power(n.tag) < min) std.fmt.allocPrint(a, "({s})", .{text}) else text;
}

/// A literal in its deck unit: a voltage in `mV`, a length in `nm`, an area in `nm2`, a count
/// as a whole number, any other bare number as itself (`%` when whole, so
/// it reads back as no count).
fn literal(p: *const Printer, v: f64, ty: expr.Ty) PrintError![]const u8 {
    if (!(v >= 0) or !(v < 0x1p53)) return p.unprintable("the literal {d} is negative or past 2^53; a deck writes `-` and a magnitude", .{v});
    const whole = @floor(v) == v;
    // A voltage in mV, written as a decimal so it reads back exactly.
    if (ty.volt) return std.fmt.allocPrint(p.arena, "{d}mV", .{v});
    switch (ty.length) {
        1, 2 => {
            if (!whole) return p.unprintable("the literal {d} is no whole number of grid units", .{v});
            const raw: i128 = @intFromFloat(v);
            return if (ty.length == 1) p.dbu(@intCast(raw)) else p.area(raw);
        },
        0 => {
            if (!whole) return p.number(v);
            if (ty.count) return std.fmt.allocPrint(p.arena, "{d}", .{@as(u64, @intFromFloat(v))});
            return std.fmt.allocPrint(p.arena, "{d}%", .{@as(u64, @intFromFloat(v)) * 100});
        },
        else => return p.unprintable("a literal of length power {d}", .{ty.length}),
    }
}
