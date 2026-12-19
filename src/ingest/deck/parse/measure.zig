//! A `measure` rule's body: `measure(<source>(<layers>[, manhattan][;
//! <param>: <length>, ...]), [where: <condition>,] require: <comparison>[,
//! message: "<text>"][, property: <name> = <expr>, ...])` → its `RuleSource` row (kind `measure`: the layers,
//! the source's parameters, `manhattan`) and its `MeasureRule` row, the expressions typed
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
const Dbu = @import("geom").Dbu;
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
    const properties = m.properties.items.len;
    errdefer {
        m.properties.shrinkRetainingCapacity(properties);
        m.exprs.tag.shrinkRetainingCapacity(first);
        m.exprs.ty.shrinkRetainingCapacity(first);
        m.exprs.lhs.shrinkRetainingCapacity(first);
        m.exprs.rhs.shrinkRetainingCapacity(first);
        m.exprs.numbers.shrinkRetainingCapacity(numbers);
        m.exprs.extra.shrinkRetainingCapacity(extra);
    }
    if (m.rules.items.len >= measure.max_rules) return p.failTok(p.peek(), "a deck holds at most {d} `measure` rules", .{measure.max_rules});
    _ = try p.expect("(");
    const head = try p.ident("a measure source (figures, holes, pairs, edges, windows or layer)");
    const src = std.meta.stringToEnum(Source, head.name) orelse return p.failCode(head.span, .E3108, "unknown measure source `{s}`; expected figures, holes, pairs, edges, windows or layer", .{head.name});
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
    try lengths(p, src, named.items, source_span, &params);
    if (warning) try params.append(p.arena, .{ .name = "warning", .value = .{ .value = .{ .flag = true } } });
    const shape: Shape = .{ .source = src, .layer_count = @intCast(n), .manhattan = manhattan };
    var row: measure.MeasureRule = .{ .rule = id, .source = src, .require = measure.no_node, .first = first, .last = measure.no_node };
    var given_message = false;
    var given_property = false;
    var steps: u32 = 0;
    while (true) : (steps += 1) {
        assert(steps < 5);
        if (p.eat(")")) break;
        _ = try p.expect(",");
        if (p.eat(")")) break;
        const part = try p.ident("where:, require:, message: or property:");
        _ = try p.expect(":");
        if (std.mem.eql(u8, part.name, "message")) {
            if (given_message) return p.failCode(part.span, .E3110, "`message` is given twice", .{});
            given_message = true;
            row.message = try p.quoted("the rule's message in quotes");
        } else if (std.mem.eql(u8, part.name, "property")) {
            if (given_property) return p.failCode(part.span, .E3110, "`property` is given twice; name each property after one `property:`", .{});
            given_property = true;
            row.props = @intCast(m.properties.items.len);
            row.props_len = try propertyList(p, shape, @intCast(m.properties.items.len));
        } else if (std.mem.eql(u8, part.name, "where")) {
            if (row.where != measure.no_node) return p.failCode(part.span, .E3110, "`where` is given twice", .{});
            if (row.require != measure.no_node) return p.failCode(part.span, .E3110, "`where` comes before `require`", .{});
            const w = try parse_expr.expression(p, .{ .measure = shape });
            if (!w.ty.condition) return p.failCode(w.span, .E3103, "`where` needs a condition, got a number", .{});
            row.where = w.node;
        } else if (std.mem.eql(u8, part.name, "require")) {
            if (row.require != measure.no_node) return p.failCode(part.span, .E3110, "`require` is given twice", .{});
            const r = try parse_expr.expression(p, .{ .measure = shape });
            switch (m.exprs.tag.items[r.node]) {
                .lt, .le, .gt, .ge, .eq, .ne => {},
                else => return p.failCode(r.span, .E3107, "`require` is one comparison (`measured >= limit`); its two sides are what the report shows", .{}),
            }
            const power = m.exprs.ty.items[m.exprs.lhs.items[r.node]].length;
            if (power < 0 or power > 2) return p.failCode(r.span, .E3111, "`require` compares a power of length {d}; a report shows a length, an area or a bare number", .{power});
            row.require = r.node;
        } else return p.failCode(part.span, .E3110, "unknown part `{s}` of a measure; expected where:, require:, message: or property:", .{part.name});
        if (steps == 4) {
            _ = try p.expect(")");
            break;
        }
    }
    const end = p.toks[p.pos - 1];
    if (row.require == measure.no_node) return p.failCode(.{ .start = head.span.start, .end = end.end }, .E3110, "a measure needs `require: <comparison>`", .{});
    if (!p.lineEnd()) return p.failTok(p.peek(), "expected the end of the rule, found {s}", .{try p.found(p.peek())});
    row.last = m.exprs.len() - 1;
    assert(row.last >= row.require);
    try m.rules.append(p.arena, row);
    return .{ .id = id, .kind = "measure", .layers = layers, .params = params.items };
}

// ---- private ----

/// `name = expr[, name = expr ...]` after `property:`, each a number of at
/// most an area, each name once; appended from `at`. Returns how many.
fn propertyList(p: *Parser, shape: Shape, at: u32) PErr!u8 {
    const m = &p.out.measures;
    var count: u8 = 0;
    while (true) {
        const name = try p.ident("a property name");
        if (count == measure.max_properties) return p.failCode(name.span, .E3110, "a measure attaches at most {d} properties", .{measure.max_properties});
        for (m.properties.items[at..]) |prev| if (std.mem.eql(u8, prev.name, name.name)) return p.failCode(name.span, .E3110, "property `{s}` is given twice", .{name.name});
        _ = try p.expect("=");
        const v = try parse_expr.expression(p, .{ .measure = shape });
        if (v.ty.condition) return p.failCode(v.span, .E3104, "a property is a number, got a condition", .{});
        if (v.ty.length < 0 or v.ty.length > 2) return p.failCode(v.span, .E3111, "a property is a power of length {d}; a report shows a length, an area or a bare number", .{v.ty.length});
        try m.properties.append(p.arena, .{ .name = name.name, .node = v.node });
        count += 1;
        // Another `name =` after a comma continues the list; any other part ends it.
        const more = p.is(",") and p.pos + 2 < p.toks.len and p.toks[p.pos + 1].tok == .ident and std.mem.eql(u8, p.text(p.toks[p.pos + 2]), "=");
        if (!more) return count;
        _ = p.bump();
    }
}

/// The source's named lengths (`within:` on `pairs`, `window:` and
/// `step:` on `windows`), each positive, each required, in the table's
/// order whatever order they are written in.
fn lengths(p: *Parser, src: Source, named: []const Named, span: Span, params: *std.ArrayList(NamedSource)) PErr!void {
    var given: [measure.params.len]?Dbu = @splat(null);
    for (named) |arg| {
        const at = measure.param(src, arg.name) orelse return p.failCode(arg.span, .E3108, "unknown parameter `{s}` of {s}; it takes {s}", .{ arg.name, @tagName(src), try takes(p, src) });
        if (given[at] != null) return p.failCode(arg.span, .E3110, "`{s}` is given twice", .{arg.name});
        const d = try convert.length(p, arg.value, arg.name);
        if (d <= 0) return p.fail(arg.value.span(), "{s} needs a positive length", .{arg.name});
        given[at] = d;
    }
    for (measure.params, given) |prm, d| {
        if (prm.source != src) continue;
        const length = d orelse return p.failCode(span, .E3110, "{s} needs `{s}: <length>`, {s}", .{ @tagName(src), prm.name, prm.doc });
        try params.append(p.arena, .{ .name = prm.name, .value = .{ .value = .{ .length = length } } });
    }
    assert(params.items.len <= measure.params.len + 1);
}

/// The parameters `src` takes, for an error: "within", "window and step", "none".
fn takes(p: *Parser, src: Source) PErr![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (measure.params) |prm| if (prm.source == src) try names.append(p.scratch, prm.name);
    if (names.items.len == 0) return "none";
    return std.mem.join(p.scratch, " and ", names.items);
}
