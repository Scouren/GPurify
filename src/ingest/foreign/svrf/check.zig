//! The statements of an SVRF rule check → `check` and `output` rows: the
//! dimensional checks `INTERNAL`, `EXTERNAL` and `ENCLOSURE` with one `<`
//! constraint and no option, `RECTANGLE ENCLOSURE` in its two-opposite-
//! sides form, `OFFGRID` with one grid for x and y, and a layer expression
//! whose every shape is a violation.
//! Any other constraint, any option and any other statement is refused by
//! name. Cites docs/src/reference/deck/svrf.md (Rule checks).
//!
//! Contents:
//! - `pub fn ruleStatement(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8, first: u32) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const Check = program.Check;
const none = program.none;
const Cursor = @import("../cursor.zig").Cursor;
const expr = @import("expr.zig");
const Dec = @import("../../deck/units.zig").Dec;

/// Reads one statement inside a rule check's braces; `name` is what
/// `statementName` found, its words consumed unless it is an operation;
/// `first` is the statement's first token.
pub fn ruleStatement(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8, first: u32) Allocator.Error!void {
    assert(name.len > 0);
    assert(first <= c.at);
    const start = c.at;
    if (std.mem.eql(u8, name, "INTERNAL")) return dimensional(arena, c, p, at, name, .width);
    if (std.mem.eql(u8, name, "EXTERNAL")) return dimensional(arena, c, p, at, name, .space);
    if (std.mem.eql(u8, name, "ENCLOSURE")) return dimensional(arena, c, p, at, name, .enclosure);
    if (std.mem.eql(u8, name, "RECTANGLE ENCLOSURE")) return rectangleEnclosure(arena, c, p, at);
    if (std.mem.eql(u8, name, "OFFGRID")) return offGrid(arena, c, p, at);
    // A statement keyword that is no operation: read, not lowered.
    if (!std.mem.eql(u8, name, "?") and c.at != first) return p.refuse(arena, at, name, .E3803);
    if (try expr.expr(arena, c, p, 0)) |n| {
        if (c.done()) return p.stmt(arena, .output, at, @backingInt(n), 0);
    }
    c.at = start;
    const what = if (std.mem.eql(u8, name, "?")) try c.rest(arena) else try std.fmt.allocPrint(arena, "{s} (this form)", .{name});
    return p.refuse(arena, at, what, if (std.mem.eql(u8, name, "?")) .E3802 else .E3804);
}

// ---- private ----

/// `INTERNAL a < v`, `EXTERNAL a [b] < v`, `ENCLOSURE a b < v`.
fn dimensional(arena: Allocator, c: *Cursor, p: *Program, at: Where, name: []const u8, kind: Check) Allocator.Error!void {
    const a = try expr.term(arena, c, p, 0) orelse return p.refuse(arena, at, name, .E3802);
    var b: u32 = none;
    if (!c.done() and c.toks.tags.items[c.at] == .word) {
        b = @backingInt(try expr.term(arena, c, p, 0) orelse return p.refuse(arena, at, name, .E3802));
    }
    const save = c.at;
    const op = c.cmp() orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no constraint)", .{name}), .E3802);
    if (op != .lt) {
        c.at = save;
        return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s}", .{ name, c.peek() }), .E3804);
    }
    const v = try c.number(arena, p) orelse return p.refuse(arena, at, name, .E3802);
    if (!c.done()) {
        const option = try std.ascii.allocUpperString(arena, c.peek());
        return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ name, option }), .E3804);
    }
    const check: Check = switch (kind) {
        .width => if (b == none) .width else return p.refuse(arena, at, "INTERNAL (two layers)", .E3804),
        .space => if (b == none) .space else .space2,
        .enclosure => if (b != none) .enclosure else return p.refuse(arena, at, name, .E3802),
        .space2, .enclosure_opposite, .area, .off_grid, .notch, .isolated, .enclosed_euclidean, .enclosing_euclidean, .overlap, .space_projection, .facing_space, .edge_width, .enclosure_all, .extension, .space_touch => unreachable,
    };
    assert(check != .space2 or b != none);
    return p.stmt(arena, .check, at, @backingInt(check), try p.list(arena, &.{ @backingInt(a), b, @backingInt(v) }));
}

/// `RECTANGLE ENCLOSURE a b GOOD 0 v OPPOSITE 0 v OPPOSITE`: `b` past `a`
/// by `v` on two opposite sides, as the FreePDK45 deck's own comments
/// state it ("must extend past contact by 0.035 on two opposite sides").
fn rectangleEnclosure(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    const name = "RECTANGLE ENCLOSURE";
    const a = try expr.term(arena, c, p, 0) orelse return p.refuse(arena, at, name, .E3802);
    const b = try expr.term(arena, c, p, 0) orelse return p.refuse(arena, at, name, .E3802);
    const form = name ++ " (other than GOOD 0 v OPPOSITE 0 v OPPOSITE)";
    if (!c.eat("GOOD")) return p.refuse(arena, at, form, .E3804);
    var values: [4]?program.NumId = undefined;
    for (&values, 0..) |*v, i| {
        v.* = try c.number(arena, p);
        if (i % 2 == 1 and !c.eat("OPPOSITE")) return p.refuse(arena, at, form, .E3804);
    }
    if (!c.done()) return p.refuse(arena, at, form, .E3804);
    for (values) |v| if (v == null) return p.refuse(arena, at, form, .E3804);
    const lo0 = p.num(values[0].?);
    const lo1 = p.num(values[2].?);
    const hi0 = p.num(values[1].?);
    const hi1 = p.num(values[3].?);
    if (lo0.m != 0 or lo1.m != 0 or !same(hi0, hi1)) return p.refuse(arena, at, form, .E3804);
    return p.stmt(arena, .check, at, @backingInt(Check.enclosure_opposite), try p.list(arena, &.{ @backingInt(a), @backingInt(b), @backingInt(values[1].?) }));
}

/// `OFFGRID a x y`: every vertex of `a` on the lattice of `x` by `y`
/// database units, as the FreePDK45 deck's own comment reads its
/// `OFFGRID active 5 5` at 0.5 nm a unit ("All shapes must be on a 2.5 nm
/// grid"). Unequal grids, one value or an option: E3804.
fn offGrid(arena: Allocator, c: *Cursor, p: *Program, at: Where) Allocator.Error!void {
    const name = "OFFGRID";
    const a = try expr.term(arena, c, p, 0) orelse return p.refuse(arena, at, name, .E3802);
    const x = try c.number(arena, p) orelse return p.refuse(arena, at, name, .E3802);
    const y = try c.number(arena, p) orelse return p.refuse(arena, at, name ++ " (one grid value)", .E3804);
    if (!c.done()) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ name, try std.ascii.allocUpperString(arena, c.peek()) }), .E3804);
    const units = p.num(x).integer() orelse return p.refuse(arena, at, name ++ " (a grid of no whole number of units)", .E3804);
    if (!same(p.num(x), p.num(y))) return p.refuse(arena, at, name ++ " (unequal x and y grids)", .E3804);
    if (units <= 0) return p.refuse(arena, at, name ++ " (a grid of no whole number of units)", .E3804);
    return p.stmt(arena, .check, at, @backingInt(Check.off_grid), try p.list(arena, &.{ @backingInt(a), none, @backingInt(x) }));
}

/// Whether two decimals are the same number.
fn same(x: Dec, y: Dec) bool {
    const e = @min(x.e, y.e);
    const a = x.at(e) orelse return false;
    const b = y.at(e) orelse return false;
    return a == b;
}
