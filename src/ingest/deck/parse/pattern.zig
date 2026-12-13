//! The `pattern` statement: a named circuit, its outer nets, and its parts
//! in brackets, one `chain` among them at most. A pattern named twice is
//! E3702; anything else wrong is E3701, at the statement. The language:
//! docs/src/reference/deck/pattern.md.
//!
//! Contents:
//! - `pub fn pattern(p: *Parser, span: Span) PErr!void`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const convert = @import("../convert.zig");
const pat = @import("../pattern.zig");
const Patterns = pat.Patterns;
const DeviceKind = @import("../tables.zig").DeviceKind;

/// Every column's length, to drop a statement that fails half read.
const Mark = struct {
    lens: [fields.len]usize,

    const fields = @typeInfo(Patterns).@"struct".field_names;

    fn of(t: *const Patterns) Mark {
        var m: Mark = undefined;
        inline for (fields, 0..) |f, i| m.lens[i] = @field(t, f).items.len;
        return m;
    }

    fn restore(m: Mark, t: *Patterns) void {
        inline for (fields, 0..) |f, i| @field(t, f).shrinkRetainingCapacity(m.lens[i]);
    }
};

/// `pattern <name>(<outer>, ..) [open (<net>, ..)] [<part>, ..]`, a part being
/// `<kind> "<model glob>" (<net>, ..) [w|l|nf|area >=|<= <value>]..` or
/// `chain <lo> to <hi> (<from>, <to>) [<part>, ..]`; `span` is the word
/// `pattern`. The rows are appended whole or not at all.
pub fn pattern(p: *Parser, span: Span) PErr!void {
    const t = &p.out.patterns;
    const mark = Mark.of(t);
    assert(t.part_start.items.len == 0 or t.part_start.items.len == t.name.items.len + 1);
    read(p, span, t) catch |err| {
        mark.restore(t);
        return err;
    };
    if (try pat.problem(t, p.scratch)) |why| {
        mark.restore(t);
        return p.failCode(.{ .start = span.start, .end = p.peek().start }, .E3701, "{s}", .{why});
    }
    assert(t.part_start.items.len == t.name.items.len + 1);
}

// ---- private ----

fn read(p: *Parser, span: Span, t: *Patterns) PErr!void {
    const arena = p.arena;
    const name = try p.ident("a pattern name");
    if (t.find(name.name) != null) return p.failCode(name.span, .E3702, "a pattern named `{s}` is already stated", .{name.name});
    if (t.count() >= pat.max_patterns) return p.failCode(span, .E3701, "a deck states at most {d} patterns", .{pat.max_patterns});
    if (t.net_start.items.len == 0) try t.net_start.append(arena, 0);
    if (t.part_start.items.len == 0) try t.part_start.append(arena, 0);
    if (t.term_start.items.len == 0) try t.term_start.append(arena, 0);
    if (t.bound_start.items.len == 0) try t.bound_start.append(arena, 0);
    const first_net = t.net_name.items.len;
    _ = try p.expect("(");
    var outer: u8 = 0;
    while (true) {
        const net = try p.ident("an outer net's name");
        if (outer >= pat.max_nets) return p.failCode(net.span, .E3701, "a pattern has at most {d} nets", .{pat.max_nets});
        for (t.net_name.items[first_net..]) |n| if (std.mem.eql(u8, n, net.name)) return p.failCode(net.span, .E3701, "outer net `{s}` is named twice", .{net.name});
        try t.net_name.append(arena, net.name);
        outer += 1;
        if (p.eat(")")) break;
        _ = try p.expect(",");
    }
    // Open own nets follow the outer ones, before any part names a net.
    var open: u8 = 0;
    if (p.is("open")) {
        _ = p.bump();
        _ = try p.expect("(");
        while (true) {
            const net = try p.ident("an open net's name");
            if (outer + open >= pat.max_nets) return p.failCode(net.span, .E3701, "a pattern has at most {d} nets", .{pat.max_nets});
            for (t.net_name.items[first_net..]) |n| if (std.mem.eql(u8, n, net.name)) return p.failCode(net.span, .E3701, "net `{s}` is named twice before the parts", .{net.name});
            try t.net_name.append(arena, net.name);
            open += 1;
            if (p.eat(")")) break;
            _ = try p.expect(",");
        }
    }
    try t.name.append(arena, name.name);
    try t.outer.append(arena, outer);
    try t.open.append(arena, open);
    var chain: pat.Chain = .none;
    _ = try p.expect("[");
    var parts: u32 = 0;
    while (!p.eat("]")) : (parts += 1) {
        if (parts >= pat.max_parts) return p.failTok(p.peek(), "a pattern writes at most {d} parts", .{pat.max_parts});
        if (p.is("chain")) {
            const at = p.bump();
            if (chain.hi != 0) return p.failCode(.{ .start = at.start, .end = at.end }, .E3701, "a pattern holds one chain", .{});
            chain = try readChain(p, t, first_net);
        } else try readPart(p, t, first_net, false);
        if (!p.is("]")) _ = try p.expect(",");
    }
    try t.chain.append(arena, chain);
    try t.net_start.append(arena, @intCast(t.net_name.items.len));
    try t.part_start.append(arena, @intCast(t.part_kind.items.len));
}

/// `chain <lo> to <hi> (<from>, <to>) [<part>, ..]`, after the word.
fn readChain(p: *Parser, t: *Patterns, first_net: usize) PErr!pat.Chain {
    const lo = try convert.count(p, try p.value(), "chain");
    _ = try p.expect("to");
    const hi_v = try p.value();
    const hi = try convert.count(p, hi_v, "chain");
    if (lo == 0 or hi < lo or hi > pat.max_stages) return p.failCode(hi_v.span(), .E3701, "a chain repeats 1 to {d} times, low first", .{pat.max_stages});
    _ = try p.expect("(");
    const from = try netIndex(p, t, first_net);
    _ = try p.expect(",");
    const to = try netIndex(p, t, first_net);
    _ = try p.expect(")");
    _ = try p.expect("[");
    var body: u32 = 0;
    while (!p.eat("]")) : (body += 1) {
        if (body >= pat.max_parts) return p.failTok(p.peek(), "a pattern writes at most {d} parts", .{pat.max_parts});
        if (p.is("chain")) return p.failTok(p.peek(), "a chain holds no chain", .{});
        try readPart(p, t, first_net, true);
        if (!p.is("]")) _ = try p.expect(",");
    }
    return .{ .lo = @intCast(lo), .hi = @intCast(hi), .from = from, .to = to };
}

/// `<kind> "<model glob>" (<net>, ..)` and its bounds.
fn readPart(p: *Parser, t: *Patterns, first_net: usize, in_chain: bool) PErr!void {
    const arena = p.arena;
    const word = try p.ident("a device kind: mos, bjt, resistor, capacitor, diode, inductor or cell, or chain");
    const kind = std.meta.stringToEnum(DeviceKind, word.name) orelse return p.failCode(word.span, .E3701, "`{s}` is no device kind; expected mos, bjt, resistor, capacitor, diode, inductor, cell or chain", .{word.name});
    const model = try p.quoted("a model glob in quotes");
    _ = try p.expect("(");
    var n: u32 = 0;
    while (true) : (n += 1) {
        if (n >= pat.max_terminals) return p.failTok(p.peek(), "a part names at most {d} terminals", .{pat.max_terminals});
        try t.term.append(arena, try netIndex(p, t, first_net));
        if (p.eat(")")) break;
        _ = try p.expect(",");
    }
    try t.part_kind.append(arena, kind);
    try t.part_model.append(arena, model);
    try t.part_in_chain.append(arena, in_chain);
    try t.term_start.append(arena, @intCast(t.term.items.len));
    while (p.peek().tok == .ident and std.meta.stringToEnum(pat.BoundParam, p.text(p.peek())) != null) {
        const param = std.meta.stringToEnum(pat.BoundParam, p.text(p.bump())).?;
        const sense: pat.Sense = if (p.eat(">=")) .at_least else if (p.eat("<=")) .at_most else return p.failTok(p.peek(), "expected >= or <= after `{t}`", .{param});
        const v = try p.value();
        const value: i64 = switch (param) {
            .w, .l => try convert.length(p, v, @tagName(param)),
            .area => std.math.cast(i64, try convert.area(p, v, "area")) orelse return p.failCode(v.span(), .E3701, "this area is too large a bound", .{}),
            .nf => try convert.count(p, v, "nf"),
        };
        try t.bound_param.append(arena, param);
        try t.bound_sense.append(arena, sense);
        try t.bound_value.append(arena, value);
    }
    try t.bound_start.append(arena, @intCast(t.bound_param.items.len));
}

/// A net's index in the pattern being read, a new name appended.
fn netIndex(p: *Parser, t: *Patterns, first_net: usize) PErr!u8 {
    const net = try p.ident("a net's name");
    const nets = t.net_name.items[first_net..];
    for (nets, 0..) |n, k| if (std.mem.eql(u8, n, net.name)) return @intCast(k);
    if (nets.len >= pat.max_nets) return p.failCode(net.span, .E3701, "a pattern has at most {d} nets", .{pat.max_nets});
    try t.net_name.append(p.arena, net.name);
    return @intCast(nets.len);
}
