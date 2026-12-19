//! SVRF `NET AREA RATIO` in a rule check → a `ratio` row, in the forms
//! whose meaning is GPurify's `antenna` row (ERC-A1, ERC-A3 with `stage:`):
//! `> r` and a bracket that divides a sum of `AREA(c)` terms, at most once
//! multiplied by `!AREA(d)`, by one `AREA(g)`, every layer it names listed
//! by the statement. Whether the nets it reads are one GPurify etch stage
//! is decided by the lowering against the translated stack
//! (lower/antenna.zig); the row carries whether `DRC INCREMENTAL CONNECT
//! YES` came before it. Any other form is refused by name: another
//! constraint, another bracket (a product, a quotient of sums, a diode
//! factor inside a sum), an option. Cites docs/src/reference/deck/svrf.md
//! (Antenna ratios).
//!
//! Contents:
//! - `pub fn netAreaRatio(arena: Allocator, c: *Cursor, p: *Program, at: Where, incremental: bool) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const none = program.none;
const Cursor = @import("../cursor.zig").Cursor;
const expr = @import("expr.zig");

const name = "NET AREA RATIO";
/// The most layers one statement lists, and the most `AREA` terms a sum
/// holds.
const max_layers = 32;
/// How deep the bracket's parentheses nest.
const max_depth = 8;

/// The bracket's layers: the summed collectors, the diode, the gate.
const Ratio = struct {
    collectors: [max_layers][]const u8 = undefined,
    n: u32 = 0,
    diode: ?[]const u8 = null,
};

/// Reads `NET AREA RATIO l ... > r [bracket]`, its name consumed.
/// `incremental`: `DRC INCREMENTAL CONNECT YES` came before it, so it
/// reads the connectivity of the `CONNECT`s above it only.
pub fn netAreaRatio(arena: Allocator, c: *Cursor, p: *Program, at: Where, incremental: bool) Allocator.Error!void {
    const rows_before = p.stmts.len;
    defer assert(p.stmts.len == rows_before + 1);
    var layers: [max_layers][]const u8 = undefined;
    var n: u32 = 0;
    while (n < max_layers) : (n += 1) layers[n] = c.word() orelse break;
    if (n < 2 or n == max_layers) return p.refuse(arena, at, name, .E3802);
    const op = c.cmp() orelse return p.refuse(arena, at, name ++ " (no constraint)", .E3802);
    if (op != .gt) return p.refuse(arena, at, name ++ " (a constraint other than > r)", .E3804);
    const limit = try c.number(arena, p) orelse return p.refuse(arena, at, name, .E3802);
    if (!c.eatPunct("[")) {
        if (c.done()) return p.refuse(arena, at, name ++ " (no bracketed ratio)", .E3804);
        return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ name, try std.ascii.allocUpperString(arena, c.peek()) }), .E3804);
    }
    var r: Ratio = .{};
    var gate: []const u8 = "";
    const formed = numerator(c, &r, 0) and c.eatPunct("/") and area(c, &gate) and c.eatPunct("]") and c.done();
    if (!formed) return p.refuse(arena, at, name ++ " (a ratio other than a sum of AREA(c), times !AREA(d), over AREA(g))", .E3804);
    // GPurify's row collects a layer named twice once; the bracket sums it twice.
    for (r.collectors[0..r.n], 0..) |l, k| if (listed(r.collectors[0..k], l)) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (AREA({s}) summed twice)", .{ name, l }), .E3804);
    const named = [_]?[]const u8{ gate, r.diode };
    for (r.collectors[0..r.n]) |l| if (!listed(layers[0..n], l)) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (AREA({s}) of a layer it does not list)", .{ name, l }), .E3802);
    for (named) |maybe| if (maybe) |l| if (!listed(layers[0..n], l)) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (AREA({s}) of a layer it does not list)", .{ name, l }), .E3802);
    // [incremental, gate, diode or none, collector ...]
    var row: std.ArrayList(u32) = .empty;
    try row.appendSlice(arena, &.{ @intFromBool(incremental), try node(arena, p, gate), if (r.diode) |d| try node(arena, p, d) else none });
    for (r.collectors[0..r.n]) |l| try row.append(arena, try node(arena, p, l));
    assert(row.items.len >= 4);
    return p.stmt(arena, .ratio, at, @backingInt(limit), try p.list(arena, row.items));
}

// ---- private ----

/// `S * !AREA(d)`, a bare sum, or either in parentheses, where `S` is
/// `AREA(x)` or a parenthesised sum. False, `c` anywhere, for any other.
fn numerator(c: *Cursor, r: *Ratio, depth: u32) bool {
    if (depth > max_depth) return false;
    const save = c.at;
    const kept = r.*;
    if (group(c, r) and c.eatPunct("*")) {
        var d: []const u8 = "";
        if (c.eatPunct("!") and area(c, &d)) {
            r.diode = d;
            return true;
        }
        return false;
    }
    c.at = save;
    r.* = kept;
    if (sum(c, r) and !c.isAt(0, "*")) return true;
    c.at = save;
    r.* = kept;
    return c.eatPunct("(") and numerator(c, r, depth + 1) and c.eatPunct(")");
}

/// `AREA(x)` or `( AREA(x) + ... )`.
fn group(c: *Cursor, r: *Ratio) bool {
    if (c.eatPunct("(")) return sum(c, r) and c.eatPunct(")");
    return term(c, r);
}

/// `AREA(x) + AREA(y) ...`.
fn sum(c: *Cursor, r: *Ratio) bool {
    if (!term(c, r)) return false;
    while (r.n < max_layers and c.eatPunct("+")) if (!term(c, r)) return false;
    return !c.isAt(0, "+");
}

fn term(c: *Cursor, r: *Ratio) bool {
    if (r.n == max_layers) return false;
    var l: []const u8 = "";
    if (!area(c, &l)) return false;
    r.collectors[r.n] = l;
    r.n += 1;
    return true;
}

/// `AREA(x)`: `x` into `out`.
fn area(c: *Cursor, out: *[]const u8) bool {
    if (!c.eat("AREA") or !c.eatPunct("(")) return false;
    out.* = c.word() orelse return false;
    return c.eatPunct(")");
}

fn listed(layers: []const []const u8, l: []const u8) bool {
    for (layers) |x| if (std.ascii.eqlIgnoreCase(x, l)) return true;
    return false;
}

fn node(arena: Allocator, p: *Program, l: []const u8) Allocator.Error!u32 {
    assert(l.len > 0);
    return @backingInt(try p.node(arena, .{ .tag = .layer, .a = @backingInt(try expr.layerName(arena, p, l)), .b = 0 }));
}
