//! Device property programs (report id L11): the facts a program's
//! expressions are typed against (its geometry functions, the terminal
//! names a device kind has, the fixed measures a program may replace by
//! name), the programs as written (`Programs`, grown by parse/props.zig),
//! and the flat instruction table each recogniser's program is compiled to
//! (`Code`, written by lower/props.zig, run per batch of devices by
//! check/topology/props). One row per fact, so a new function is one line.
//! The language: docs/src/reference/deck/properties.md.
//!
//! A program's nodes are the measure language's (expr.zig) in their own
//! table: a `column` node's `lhs` indexes `Programs.operands`, a geometry
//! function applied to its arguments or a reference to another property.
//!
//! Contents:
//! - `pub const Func = enum(u8)`, `pub const FuncFact = struct`, `pub const funcs`, `pub fn func(name: []const u8) ?Func`
//! - `pub const Role = enum(u8)`, `pub fn rolePosition(kind: DeviceKind, role: Role) ?u8`
//! - `pub const Fixed = struct`, `pub const fixed`, `pub fn fixedOf(name: []const u8) ?u8`
//! - `pub const ArgKind = enum(u8)`, `pub const Arg = struct`, `pub const Operand = struct`, `pub const Prop = struct`,
//!   `pub const Program = struct`, `pub const Call = struct`, `pub const Programs = struct`,
//!   `Programs.find(p: *const Programs, name: []const u8) ?u32`, `Programs.propsOf`, `Programs.paramsOf`, `Programs.operandsOf`
//! - `pub const PlaceKind = enum(u8)`, `pub const Place = struct`, `pub const Load = struct`, `pub const Out = struct`,
//!   `pub const Compiled = struct`, `pub const Code = struct`, `Code.instructions(c: Code, k: u32) ExprTable`
//! - `pub const max_props`, `pub const max_params`, `pub const max_programs`, `pub const max_operands`, `pub const no_fixed`

const std = @import("std");
const assert = std.debug.assert;
const expr = @import("expr.zig");
const Ty = expr.Ty;
const ExprTable = expr.ExprTable;
const DeviceKind = @import("tables.zig").DeviceKind;

/// A geometry function of a device, or a reference to another property.
pub const Func = enum(u8) {
    area,
    perimeter,
    shared_edge,
    count,
    shared,
    width,
    length,
    /// Not callable: an operand reading property `Operand.a.at` of the
    /// same program.
    property,
};

/// What one function takes and gives.
pub const FuncFact = struct {
    name: []const u8,
    /// Arguments, each a place: `seed`, a terminal, a layer or a parameter.
    arity: u8,
    ty: Ty,
    /// For the reference and for an error.
    doc: []const u8,
};

/// One row per callable function, by `Func`.
pub const funcs = std.EnumArray(Func, FuncFact).init(.{
    .area = .{ .name = "area", .arity = 1, .ty = .number(2), .doc = "the area of the place, holes out" },
    .perimeter = .{ .name = "perimeter", .arity = 1, .ty = .number(1), .doc = "the length of every ring of the place, holes included" },
    .shared_edge = .{ .name = "shared_edge", .arity = 2, .ty = .number(1), .doc = "the length of boundary the two places share with material on opposite sides" },
    .count = .{ .name = "count", .arity = 1, .ty = .{ .count = true }, .doc = "how many shapes of a layer, touching pieces one, share a point with the seed" },
    .shared = .{ .name = "shared", .arity = 1, .ty = .{ .count = true }, .doc = "how many transistors take a source or drain polygon as their source or drain" },
    .width = .{ .name = "width", .arity = 1, .ty = .number(1), .doc = "the seed's `w` as the recogniser measures it" },
    .length = .{ .name = "length", .arity = 1, .ty = .number(1), .doc = "the seed's `l` as the recogniser measures it" },
    .property = .{ .name = "", .arity = 0, .ty = .{}, .doc = "another property of the program" },
});

/// The terminal names a program may read, each a position of its device's
/// `terminals [..]` list (`rolePosition`); `pin1`, `pin2`, .. name any
/// position by number.
pub const Role = enum(u8) { gate, source, drain, bulk, base, emitter, collector };

/// A fixed measure's name (its SPICE name), its power of length, and
/// whether a program may replace it.
pub const Fixed = struct { name: []const u8, length: i8, replaceable: bool = true };

/// Every measure a recogniser computes, by the name LVS compares it under
/// (check/lvs/project.zig `spiceParamName`, held equal by a test). A
/// program property of one of these names replaces the device's own; a
/// spiral's are counted in their own units and are not replaced.
pub const fixed = [_]Fixed{
    .{ .name = "w", .length = 1 },                            .{ .name = "l", .length = 1 },                            .{ .name = "area", .length = 2 },
    .{ .name = "perim", .length = 1 },                        .{ .name = "nfin", .length = 0 },                         .{ .name = "nf", .length = 0 },
    .{ .name = "as", .length = 2 },                           .{ .name = "ad", .length = 2 },                           .{ .name = "ps", .length = 1 },
    .{ .name = "pd", .length = 1 },                           .{ .name = "ae", .length = 2 },                           .{ .name = "pe", .length = 1 },
    .{ .name = "ne", .length = 0 },                           .{ .name = "ab", .length = 2 },                           .{ .name = "pb", .length = 1 },
    .{ .name = "ac", .length = 2 },                           .{ .name = "pc", .length = 1 },                           .{ .name = "asej", .length = 2 },
    .{ .name = "adej", .length = 2 },                         .{ .name = "psej", .length = 1 },                         .{ .name = "pdej", .length = 1 },
    .{ .name = "nturns", .length = 0, .replaceable = false }, .{ .name = "nsides", .length = 0, .replaceable = false }, .{ .name = "dout", .length = 1, .replaceable = false },
    .{ .name = "din", .length = 1, .replaceable = false },    .{ .name = "s", .length = 1, .replaceable = false },      .{ .name = "b", .length = 0, .replaceable = false },
};

/// No fixed measure has the name.
pub const no_fixed: u8 = std.math.maxInt(u8);

/// Properties one program computes.
pub const max_props = 32;

/// Layer parameters one program (a macro) takes.
pub const max_params = 8;

/// Programs one deck holds, macros and those written on device lines.
pub const max_programs = 1 << 12;

/// Distinct geometry functions and property references one program
/// applies (each held once, however often written), so a property's loads
/// fit a `u64` (`Out.reads`).
pub const max_operands = 64;

/// What an argument names.
pub const ArgKind = enum(u8) {
    none,
    /// The device's seed: the marker polygon.
    seed,
    /// `at` a `Role`: the terminal of that role.
    role,
    /// `at` a position, from `pin1`: that terminal.
    pin,
    /// `at` the macro parameter's index.
    param,
    /// `at` indexes `Programs.layers`: a layer the recogniser reads.
    layer,
};

/// One argument of a function.
pub const Arg = struct { kind: ArgKind = .none, at: u32 = 0 };

/// A function applied to its arguments, or (`property`) a reference to the
/// program's property `a.at`; `at` is where it is first written.
pub const Operand = struct { func: Func, a: Arg = .{}, b: Arg = .{}, at: u32 };

/// A named property: its expression's root in `Programs.exprs`, its type.
pub const Prop = struct { name: []const u8, node: u32, ty: Ty };

/// One program as written: a macro (`properties name(params) (..)`) or
/// the program of one device line (`name` empty). Its nodes are
/// `first..last` of `Programs.exprs`, in evaluation order.
pub const Program = struct {
    name: []const u8,
    /// Where it is written: the macro's name, or the line's `properties`.
    at: u32,
    params: u32 = 0,
    params_len: u8 = 0,
    props: u32 = 0,
    props_len: u8 = 0,
    operands: u32 = 0,
    operands_len: u32 = 0,
    first: u32 = 0,
    last: u32 = 0,
};

/// A device line's program: `program` indexes `Programs.programs`; `args`
/// are the layers a macro's parameters take, in order (none for a program
/// written on the line); `at` is where the call is written.
pub const Call = struct { program: u32, args: []const []const u8 = &.{}, at: u32 = 0 };

/// Every program of a deck, as written, and their nodes. Shared by
/// `DeckSource` and `Deck`, so its lists grow in the deck's arena.
pub const Programs = struct {
    programs: std.ArrayList(Program) = .empty,
    /// The macros' parameter names, by `Program.params`.
    params: std.ArrayList([]const u8) = .empty,
    props: std.ArrayList(Prop) = .empty,
    operands: std.ArrayList(Operand) = .empty,
    /// The layer names arguments read, by `Arg.at` of a `layer` argument.
    layers: std.ArrayList([]const u8) = .empty,
    exprs: expr.Exprs = .{},

    /// The macro named `name`.
    pub fn find(p: *const Programs, name: []const u8) ?u32 {
        assert(name.len > 0);
        for (p.programs.items, 0..) |g, i| if (std.mem.eql(u8, g.name, name)) return @intCast(i);
        return null;
    }

    /// Program `g`'s properties, in the order written.
    pub fn propsOf(p: *const Programs, g: Program) []const Prop {
        assert(g.props_len <= max_props);
        return p.props.items[g.props..][0..g.props_len];
    }

    /// Macro `g`'s parameter names.
    pub fn paramsOf(p: *const Programs, g: Program) []const []const u8 {
        assert(g.params_len <= max_params);
        return p.params.items[g.params..][0..g.params_len];
    }

    /// Program `g`'s geometry functions and property references.
    pub fn operandsOf(p: *const Programs, g: Program) []const Operand {
        assert(g.operands + g.operands_len <= p.operands.items.len);
        return p.operands.items[g.operands..][0..g.operands_len];
    }
};

/// Where a load reads, once bound to a recogniser.
pub const PlaceKind = enum(u8) {
    none,
    /// The marker polygon.
    seed,
    /// `at` a terminal position: the polygon bound there, where it is one
    /// polygon no other of its layer touches; nothing otherwise.
    terminal,
    /// `at` a `LayerId`: that layer's polygons sharing a point with the
    /// marker, touching pieces one figure.
    layer,
};

/// A bound argument.
pub const Place = struct { kind: PlaceKind = .none, at: u32 = 0 };

/// One geometry function on bound places: the leaf a `column`
/// instruction reads.
pub const Load = struct { func: Func, a: Place = .{}, b: Place = .{} };

/// A property a compiled program writes: its name (a fixed measure's, as
/// `fixed` lists them, replaces that measure), the instruction that
/// computes it, its type, and the loads it reads, bit `k` load `k`: a
/// device missing any of them has no such property.
pub const Out = struct { name: []const u8, node: u32, ty: Ty, reads: u64 };

/// One recogniser's compiled program: its instructions, loads and outputs,
/// ranges of `Code`'s columns; `outs_len` 0 for a recogniser with none.
pub const Compiled = struct {
    first: u32 = 0,
    len: u32 = 0,
    loads: u32 = 0,
    loads_len: u8 = 0,
    outs: u32 = 0,
    outs_len: u8 = 0,
};

/// Every recogniser's program, compiled, one `programs` row per
/// recogniser (none at all in a deck with no program): instructions are expr.zig nodes
/// in evaluation order, operands relative to their program's first
/// instruction; a `column` instruction's `lhs` indexes its program's
/// loads; property references are resolved, so an instruction reads only
/// earlier ones.
pub const Code = struct {
    programs: []const Compiled = &.{},
    tag: []const expr.Tag = &.{},
    ty: []const Ty = &.{},
    lhs: []const u32 = &.{},
    rhs: []const u32 = &.{},
    numbers: []const f64 = &.{},
    extra: []const u32 = &.{},
    loads: []const Load = &.{},
    outs: []const Out = &.{},

    /// Program `k`'s instructions as an expression table: node `i` is its
    /// `i`-th instruction; numbers and `select`'s extra words are shared.
    pub fn instructions(c: Code, k: u32) ExprTable {
        const g = c.programs[k];
        assert(g.first + g.len <= c.tag.len);
        assert(g.outs_len == 0 or g.len > 0);
        return .{ .tag = c.tag[g.first..][0..g.len], .ty = c.ty[g.first..][0..g.len], .lhs = c.lhs[g.first..][0..g.len], .rhs = c.rhs[g.first..][0..g.len], .numbers = c.numbers, .extra = c.extra };
    }
};

/// The function named `name`; null for none (`property` is unnamed).
pub fn func(name: []const u8) ?Func {
    for (std.enums.values(Func)) |f| {
        if (f != .property and std.mem.eql(u8, funcs.get(f).name, name)) return f;
    }
    return null;
}

/// The position of terminal `role` in a `kind` recogniser's list: MOS
/// gate, source, drain, bulk; bipolar base, emitter, collector, bulk; a
/// resistor's or capacitor's third terminal its bulk; null where the kind
/// has no such terminal.
pub fn rolePosition(kind: DeviceKind, role: Role) ?u8 {
    return switch (kind) {
        .mos => switch (role) {
            .gate => 0,
            .source => 1,
            .drain => 2,
            .bulk => 3,
            .base, .emitter, .collector => null,
        },
        .bjt => switch (role) {
            .base => 0,
            .emitter => 1,
            .collector => 2,
            .bulk => 3,
            .gate, .source, .drain => null,
        },
        .resistor, .capacitor => if (role == .bulk) 2 else null,
        .diode, .inductor, .cell => null,
    };
}

/// The index of the fixed measure named `name` in `fixed`.
pub fn fixedOf(name: []const u8) ?u8 {
    for (fixed, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return @intCast(i);
    return null;
}

// ---- tests ----

test "every callable function is found by its name, and the fixed names are distinct" {
    // Oracle: the tables' own invariants by brute force: a name once, a
    // lookup returning its own row.
    for (std.enums.values(Func)) |f| {
        if (f == .property) continue;
        try std.testing.expectEqual(@as(?Func, f), func(funcs.get(f).name));
        try std.testing.expect(funcs.get(f).arity >= 1 and funcs.get(f).arity <= 2);
    }
    try std.testing.expectEqual(@as(?Func, null), func("volume"));
    for (fixed, 0..) |a, i| {
        for (fixed[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
        try std.testing.expectEqual(@as(?u8, @intCast(i)), fixedOf(a.name));
        try std.testing.expect(a.length >= 0 and a.length <= 2);
    }
    try std.testing.expect(fixed.len < no_fixed);
}

test "a terminal role is a position of its own kinds only" {
    // Oracle: the deck reference's terminal orders (devices.md): mos gate,
    // source, drain, bulk; bjt base, emitter, collector, bulk.
    try std.testing.expectEqual(@as(?u8, 2), rolePosition(.mos, .drain));
    try std.testing.expectEqual(@as(?u8, 1), rolePosition(.bjt, .emitter));
    try std.testing.expectEqual(@as(?u8, null), rolePosition(.resistor, .source));
    try std.testing.expectEqual(@as(?u8, 2), rolePosition(.capacitor, .bulk));
    try std.testing.expectEqual(@as(?u8, null), rolePosition(.diode, .bulk));
}
