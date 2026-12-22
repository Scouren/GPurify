//! What an SVRF statement that is refused, or stands in a branch the
//! preprocessor cannot evaluate, could have set: layer names, layer
//! numbers, the units, the connectivity, rule check and group names. Each
//! becomes a `lost` row, so the lowering refuses what would read it rather
//! than keep a value the deck may not hold. A name set twice is an error
//! in Calibre, so `variables` finds every name `VARIABLE` sets before one
//! is read. A macro's call loses the arguments its body assigns. In: the
//! deck's tokens. Out: rows. Cites docs/src/reference/deck/svrf.md
//! (Statements not read).
//!
//! Contents:
//! - `pub fn variables(arena: Allocator, toks: *const Tokens, vars: *Vars) Allocator.Error!Counts`
//! - `pub const Counts`
//! - `pub fn spoil(arena: Allocator, toks: *const Tokens, lines: []const Line, p: *Program, start: u32, end: u32) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("../program.zig");
const Program = program.Program;
const Where = program.Where;
const Lost = program.Lost;
const Tokens = @import("../lex.zig").Tokens;
const Line = @import("../lines.zig").Line;
const Vars = @import("../cursor.zig").Vars;
const layerName = @import("expr.zig").layerName;

/// How many `VARIABLE` statements name each variable, read or not.
pub const Counts = std.StringHashMapUnmanaged(u32);

/// Enters every variable the deck names into `vars`, its value unknown
/// until the one statement that sets it is read.
pub fn variables(arena: Allocator, toks: *const Tokens, vars: *Vars) Allocator.Error!Counts {
    var counts: Counts = .empty;
    for (0..toks.len()) |i| {
        const k: u32 = @intCast(i);
        if (k + 1 >= toks.len() or !is(toks, k, "VARIABLE") or toks.tags.items[k + 1] != .word) continue;
        const name = try std.ascii.allocLowerString(arena, toks.text(k + 1));
        const got = try counts.getOrPutValue(arena, name, 0);
        got.value_ptr.* += 1;
        try vars.map.put(arena, name, null);
    }
    assert(counts.count() == vars.map.count());
    return counts;
}

/// Appends a `lost` row for whatever the statements in `start..end` could set.
pub fn spoil(arena: Allocator, toks: *const Tokens, lines: []const Line, p: *Program, start: u32, end: u32) Allocator.Error!void {
    assert(start < end and end <= toks.len());
    var square: i32 = 0;
    for (start..end) |i| {
        const k: u32 = @intCast(i);
        if (is(toks, k, "[")) square += 1;
        if (is(toks, k, "]")) square -= 1;
        const first = k == start or toks.lines.items[k] != toks.lines.items[k - 1] or is(toks, k - 1, "{") or is(toks, k - 1, "}");
        if (!first or square > 0 or toks.tags.items[k] != .word) continue;
        const l = lines[toks.lines.items[k]];
        try statement(arena, toks, p, .{ .file = l.file, .line = l.line }, k, end);
    }
}

// ---- private ----

fn is(toks: *const Tokens, k: u32, w: []const u8) bool {
    return k < toks.len() and std.ascii.eqlIgnoreCase(toks.text(k), w);
}

/// What the statement at `k` sets; its words run to the line's end, a
/// number of a later line belonging to it at the worst.
fn statement(arena: Allocator, toks: *const Tokens, p: *Program, at: Where, k: u32, end: u32) Allocator.Error!void {
    const word = toks.text(k);
    if (k + 1 < end and is(toks, k + 1, "=")) return layer(arena, p, at, word);
    if (k + 1 < end and is(toks, k + 1, "{")) return p.lose(arena, at, .rule, word);
    if (is(toks, k, "LAYER") and is(toks, k + 1, "MAP")) {
        const last = lastNumber(toks, k, end) orelse return p.lose(arena, at, .numbers, "");
        return p.stmt(arena, .lost, at, last, @backingInt(Lost.number));
    }
    if (is(toks, k, "LAYER") and k + 1 < end) return layer(arena, p, at, toks.text(k + 1));
    if (is(toks, k, "GROUP") and k + 1 < end) return p.lose(arena, at, .group, toks.text(k + 1));
    if (is(toks, k, "POLYGON")) {
        // It draws on a layer, by name or by number.
        for (k + 1..end) |i| if (toks.tags.items[i] == .word) return layer(arena, p, at, toks.text(@intCast(i)));
        return p.lose(arena, at, .numbers, "");
    }
    for ([_][]const u8{ "CONNECT", "SCONNECT", "DISCONNECT" }) |c| if (is(toks, k, c)) return p.lose(arena, at, .connect, "");
    if (is(toks, k, "DRC") and is(toks, k + 1, "INCREMENTAL")) return p.lose(arena, at, .connect, "");
    if (is(toks, k, "PRECISION")) return p.lose(arena, at, .precision, "");
    if (is(toks, k, "UNIT") and is(toks, k + 1, "LENGTH") and !is(toks, k + 2, "U")) return p.lose(arena, at, .unit, "");
    if (is(toks, k, "LAYOUT") and is(toks, k + 1, "MAGNIFY")) return p.lose(arena, at, .unit, "");
    if (is(toks, k, "CMACRO")) return call(arena, toks, p, at, k, end);
}

fn layer(arena: Allocator, p: *Program, at: Where, word: []const u8) Allocator.Error!void {
    const id = try layerName(arena, p, word);
    return p.stmt(arena, .lost, at, @backingInt(id), @backingInt(Lost.layer));
}

/// The last whole number on the line of `k`.
fn lastNumber(toks: *const Tokens, k: u32, end: u32) ?u32 {
    var i = k;
    while (i < end and toks.lines.items[i] == toks.lines.items[k]) i += 1;
    assert(i > k);
    if (toks.tags.items[i - 1] != .number) return null;
    return std.fmt.parseInt(u32, toks.text(i - 1), 10) catch null;
}

/// `CMACRO name a b ...`: the arguments whose parameter the macro's body
/// assigns; all of them when the body is not seen or calls a macro itself.
fn call(arena: Allocator, toks: *const Tokens, p: *Program, at: Where, k: u32, end: u32) Allocator.Error!void {
    if (k + 1 >= end) return;
    var stop = k + 2;
    while (stop < end and toks.lines.items[stop] == toks.lines.items[k]) stop += 1;
    var d: u32 = 0;
    while (d < toks.len() and !(is(toks, d, "DMACRO") and is(toks, d + 1, toks.text(k + 1)))) d += 1;
    var open = d + 2;
    while (open < toks.len() and !is(toks, open, "{")) open += 1;
    var close = open;
    while (close < toks.len() and !is(toks, close, "}") and !is(toks, close, "CMACRO")) close += 1;
    const seen = close < toks.len() and is(toks, close, "}");
    for (k + 2..stop) |i| {
        if (toks.tags.items[i] != .word) continue;
        const param: u32 = d + @as(u32, @intCast(i)) - k;
        const sets = !seen or param >= open or for (open..close) |b| {
            const j: u32 = @intCast(b);
            if (is(toks, j, toks.text(param)) and (is(toks, j + 1, "=") or is(toks, j - 1, "LAYER") or is(toks, j - 1, "POLYGON"))) break true;
        } else false;
        if (sets) try layer(arena, p, at, toks.text(@intCast(i)));
    }
}

// ---- tests ----

test "a macro's call loses the argument its body assigns and no other" {
    // Oracle: hand-derived: GROW's body assigns its second parameter, so
    // the call may set `big`; `m1` it only reads. NONE is no macro the deck
    // defines, so both of its arguments may be set.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const texts = [_][]const u8{ "DMACRO GROW in out {", "out = SIZE in BY 1", "}", "CMACRO GROW m1 big", "CMACRO NONE m2 m3" };
    var lines: [texts.len]Line = undefined;
    for (texts, &lines, 1..) |t, *l, n| l.* = .{ .file = 0, .line = @intCast(n), .text = t };
    var toks: Tokens = .{};
    try @import("../lex.zig").lex(a, .svrf, &lines, &toks);
    var p: Program = .{};
    const start: u32 = for (0..toks.len()) |i| {
        if (is(&toks, @intCast(i), "CMACRO")) break @intCast(i);
    } else unreachable;
    try spoil(a, &toks, &lines, &p, start, toks.len());
    var got: std.ArrayList(u8) = .empty;
    for (p.stmts.items(.a)) |id| try got.print(a, "{s} ", .{p.name(@fromBackingInt(@intCast(id)))});
    try std.testing.expectEqualStrings("big m2 m3 ", got.items);
}
