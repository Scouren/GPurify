//! A `measure` rule's body: `measure(<source>(<layers>[, manhattan][;
//! within: <length>]), [where: <condition>,] require: <comparison>[,
//! message: "<text>"])` → its `RuleSource` row (kind `measure`: the layers,
//! `within`, `manhattan`) and its `MeasureRule` row, the expressions typed
//! against the source's columns. The language:
//! docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub fn measureRule(p: *Parser, id: []const u8, warning: bool) PErr!RuleSource`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const Val = parser.Val;
const Named = parser.Named;
const source = @import("../source.zig");
const RuleSource = source.RuleSource;
const NamedSource = source.NamedSource;
const convert = @import("../convert.zig");
const measure = @import("../measure.zig");
const Source = measure.Source;
const Shape = measure.Shape;
const parse_rules = @import("rules.zig");
const parse_expr = @import("expr.zig");

/// Reads the body after `measure`, up to its closing `)`, and appends its
/// `MeasureRule`; the caller appends the returned rule row. On an error
/// the rule's nodes are dropped.
pub fn measureRule(p: *Parser, id: []const u8, warning: bool) PErr!RuleSource {
    const m = &p.out.measures;
    const first = m.exprs.len();
    const numbers = m.exprs.numbers.items.len;
    const extra = m.exprs.extra.items.len;
    errdefer {
        m.exprs.tag.shrinkRetainingCapacity(first);
        m.exprs.ty.shrinkRetainingCapacity(first);
        m.exprs.lhs.shrinkRetainingCapacity(first);
        m.exprs.rhs.shrinkRetainingCapacity(first);
        m.exprs.numbers.shrinkRetainingCapacity(numbers);
        m.exprs.extra.shrinkRetainingCapacity(extra);
    }
    if (m.rules.items.len >= measure.max_rules) return p.failTok(p.peek(), "a deck holds at most {d} `measure` rules", .{measure.max_rules});
    _ = try p.expect("(");
    const head = try p.ident("a measure source (figures, holes or pairs)");
    const src = std.meta.stringToEnum(Source, head.name) orelse return p.failCode(head.span, .E3108, "unknown measure source `{s}`; expected figures, holes or pairs", .{head.name});
    _ = try p.expect("(");
    var positional: std.ArrayList(Val) = .empty;
    var named: std.ArrayList(Named) = .empty;
    try parse_rules.args(p, &positional, &named);
    const close_source = p.toks[p.pos - 1];
    const source_span: Span = .{ .start = head.span.start, .end = close_source.end };
    var params: std.ArrayList(NamedSource) = .empty;
    const manhattan = positional.items.len > 0 and positional.items[positional.items.len - 1] == .word and std.mem.eql(u8, positional.items[positional.items.len - 1].word.name, "manhattan");
    if (manhattan) {
        _ = positional.pop();
        try params.append(p.arena, .{ .name = "manhattan", .value = .{ .value = .{ .flag = true } } });
    }
    const range = src.layers();
    const n = positional.items.len;
    if (n < range[0] or n > range[1]) return p.failCode(source_span, .E3108, "{s} takes {d}{s} layer{s}, got {d}", .{ head.name, range[0], if (range[1] > range[0]) " or 2" else "", if (range[1] > 1) "s" else "", n });
    const layers = try p.arena.alloc([]const u8, n);
    for (positional.items, layers) |v, *l| l.* = try p.layerName(v);
    try within(p, src, named.items, source_span, &params);
    if (warning) try params.append(p.arena, .{ .name = "warning", .value = .{ .value = .{ .flag = true } } });
    const shape: Shape = .{ .source = src, .layer_count = @intCast(n), .manhattan = manhattan };
    var row: measure.MeasureRule = .{ .rule = id, .source = src, .require = measure.no_node, .first = first };
    var given_message = false;
    var steps: u32 = 0;
    while (true) : (steps += 1) {
        assert(steps < 4);
        if (p.eat(")")) break;
        _ = try p.expect(",");
        if (p.eat(")")) break;
        const part = try p.ident("where:, require: or message:");
        _ = try p.expect(":");
        if (std.mem.eql(u8, part.name, "message")) {
            if (given_message) return p.failCode(part.span, .E3110, "`message` is given twice", .{});
            given_message = true;
            row.message = try p.quoted("the rule's message in quotes");
        } else if (std.mem.eql(u8, part.name, "where")) {
            if (row.where != measure.no_node) return p.failCode(part.span, .E3110, "`where` is given twice", .{});
            if (row.require != measure.no_node) return p.failCode(part.span, .E3110, "`where` comes before `require`", .{});
            const w = try parse_expr.expression(p, shape);
            if (!w.ty.condition) return p.failCode(w.span, .E3103, "`where` needs a condition, got a number", .{});
            row.where = w.node;
        } else if (std.mem.eql(u8, part.name, "require")) {
            if (row.require != measure.no_node) return p.failCode(part.span, .E3110, "`require` is given twice", .{});
            const r = try parse_expr.expression(p, shape);
            switch (m.exprs.tag.items[r.node]) {
                .lt, .le, .gt, .ge, .eq, .ne => {},
                else => return p.failCode(r.span, .E3107, "`require` is one comparison (`measured >= limit`); its two sides are what the report shows", .{}),
            }
            const power = m.exprs.ty.items[m.exprs.lhs.items[r.node]].length;
            if (power < 0 or power > 2) return p.failCode(r.span, .E3111, "`require` compares a power of length {d}; a report shows a length, an area or a bare number", .{power});
            row.require = r.node;
        } else return p.failCode(part.span, .E3110, "unknown part `{s}` of a measure; expected where:, require: or message:", .{part.name});
        if (steps == 3) {
            _ = try p.expect(")");
            break;
        }
    }
    const end = p.toks[p.pos - 1];
    if (row.require == measure.no_node) return p.failCode(.{ .start = head.span.start, .end = end.end }, .E3110, "a measure needs `require: <comparison>`", .{});
    if (!p.lineEnd()) return p.failTok(p.peek(), "expected the end of the rule, found {s}", .{try p.found(p.peek())});
    try m.rules.append(p.arena, row);
    return .{ .id = id, .kind = "measure", .layers = layers, .params = params.items };
}

// ---- private ----

/// `within: <length>`: required by `pairs`, refused by the rest.
fn within(p: *Parser, src: Source, named: []const Named, span: Span, params: *std.ArrayList(NamedSource)) PErr!void {
    var seen = false;
    for (named) |arg| {
        if (!std.mem.eql(u8, arg.name, "within") or src != .pairs) return p.failCode(arg.span, .E3108, "unknown parameter `{s}` of {s}; {s}", .{ arg.name, @tagName(src), if (src == .pairs) "it takes within" else "it takes none" });
        if (seen) return p.failCode(arg.span, .E3110, "`within` is given twice", .{});
        seen = true;
        const d = try convert.length(p, arg.value, "within");
        if (d <= 0) return p.fail(arg.value.span(), "within needs a positive length", .{});
        try params.append(p.arena, .{ .name = "within", .value = .{ .value = .{ .length = d } } });
    }
    if (src == .pairs and !seen) return p.failCode(span, .E3110, "pairs needs `within: <length>`, how far apart a pair may be", .{});
}
