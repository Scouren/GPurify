//! `unwritten <id> <layer> rules ["..", ..]` and `.. devices ["..", ..]`:
//! what the deck knows it does not do with a layer it declares → one
//! `UnwrittenSource` row. The language: docs/src/reference/deck/layers.md.
//! No Rust source: the Rust deck has no such statement.
//!
//! Contents:
//! - `pub fn unwritten(p: *Parser) PErr!void`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const What = @import("../unwritten.zig").What;
const rules = @import("rules.zig");

/// The statement after `unwritten`: an id no other line has, a layer or a
/// list of them (drawn, for `rules`), and the names of the rules or devices
/// left out.
pub fn unwritten(p: *Parser) PErr!void {
    const t = p.peek();
    if (t.tok != .rule_id) return p.failTok(t, "expected an id after `unwritten`", .{});
    _ = p.bump();
    const id = try rules.ruleId(p, t);
    for (p.out.unwritten.items) |u| if (std.mem.eql(u8, u.id, id)) return p.failTok(t, "`{s}` is already stated", .{id});
    const on = try p.value();
    var layers: std.ArrayList([]const u8) = .empty;
    for (if (on == .list) on.list.items else &.{on}) |v| {
        const name = try p.layerName(v);
        try layers.append(p.arena, name);
    }
    if (layers.items.len == 0) return p.fail(on.span(), "`unwritten` names no layer", .{});
    const word = try p.ident("rules or devices");
    const what = std.meta.stringToEnum(What, word.name) orelse return p.fail(word.span, "expected rules or devices, found `{s}`", .{word.name});
    // A `devices` line may read a part of a drawn layer (lowering checks it).
    if (what == .rules) for (layers.items) |name| if (!p.isDrawn(name)) return p.fail(on.span(), "`{s}` is derived; an `unwritten` line of rules reads drawn layers", .{name});
    const list = try p.value();
    if (list != .list or list.list.items.len == 0) return p.fail(list.span(), "expected a list of the {s}' names in quotes", .{word.name});
    const names = try p.arena.alloc([]const u8, list.list.items.len);
    for (list.list.items, names, 0..) |v, *name, at| {
        if (v != .str) return p.wrong(v, "a name in quotes", word.name);
        for (names[0..at]) |before| if (std.mem.eql(u8, before, v.str.text)) return p.fail(v.span(), "\"{s}\" is listed twice", .{v.str.text});
        name.* = v.str.text;
    }
    try p.out.unwritten.append(p.arena, .{ .id = id, .layers = layers.items, .what = what, .names = names });
    assert(layers.items.len > 0 and names.len > 0);
}
