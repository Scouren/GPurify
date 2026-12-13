//! The compare-control `lvs` rows by name → `LvsControls` rows by id
//! (report ids L20, L23, L25, L27, L28). A row whose target no `device`
//! statement declares is refused, as every other lvs control's is: it would
//! change nothing, silently. So is a model that both `tolerance` and `trace`
//! hold to a bound on one parameter, which would be two bounds.
//!
//! Contents:
//! - `pub fn buildCompare(c: Ctx, declared: *const LvsSrc, devices: []const DeviceSource, lvs: *LvsControls) Error!void`

const std = @import("std");
const StrId = @import("geom").StrId;
const tables = @import("../tables.zig");
const LvsControls = tables.LvsControls;
const source = @import("../source.zig");
const LvsSrc = source.LvsSrc;
const DeviceSource = source.DeviceSource;
const TargetSrc = source.TargetSrc;
const Error = @import("../diagnostic.zig").Error;
const Ctx = @import("root.zig").Ctx;

/// Resolves the compare controls of `declared` into `lvs`, after
/// `buildLvs` has filled the rest.
pub fn buildCompare(c: Ctx, declared: *const LvsSrc, devices: []const DeviceSource, lvs: *LvsControls) Error!void {
    std.debug.assert(lvs.reduce.len == 0 and lvs.merge.len == 0 and lvs.trace.len == 0);
    std.debug.assert(lvs.filter.len == 0 and lvs.non_user_name.len == 0);
    lvs.filter_unused_reference = declared.filter_unused_reference.items;
    if (std.mem.indexOfScalar(tables.UnusedFilter, lvs.filter_unused_reference, .c) != null and declared.supply.items.len == 0) {
        return c.malformed("lvs filter_unused c holds a gate to the supply nets, and no lvs supply names one", .{});
    }
    lvs.reduction_priority = declared.reduction_priority orelse .parallel;
    lvs.subtypes = declared.subtypes orelse .strict;
    lvs.non_user_name = declared.non_user_name.items;
    lvs.equivalence_points = declared.equivalence_points;

    const reduce = try c.arena.alloc(tables.LvsReduce, declared.reduce.items.len);
    for (declared.reduce.items, reduce) |row, *out| {
        const target = try resolve(c, devices, row.target, "reduce");
        if (row.mode == .semi_series and !allMos(devices, row.target)) {
            return c.malformed("lvs reduce: semi_series joins transistors of unequal widths, and {s} is no mos target", .{try shown(c, row.target)});
        }
        const gate = try c.arena.alloc(tables.ParamFraction, row.gate.len);
        for (row.gate, gate) |g, *o| o.* = .{ .param = try c.strings.intern(c.gpa, g.param), .relative = g.relative };
        out.* = .{ .target = target, .mode = row.mode, .on = row.on, .gate = gate };
    }
    lvs.reduce = reduce;

    const merge = try c.arena.alloc(tables.LvsMerge, declared.merge.items.len);
    for (declared.merge.items, merge) |row, *out| {
        const target = try resolve(c, devices, row.target, "merge");
        std.debug.assert(row.program.len > 0 and row.program.len <= tables.max_merge_nodes);
        const program = try c.arena.alloc(tables.MergeNode, row.program.len);
        for (row.program, program, 0..) |n, *o, at| {
            std.debug.assert(n.lhs < at or n.op.arity() == 0);
            const name = if (n.op == .param) try c.strings.intern(c.gpa, n.name) else @as(StrId, @fromBackingInt(0));
            o.* = .{ .op = n.op, .lhs = n.lhs, .rhs = n.rhs, .name = name, .value = n.value };
        }
        out.* = .{ .target = target, .mode = row.mode, .param = try c.strings.intern(c.gpa, row.param), .program = program };
    }
    lvs.merge = merge;

    const trace = try c.arena.alloc(tables.LvsTrace, declared.trace.items.len);
    for (declared.trace.items, trace) |row, *out| {
        const target = try resolve(c, devices, row.target, "trace");
        for (declared.tolerance.items) |t| if (std.mem.eql(u8, t.param, row.reference) and covers(devices, row.target, t.model)) {
            return c.malformed("lvs trace: `{s}` of \"{s}\" has a tolerance already; one parameter takes one bound", .{ row.reference, t.model });
        };
        for (declared.ignore_parameter.items) |t| if (std.mem.eql(u8, t.b, row.reference) and covers(devices, row.target, t.a)) {
            return c.malformed("lvs trace: `{s}` of \"{s}\" is ignored, so tracing it means nothing", .{ row.reference, t.a });
        };
        const to_si = if (tables.absoluteUnit(row.reference)) |u| u.to_si else 1.0;
        const reference = try c.strings.intern(c.gpa, row.reference);
        const layout = try c.strings.intern(c.gpa, row.layout);
        out.* = .{ .target = target, .reference = reference, .layout = layout, .bounded = row.bounded, .relative = row.relative, .absolute = row.absolute * to_si, .stated = row.absolute };
    }
    lvs.trace = trace;

    const filter = try c.arena.alloc(tables.LvsFilter, declared.filter.items.len);
    for (declared.filter.items, filter, 0..) |row, *out, at| {
        const target = try resolve(c, devices, row.target, "filter");
        for (declared.filter.items[0..at]) |before| if (std.meta.eql(before.target, row.target) and before.sides.has(true) == row.sides.has(true) and before.sides.has(false) == row.sides.has(false)) {
            return c.malformed("lvs filter: {s} is already filtered on these sides", .{try shown(c, row.target)});
        };
        if (row.target == .model) for (declared.ignore.items) |m| if (std.mem.eql(u8, m, row.target.model)) {
            return c.malformed("lvs filter: \"{s}\" is ignored already, so filtering it means nothing", .{m});
        };
        if (row.as == .short and target == .kind and target.kind == .cell) {
            return c.malformed("lvs filter: a cell has no conducting pins to short", .{});
        }
        out.* = .{ .target = target, .as = row.as, .sides = row.sides };
    }
    lvs.filter = filter;
}

// ---- private ----

/// `target` by id: a declared model, or a kind some device statement has.
fn resolve(c: Ctx, devices: []const DeviceSource, target: TargetSrc, control: []const u8) Error!tables.LvsTarget {
    switch (target) {
        .model => |m| {
            for (devices) |d| if (std.mem.eql(u8, d.model, m)) return .{ .model = try c.strings.intern(c.gpa, m) };
            return c.malformed("lvs {s}: model \"{s}\" is not declared by any device statement", .{ control, m });
        },
        .kind => |k| {
            for (devices) |d| if (d.kind == k) return .{ .kind = k };
            return c.malformed("lvs {s}: no device statement declares a {s}", .{ control, @tagName(k) });
        },
    }
}

/// Whether the row for `target` applies to declared `model`.
fn covers(devices: []const DeviceSource, target: TargetSrc, model: []const u8) bool {
    return switch (target) {
        .model => |m| std.mem.eql(u8, m, model),
        .kind => |k| for (devices) |d| {
            if (std.mem.eql(u8, d.model, model)) break d.kind == k;
        } else false,
    };
}

/// Whether every declared model `target` covers is a transistor.
fn allMos(devices: []const DeviceSource, target: TargetSrc) bool {
    return switch (target) {
        .kind => |k| k == .mos,
        .model => |m| for (devices) |d| {
            if (std.mem.eql(u8, d.model, m)) break d.kind == .mos;
        } else false,
    };
}

fn shown(c: Ctx, target: TargetSrc) Error![]const u8 {
    return switch (target) {
        .model => |m| std.fmt.allocPrint(c.arena, "\"{s}\"", .{m}),
        .kind => |k| @tagName(k),
    };
}
