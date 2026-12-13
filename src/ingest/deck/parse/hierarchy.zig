//! The `hierarchy` statement (D57): the deck-wide mode, a rule's mode, or a
//! cell's treatment, each stated once (E3302), a rule control naming a rule
//! of the deck (E3301, checked once every rule is read), and anything else
//! E3303. The language: docs/src/reference/deck/hierarchy.md.
//!
//! Contents:
//! - `pub fn hierarchy(p: *Parser, span: Span) PErr!void`
//! - `pub fn checkRules(p: *Parser) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const h = @import("../hierarchy.zig");
const parse_rules = @import("rules.zig");

/// `hierarchy flat|hierarchical`, `hierarchy rule <id> flat|hierarchical`
/// or `hierarchy cell "<pattern>" flat|black_box|gray_box`; `span` is the
/// word `hierarchy`.
pub fn hierarchy(p: *Parser, span: Span) PErr!void {
    const src = &p.out.hierarchy;
    assert(src.rule.items.len == p.hierarchy_at.items.len);
    const t = p.peek();
    if (t.tok == .ident and std.meta.stringToEnum(h.Mode, p.text(t)) != null) {
        _ = p.bump();
        const mode = std.meta.stringToEnum(h.Mode, p.text(t)).?;
        const whole: Span = .{ .start = span.start, .end = t.end };
        if (src.mode) |was| return p.failCode(whole, .E3302, "the deck's hierarchy mode is already stated ({t})", .{was});
        src.mode = mode;
        return;
    }
    if (t.tok == .ident and std.mem.eql(u8, p.text(t), "rule")) {
        _ = p.bump();
        const id_tok = p.peek();
        if (id_tok.tok != .rule_id) return p.failCode(.{ .start = id_tok.start, .end = id_tok.end }, .E3303, "expected the id of a rule after `hierarchy rule`", .{});
        _ = p.bump();
        const id = try parse_rules.ruleId(p, id_tok);
        const mode = try word(p, h.Mode, "flat or hierarchical");
        const at: Span = .{ .start = id_tok.start, .end = id_tok.end };
        for (src.rule.items) |r| if (std.mem.eql(u8, r, id)) return p.failCode(at, .E3302, "`{s}` already has a hierarchy control", .{id});
        if (src.rule.items.len >= h.max_controls) return p.failCode(at, .E3303, "a deck states at most {d} rule hierarchy controls", .{h.max_controls});
        try src.rule.append(p.arena, id);
        try src.rule_mode.append(p.arena, mode);
        try p.hierarchy_at.append(p.scratch, at);
        return;
    }
    if (t.tok == .ident and std.mem.eql(u8, p.text(t), "cell")) {
        _ = p.bump();
        const q = p.peek();
        const at: Span = .{ .start = q.start, .end = q.end };
        if (q.tok != .str) return p.failCode(at, .E3303, "expected a cell-name pattern in quotes after `hierarchy cell`", .{});
        const pattern = try p.quoted("a cell-name pattern in quotes");
        if (pattern.len == 0) return p.failCode(at, .E3303, "an empty pattern matches no cell", .{});
        if (std.mem.indexOfAny(u8, pattern, "[]{}\\\"") != null) return p.failCode(at, .E3303, "a cell-name pattern takes `*` and `?` only; `[`, `]`, `{{`, `}}`, `\\` and `\"` are refused", .{});
        const treatment = try word(p, h.Treatment, "flat, black_box or gray_box");
        for (src.cell.items) |c| if (std.mem.eql(u8, c, pattern)) return p.failCode(at, .E3302, "\"{s}\" already has a hierarchy control", .{pattern});
        if (src.cell.items.len >= h.max_controls) return p.failCode(at, .E3303, "a deck states at most {d} cell hierarchy controls", .{h.max_controls});
        try src.cell.append(p.arena, pattern);
        try src.cell_treatment.append(p.arena, treatment);
        return;
    }
    return p.failCode(.{ .start = t.start, .end = t.end }, .E3303, "expected flat, hierarchical, rule or cell after `hierarchy`, found {s}", .{try p.found(t)});
}

/// E3301 for each `hierarchy rule` naming no rule the deck states; run
/// once every statement is read, since a control may precede its rule.
pub fn checkRules(p: *Parser) Allocator.Error!void {
    const src = &p.out.hierarchy;
    assert(src.rule.items.len == p.hierarchy_at.items.len);
    assert(src.rule.items.len <= h.max_controls);
    for (src.rule.items, p.hierarchy_at.items) |id, at| {
        if (p.rule_ids.contains(id)) continue;
        const err = p.failCode(at, .E3301, "no rule of the deck has the id `{s}`", .{id});
        if (err == error.OutOfMemory) return error.OutOfMemory;
    }
}

// ---- private ----

/// The word ending the statement, one of `E`'s names.
fn word(p: *Parser, comptime E: type, expected: []const u8) PErr!E {
    const t = p.peek();
    const at: Span = .{ .start = t.start, .end = t.end };
    const value = if (t.tok == .ident) std.meta.stringToEnum(E, p.text(t)) else null;
    const v = value orelse return p.failCode(at, .E3303, "expected {s}, found {s}", .{ expected, try p.found(t) });
    _ = p.bump();
    return v;
}
