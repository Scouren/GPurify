//! The compare-control `lvs` statements → `LvsSrc` rows: `reduce`,
//! `reduction_priority`, `merge`, `trace`, `subtypes`, `filter`,
//! `non_user_name`, `equivalence_points`, each as
//! docs/src/reference/deck/lvs-controls.md spells it (report ids L20, L23,
//! L25, L27, L28). A target is a model in quotes or a device kind word.
//!
//! Contents:
//! - `pub fn handles(control: []const u8) bool`
//! - `pub fn statement(p: *Parser, control: parser.Ident) PErr!void`

const std = @import("std");
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const tables = @import("../tables.zig");
const kinds = @import("../kinds.zig");
const Dim = kinds.Dim;
const convert = @import("../convert.zig");
const source = @import("../source.zig");
const TargetSrc = source.TargetSrc;
const MergeNodeSrc = source.MergeNodeSrc;

/// The controls this file reads.
const controls = [_][]const u8{ "reduce", "reduction_priority", "merge", "trace", "subtypes", "filter", "non_user_name", "equivalence_points" };

/// A merge rule's expression, by precedence climbing: `+ -` over `* /`
/// over unary `-` over atoms. Atoms are a bare number, `(e)`, `sqrt(e)`,
/// an aggregate `sum(e)`, `min(e)`, `max(e)`, `count()`, and inside an
/// aggregate a member's parameter.
const Expr = struct {
    p: *Parser,
    nodes: std.ArrayList(MergeNodeSrc) = .empty,
    in_aggregate: bool = false,
    depth: u32 = 0,

    fn push(e: *Expr, node: MergeNodeSrc) PErr!u8 {
        if (e.nodes.items.len >= tables.max_merge_nodes) return e.p.failTok(e.p.peek(), "a merge rule holds at most {d} operations", .{tables.max_merge_nodes});
        try e.nodes.append(e.p.arena, node);
        return @intCast(e.nodes.items.len - 1);
    }

    fn sum(e: *Expr) PErr!u8 {
        var lhs = try e.product();
        while (e.p.is("+") or e.p.is("-")) {
            const op: tables.MergeOp = if (e.p.eat("+")) .add else blk: {
                _ = e.p.bump();
                break :blk .sub;
            };
            const rhs = try e.product();
            lhs = try e.push(.{ .op = op, .lhs = lhs, .rhs = rhs });
        }
        return lhs;
    }

    fn product(e: *Expr) PErr!u8 {
        var lhs = try e.unary();
        while (e.p.is("*") or e.p.is("/")) {
            const op: tables.MergeOp = if (e.p.eat("*")) .mul else blk: {
                _ = e.p.bump();
                break :blk .div;
            };
            const rhs = try e.unary();
            lhs = try e.push(.{ .op = op, .lhs = lhs, .rhs = rhs });
        }
        return lhs;
    }

    fn unary(e: *Expr) PErr!u8 {
        if (e.p.eat("-")) return e.push(.{ .op = .neg, .lhs = try e.unary() });
        return e.atom();
    }

    fn atom(e: *Expr) PErr!u8 {
        const p = e.p;
        const t = p.peek();
        e.depth += 1;
        defer e.depth -= 1;
        if (e.depth > tables.max_merge_nodes) return p.failTok(t, "a merge rule nests too deep", .{});
        if (t.tok == .num) {
            const v = try p.value();
            const n = (try convert.quantity(p, v, .scalar, "a number")).toF64();
            return e.push(.{ .op = .number, .value = n });
        }
        if (p.eat("(")) {
            const inner = try e.sum();
            _ = try p.expect(")");
            return inner;
        }
        const word = try p.ident("a number, a parameter, `(`, sqrt, sum, min, max or count");
        const call: ?tables.MergeOp = if (!p.is("(")) null else if (eql(word.name, "sqrt")) .sqrt else if (eql(word.name, "sum")) .sum else if (eql(word.name, "min")) .smallest else if (eql(word.name, "max")) .largest else if (eql(word.name, "count")) .count else null;
        if (call) |op| {
            _ = try p.expect("(");
            if (op == .count) {
                _ = try p.expect(")");
                return e.push(.{ .op = .count });
            }
            const aggregate = op != .sqrt;
            if (aggregate and e.in_aggregate) return p.fail(word.span, "an aggregate inside another reads no member", .{});
            if (aggregate) e.in_aggregate = true;
            const inner = try e.sum();
            if (aggregate) e.in_aggregate = false;
            _ = try p.expect(")");
            return e.push(.{ .op = op, .lhs = inner });
        }
        if (p.is("(")) return p.fail(word.span, "unknown function `{s}`; expected sqrt, sum, min, max or count", .{word.name});
        if (!e.in_aggregate) return p.fail(word.span, "a parameter is a member's, so `{s}` stands inside sum, min or max", .{word.name});
        return e.push(.{ .op = .param, .name = try lower(p, word.name) });
    }
};

/// Whether `control` is one of this file's statements.
pub fn handles(control: []const u8) bool {
    for (controls) |c| if (eql(c, control)) return true;
    return false;
}

/// One compare-control statement, its control word already read.
pub fn statement(p: *Parser, control: parser.Ident) PErr!void {
    std.debug.assert(handles(control.name));
    const c = control.name;
    const src = &p.out.lvs;
    if (eql(c, "reduce")) return reduce(p);
    if (eql(c, "merge")) return merge(p);
    if (eql(c, "trace")) return trace(p);
    if (eql(c, "filter")) {
        const target = try readTarget(p);
        const as = try oneOf(p, tables.FilterAs, "open or short");
        const sides: tables.FilterSides = if (p.lineEnd()) .both else try oneOf(p, tables.FilterSides, "layout, reference or both");
        return src.filter.append(p.arena, .{ .target = target, .as = as, .sides = sides });
    }
    if (eql(c, "reduction_priority")) {
        const priority = try oneOf(p, tables.ReductionPriority, "parallel or series");
        if (src.reduction_priority != null) return p.fail(control.span, "the reduction priority is already stated", .{});
        src.reduction_priority = priority;
        return;
    }
    if (eql(c, "subtypes")) {
        const policy = try oneOf(p, tables.Subtypes, "strict or loose");
        if (src.subtypes != null) return p.fail(control.span, "the subtype policy is already stated", .{});
        src.subtypes = policy;
        return;
    }
    if (eql(c, "non_user_name")) {
        const t = p.peek();
        if (t.tok != .str) return p.failTok(t, "non_user_name takes one net-name pattern or more, each in quotes", .{});
        while (p.peek().tok == .str) {
            const at = p.peek();
            const pattern = try p.quoted("a net-name pattern in quotes");
            if (pattern.len == 0) return p.failTok(at, "an empty pattern matches no name", .{});
            if (std.mem.indexOfAny(u8, pattern, "[]{}\\") != null) return p.failTok(at, "a name pattern takes `*`, `?` and `#` only", .{});
            if (pattern.len > tables.max_name_pattern) return p.failTok(at, "a name pattern is at most {d} characters", .{tables.max_name_pattern});
            for (src.non_user_name.items) |stated| if (eql(stated, pattern)) return p.failTok(at, "\"{s}\" is already a non-user name", .{pattern});
            try src.non_user_name.append(p.arena, pattern);
        }
        return;
    }
    // `equivalence_points`, the last of `controls`.
    if (src.equivalence_points) return p.fail(control.span, "equivalence points are already on", .{});
    src.equivalence_points = true;
}

// ---- private ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn lower(p: *Parser, name: []const u8) PErr![]const u8 {
    const out = try p.arena.alloc(u8, name.len);
    return std.ascii.lowerString(out, name);
}

/// One word naming a tag of `E`, `what` listing them in an error.
fn oneOf(p: *Parser, comptime E: type, comptime what: []const u8) PErr!E {
    const word = try p.ident(what);
    if (std.meta.stringToEnum(E, word.name)) |e| return e;
    return p.fail(word.span, "unknown `{s}`; expected " ++ what, .{word.name});
}

/// A model in quotes, or a device kind (`mos`, `bjt`, `resistor`,
/// `capacitor`, `diode`, `inductor`).
fn readTarget(p: *Parser) PErr!TargetSrc {
    if (p.peek().tok == .str) return .{ .model = try p.model() };
    const word = try p.ident("a model in quotes or a device kind");
    inline for (.{ "mos", "bjt", "resistor", "capacitor", "diode", "inductor" }) |k| {
        if (eql(k, word.name)) return .{ .kind = @field(tables.DeviceKind, k) };
    }
    return p.fail(word.span, "unknown device kind `{s}`; expected a model in quotes, mos, bjt, resistor, capacitor, diode or inductor", .{word.name});
}

/// A relative tolerance: a fraction from 0 to 1, bare or as `%`.
fn fraction(p: *Parser, label: []const u8) PErr!f64 {
    const v = try p.value();
    const f = (try convert.quantity(p, v, .fraction, label)).toF64();
    if (!(f >= 0.0 and f <= 1.0)) return p.fail(v.span(), "a relative tolerance is a fraction: 0 to 1, or 0% to 100%", .{});
    return f;
}

/// `lvs reduce <target> parallel|series|semi_series [off] [tolerance
/// <param> <fraction> ...]`.
fn reduce(p: *Parser) PErr!void {
    const target = try readTarget(p);
    const mode = try oneOf(p, tables.ReduceMode, "parallel, series or semi_series");
    const on = !p.eat("off");
    var gate: std.ArrayList(source.GateSrc) = .empty;
    if (!p.lineEnd()) {
        _ = try p.expect("tolerance");
        if (!on) return p.failTok(p.peek(), "a law turned off merges nothing to hold to a tolerance", .{});
        if (mode == .semi_series) return p.failTok(p.peek(), "semi_series widens the series law; give its tolerance on the series row", .{});
        while (!p.lineEnd()) {
            const word = try p.ident("a parameter name");
            const param = try lower(p, word.name);
            for (gate.items) |g| if (eql(g.param, param)) return p.fail(word.span, "`{s}` is given twice", .{param});
            try gate.append(p.arena, .{ .param = param, .relative = try fraction(p, "tolerance") });
        }
        if (gate.items.len == 0) return p.failTok(p.peek(), "tolerance names one parameter or more, each with a fraction", .{});
    }
    for (p.out.lvs.reduce.items) |row| if (std.meta.eql(row.target, target) and row.mode == mode) {
        return p.failTok(p.peek(), "this target's {s} law is already stated", .{@tagName(mode)});
    };
    try p.out.lvs.reduce.append(p.arena, .{ .target = target, .mode = mode, .on = on, .gate = gate.items });
}

/// `lvs trace <target> <reference param> <layout param> [relative r]
/// [absolute a]`; with neither part the run's default bound applies. `m`
/// takes none but zero.
fn trace(p: *Parser) PErr!void {
    const target = try readTarget(p);
    const ref_word = try p.ident("the reference's parameter name");
    const reference = try lower(p, ref_word.name);
    const layout = try lower(p, (try p.ident("the layout's parameter name")).name);
    for (p.out.lvs.trace.items) |row| if (std.meta.eql(row.target, target) and eql(row.reference, reference)) {
        return p.fail(ref_word.span, "`{s}` of this target is already traced", .{reference});
    };
    var relative: ?f64 = null;
    var absolute: ?f64 = null;
    while (!p.lineEnd()) {
        const key = try p.ident("relative or absolute");
        if (eql(key.name, "relative")) {
            if (relative != null) return p.fail(key.span, "`relative` is given twice", .{});
            relative = try fraction(p, "relative");
        } else if (eql(key.name, "absolute")) {
            const unit = tables.absoluteUnit(reference) orelse return p.fail(key.span, "`{s}` has no known unit, so it takes a relative tolerance only", .{reference});
            const v = try p.value();
            const dim: Dim = if (eql(unit.unit, "nm")) .length else if (eql(unit.unit, "nm2")) .area else if (eql(unit.unit, "ohm")) .resistance else if (eql(unit.unit, "aF")) .capacitance else if (eql(unit.unit, "nH")) .inductance else .count;
            const amount = (try convert.quantity(p, v, dim, "absolute")).toF64();
            if (!(amount >= 0.0)) return p.fail(v.span(), "an absolute tolerance is zero or more", .{});
            if (absolute != null) return p.fail(key.span, "`absolute` is given twice", .{});
            absolute = amount;
        } else return p.fail(key.span, "unknown trace part `{s}`; expected relative or absolute", .{key.name});
    }
    // A count agrees only exactly (F99): Calibre decks trace `m m 0`.
    if (eql(reference, "m") and ((relative orelse 0) != 0 or (absolute orelse 0) != 0)) {
        return p.fail(ref_word.span, "`m` counts devices and agrees only exactly, so its trace takes no tolerance but zero", .{});
    }
    try p.out.lvs.trace.append(p.arena, .{ .target = target, .reference = reference, .layout = layout, .bounded = relative != null or absolute != null, .relative = relative orelse 0, .absolute = absolute orelse 0 });
}

/// `lvs merge <target> parallel|series <param> = <expression>`.
fn merge(p: *Parser) PErr!void {
    const target = try readTarget(p);
    const mode = try oneOf(p, tables.MergeMode, "parallel or series");
    const word = try p.ident("the parameter the merge writes");
    const param = try lower(p, word.name);
    if (eql(param, "m")) return p.fail(word.span, "`m` is the merge's count, which no rule writes", .{});
    for (p.out.lvs.merge.items) |row| if (std.meta.eql(row.target, target) and row.mode == mode and eql(row.param, param)) {
        return p.fail(word.span, "`{s}` of this target's {s} merge already has a rule", .{ param, @tagName(mode) });
    };
    _ = try p.expect("=");
    var e: Expr = .{ .p = p };
    _ = try e.sum();
    if (!p.lineEnd()) return p.failTok(p.peek(), "expected an operator or the end of the rule, found {s}", .{try p.found(p.peek())});
    try p.out.lvs.merge.append(p.arena, .{ .target = target, .mode = mode, .param = param, .program = e.nodes.items });
}
