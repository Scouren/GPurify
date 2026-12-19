//! PVL's per-model comparison statements → `control` rows, each onto the
//! compare control GPurify's deck has for it (docs/src/reference/deck/
//! lvs-controls.md, Comparison controls): `lvs_check_property` onto
//! `lvs trace`, `lvs_reduce_device` onto `lvs reduce` and its bracketed
//! merge program onto `lvs merge`. Only a tolerance of 0 is read: Pegasus
//! publishes no unit for a tolerance, and 0 is equality in any unit. A
//! program's step GPurify has no statement for (an `if`, a temporary) is
//! refused by name with the rest of the program, the reduction kept.
//! Cites docs/src/reference/deck/svrf.md (Comparison statements).
//!
//! Contents:
//! - `pub fn checkProperty(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8) Allocator.Error!void`
//! - `pub fn reduceDevice(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("program.zig");
const Program = program.Program;
const Where = program.Where;
const Control = program.Control;
const Cursor = @import("cursor.zig").Cursor;

/// The most parameters one `tolerance` list or `effective` list names.
const max_params = 16;

/// The functions a merge expression may call, as GPurify spells them.
const functions = [_][]const u8{ "sum", "min", "max", "sqrt", "count" };

/// `lvs_check_property <element>(<model>) <reference> <layout> -tolerance 0`
/// → `lvs trace "<model>" <reference> <layout> relative 0`.
pub fn checkProperty(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8) Allocator.Error!void {
    assert(cmd.len > 0);
    const rows_before = p.stmts.len;
    defer assert(p.stmts.len == rows_before + 1);
    const model = target(c) orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no model)", .{cmd}), .E3804);
    const reference = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
    const layout = c.word() orelse return p.refuse(arena, at, cmd, .E3802);
    if (!std.ascii.eqlIgnoreCase(c.word() orelse "", "-tolerance")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no -tolerance)", .{cmd}), .E3804);
    if (!zero(c) or !c.done()) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} -tolerance (other than 0)", .{cmd}), .E3804);
    const values = [_]u32{ try str(arena, p, model, false), try str(arena, p, reference, true), try str(arena, p, layout, true) };
    return p.stmt(arena, .control, at, @backingInt(Control.trace), try p.list(arena, &values));
}

/// `lvs_reduce_device <element> (<model>) -parallel|-series yes|no
/// [ tolerance P 0 ... effective P, ... P = <expression> ... ]`.
pub fn reduceDevice(arena: Allocator, c: *Cursor, p: *Program, at: Where, cmd: []const u8) Allocator.Error!void {
    assert(cmd.len > 0);
    const rows_before = p.stmts.len;
    defer assert(p.stmts.len > rows_before);
    const model = target(c) orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no model)", .{cmd}), .E3804);
    const law_word = c.word() orelse "";
    const law: u32 = if (std.ascii.eqlIgnoreCase(law_word, "-parallel")) 0 else if (std.ascii.eqlIgnoreCase(law_word, "-series")) 1 else return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ cmd, law_word }), .E3804);
    const value = c.word() orelse "";
    const on = std.ascii.eqlIgnoreCase(value, "yes");
    if (!on and !std.ascii.eqlIgnoreCase(value, "no")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s} {s}", .{ cmd, law_word, value }), .E3804);
    const model_id = try str(arena, p, model, false);
    var reduce: std.ArrayList(u32) = .empty;
    try reduce.appendSlice(arena, &.{ model_id, law, @intFromBool(on) });
    if (c.done()) return p.stmt(arena, .control, at, @backingInt(Control.reduce_model), try p.list(arena, reduce.items));
    if (!on or !c.eatPunct("[")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ cmd, c.peek() }), .E3804);

    // The program: a tolerance list, the effective list, then assignments.
    var effective: std.ArrayList([]const u8) = .empty;
    var merges: std.ArrayList([2]u32) = .empty;
    var refused: ?[]const u8 = null;
    var steps: u32 = 0;
    while (!c.done() and !c.isAt(0, "]") and refused == null) : (steps += 1) {
        assert(steps < c.end);
        if (c.is("tolerance")) {
            c.at += 1;
            var n: u32 = 0;
            while (n < max_params and c.at + 1 < c.end and c.toks.tags.items[c.at] == .word and c.toks.tags.items[c.at + 1] == .number) : (n += 1) {
                const param = c.word().?;
                if (!zero(c)) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... [tolerance {s}] (other than 0)", .{ cmd, param }), .E3804);
                try reduce.append(arena, try str(arena, p, param, true));
            }
            if (n == 0) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... [tolerance]", .{cmd}), .E3802);
        } else if (c.is("effective")) {
            c.at += 1;
            while (effective.items.len < max_params) {
                try effective.append(arena, c.word() orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... [effective]", .{cmd}), .E3802));
                if (!c.eatPunct(",")) break;
            }
        } else {
            const name = if (c.toks.tags.items[c.at] == .word) c.toks.text(c.at) else "";
            const listed = for (effective.items) |e| {
                if (std.ascii.eqlIgnoreCase(e, name)) break true;
            } else false;
            const save = c.at;
            var text: std.ArrayList(u8) = .empty;
            if (listed and c.isAt(1, "=")) {
                c.at += 2;
                if (try expression(arena, c, &text, 0)) {
                    try merges.append(arena, .{ try str(arena, p, name, true), @backingInt(try p.intern(arena, text.items)) });
                    continue;
                }
            }
            c.at = save;
            refused = try std.fmt.allocPrint(arena, "{s} ... [{s}]", .{ cmd, if (name.len > 0) name else c.peek() });
        }
    }
    if (refused == null and !c.isAt(0, "]")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... [", .{cmd}), .E3802);
    try p.stmt(arena, .control, at, @backingInt(Control.reduce_model), try p.list(arena, reduce.items));
    for (merges.items) |m| try p.stmt(arena, .control, at, @backingInt(Control.merge), try p.list(arena, &.{ model_id, law, m[0], m[1] }));
    if (refused) |what| try p.refuse(arena, at, what, .E3804);
}

// ---- private ----

/// `<element>(<model>)` or `<element> (<model>)`: the model's name.
fn target(c: *Cursor) ?[]const u8 {
    _ = c.word() orelse return null;
    if (!c.eatPunct("(")) return null;
    const model = c.word() orelse return null;
    return if (c.eatPunct(")")) model else null;
}

/// Consumes a number if it is zero.
fn zero(c: *Cursor) bool {
    if (c.done() or c.toks.tags.items[c.at] != .number) return false;
    const t = c.toks.text(c.at);
    for (t) |ch| if (ch != '0' and ch != '.') return false;
    c.at += 1;
    return true;
}

/// A name interned, lower-cased when `lower` (GPurify's parameter names).
fn str(arena: Allocator, p: *Program, text: []const u8, lower: bool) Allocator.Error!u32 {
    assert(text.len > 0);
    return @backingInt(try p.intern(arena, if (lower) try std.ascii.allocLowerString(arena, text) else text));
}

/// A merge expression in GPurify's spelling, appended to `out`: numbers,
/// parameters, `+ - * /`, unary `-`, parentheses and the calls `functions`
/// names. False, `c` anywhere, when the words make none.
fn expression(arena: Allocator, c: *Cursor, out: *std.ArrayList(u8), depth: u32) Allocator.Error!bool {
    if (depth > 16) return false;
    if (!try operand(arena, c, out, depth)) return false;
    var steps: u32 = 0;
    while (!c.done()) : (steps += 1) {
        assert(steps < c.end);
        const op = c.toks.text(c.at);
        const binary = c.toks.tags.items[c.at] == .punct and op.len == 1 and std.mem.indexOfScalar(u8, "+-*/", op[0]) != null;
        if (!binary) break;
        c.at += 1;
        try out.print(arena, " {s} ", .{op});
        if (!try operand(arena, c, out, depth)) return false;
    }
    return true;
}

fn operand(arena: Allocator, c: *Cursor, out: *std.ArrayList(u8), depth: u32) Allocator.Error!bool {
    if (c.done()) return false;
    if (c.eatPunct("-")) {
        try out.append(arena, '-');
        return operand(arena, c, out, depth + 1);
    }
    if (c.eatPunct("(")) {
        try out.append(arena, '(');
        if (!try expression(arena, c, out, depth + 1) or !c.eatPunct(")")) return false;
        try out.append(arena, ')');
        return true;
    }
    const t = c.toks.text(c.at);
    switch (c.toks.tags.items[c.at]) {
        .number => {
            c.at += 1;
            try out.appendSlice(arena, t);
            return true;
        },
        .word => {
            c.at += 1;
            const lower = try std.ascii.allocLowerString(arena, t);
            if (!c.eatPunct("(")) {
                try out.appendSlice(arena, lower);
                return true;
            }
            const known = for (functions) |f| {
                if (std.mem.eql(u8, f, lower)) break true;
            } else false;
            if (!known) return false;
            try out.print(arena, "{s}(", .{lower});
            if (!std.mem.eql(u8, lower, "count") and !try expression(arena, c, out, depth + 1)) return false;
            if (!c.eatPunct(")")) return false;
            try out.append(arena, ')');
            return true;
        },
        else => return false,
    }
}
