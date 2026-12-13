//! `recipe <name> { <rule id or glob> ... }` → a `RecipeSource` row (D56):
//! a name stated once, at least one entry, each entry once within its
//! recipe (E3402), the braces on the statement's line (E3403), and each
//! entry naming or matching a rule of the deck (E3401, checked once every
//! rule is read, since a recipe may precede its rules). The language:
//! docs/src/reference/deck/recipes.md.
//!
//! Contents:
//! - `pub fn recipe(p: *Parser, span: Span) PErr!void`
//! - `pub fn checkRules(p: *Parser) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const recipes = @import("../recipe.zig");
const globMatches = @import("../../glob.zig").globMatches;

/// The statement after `recipe` (`span` the keyword), up to its line's end.
pub fn recipe(p: *Parser, span: Span) PErr!void {
    const name_tok = p.peek();
    if (name_tok.tok != .ident) return p.failCode(.{ .start = span.start, .end = name_tok.end }, .E3403, "expected a recipe name after `recipe`", .{});
    _ = p.bump();
    const name = p.text(name_tok);
    const name_span: Span = .{ .start = name_tok.start, .end = name_tok.end };
    for (p.out.recipes.items) |r| if (std.mem.eql(u8, r.name, name)) return p.failCode(name_span, .E3402, "the recipe `{s}` is already stated", .{name});
    if (p.out.recipes.items.len >= recipes.max_recipes) return p.failCode(name_span, .E3403, "a deck states at most {d} recipes", .{recipes.max_recipes});
    if (!p.eat("{")) return p.failCode(name_span, .E3403, "expected `{{` after the recipe name, then rule ids or globs and `}}` on the same line", .{});
    var patterns: std.ArrayList([]const u8) = .empty;
    const spans_before = p.recipe_at.items.len;
    errdefer p.recipe_at.shrinkRetainingCapacity(spans_before);
    while (p.peek().tok == .rule_id) {
        const t = p.bump();
        const at: Span = .{ .start = t.start, .end = t.end };
        const pattern = p.text(t);
        if (patterns.items.len == recipes.max_patterns) return p.failCode(at, .E3403, "a recipe lists at most {d} rule ids and globs", .{recipes.max_patterns});
        for (patterns.items) |e| if (std.mem.eql(u8, e, pattern)) return p.failCode(at, .E3402, "`{s}` is already in the recipe `{s}`", .{ pattern, name });
        try patterns.append(p.arena, pattern);
        try p.recipe_at.append(p.scratch, at);
    }
    const close = p.peek();
    if (!p.eat("}")) return p.failCode(.{ .start = span.start, .end = close.start }, .E3403, "expected `}}` closing the recipe `{s}` on its line", .{name});
    if (patterns.items.len == 0) return p.failCode(.{ .start = span.start, .end = close.end }, .E3403, "the recipe `{s}` lists no rule", .{name});
    try p.out.recipes.append(p.arena, .{ .name = name, .patterns = patterns.items });
    assert(p.recipe_at.items.len == spans_before + patterns.items.len);
}

/// E3401 for each recipe entry naming or matching no rule the deck
/// states; run once every statement is read.
pub fn checkRules(p: *Parser) Allocator.Error!void {
    var at: usize = 0;
    for (p.out.recipes.items) |r| for (r.patterns) |pattern| {
        defer at += 1;
        assert(at < p.recipe_at.items.len);
        var it = p.rule_ids.keyIterator();
        const matched = while (it.next()) |id| {
            if (globMatches(pattern, id.*)) break true;
        } else false;
        if (matched) continue;
        const err = p.failCode(p.recipe_at.items[at], .E3401, "`{s}` names no rule of the deck", .{pattern});
        if (err == error.OutOfMemory) return error.OutOfMemory;
    };
    assert(at == p.recipe_at.items.len);
}
