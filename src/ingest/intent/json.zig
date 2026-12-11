//! The JSON intent reader. In: the intent JSON (schema in
//! docs/src/reference/design-intent.md). Out: a `DesignIntent`, its shared
//! sections (domains, supplies, states, power domains, switches,
//! strategies, cells) written by the `Builder` exactly as the UPF and CPF
//! readers' are, its JSON-only ones (limits, temperature, net types) here.
//! Every wire object refuses unknown keys: a typo'd key would silently
//! ungate a rule. Net types and type sets cite US20100306720A1
//! [0198]-[0246]. Ported from crates/ingest/src/intent.rs.
//!
//! Contents:
//! - `pub fn parseIntent(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const root = @import("root.zig");
const Error = root.Error;
const Diagnostic = root.Diagnostic;
const DesignIntent = root.DesignIntent;
const NetLimits = root.NetLimits;
const NetType = root.NetType;
const NetTypeBy = root.NetTypeBy;
const TypeSet = root.TypeSet;
const Switching = root.Switching;
const Millivolts = root.Millivolts;
const build = @import("build.zig");
const Builder = build.Builder;

/// The wire shape. std.json refuses unknown and repeated keys by default.
const IntentFile = struct {
    domains: std.json.ArrayHashMap(DomainSpec) = .{},
    supplies: []const build.SupplyReq = &.{},
    limits: []const LimitSpec = &.{},
    temperature_c: ?f64 = null,
    states: []const build.StateReq = &.{},
    net_types: []const struct {
        type: []const u8,
        nets: ?[]const []const u8 = null,
        models: ?[]const []const u8 = null,
        pins: []const []const u8 = &.{},
    } = &.{},
    type_sets: []const struct { set: []const u8, types: []const []const u8 } = &.{},
    power_domains: []const build.PowerDomainReq = &.{},
    switches: []const build.SwitchReq = &.{},
    isolation: []const build.IsolationReq = &.{},
    retention: []const build.RetentionReq = &.{},
    cells: build.CellsReq = .{},
};

const DomainSpec = struct { voltage_mv: f64 };

const LimitSpec = struct {
    net: []const u8,
    max_drop_mv: ?f64 = null,
    max_drop_fraction: ?f64 = null,
    max_overvoltage_mv: ?f64 = null,
    budget_current_ua: ?f64 = null,
    dynamic: ?DynamicSpec = null,
    rms_current_ua: ?f64 = null,
    peak_current_ua: ?f64 = null,
    frequency_mhz: ?f64 = null,
};

const DynamicSpec = struct {
    max_drop_mv: f64,
    toggle_rate: f64,
    clock_period_ps: f64,
    rise_time_ps: f64,
    decap_pf: f64 = 0,
};

/// Pin names a device-assigned net type may list.
const pin_names = [_][]const u8{ "g", "s", "d", "b", "c", "e", "pos", "neg" };

/// Parses and validates design intent, the schema of the Rust tool's
/// `parse_intent` plus the power-intent sections
/// (docs/src/reference/design-intent.md). Output and scratch go to
/// `arena`; names are interned into `strings` with `gpa`. Every section is
/// optional. On error nothing is returned, `diag` says why, and `strings`
/// may have gained names.
pub fn parseIntent(arena: Allocator, gpa: Allocator, source: []const u8, strings: *StrTable, diag: *Diagnostic) Error!DesignIntent {
    const file = blk: {
        var scanner: std.json.Scanner = .initCompleteInput(arena, source);
        var where: std.json.Diagnostics = .{};
        scanner.enableDiagnostics(&where);
        break :blk std.json.parseFromTokenSourceLeaky(IntentFile, arena, &scanner, .{}) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return malformed(diag, "{s} at line {d} column {d}", .{ @errorName(err), where.getLine(), where.getColumn() });
        };
    };
    var out: DesignIntent = .{};
    if (file.temperature_c) |degrees| {
        const kelvin = geom.celsius(degrees);
        if (!(kelvin.isFinite() and kelvin.raw > 0)) return malformed(diag, "temperature_c is {d}, not a temperature above absolute zero", .{degrees});
        out.temperature = kelvin;
    }
    var b: Builder = .{};
    defer b.deinit(arena);
    for (file.domains.map.keys(), file.domains.map.values()) |name, spec| try b.domains.append(arena, .{ .name = name, .voltage_mv = spec.voltage_mv });
    try b.supply.appendSlice(arena, file.supplies);
    try b.states.appendSlice(arena, file.states);
    try b.power_domains.appendSlice(arena, file.power_domains);
    try b.switches.appendSlice(arena, file.switches);
    try b.isolation.appendSlice(arena, file.isolation);
    try b.retention.appendSlice(arena, file.retention);
    inline for (comptime std.enums.values(root.CellRole)) |role| try b.cells.getPtr(role).appendSlice(arena, @field(file.cells, @tagName(role)));
    try b.supplies(arena, gpa, strings, diag, &out);
    try readLimits(arena, gpa, file.limits, strings, diag, &out);
    try b.power(arena, gpa, strings, diag, &out);
    try readNetTypes(arena, gpa, file, strings, diag, &out);
    return out;
}

// ---- private ----

fn malformed(diag: *Diagnostic, comptime fmt: []const u8, args: anytype) Error {
    diag.set("malformed intent file: " ++ fmt, args);
    return error.Malformed;
}

/// `limits`, each value checked in field order, sorted by net.
fn readLimits(arena: Allocator, gpa: Allocator, specs: []const LimitSpec, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void {
    const nets = try arena.alloc(StrId, specs.len);
    const rows = try arena.alloc(NetLimits, specs.len);
    for (specs, nets, rows) |spec, *net, *row| {
        const n = spec.net;
        row.* = .{
            .max_drop = mv(try checked(diag, spec.max_drop_mv, n, "max_drop_mv")),
            .max_drop_fraction = try checked(diag, spec.max_drop_fraction, n, "max_drop_fraction"),
            .max_overvoltage = mv(try checked(diag, spec.max_overvoltage_mv, n, "max_overvoltage_mv")),
            .budget_current_ua = try checked(diag, spec.budget_current_ua, n, "budget_current_ua"),
            .dynamic = if (spec.dynamic) |d| try checkedSwitching(diag, d, n, spec.budget_current_ua) else null,
            .rms_current_ua = try checked(diag, spec.rms_current_ua, n, "rms_current_ua"),
            .peak_current_ua = try checked(diag, spec.peak_current_ua, n, "peak_current_ua"),
            .frequency_mhz = try checked(diag, spec.frequency_mhz, n, "frequency_mhz"),
        };
        net.* = try strings.intern(gpa, n);
    }
    // Sorted so the file may state its nets in any order.
    const order = try arena.alloc(u32, specs.len);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    std.mem.sort(u32, order, nets, struct {
        fn less(ids: []const StrId, a: u32, b: u32) bool {
            return @backingInt(ids[a]) < @backingInt(ids[b]);
        }
    }.less);
    const sorted_nets = try arena.alloc(StrId, specs.len);
    const sorted = try arena.alloc(NetLimits, specs.len);
    for (order, sorted_nets, sorted, 0..) |o, *net, *row, k| {
        net.* = nets[o];
        row.* = rows[o];
        if (k > 0 and sorted_nets[k - 1] == net.*) return malformed(diag, "net {s} has two limits entries", .{strings.resolve(net.*)});
    }
    out.limit_net = sorted_nets;
    out.limit = sorted;
}

fn mv(value: ?f64) ?Millivolts {
    return if (value) |v| .{ .raw = v } else null;
}

/// A stated limit must be strictly positive and finite: a NaN compares false
/// against every measurement, so it would check nothing.
fn checked(diag: *Diagnostic, value: ?f64, net: []const u8, comptime key: []const u8) Error!?f64 {
    const v = value orelse return null;
    if (std.math.isFinite(v) and v > 0) return v;
    diag.set("net {s}: " ++ key ++ " is not a positive finite number", .{net});
    return error.BadLimit;
}

/// A `dynamic` entry: every number positive and finite (`decap_pf` zero or
/// more), a toggle rate of at most 1, a rise within the period, and a budget
/// beside it for the charge to come from.
fn checkedSwitching(diag: *Diagnostic, spec: DynamicSpec, net: []const u8, budget: ?f64) Error!Switching {
    const s: Switching = .{
        .max_drop = .{ .raw = (try checked(diag, spec.max_drop_mv, net, "dynamic.max_drop_mv")).? },
        .toggle_rate = (try checked(diag, spec.toggle_rate, net, "dynamic.toggle_rate")).?,
        .clock_period_ps = (try checked(diag, spec.clock_period_ps, net, "dynamic.clock_period_ps")).?,
        .rise_time_ps = (try checked(diag, spec.rise_time_ps, net, "dynamic.rise_time_ps")).?,
        .decap_pf = spec.decap_pf,
    };
    const why = if (budget == null)
        "needs budget_current_ua, the current it switches"
    else if (s.toggle_rate > 1)
        "toggle_rate is a fraction of cycles, at most 1"
    else if (s.rise_time_ps > s.clock_period_ps)
        "rise_time_ps is longer than clock_period_ps"
    else if (!(std.math.isFinite(s.decap_pf) and s.decap_pf >= 0))
        "decap_pf is negative or not finite"
    else
        return s;
    return malformed(diag, "net {s}: dynamic {s}", .{ net, why });
}

/// `net_types` then `type_sets`, in file order; together at most
/// `max_net_types` names.
fn readNetTypes(arena: Allocator, gpa: Allocator, file: IntentFile, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void {
    var names: std.ArrayList(StrId) = .empty;
    const types = try arena.alloc(NetType, file.net_types.len);
    for (file.net_types, types) |spec, *t| {
        const name = try strings.intern(gpa, spec.type);
        const by = try netTypeBy(arena, gpa, spec.type, spec.nets, spec.models, spec.pins, strings, diag) orelse
            return malformed(diag, "net type {s}: states either nets, or models with optional pins", .{spec.type});
        if (std.mem.indexOfScalar(StrId, names.items, name) == null) try names.append(arena, name);
        t.* = .{ .name = name, .by = by };
    }
    const sets = try arena.alloc(TypeSet, file.type_sets.len);
    for (file.type_sets, sets) |spec, *set| {
        const name = try strings.intern(gpa, spec.set);
        if (std.mem.indexOfScalar(StrId, names.items, name) != null) return malformed(diag, "type set {s} repeats a type or set name", .{spec.set});
        const members = try arena.alloc(StrId, spec.types.len);
        for (spec.types, members) |member, *id| {
            id.* = try strings.intern(gpa, member);
            if (std.mem.indexOfScalar(StrId, names.items, id.*) == null) return malformed(diag, "type set {s} names {s}, no type or earlier set", .{ spec.set, member });
        }
        try names.append(arena, name);
        set.* = .{ .name = name, .types = members };
    }
    if (names.items.len > root.max_net_types) return malformed(diag, "{d} net types and type sets declared; at most 64", .{names.items.len});
    out.net_types = types;
    out.type_sets = sets;
}

/// What one `net_types` entry assigns by: `nets` alone, or `models` (a
/// leading `!` negating) with known `pins`; null when it states neither or
/// both.
fn netTypeBy(arena: Allocator, gpa: Allocator, name: []const u8, nets: ?[]const []const u8, models: ?[]const []const u8, pins: []const []const u8, strings: *StrTable, diag: *Diagnostic) Error!?NetTypeBy {
    if (nets) |n| return if (models == null and pins.len == 0) .{ .names = n } else null;
    const all = models orelse return null;
    for (pins) |pin| {
        const known = for (pin_names) |p| {
            if (std.mem.eql(u8, p, pin)) break true;
        } else false;
        if (!known) return malformed(diag, "net type {s}: pin {s} is none of g, s, d, b, c, e, pos, neg", .{ name, pin });
    }
    const negate = all.len > 0 and std.mem.eql(u8, all[0], "!");
    const listed = all[@intFromBool(negate)..];
    if (listed.len == 0) return malformed(diag, "net type {s}: models names no model", .{name});
    const ids = try arena.alloc(StrId, listed.len);
    for (listed, ids) |m, *id| id.* = try strings.intern(gpa, m);
    return .{ .devices = .{ .models = ids, .negate = negate, .pins = pins } };
}
