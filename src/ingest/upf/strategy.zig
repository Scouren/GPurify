//! The UPF commands that place protection: isolation, retention and level
//! shifting strategies, the cells that implement them, and the
//! power-management cell definitions. In: one command's words. Out:
//! strategy rows and cell globs appended to the reader's `Model`, or the
//! command refused. Each command cites its IEEE 1801-2015 clause 6
//! subclause by name (`define_*_cell`: clause 7, power-management cell
//! commands, 1801-2009 on). Worked from public tutorial and vendor
//! material, not the standard's text; the defaults the standard gives an
//! omitted isolation or retention supply are not assumed, so the supply is
//! required.
//!
//! Contents:
//! - `pub fn setIsolation(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn setIsolationControl(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn setRetention(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn setRetentionControl(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn setLevelShifter(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn mapCell(r: *Reader, comptime role: CellRole, words: []const []const u8) Error!void`
//! - `pub fn useInterfaceCell(r: *Reader, words: []const []const u8) Error!void`
//! - `pub fn defineCell(r: *Reader, comptime role: CellRole, words: []const []const u8) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const CellRole = intent.CellRole;
const model = @import("model.zig");
const Reader = model.Reader;
const SupplyRef = model.SupplyRef;

/// The senses a save or restore signal may have.
const edges = [_][]const u8{ "high", "low", "posedge", "negedge" };

/// `set_isolation name -domain d [-isolation_power_net n
/// -isolation_ground_net g | -isolation_supply_set s] [-isolation_signal
/// e -isolation_sense high|low] [-clamp_value v] [-applies_to dir]
/// [-location l] [-name_prefix p] [-name_suffix s] [-update]` (6,
/// set_isolation). The power net, or the set's power, is the isolation
/// supply; the ground, clamp, direction and placement are read, not
/// lowered. `-elements`, `-source`, `-sink` and `-no_isolation` are refused.
pub fn setIsolation(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, isolation_power_net, isolation_ground_net, isolation_supply_set, isolation_signal, isolation_sense, clamp_value, applies_to, location, name_prefix, name_suffix, update };
    const a = try r.args(Opt, .init(.{ .domain = .value, .isolation_power_net = .value, .isolation_ground_net = .value, .isolation_supply_set = .value, .isolation_signal = .value, .isolation_sense = .value, .clamp_value = .value, .applies_to = .value, .location = .value, .name_prefix = .value, .name_suffix = .value, .update = .flag }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const at = try strategy(r, &r.m.isolation, a.positional[0], domain, a.has(.update), "isolation");
    if (try supplyOf(r, a.one(.isolation_power_net), a.one(.isolation_supply_set), "isolation")) |s| try setSupply(r, &r.m.isolation.items[at].supply, s, "isolation");
    if (a.one(.isolation_ground_net)) |g| _ = try r.net(g);
    if (a.one(.isolation_sense)) |s| try sense(r, s, "isolation_sense");
    if (a.one(.applies_to)) |d| if (!oneOf(d, &.{ "inputs", "outputs", "both" })) return r.fail(.bad_value, "-applies_to {s}", .{d});
    if (a.one(.isolation_signal)) |e| try setNet(r, &r.m.isolation.items[at].enable, try signal(r, e), "isolation_signal");
}

/// `set_isolation_control name -domain d -isolation_signal e
/// [-isolation_sense s] [-location l]` (6, set_isolation_control): the
/// enable of an isolation strategy already stated.
pub fn setIsolationControl(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, isolation_signal, isolation_sense, location };
    const a = try r.args(Opt, .init(.{ .domain = .value, .isolation_signal = .value, .isolation_sense = .value, .location = .value }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const at = findStrategy(&r.m.isolation, a.positional[0], domain) orelse return r.fail(.undeclared, "{s} is no isolation strategy of {s}", .{ a.positional[0], r.m.domains.items[domain].name });
    if (a.one(.isolation_sense)) |s| try sense(r, s, "isolation_sense");
    try setNet(r, &r.m.isolation.items[at].enable, try signal(r, try r.required(a.one(.isolation_signal), "isolation_signal")), "isolation_signal");
}

/// `set_retention name -domain d [-retention_power_net n
/// -retention_ground_net g | -retention_supply_set s] [-save_signal {net
/// sense}] [-restore_signal {net sense}] [-update]` (6, set_retention).
/// `-elements` and the retention conditions are refused.
pub fn setRetention(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, retention_power_net, retention_ground_net, retention_supply_set, save_signal, restore_signal, update };
    const a = try r.args(Opt, .init(.{ .domain = .value, .retention_power_net = .value, .retention_ground_net = .value, .retention_supply_set = .value, .save_signal = .value, .restore_signal = .value, .update = .flag }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const at = try strategy(r, &r.m.retention, a.positional[0], domain, a.has(.update), "retention");
    if (try supplyOf(r, a.one(.retention_power_net), a.one(.retention_supply_set), "retention")) |s| try setSupply(r, &r.m.retention.items[at].supply, s, "retention");
    if (a.one(.retention_ground_net)) |g| _ = try r.net(g);
    try retentionSignals(r, at, a.one(.save_signal), a.one(.restore_signal));
}

/// `set_retention_control name -domain d -save_signal {net sense}
/// -restore_signal {net sense}` (6, set_retention_control).
pub fn setRetentionControl(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, save_signal, restore_signal };
    const a = try r.args(Opt, .init(.{ .domain = .value, .save_signal = .value, .restore_signal = .value }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const at = findStrategy(&r.m.retention, a.positional[0], domain) orelse return r.fail(.undeclared, "{s} is no retention strategy of {s}", .{ a.positional[0], r.m.domains.items[domain].name });
    try retentionSignals(r, at, try r.required(a.one(.save_signal), "save_signal"), try r.required(a.one(.restore_signal), "restore_signal"));
}

/// `set_level_shifter name -domain d [-applies_to dir] [-rule r]
/// [-threshold v] [-location l] [-name_prefix p] [-name_suffix s]
/// [-update]` (6, set_level_shifter): read so the cells mapped to it are
/// shifters; where shifters are required is the layout's voltages, not the
/// strategy. `-no_shift`, `-elements`, `-source` and `-sink` are refused.
pub fn setLevelShifter(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { domain, applies_to, rule, threshold, location, name_prefix, name_suffix, update };
    const a = try r.args(Opt, .init(.{ .domain = .value, .applies_to = .value, .rule = .value, .threshold = .value, .location = .value, .name_prefix = .value, .name_suffix = .value, .update = .flag }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    if (a.one(.rule)) |v| if (!oneOf(v, &.{ "low_to_high", "high_to_low", "both" })) return r.fail(.bad_value, "-rule {s}", .{v});
    const found = for (r.m.shifters.items) |s| {
        if (s.domain == domain and std.mem.eql(u8, s.name, a.positional[0])) break true;
    } else false;
    if (found and !a.has(.update)) return r.fail(.redeclared, "level shifter strategy {s} is declared twice", .{a.positional[0]});
    if (!found and a.has(.update)) return r.fail(.undeclared, "-update of {s}, which is no level shifter strategy", .{a.positional[0]});
    if (!found) try r.m.shifters.append(r.arena, .{ .name = a.positional[0], .domain = domain });
}

/// `map_isolation_cell`, `map_retention_cell`, `map_level_shifter_cell`
/// `name -domain d -lib_cells {..}` (6, map_isolation_cell and the
/// others): the cells implementing a strategy already stated have `role`.
pub fn mapCell(r: *Reader, comptime role: CellRole, words: []const []const u8) Error!void {
    comptime assert(role == .isolation or role == .retention or role == .level_shifter);
    const Opt = enum { domain, lib_cells };
    const a = try r.args(Opt, .init(.{ .domain = .value, .lib_cells = .value }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    if (!hasStrategy(r, role, a.positional[0], domain)) return r.fail(.undeclared, "{s} is no {t} strategy of {s}", .{ a.positional[0], role, r.m.domains.items[domain].name });
    try r.m.cells.getPtr(role).appendSlice(r.arena, try r.globsOf(try r.required(a.one(.lib_cells), "lib_cells")));
}

/// `use_interface_cell name -strategy {..} -domain d -lib_cells {..}` (6,
/// use_interface_cell): the cells take the role of every strategy named,
/// isolation, level shifting or both (a combined cell).
pub fn useInterfaceCell(r: *Reader, words: []const []const u8) Error!void {
    const Opt = enum { strategy, domain, lib_cells };
    const a = try r.args(Opt, .init(.{ .strategy = .value, .domain = .value, .lib_cells = .value }), words);
    try r.positional(a, 1);
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const cells = try r.globsOf(try r.required(a.one(.lib_cells), "lib_cells"));
    for (try r.globsOf(try r.required(a.one(.strategy), "strategy"))) |name| {
        const role: CellRole = if (hasStrategy(r, .isolation, name, domain)) .isolation else if (hasStrategy(r, .level_shifter, name, domain)) .level_shifter else return r.fail(.undeclared, "{s} is no isolation or level shifter strategy of {s}", .{ name, r.m.domains.items[domain].name });
        try r.m.cells.getPtr(role).appendSlice(r.arena, cells);
    }
}

/// `define_isolation_cell`, `define_retention_cell`,
/// `define_level_shifter_cell`, `define_always_on_cell`,
/// `define_power_switch_cell -cells {..} [pin options]` (7, 1801-2009 on;
/// 1801-2015 keeps them beside the Liberty attributes): `-cells` take
/// `role`. The pin and voltage options are read, not lowered: the checks
/// look at the cells' supplies in the layout, not at their pins.
pub fn defineCell(r: *Reader, comptime role: CellRole, words: []const []const u8) Error!void {
    const Opt = enum { cells, power, ground, enable, clamp_cell, valid_location, always_on_pins, non_dependent, power_switchable, ground_switchable, save_function, restore_function, restore_check, always_on_components, input_voltage_range, output_voltage_range, input_power_pin, output_power_pin, direction, type, stage_1_enable, stage_1_output };
    const a = try r.args(Opt, .init(.{ .cells = .value, .power = .value, .ground = .value, .enable = .value, .clamp_cell = .value, .valid_location = .value, .always_on_pins = .value, .non_dependent = .flag, .power_switchable = .value, .ground_switchable = .value, .save_function = .value, .restore_function = .value, .restore_check = .value, .always_on_components = .value, .input_voltage_range = .value, .output_voltage_range = .value, .input_power_pin = .value, .output_power_pin = .value, .direction = .value, .type = .value, .stage_1_enable = .value, .stage_1_output = .value }), words);
    try r.positional(a, 0);
    if (role == .power_switch) if (a.one(.type)) |t| if (!oneOf(t, &.{ "header", "footer" })) return r.fail(.bad_value, "-type {s}", .{t});
    try r.m.cells.getPtr(role).appendSlice(r.arena, try r.globsOf(try r.required(a.one(.cells), "cells")));
}

// ---- private ----

fn oneOf(word: []const u8, words: []const []const u8) bool {
    for (words) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

/// The row of strategy `name` of `domain` in `rows`.
fn findStrategy(rows: anytype, name: []const u8, domain: u32) ?u32 {
    for (rows.items, 0..) |s, k| if (s.domain == domain and std.mem.eql(u8, s.name, name)) return @intCast(k);
    return null;
}

fn hasStrategy(r: *const Reader, role: CellRole, name: []const u8, domain: u32) bool {
    return switch (role) {
        .isolation => findStrategy(&r.m.isolation, name, domain) != null,
        .retention => findStrategy(&r.m.retention, name, domain) != null,
        .level_shifter => findStrategy(&r.m.shifters, name, domain) != null,
        .always_on, .power_switch => unreachable,
    };
}

/// The strategy's row: a new one, or with `-update` the stated one.
fn strategy(r: *Reader, rows: anytype, name: []const u8, domain: u32, update: bool, comptime what: []const u8) Error!u32 {
    const found = findStrategy(rows, name, domain);
    if (found != null and !update) return r.fail(.redeclared, what ++ " strategy {s} is declared twice", .{name});
    if (found == null and update) return r.fail(.undeclared, "-update of {s}, which is no " ++ what ++ " strategy", .{name});
    if (found) |k| return k;
    try rows.append(r.arena, .{ .name = name, .domain = domain, .where = r.where });
    return @intCast(rows.items.len - 1);
}

/// A strategy's supply: a power net or a supply set (or `PD.primary`),
/// not both.
fn supplyOf(r: *Reader, power_net: ?[]const u8, set: ?[]const u8, comptime what: []const u8) Error!?SupplyRef {
    if (power_net != null and set != null) return r.fail(.contradiction, "-" ++ what ++ "_power_net and -" ++ what ++ "_supply_set both given", .{});
    if (power_net) |n| return .{ .net = try r.net(n) };
    if (set) |s| {
        const ref = try r.supplyRef(s);
        if (ref == .net) return r.fail(.undeclared, "{s} is no supply set", .{s});
        return ref;
    }
    return null;
}

fn setSupply(r: *Reader, slot: *?SupplyRef, s: SupplyRef, comptime what: []const u8) Error!void {
    if (slot.*) |old| if (!std.meta.eql(old, s)) return r.fail(.contradiction, what ++ " strategy is given two supplies", .{});
    slot.* = s;
}

fn setNet(r: *Reader, slot: *?[]const u8, net: []const u8, comptime option: []const u8) Error!void {
    if (slot.*) |old| if (!std.mem.eql(u8, old, net)) return r.fail(.contradiction, "-" ++ option ++ " is given two nets", .{});
    slot.* = net;
}

fn sense(r: *Reader, value: []const u8, comptime option: []const u8) Error!void {
    if (!oneOf(value, &.{ "high", "low" })) return r.fail(.bad_value, "-" ++ option ++ " {s}", .{value});
}

/// An isolation signal: one net (a list of several is refused).
fn signal(r: *Reader, value: []const u8) Error![]const u8 {
    const items = try r.globsOf(value);
    if (items.len != 1) return r.fail(.not_lowered, "-isolation_signal {s}: one net is lowered", .{value});
    return items[0];
}

/// `{net sense}` save and restore signals onto retention row `at`.
fn retentionSignals(r: *Reader, at: u32, save: ?[]const u8, restore: ?[]const u8) Error!void {
    const row = &r.m.retention.items[at];
    if (save) |s| {
        const net, const sense_ = try r.pair(s, "save_signal");
        if (!oneOf(sense_, &edges)) return r.fail(.bad_value, "-save_signal {s}", .{s});
        try setNet(r, &row.save, net, "save_signal");
    }
    if (restore) |s| {
        const net, const sense_ = try r.pair(s, "restore_signal");
        if (!oneOf(sense_, &edges)) return r.fail(.bad_value, "-restore_signal {s}", .{s});
        try setNet(r, &row.restore, net, "restore_signal");
    }
}
