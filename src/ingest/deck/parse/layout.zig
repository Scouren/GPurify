//! `layout <control> ...` statements: how a run reads the layout file the
//! deck is checked against, each control once. The language:
//! docs/src/reference/deck/layout.md. No Rust source: the Rust deck has no
//! `layout` statement.
//!
//! Contents:
//! - `pub fn layout(p: *Parser) PErr!void`

const std = @import("std");
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const tables = @import("../tables.zig");

/// One `layout` control: `duplicate_cells refuse|first|last|merge`,
/// `text_depth top|all`, `select_text_depth top|all`, `text_cut
/// "<characters>"`, `text_replace "<characters>" "<character>"` or
/// `text_numeric keep|ignore`.
pub fn layout(p: *Parser) PErr!void {
    const control = try p.ident("a layout control");
    if (std.mem.eql(u8, control.name, "text_cut")) {
        const chars = try p.quoted("the characters a text ends at, in quotes");
        if (p.out.text_cut != null) return p.fail(control.span, "text_cut is already stated", .{});
        p.out.text_cut = chars;
        return;
    }
    if (std.mem.eql(u8, control.name, "text_replace")) {
        const from = try p.quoted("the characters to replace, in quotes");
        const to = try p.quoted("the character that replaces them, in quotes");
        if (p.out.text_replace != null) return p.fail(control.span, "text_replace is already stated", .{});
        p.out.text_replace = .{ from, to };
        return;
    }
    if (std.mem.eql(u8, control.name, "text_numeric")) {
        const word = try p.ident("keep or ignore");
        const numeric = std.meta.stringToEnum(tables.TextNumeric, word.name) orelse return p.fail(word.span, "unknown text_numeric `{s}`; expected keep or ignore", .{word.name});
        if (p.out.text_numeric != null) return p.fail(control.span, "text_numeric is already stated", .{});
        p.out.text_numeric = numeric;
        return;
    }
    inline for (.{ "text_depth", "select_text_depth" }) |name| if (std.mem.eql(u8, control.name, name)) {
        const word = try p.ident("top or all");
        const depth = std.meta.stringToEnum(tables.TextDepth, word.name) orelse return p.fail(word.span, "unknown " ++ name ++ " `{s}`; expected top or all", .{word.name});
        const stated = &@field(p.out, name);
        if (stated.* != null) return p.fail(control.span, name ++ " is already stated", .{});
        stated.* = depth;
        return;
    };
    if (!std.mem.eql(u8, control.name, "duplicate_cells")) return p.fail(control.span, "unknown layout control `{s}`; expected duplicate_cells, text_depth, select_text_depth, text_cut, text_replace or text_numeric", .{control.name});
    const word = try p.ident("refuse, first, last or merge");
    const policy = std.meta.stringToEnum(tables.DuplicateCells, word.name) orelse return p.fail(word.span, "unknown duplicate_cells policy `{s}`; expected refuse, first, last or merge", .{word.name});
    if (p.out.duplicate_cells != null) return p.fail(control.span, "duplicate_cells is already stated", .{});
    p.out.duplicate_cells = policy;
}
