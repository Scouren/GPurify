//! Device property programs (report id L11): the `properties` statement
//! (a macro, its layers parameters) and a `device` line's `properties`
//! clause (a macro called with the line's layers, or a program written in
//! place), into `p.out.programs`. A program is `(name = expression, ..)`
//! in the measure language (parse/expr.zig) whose names are its own
//! properties and whose calls are also geometry functions of the device
//! (props.zig `funcs`). Properties may refer to one another in any order;
//! each is read once, where first needed, and a reference back to one
//! being read is a cycle (E3902). Every error carries its code. The
//! language: docs/src/reference/deck/properties.md.
//!
//! Contents:
//! - `pub const Reading = struct`
//! - `pub fn macro(p: *Parser) PErr!void`
//! - `pub fn clause(p: *Parser, key: Span) PErr!props.Call`
//! - `pub fn bind(p: *Parser, call: props.Call, device: Device) PErr!void`, `pub const Device = struct`
//! - `pub fn property(p: *Parser, r: *Reading, name: []const u8, span: Span) PErr!?expr.Node`
//! - `pub fn geometry(p: *Parser, r: *Reading, name: []const u8, span: Span) PErr!expr.Node`
//! - `pub fn constant(t: expr.ExprTable, i: u32, depth: u32) ?f64`

const std = @import("std");
const assert = std.debug.assert;
const parser = @import("../parser.zig");
const Parser = parser.Parser;
const PErr = parser.PErr;
const Span = parser.Span;
const expr = @import("../expr.zig");
const Ty = expr.Ty;
const props = @import("../props.zig");
const DeviceKind = @import("../tables.zig").DeviceKind;
const parse_expr = @import("expr.zig");

/// One program being read: its properties' names, where each expression
/// starts, and how far each is read.
pub const Reading = struct {
    program: u32,
    params: []const []const u8,
    names: []const []const u8,
    spans: []const Span,
    starts: []const usize,
    state: []State,
    nodes: []u32,
    tys: []Ty,
    /// Where the program's operands start in `Programs.operands`.
    operands: u32,
};

/// What a `device` line reads, for `bind`.
pub const Device = struct {
    kind: DeviceKind,
    marker: []const u8,
    terminals: []const []const u8,
    fins: ?[]const u8,
};

const State = enum(u8) { unread, reading, done };

/// `properties <name>(<layer parameter>, ..) (<property> = <expression>, ..)`:
/// a macro, for `device` lines to call by name.
pub fn macro(p: *Parser) PErr!void {
    const name = try p.ident("a property macro's name");
    if (p.out.programs.find(name.name) != null) return p.failCode(name.span, .E3905, "property macro `{s}` is already defined", .{name.name});
    _ = try p.expect("(");
    var params: std.ArrayList([]const u8) = .empty;
    while (!p.is(")")) {
        const param = try p.ident("a layer parameter");
        if (params.items.len == props.max_params) return p.failCode(param.span, .E3905, "a property macro takes at most {d} layers", .{props.max_params});
        if (reserved(param.name)) return p.failCode(param.span, .E3905, "`{s}` names a place of every device; a parameter needs a name of its own", .{param.name});
        for (params.items) |q| if (eql(q, param.name)) return p.failCode(param.span, .E3905, "parameter `{s}` is given twice", .{param.name});
        try params.append(p.arena, param.name);
        if (!p.eat(",")) break;
    }
    _ = try p.expect(")");
    const g = try open(p, name.name, name.span, params.items);
    try body(p, g, params.items);
}

/// A `device` line's `properties` value after the key at `key`: `(..)`, a
/// program of its own, or `<macro>(<layer>, ..)`.
pub fn clause(p: *Parser, key: Span) PErr!props.Call {
    if (p.is("(")) {
        const g = try open(p, "", key, &.{});
        try body(p, g, &.{});
        return .{ .program = g, .at = key.start };
    }
    const name = try p.ident("a property macro's name or `(`");
    const g = p.out.programs.find(name.name) orelse return p.failCode(name.span, .E3904, "unknown property macro `{s}`", .{name.name});
    _ = try p.expect("(");
    var args: std.ArrayList([]const u8) = .empty;
    while (!p.is(")") and args.items.len <= props.max_params) {
        try args.append(p.arena, try p.layerWord());
        if (!p.eat(",")) break;
    }
    const close = try p.expect(")");
    const want = p.out.programs.programs.items[g].params_len;
    if (args.items.len != want) return p.failCode(.{ .start = name.span.start, .end = close.end }, .E3904, "property macro `{s}` takes {d} layer{s}, got {d}", .{ name.name, want, if (want == 1) "" else "s", args.items.len });
    return .{ .program = g, .args = args.items, .at = name.span.start };
}

/// Refuses `call` on `device` where an argument names a layer the device
/// does not read (E3901), a terminal it has not, or `shared` a terminal
/// no transistor's source or drain (E3906).
pub fn bind(p: *Parser, call: props.Call, device: Device) PErr!void {
    const all = &p.out.programs;
    const g = all.programs.items[call.program];
    const at: Span = .{ .start = call.at, .end = call.at + 1 };
    for (all.operandsOf(g)) |op| {
        if (op.func == .property) continue;
        const where: Span = .{ .start = op.at, .end = op.at + 1 };
        const arity = props.funcs.get(op.func).arity;
        for ([2]props.Arg{ op.a, op.b }, 0..) |arg, k| {
            if (k >= arity) break;
            switch (arg.kind) {
                .none => unreachable,
                .seed => {},
                .param, .layer => {
                    const layer = if (arg.kind == .param) call.args[arg.at] else all.layers.items[arg.at];
                    if (!reads(device, layer)) return p.failCode(if (arg.kind == .param) at else where, .E3901, "`{s}` is not a layer the device reads: its marker, terminals or fins", .{layer});
                },
                .role, .pin => {
                    const position = positionOf(device.kind, arg) orelse return p.failCode(where, .E3901, "{s} device has no {s} terminal", .{ @tagName(device.kind), @tagName(@as(props.Role, @fromBackingInt(@intCast(arg.at)))) });
                    if (position >= device.terminals.len) return p.failCode(where, .E3901, "the device names {d} terminals; this reads the one at {d}", .{ device.terminals.len, position + 1 });
                    if (op.func == .shared and !(device.kind == .mos and (position == 1 or position == 2))) return p.failCode(where, .E3906, "`shared` reads a transistor's source or drain", .{});
                },
            }
        }
    }
}

/// The program's reference to its property `name`, read first if it has
/// not been; null where `name` is no property of it.
pub fn property(p: *Parser, r: *Reading, name: []const u8, span: Span) PErr!?expr.Node {
    const k = for (r.names, 0..) |n, i| {
        if (eql(n, name)) break i;
    } else return null;
    switch (r.state[k]) {
        .reading => return p.failCode(span, .E3902, "property `{s}` refers back to itself: the properties form a cycle", .{name}),
        .unread => try read(p, r, k),
        .done => {},
    }
    const op = try operand(p, r, .{ .func = .property, .a = .{ .at = @intCast(k) }, .at = span.start }, span);
    return .{ .tag = .column, .ty = r.tys[k], .lhs = op, .rhs = 0 };
}

/// `name(<place>, ..)` after its name at `span`: a geometry function of
/// the device (E3106 for none, or the wrong number of places).
pub fn geometry(p: *Parser, r: *Reading, name: []const u8, span: Span) PErr!expr.Node {
    const f = props.func(name) orelse return p.failCode(span, .E3106, "unknown function `{s}`; expected min, max, abs, sqrt, area, perimeter, shared_edge, count, shared, width or length", .{name});
    const fact = props.funcs.get(f);
    _ = try p.expect("(");
    var args: [2]props.Arg = .{ .{}, .{} };
    var n: usize = 0;
    while (n <= props.max_params) : (n += 1) {
        const id = try p.ident("a place: seed, a terminal, a layer or a parameter");
        const arg = try place(p, r, id.name, id.span);
        if (n < 2) args[n] = arg;
        if (!p.eat(",")) break;
    }
    const close = try p.expect(")");
    const whole: Span = .{ .start = span.start, .end = close.end };
    const got = n + 1;
    if (got != fact.arity) return p.failCode(whole, .E3106, "`{s}` takes {d} place{s}, got {d}", .{ name, fact.arity, if (fact.arity == 1) "" else "s", got });
    const a = args[0].kind;
    switch (f) {
        .count => if (a != .layer and a != .param) return p.failCode(whole, .E3906, "`count` reads a layer", .{}),
        .shared => if (a != .role and a != .pin) return p.failCode(whole, .E3906, "`shared` reads a transistor's source or drain terminal", .{}),
        .width, .length => if (a != .seed) return p.failCode(whole, .E3906, "`{s}` reads the seed", .{name}),
        .area, .perimeter, .shared_edge => {},
        .property => unreachable,
    }
    const op = try operand(p, r, .{ .func = f, .a = args[0], .b = args[1], .at = span.start }, whole);
    return .{ .tag = .column, .ty = fact.ty, .lhs = op, .rhs = 0 };
}

/// Node `i`'s value where it reads no geometry, null otherwise: what a
/// divisor is checked against (E3903).
pub fn constant(t: expr.ExprTable, i: u32, depth: u32) ?f64 {
    assert(i < t.tag.len);
    if (depth > 4 * expr.max_depth) return null;
    const n = t.node(i);
    const d = depth + 1;
    return switch (n.tag) {
        .number => t.numbers[n.lhs],
        .column => null,
        .neg => -(constant(t, n.lhs, d) orelse return null),
        .abs => @abs(constant(t, n.lhs, d) orelse return null),
        .sqrt => @sqrt(constant(t, n.lhs, d) orelse return null),
        .not => if ((constant(t, n.lhs, d) orelse return null) == 0) 1 else 0,
        .select => if ((constant(t, n.lhs, d) orelse return null) != 0) constant(t, t.extra[n.rhs], d) else constant(t, t.extra[n.rhs + 1], d),
        inline .add, .sub, .mul, .div, .min, .max, .lt, .le, .gt, .ge, .eq, .ne, .@"and", .@"or" => |tag| binary(tag, constant(t, n.lhs, d) orelse return null, constant(t, n.rhs, d) orelse return null),
    };
}

// ---- private ----

fn binary(comptime tag: expr.Tag, x: f64, y: f64) f64 {
    const b = struct {
        fn of(v: bool) f64 {
            return if (v) 1 else 0;
        }
    }.of;
    return switch (tag) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => x / y,
        .min => @min(x, y),
        .max => @max(x, y),
        .lt => b(x < y),
        .le => b(x <= y),
        .gt => b(x > y),
        .ge => b(x >= y),
        .eq => b(x == y),
        .ne => b(x != y),
        .@"and" => b(x != 0 and y != 0),
        .@"or" => b(x != 0 or y != 0),
        else => comptime unreachable,
    };
}

/// A name every device gives a place: a parameter may not take it.
fn reserved(name: []const u8) bool {
    return eql(name, "seed") or std.meta.stringToEnum(props.Role, name) != null or pinOf(name) != null;
}

/// `pin1`, `pin2`, ..: the position, from 0.
fn pinOf(name: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, name, "pin")) return null;
    const n = std.fmt.parseInt(u32, name[3..], 10) catch return null;
    return if (n >= 1 and n <= 256) n - 1 else null;
}

fn place(p: *Parser, r: *const Reading, name: []const u8, span: Span) PErr!props.Arg {
    if (eql(name, "seed")) return .{ .kind = .seed };
    if (std.meta.stringToEnum(props.Role, name)) |role| return .{ .kind = .role, .at = @backingInt(role) };
    if (pinOf(name)) |at| return .{ .kind = .pin, .at = at };
    for (r.params, 0..) |q, i| if (eql(q, name)) return .{ .kind = .param, .at = @intCast(i) };
    if (!p.layers.contains(name)) return p.failCode(span, .E3101, "unknown place `{s}`: not seed, a terminal (gate, source, drain, bulk, base, emitter, collector, pin1, ..), a parameter nor a layer", .{name});
    const layers = &p.out.programs.layers;
    for (layers.items, 0..) |l, i| if (eql(l, name)) return .{ .kind = .layer, .at = @intCast(i) };
    try layers.append(p.arena, name);
    return .{ .kind = .layer, .at = @intCast(layers.items.len - 1) };
}

/// Where `arg` (a role or a pin) sits in a `kind` device's terminals.
fn positionOf(kind: DeviceKind, arg: props.Arg) ?u32 {
    assert(arg.kind == .role or arg.kind == .pin);
    if (arg.kind == .pin) return arg.at;
    return props.rolePosition(kind, @fromBackingInt(@intCast(arg.at))) orelse return null;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn reads(device: Device, layer: []const u8) bool {
    if (eql(device.marker, layer)) return true;
    if (device.fins) |f| if (eql(f, layer)) return true;
    for (device.terminals) |t| if (eql(t, layer)) return true;
    return false;
}

/// `op`'s index among the program's operands, appended if new.
fn operand(p: *Parser, r: *const Reading, op: props.Operand, span: Span) PErr!u32 {
    const ops = &p.out.programs.operands;
    assert(ops.items.len >= r.operands);
    // One operand per distinct function and places: its first writing.
    for (ops.items[r.operands..], r.operands..) |o, i| {
        if (o.func == op.func and std.meta.eql(o.a, op.a) and std.meta.eql(o.b, op.b)) return @intCast(i);
    }
    if (ops.items.len - r.operands == props.max_operands) return p.failCode(span, .E3905, "a program applies at most {d} distinct geometry functions and references", .{props.max_operands});
    try ops.append(p.arena, op);
    return @intCast(ops.items.len - 1);
}

/// A new program row named `name` (empty for a device line's).
fn open(p: *Parser, name: []const u8, span: Span, params: []const []const u8) PErr!u32 {
    const all = &p.out.programs;
    if (all.programs.items.len == props.max_programs) return p.failCode(span, .E3905, "a deck holds at most {d} property programs", .{props.max_programs});
    const first: u32 = @intCast(all.params.items.len);
    try all.params.appendSlice(p.arena, params);
    try all.programs.append(p.arena, .{ .name = name, .at = span.start, .params = first, .params_len = @intCast(params.len) });
    return @intCast(all.programs.items.len - 1);
}

/// `(<property> = <expression>, ..)` of program `g`: the names first, so
/// a property may read one written after it, then each expression.
fn body(p: *Parser, g: u32, params: []const []const u8) PErr!void {
    _ = try p.expect("(");
    var names: std.ArrayList([]const u8) = .empty;
    var spans: std.ArrayList(Span) = .empty;
    var starts: std.ArrayList(usize) = .empty;
    while (true) {
        const id = try p.ident("a property name");
        for (names.items) |n| if (eql(n, id.name)) return p.failCode(id.span, .E3905, "property `{s}` is given twice", .{id.name});
        if (names.items.len == props.max_props) return p.failCode(id.span, .E3905, "a program computes at most {d} properties", .{props.max_props});
        try names.append(p.scratch, id.name);
        try spans.append(p.scratch, id.span);
        _ = try p.expect("=");
        try starts.append(p.scratch, p.pos);
        try skip(p);
        if (!p.eat(",")) break;
    }
    _ = try p.expect(")");
    const end = p.pos;
    const k = names.items.len;
    const all = &p.out.programs;
    var r: Reading = .{
        .program = g,
        .params = params,
        .names = names.items,
        .spans = spans.items,
        .starts = starts.items,
        .state = try p.scratch.alloc(State, k),
        .nodes = try p.scratch.alloc(u32, k),
        .tys = try p.scratch.alloc(Ty, k),
        .operands = @intCast(all.operands.items.len),
    };
    @memset(r.state, .unread);
    const first = all.exprs.len();
    for (0..k) |i| if (r.state[i] == .unread) try read(p, &r, i);
    p.pos = end;
    assert(all.exprs.len() > first);
    const row = &all.programs.items[g];
    row.props = @intCast(all.props.items.len);
    row.props_len = @intCast(k);
    for (names.items, r.nodes, r.tys) |n, node, ty| try all.props.append(p.arena, .{ .name = n, .node = node, .ty = ty });
    row.operands = r.operands;
    row.operands_len = @intCast(all.operands.items.len - r.operands);
    row.first = first;
    row.last = all.exprs.len() - 1;
}

/// Past one expression: to the `,` or `)` that ends it, outside brackets.
fn skip(p: *Parser) PErr!void {
    var depth: u32 = 0;
    const start = p.pos;
    while (p.pos < p.toks.len) {
        const t = p.peek();
        if (t.tok == .eof or t.tok == .newline) break;
        if (depth == 0 and (p.is(",") or p.is(")"))) {
            if (p.pos == start) return p.failTok(t, "expected an expression, found {s}", .{try p.found(t)});
            return;
        }
        if (p.is("(") or p.is("[")) depth += 1;
        if (p.is(")") or p.is("]")) depth -|= 1;
        _ = p.bump();
    }
    return p.failTok(p.peek(), "expected `,` or `)` after a property's expression, found {s}", .{try p.found(p.peek())});
}

/// Property `k` of `r`, from its expression's first token.
fn read(p: *Parser, r: *Reading, k: usize) PErr!void {
    assert(r.state[k] == .unread);
    r.state[k] = .reading;
    const back = p.pos;
    p.pos = r.starts[k];
    const t = try parse_expr.expression(p, .{ .program = r });
    if (!p.is(",") and !p.is(")")) return p.failTok(p.peek(), "expected `,` or `)` after property `{s}`, found {s}", .{ r.names[k], try p.found(p.peek()) });
    p.pos = back;
    r.state[k] = .done;
    r.nodes[k] = t.node;
    r.tys[k] = t.ty;
    try typedFor(p, r.names[k], r.spans[k], t.ty);
}

/// Refuses a property no device states: a condition, a bare number that is
/// no count, a power of length past an area; or a fixed measure's name on
/// another dimension or one a program may not replace (E3907).
fn typedFor(p: *Parser, name: []const u8, span: Span, ty: Ty) PErr!void {
    const ok = !ty.condition and ((ty.length == 0 and ty.count) or ty.length == 1 or ty.length == 2);
    if (!ok) return p.failCode(span, .E3907, "property `{s}` is {s}; a property is a length, an area or a count", .{ name, if (ty.condition) "a condition" else if (ty.length == 0) "a bare number that is no count" else "a power of length past an area" });
    const at = props.fixedOf(name) orelse return;
    const f = props.fixed[at];
    if (!f.replaceable) return p.failCode(span, .E3907, "`{s}` is a spiral's measure in its own units; a program does not replace it", .{name});
    if (f.length != ty.length) return p.failCode(span, .E3907, "`{s}` replaces the fixed measure of length power {d}; this property's is {d}", .{ name, f.length, ty.length });
}
