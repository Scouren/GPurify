//! SVRF `NET AREA RATIO` in a rule check → a `ratio` row, in the one form
//! whose meaning is GPurify's `antenna` row (ERC-A1): one collector layer
//! over one gate layer, a diode layer optional, `> r`, and the bracket
//! `[AREA(a) / AREA(g)]` or `[(AREA(a) * !AREA(d)) / AREA(g)]`, the layers
//! listed in that order. Whether the nets it reads are GPurify's etch stage
//! of the collector is decided by the lowering against the translated
//! stack (lower/antenna.zig); the row carries whether `DRC INCREMENTAL
//! CONNECT YES` came before it. Any other form is refused by name: several
//! layers' areas summed (the FreePDK45 metal forms), another constraint,
//! another bracket, an option. Cites docs/src/reference/deck/svrf.md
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
/// The most layers one statement lists: past it the words are no layers.
const max_layers = 32;

/// Reads `NET AREA RATIO a g [d] > r [bracket]`, its name consumed.
/// `incremental`: `DRC INCREMENTAL CONNECT YES` came before it, so it
/// reads the connectivity of the `CONNECT`s above it only.
pub fn netAreaRatio(arena: Allocator, c: *Cursor, p: *Program, at: Where, incremental: bool) Allocator.Error!void {
    const rows_before = p.stmts.len;
    defer assert(p.stmts.len == rows_before + 1);
    var layers: [max_layers][]const u8 = undefined;
    var n: u32 = 0;
    while (n < max_layers) : (n += 1) layers[n] = c.word() orelse break;
    if (n < 2) return p.refuse(arena, at, name, .E3802);
    if (n > 3) return p.refuse(arena, at, name ++ " (several layers' areas summed)", .E3804);
    const op = c.cmp() orelse return p.refuse(arena, at, name ++ " (no constraint)", .E3802);
    if (op != .gt) return p.refuse(arena, at, name ++ " (a constraint other than > r)", .E3804);
    const limit = try c.number(arena, p) orelse return p.refuse(arena, at, name, .E3802);
    if (!c.eatPunct("[")) {
        if (c.done()) return p.refuse(arena, at, name ++ " (no bracketed ratio)", .E3804);
        return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ name, try std.ascii.allocUpperString(arena, c.peek()) }), .E3804);
    }
    const a = layers[0];
    const g = layers[1];
    const two = [_][]const u8{ "AREA", "(", a, ")", "/", "AREA", "(", g, ")", "]" };
    const d = if (n == 3) layers[2] else "";
    const three = [_][]const u8{ "(", "AREA", "(", a, ")", "*", "!", "AREA", "(", d, ")", ")", "/", "AREA", "(", g, ")", "]" };
    const form: []const []const u8 = if (n == 2) &two else &three;
    if (!matches(c, form)) {
        const summed = for (c.at..c.end) |k| {
            if (std.mem.eql(u8, c.toks.text(@intCast(k)), "+")) break true;
        } else false;
        return p.refuse(arena, at, if (summed) name ++ " (several layers' areas summed)" else name ++ " (a ratio other than [AREA(a) / AREA(g)], times !AREA(d))", .E3804);
    }
    var nodes: [4]u32 = .{ none, none, none, @intFromBool(incremental) };
    for (layers[0..n], nodes[0..n]) |l, *node| node.* = @backingInt(try p.node(arena, .{ .tag = .layer, .a = @backingInt(try expr.layerName(arena, p, l)), .b = 0 }));
    assert(nodes[0] != none and nodes[1] != none);
    return p.stmt(arena, .ratio, at, @backingInt(limit), try p.list(arena, &nodes));
}

// ---- private ----

/// Whether the rest of the statement is `form`, word by word; consumes it
/// when it is.
fn matches(c: *Cursor, form: []const []const u8) bool {
    assert(form.len > 0);
    if (c.end - c.at != form.len) return false;
    for (form, 0..) |w, k| if (!c.isAt(@intCast(k), w)) return false;
    c.at = c.end;
    assert(c.done());
    return true;
}
