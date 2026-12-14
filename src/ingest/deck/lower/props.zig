//! Device property programs (L11), as written → each recogniser's flat
//! instruction table (props.zig `Code`). A recogniser's call binds its
//! program's places to the recogniser's own (the seed, a terminal's
//! position, a layer's id); every geometry function becomes a load, one per
//! distinct function and places; a reference to another property becomes
//! that property's instruction, so instructions read only earlier ones; a
//! literal and `select`'s branches are copied into the code's own tables.
//! Re-checks what the parser refused (E3901, E3906) for a source built in
//! code, as `Malformed`.
//!
//! Contents:
//! - `pub fn compile(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, devices: *DeviceRecognition) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const tables = @import("../tables.zig");
const DeviceRecognition = tables.DeviceRecognition;
const LayerTable = @import("../layers.zig").LayerTable;
const DeckSource = @import("../source.zig").DeckSource;
const expr = @import("../expr.zig");
const props = @import("../props.zig");
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;

const Builder = struct {
    programs: std.ArrayList(props.Compiled) = .empty,
    tag: std.ArrayList(expr.Tag) = .empty,
    ty: std.ArrayList(expr.Ty) = .empty,
    lhs: std.ArrayList(u32) = .empty,
    rhs: std.ArrayList(u32) = .empty,
    numbers: std.ArrayList(f64) = .empty,
    extra: std.ArrayList(u32) = .empty,
    loads: std.ArrayList(props.Load) = .empty,
    outs: std.ArrayList(props.Out) = .empty,
};

/// Fills `devices.call` and `devices.code` from `doc`'s device lines, row
/// for row; leaves both empty when no line calls a program.
pub fn compile(c: Ctx, doc: *const DeckSource, layers: *const LayerTable, devices: *DeviceRecognition) Error!void {
    assert(devices.kind.len == doc.devices.items.len);
    const any = for (doc.devices.items) |d| {
        if (d.properties != null) break true;
    } else false;
    if (!any) return;
    const calls = try c.arena.alloc(?props.Call, doc.devices.items.len);
    var out: Builder = .{};
    for (doc.devices.items, calls, 0..) |d, *call, row| {
        call.* = d.properties;
        if (d.properties) |k| {
            try one(c, &doc.programs, layers, devices, row, k, &out);
        } else try out.programs.append(c.arena, .{});
    }
    assert(out.programs.items.len == devices.kind.len);
    devices.call = calls;
    devices.code = .{
        .programs = out.programs.items,
        .tag = out.tag.items,
        .ty = out.ty.items,
        .lhs = out.lhs.items,
        .rhs = out.rhs.items,
        .numbers = out.numbers.items,
        .extra = out.extra.items,
        .loads = out.loads.items,
        .outs = out.outs.items,
    };
}

// ---- private ----

/// Row `row`'s program: its loads, instructions and outputs appended.
fn one(c: Ctx, all: *const props.Programs, layers: *const LayerTable, devices: *const DeviceRecognition, row: usize, call: props.Call, out: *Builder) Error!void {
    if (call.program >= all.programs.items.len) return c.malformed("device row {d}: no property program {d}", .{ row, call.program });
    const g = all.programs.items[call.program];
    if (call.args.len != g.params_len) return c.malformed("device row {d}: property macro {s} takes {d} layers, got {d}", .{ row, g.name, g.params_len, call.args.len });
    const e = all.exprs.slice();
    assert(g.first <= g.last and g.last < e.tag.len);
    const ops = all.operandsOf(g);
    const first: u32 = @intCast(out.tag.items.len);
    const loads_first: u32 = @intCast(out.loads.items.len);
    // Node of `e` → instruction, from `first`; a reference aliases.
    const map = try c.arena.alloc(u32, g.last - g.first + 1);
    // Instruction → the loads it reads, a bit each.
    var reads: std.ArrayList(u64) = .empty;
    for (g.first..g.last + 1) |at| {
        const i: u32 = @intCast(at);
        const n = e.node(i);
        const slot = &map[i - g.first];
        if (n.tag == .column) {
            assert(n.lhs >= g.operands and n.lhs < g.operands + g.operands_len);
            const op = ops[n.lhs - g.operands];
            if (op.func == .property) {
                slot.* = map[all.propsOf(g)[op.a.at].node - g.first];
                continue;
            }
            const load: props.Load = .{ .func = op.func, .a = try bound(c, all, layers, devices, row, call, op, op.a), .b = try bound(c, all, layers, devices, row, call, op, op.b) };
            const k = for (out.loads.items[loads_first..], 0..) |l, j| {
                if (std.meta.eql(l, load)) break j;
            } else blk: {
                try out.loads.append(c.arena, load);
                break :blk out.loads.items.len - 1 - loads_first;
            };
            assert(k < props.max_operands);
            slot.* = try push(c, out, .{ .tag = .column, .ty = n.ty, .lhs = @intCast(k), .rhs = 0 }, first);
            try reads.append(c.arena, @as(u64, 1) << @intCast(k));
            continue;
        }
        var copy = n;
        switch (n.tag) {
            .number => {
                copy.lhs = @intCast(out.numbers.items.len);
                try out.numbers.append(c.arena, e.numbers[n.lhs]);
            },
            .select => {
                copy.lhs = map[n.lhs - g.first] - first;
                copy.rhs = @intCast(out.extra.items.len);
                try out.extra.appendSlice(c.arena, &.{ map[e.extra[n.rhs] - g.first] - first, map[e.extra[n.rhs + 1] - g.first] - first });
            },
            .column => unreachable,
            else => {
                copy.lhs = map[n.lhs - g.first] - first;
                if (n.tag.arity() == 2) copy.rhs = map[n.rhs - g.first] - first;
            },
        }
        slot.* = try push(c, out, copy, first);
        const mask: u64 = switch (n.tag) {
            .number => 0,
            .select => reads.items[copy.lhs] | reads.items[out.extra.items[copy.rhs]] | reads.items[out.extra.items[copy.rhs + 1]],
            else => reads.items[copy.lhs] | (if (n.tag.arity() == 2) reads.items[copy.rhs] else 0),
        };
        try reads.append(c.arena, mask);
    }
    const len: u32 = @as(u32, @intCast(out.tag.items.len)) - first;
    assert(reads.items.len == len);
    const outs_first: u32 = @intCast(out.outs.items.len);
    for (all.propsOf(g)) |prop| {
        const node = map[prop.node - g.first] - first;
        try out.outs.append(c.arena, .{ .name = prop.name, .node = node, .ty = prop.ty, .reads = reads.items[node] });
    }
    try out.programs.append(c.arena, .{
        .first = first,
        .len = len,
        .loads = loads_first,
        .loads_len = @intCast(out.loads.items.len - loads_first),
        .outs = outs_first,
        .outs_len = @intCast(out.outs.items.len - outs_first),
    });
}

/// Appends instruction `n`, returning its absolute index.
fn push(c: Ctx, out: *Builder, n: expr.Node, first: u32) Error!u32 {
    const at: u32 = @intCast(out.tag.items.len);
    assert(n.tag == .number or n.tag == .column or n.lhs < at - first);
    try out.tag.append(c.arena, n.tag);
    try out.ty.append(c.arena, n.ty);
    try out.lhs.append(c.arena, n.lhs);
    try out.rhs.append(c.arena, n.rhs);
    return at;
}

/// Argument `arg` of `op` bound to row `row`'s places.
fn bound(c: Ctx, all: *const props.Programs, layers: *const LayerTable, devices: *const DeviceRecognition, row: usize, call: props.Call, op: props.Operand, arg: props.Arg) Error!props.Place {
    const terminals = devices.terminal[devices.terminal_start[row]..devices.terminal_start[row + 1]];
    const kind = devices.kind[row];
    return switch (arg.kind) {
        .none => .{},
        .seed => .{ .kind = .seed },
        .role, .pin => blk: {
            const position = if (arg.kind == .pin) arg.at else props.rolePosition(kind, @fromBackingInt(@intCast(arg.at))) orelse return c.malformed("device row {d}: a {t} device has no {t} terminal", .{ row, kind, @as(props.Role, @fromBackingInt(@intCast(arg.at))) });
            if (position >= terminals.len) return c.malformed("device row {d}: no terminal at {d}", .{ row, position + 1 });
            if (op.func == .shared and !(kind == .mos and (position == 1 or position == 2))) return c.malformed("device row {d}: `shared` reads a transistor's source or drain", .{row});
            break :blk .{ .kind = .terminal, .at = position };
        },
        .param, .layer => blk: {
            const name = if (arg.kind == .param) call.args[arg.at] else all.layers.items[arg.at];
            const layer = try layerOf(c, layers, devices, row, name);
            // The marker's own layer is the seed: its other shapes are other devices.
            if (layer == devices.marker[row]) break :blk .{ .kind = .seed };
            break :blk .{ .kind = .layer, .at = @backingInt(layer) };
        },
    };
}

/// Layer `name` where row `row` reads it (marker, terminals, fins).
fn layerOf(c: Ctx, layers: *const LayerTable, devices: *const DeviceRecognition, row: usize, name: []const u8) Error!LayerId {
    const id = layers.id(c.strings, name) orelse return c.malformed("device row {d}: unknown layer {s}", .{ row, name });
    const terminals = devices.terminal[devices.terminal_start[row]..devices.terminal_start[row + 1]];
    const fins: ?LayerId = if (row < devices.fins.len) devices.fins[row] else null;
    if (id == devices.marker[row] or (fins != null and fins.? == id) or std.mem.indexOfScalar(LayerId, terminals, id) != null) return id;
    return c.malformed("device row {d}: {s} is not a layer the device reads", .{ row, name });
}
