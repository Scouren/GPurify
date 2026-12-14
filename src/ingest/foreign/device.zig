//! A device statement → a `device` row, for SVRF `DEVICE` and PVL
//! `device` alike, in the form the public decks write a transistor:
//! `<element> (<model>) <seed> <layer> (G) <layer> (S) <layer> (D)
//! [<layer> [(B)]]`, with PVL's source-drain swap `(S D)` and
//! `-model "<name>"`. A pin with no name takes the first of G, S, D, B no
//! other pin names, as the FreePDK45 deck's unnamed fourth pin is its well
//! (its `CMACRO FET_PROPERTIES pgate nsub` reads it so). Only the MOS
//! elements `M`, `MN` and `MP` are lowered. A property clause after the
//! pins (SVRF `CMACRO ...`, a `[ ... ]` program) is refused on a row of its
//! own and the device is still lowered: GPurify measures w and l itself.
//! Cites docs/src/reference/deck/svrf.md (Devices).
//!
//! Contents:
//! - `pub fn read(arena: Allocator, c: *Cursor, p: *Program, at: Where, keyword: []const u8) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const program = @import("program.zig");
const Program = program.Program;
const Where = program.Where;
const none = program.none;
const Cursor = @import("cursor.zig").Cursor;
const layerName = @import("svrf/expr.zig").layerName;

/// A transistor's pins, in the order GPurify's `device mos` lists them.
const roles = [_][]const u8{ "G", "S", "D", "B" };

/// The elements that are transistors.
const mos_elements = [_][]const u8{ "M", "MN", "MP" };

/// Reads one device statement; `keyword` (`DEVICE` or `device`) is
/// consumed already. Appends a `device` row, a refusal for the whole
/// statement, or the row and one refusal per property clause.
pub fn read(arena: Allocator, c: *Cursor, p: *Program, at: Where, keyword: []const u8) Allocator.Error!void {
    assert(keyword.len > 0);
    const rows_before = p.stmts.len;
    defer assert(p.stmts.len > rows_before);
    const element = c.word() orelse return p.refuse(arena, at, keyword, .E3802);
    const is_mos = for (mos_elements) |m| {
        if (std.ascii.eqlIgnoreCase(m, element)) break true;
    } else false;
    if (!is_mos) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} {s} (not a transistor)", .{ keyword, element }), .E3804);
    var model: ?[]const u8 = null;
    if (c.eatPunct("(")) {
        model = c.word() orelse return p.refuse(arena, at, keyword, .E3802);
        if (!c.eatPunct(")")) return p.refuse(arena, at, keyword, .E3802);
    }
    const seed = c.word() orelse return p.refuse(arena, at, keyword, .E3802);
    var pins: [roles.len]u32 = @splat(none);
    var unnamed: [roles.len]u32 = undefined;
    var unnamed_len: u32 = 0;
    var count: u32 = 0;
    var turns: u32 = 0;
    // Each turn reads a token at least, or returns.
    while (!c.done() and !c.is("CMACRO") and !c.is("-model") and !c.isAt(0, "[")) : (turns += 1) {
        assert(turns < c.end);
        if (c.eatPunct("(")) {
            // `(S D)`: source and drain trade places, as GPurify's do.
            const a = c.word() orelse "";
            const b = c.word() orelse "";
            const swap = (eqlFold(a, "S") and eqlFold(b, "D")) or (eqlFold(a, "D") and eqlFold(b, "S"));
            if (!swap or !c.eatPunct(")")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (a pin swap other than (S D))", .{keyword}), .E3804);
            continue;
        }
        if (c.eatPunct("-")) {
            if (!c.is("model")) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... -{s}", .{ keyword, c.peek() }), .E3804);
            c.at -= 1;
            break;
        }
        const layer = c.word() orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ keyword, c.peek() }), .E3804);
        count += 1;
        if (count > roles.len) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (more than four pins)", .{keyword}), .E3804);
        const id = @backingInt(try layerName(arena, p, layer));
        const save = c.at;
        if (c.eatPunct("(")) {
            const name = c.word() orelse "";
            const role = for (roles, 0..) |r, k| {
                if (eqlFold(r, name)) break k;
            } else null;
            if (role != null and c.eatPunct(")")) {
                if (pins[role.?] != none) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (pin {s} twice)", .{ keyword, roles[role.?] }), .E3802);
                pins[role.?] = id;
                continue;
            }
            // Not a pin name: a swap group, read on the next turn.
            c.at = save;
        }
        unnamed[unnamed_len] = id;
        unnamed_len += 1;
    }
    for (unnamed[0..unnamed_len]) |id| {
        const free = std.mem.indexOfScalar(u32, &pins, none) orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (more pins than a transistor has)", .{keyword}), .E3804);
        pins[free] = id;
    }
    for (pins[0..3], roles[0..3]) |pin, r| if (pin == none) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no {s} pin)", .{ keyword, r }), .E3802);
    // The clauses after the pins: a model name, property programs.
    var refusals: [4][]const u8 = undefined;
    var refused: u32 = 0;
    var steps: u32 = 0;
    while (!c.done()) : (steps += 1) {
        assert(steps < c.end);
        // PVL lexes `-model` as one word, SVRF as `-` and `model`.
        const dashed = c.is("-") and c.isAt(1, "model");
        if (dashed) c.at += 2;
        if (dashed or c.eat("-model")) {
            if (c.done() or c.toks.tags.items[c.at] != .string) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} -model", .{keyword}), .E3802);
            const quoted = c.toks.text(c.at);
            model = quoted[1 .. quoted.len - 1];
            c.at += 1;
            continue;
        }
        const macro = if (c.at + 1 < c.end) c.toks.text(c.at + 1) else "";
        const what = if (c.is("CMACRO")) try std.fmt.allocPrint(arena, "{s} ... CMACRO {s}", .{ keyword, macro }) else if (c.isAt(0, "[")) try std.fmt.allocPrint(arena, "{s} ... [property program]", .{keyword}) else return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} ... {s}", .{ keyword, c.peek() }), .E3804);
        if (refused == refusals.len) return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (more than four property clauses)", .{keyword}), .E3804);
        refusals[refused] = what;
        refused += 1;
        // A clause runs to the next `-model` or the statement's end.
        c.at += 1;
        while (!c.done() and !c.is("-model") and !c.is("CMACRO")) c.at += 1;
    }
    const name = model orelse return p.refuse(arena, at, try std.fmt.allocPrint(arena, "{s} (no model name)", .{keyword}), .E3804);
    const values = [_]u32{ @backingInt(program.DeviceKind.mos), @backingInt(try p.intern(arena, name)), pins[0], pins[1], pins[2], pins[3] };
    try p.stmt(arena, .device, at, @backingInt(try layerName(arena, p, seed)), try p.list(arena, &values));
    for (refusals[0..refused]) |what| try p.refuse(arena, at, what, .E3804);
}

// ---- private ----

fn eqlFold(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
