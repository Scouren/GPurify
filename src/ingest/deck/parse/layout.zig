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

/// One `layout` control: `duplicate_cells refuse|first|last|merge` or
/// `text_depth top|all`.
pub fn layout(p: *Parser) PErr!void {
    const control = try p.ident("a layout control");
    if (std.mem.eql(u8, control.name, "text_depth")) {
        const word = try p.ident("top or all");
        const depth = std.meta.stringToEnum(tables.TextDepth, word.name) orelse return p.fail(word.span, "unknown text_depth `{s}`; expected top or all", .{word.name});
        if (p.out.text_depth != null) return p.fail(control.span, "text_depth is already stated", .{});
        p.out.text_depth = depth;
        return;
    }
    if (!std.mem.eql(u8, control.name, "duplicate_cells")) return p.fail(control.span, "unknown layout control `{s}`; expected duplicate_cells or text_depth", .{control.name});
    const word = try p.ident("refuse, first, last or merge");
    const policy = std.meta.stringToEnum(tables.DuplicateCells, word.name) orelse return p.fail(word.span, "unknown duplicate_cells policy `{s}`; expected refuse, first, last or merge", .{word.name});
    if (p.out.duplicate_cells != null) return p.fail(control.span, "duplicate_cells is already stated", .{});
    p.out.duplicate_cells = policy;
}
