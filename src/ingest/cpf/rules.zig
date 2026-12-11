//! The CPF commands the reader lowers, onto the UPF reader's `Model`. In:
//! one command's words. Out: nets, domains and strategies appended to the
//! model, and the CPF-only facts (nominal conditions, power modes, rule
//! names, switch rules) kept in `Cpf` until `finish` resolves them; or the
//! command refused. Cites the Si2 Common Power Format 1.1 reference by
//! command name (2.0 keeps these forms). Worked from public tutorial and
//! vendor material, not the specification's text: where the text below
//! says "unconfirmed", the reader refuses rather than guesses.
//!
//! Contents:
//! - `pub const Cpf = struct`, `Cpf.finish(c: *Cpf) Error!void`
//! - `pub fn createNets(c: *Cpf, role: Role, words: []const []const u8) Error!void`
//! - `pub fn createPowerDomain(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn updatePowerDomain(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createNominalCondition(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createPowerMode(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createIsolationRule(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn updateIsolationRules(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createRetentionRule(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn updateRetentionRules(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createLevelShifterRule(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn updateLevelShifterRules(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn createPowerSwitchRule(c: *Cpf, words: []const []const u8) Error!void`
//! - `pub fn updatePowerSwitchRule(c: *Cpf, words: []const []const u8) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const tcl = @import("../tcl/root.zig");
const Where = tcl.Where;
const model = @import("../upf/model.zig");
const Reader = model.Reader;
const Role = model.Role;
const none = model.none;

/// What CPF states that the model holds only once the file is read.
pub const Cpf = struct {
    r: *Reader,
    conditions: std.ArrayList(Condition) = .empty,
    modes: std.ArrayList(Mode) = .empty,
    isolation: std.ArrayList(IsolationRule) = .empty,
    shifters: std.ArrayList([]const u8) = .empty,
    switches: std.ArrayList(SwitchRule) = .empty,

    /// Resolves what waited for the whole file: each isolation rule's
    /// supply, each switch rule's output net, each power mode's states.
    pub fn finish(c: *Cpf) Error!void {
        const r = c.r;
        const before = r.m.states.items.len;
        for (c.isolation.items) |rule| {
            r.where = rule.where;
            const at = rule.secondary orelse if (rule.location_from) rule.from else rule.to orelse
                return r.fail(.missing_option, "isolation rule {s}: no -to or -secondary_domain names the domain its cells sit in", .{rule.name});
            r.m.isolation.items[rule.row].supply = .{ .primary = at };
        }
        for (c.switches.items) |s| {
            r.where = s.where;
            const d = r.m.domains.items[s.domain];
            const out = if (s.ground) d.ground else d.power;
            if (out == none) return r.fail(.undeclared, "power switch rule {s}: domain {s} has no primary {s} net", .{ s.name, d.name, if (s.ground) "ground" else "power" });
            try r.m.switches.append(r.arena, .{ .name = s.name, .input_port = "", .input = s.external, .output_port = "", .output = out, .control = s.control.items });
        }
        for (c.modes.items) |mode| try c.lowerMode(mode);
        assert(r.m.states.items.len == before + c.modes.items.len);
    }

    /// A mode's on domains' voltages, and its off domains as one state.
    fn lowerMode(c: *Cpf, mode: Mode) Error!void {
        const r = c.r;
        r.where = mode.where;
        var off: std.ArrayList(u32) = .empty;
        for (mode.domain, mode.condition) |d, k| {
            const cond = c.conditions.items[k];
            if (cond.off) {
                try off.append(r.arena, d);
                continue;
            }
            try r.m.set_on.append(r.arena, .{ .of = .{ .primary = d }, .power = cond.mv, .ground = cond.ground_mv, .where = mode.where });
        }
        try r.m.states.append(r.arena, .{ .name = mode.name, .where = mode.where, .of = .{ .domains_off = off.items } });
    }
};

/// A nominal condition: its ON voltage, ground voltage, and whether off.
const Condition = struct { name: []const u8, mv: f64, ground_mv: f64, off: bool };

/// A power mode: each domain's condition.
const Mode = struct { name: []const u8, where: Where, domain: []const u32, condition: []const u32 };

/// An isolation rule: its model row and what decides its supply.
const IsolationRule = struct { name: []const u8, row: u32, from: u32, to: ?u32, secondary: ?u32, location_from: bool = false, where: Where };

/// A power switch rule, its output resolved by `finish`.
const SwitchRule = struct { name: []const u8, domain: u32, external: u32, ground: bool, control: std.ArrayList([]const u8) = .empty, where: Where };

/// `create_power_nets` / `create_ground_nets -nets {..} [-voltage v]
/// [-internal]`: supply nets of `role`; a voltage is their ON voltage.
pub fn createNets(c: *Cpf, role: Role, words: []const []const u8) Error!void {
    assert(role != .unused);
    const r = c.r;
    const Opt = enum { nets, voltage, internal };
    const a = try r.args(Opt, .init(.{ .nets = .value, .voltage = .value, .internal = .flag }), words);
    try r.positional(a, 0);
    const mv = if (a.one(.voltage)) |v| tcl.millivolts(v) orelse return r.fail(.bad_value, "-voltage {s}: one number is lowered", .{v}) else null;
    for (try r.globsOf(try r.required(a.one(.nets), "nets"))) |name| {
        if (r.m.findNet(name) != null) return r.fail(.redeclared, "net {s} is declared twice", .{name});
        try r.m.nets.append(r.arena, .{ .name = name, .role = role });
        const k: u32 = @intCast(r.m.nets.items.len - 1);
        if (mv) |v| try r.m.set_on.append(r.arena, .{ .of = .{ .net = k }, .power = v, .ground = null, .where = r.where });
    }
}

/// `create_power_domain -name PD [-default] [-instances {..}]
/// [-boundary_ports {..}] [-shutoff_condition e]`: the shutoff condition
/// is read, not lowered (switch rules state the switch); `-default` is the
/// top, no member glob.
pub fn createPowerDomain(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, default, instances, boundary_ports, shutoff_condition };
    const a = try r.args(Opt, .init(.{ .name = .value, .default = .flag, .instances = .value, .boundary_ports = .value, .shutoff_condition = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    if (r.m.findDomain(name) != null) return r.fail(.redeclared, "power domain {s} is declared twice", .{name});
    try r.m.domains.append(r.arena, .{ .name = name });
    if (a.one(.instances)) |i| try r.m.domains.items[r.m.domains.items.len - 1].elements.appendSlice(r.arena, try r.globsOf(i));
    if (a.one(.boundary_ports)) |p| _ = try r.listOf(p);
    if (a.one(.shutoff_condition)) |e| _ = try condition(r, e, "shutoff_condition");
}

/// `update_power_domain -name PD -primary_power_net n
/// -primary_ground_net g`: the domain's primary supplies.
pub fn updatePowerDomain(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, primary_power_net, primary_ground_net };
    const a = try r.args(Opt, .init(.{ .name = .value, .primary_power_net = .value, .primary_ground_net = .value }), words);
    try r.positional(a, 0);
    const d = &r.m.domains.items[try r.domain(try r.required(a.one(.name), "name"))];
    if (a.one(.primary_power_net)) |n| d.power = try primary(r, d.power, try r.net(n), d.name);
    if (a.one(.primary_ground_net)) |n| d.ground = try primary(r, d.ground, try r.net(n), d.name);
}

/// `create_nominal_condition -name c -voltage v [-ground_voltage g]
/// [-state on|off|standby]`: a condition at 0 V or `off` turns a domain
/// off; `standby` is refused (unconfirmed what it switches).
pub fn createNominalCondition(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, voltage, ground_voltage, state };
    const a = try r.args(Opt, .init(.{ .name = .value, .voltage = .value, .ground_voltage = .value, .state = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (c.conditions.items) |k| if (std.mem.eql(u8, k.name, name)) return r.fail(.redeclared, "nominal condition {s} is declared twice", .{name});
    const v = try r.required(a.one(.voltage), "voltage");
    const mv = tcl.millivolts(v) orelse return r.fail(.bad_value, "-voltage {s}", .{v});
    const ground = if (a.one(.ground_voltage)) |g| tcl.millivolts(g) orelse return r.fail(.bad_value, "-ground_voltage {s}", .{g}) else 0;
    const state = a.one(.state) orelse "on";
    if (std.mem.eql(u8, state, "standby")) return r.fail(.not_lowered, "-state standby", .{});
    if (!std.mem.eql(u8, state, "on") and !std.mem.eql(u8, state, "off")) return r.fail(.bad_value, "-state {s}", .{state});
    try c.conditions.append(r.arena, .{ .name = name, .mv = mv, .ground_mv = ground, .off = std.mem.eql(u8, state, "off") or mv == 0 });
}

/// `create_power_mode -name m [-default] -domain_conditions {PD@c..}`: one
/// power state. A domain the mode leaves out is refused: whether it is
/// then off is unconfirmed.
pub fn createPowerMode(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, default, domain_conditions };
    const a = try r.args(Opt, .init(.{ .name = .value, .default = .flag, .domain_conditions = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (c.modes.items) |m| if (std.mem.eql(u8, m.name, name)) return r.fail(.redeclared, "power mode {s} is declared twice", .{name});
    const items = try r.globsOf(try r.required(a.one(.domain_conditions), "domain_conditions"));
    const domain = try r.arena.alloc(u32, items.len);
    const cond = try r.arena.alloc(u32, items.len);
    for (items, domain, cond, 0..) |item, *d, *k, j| {
        const at = std.mem.indexOfScalar(u8, item, '@') orelse return r.fail(.bad_value, "-domain_conditions {s}: PD@condition", .{item});
        d.* = try r.domain(item[0..at]);
        if (std.mem.indexOfScalar(u32, domain[0..j], d.*) != null) return r.fail(.redeclared, "power mode {s} states {s} twice", .{ name, item[0..at] });
        k.* = for (c.conditions.items, 0..) |x, n| {
            if (std.mem.eql(u8, x.name, item[at + 1 ..])) break @intCast(n);
        } else return r.fail(.undeclared, "{s} is no nominal condition", .{item[at + 1 ..]});
    }
    for (r.m.domains.items, 0..) |d, k| if (std.mem.indexOfScalar(u32, domain, @intCast(k)) == null)
        return r.fail(.not_lowered, "power mode {s} leaves out domain {s}; state every domain's condition", .{ name, d.name });
    try c.modes.append(r.arena, .{ .name = name, .where = r.where, .domain = domain, .condition = cond });
}

/// `create_isolation_rule -name n -from PD [-to PD] -isolation_condition e
/// [-isolation_output o] [-isolation_target from|to]
/// [-secondary_domain PD]`: an isolation strategy of the `-from` domain,
/// supplied by the secondary domain's primary power, else by that of the
/// domain its cells sit in (`-to`, or `-from` after `update_isolation_rules
/// -location from`).
pub fn createIsolationRule(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, from, to, isolation_condition, isolation_output, isolation_target, secondary_domain, pins, exclude };
    const a = try r.args(Opt, .init(.{ .name = .value, .from = .value, .to = .value, .isolation_condition = .value, .isolation_output = .value, .isolation_target = .value, .secondary_domain = .value, .pins = .value, .exclude = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (c.isolation.items) |k| if (std.mem.eql(u8, k.name, name)) return r.fail(.redeclared, "isolation rule {s} is declared twice", .{name});
    const from = try single(r, try r.required(a.one(.from), "from"), "from");
    const to = if (a.one(.to)) |t| try single(r, t, "to") else null;
    const secondary = if (a.one(.secondary_domain)) |s| try r.domain(s) else null;
    const enable = try condition(r, try r.required(a.one(.isolation_condition), "isolation_condition"), "isolation_condition");
    if (a.one(.isolation_output)) |o| if (!oneOf(o, &.{ "high", "low", "hold", "tristate" })) return r.fail(.bad_value, "-isolation_output {s}", .{o});
    if (a.one(.isolation_target)) |t| if (!oneOf(t, &.{ "from", "to" })) return r.fail(.bad_value, "-isolation_target {s}", .{t});
    try r.m.isolation.append(r.arena, .{ .name = name, .domain = from, .enable = enable, .where = r.where });
    try c.isolation.append(r.arena, .{ .name = name, .row = @intCast(r.m.isolation.items.len - 1), .from = from, .to = to, .secondary = secondary, .where = r.where });
}

/// `update_isolation_rules -names {..} [-location from|to] [-cells {..}]
/// [-prefix p]`: where the cells sit, and which cells they are.
pub fn updateIsolationRules(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { names, location, cells, prefix };
    const a = try r.args(Opt, .init(.{ .names = .value, .location = .value, .cells = .value, .prefix = .value }), words);
    try r.positional(a, 0);
    const location = a.one(.location) orelse "to";
    if (!oneOf(location, &.{ "from", "to" })) return r.fail(.bad_value, "-location {s}", .{location});
    for (try r.globsOf(try r.required(a.one(.names), "names"))) |name| {
        const rule = for (c.isolation.items) |*k| {
            if (std.mem.eql(u8, k.name, name)) break k;
        } else return r.fail(.undeclared, "{s} is no isolation rule", .{name});
        if (a.one(.location) != null) rule.location_from = std.mem.eql(u8, location, "from");
    }
    if (a.one(.cells)) |cells| try r.m.cells.getPtr(.isolation).appendSlice(r.arena, try r.globsOf(cells));
}

/// `create_state_retention_rule -name n -domain PD -save_edge e
/// -restore_edge e -secondary_domain PD`: a retention strategy supplied by
/// the secondary domain's primary power. Without `-secondary_domain` it is
/// refused: the default supply is unconfirmed.
pub fn createRetentionRule(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, domain, save_edge, restore_edge, secondary_domain };
    const a = try r.args(Opt, .init(.{ .name = .value, .domain = .value, .save_edge = .value, .restore_edge = .value, .secondary_domain = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (r.m.retention.items) |k| if (std.mem.eql(u8, k.name, name)) return r.fail(.redeclared, "retention rule {s} is declared twice", .{name});
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const secondary = try r.domain(try r.required(a.one(.secondary_domain), "secondary_domain"));
    const save = if (a.one(.save_edge)) |e| try condition(r, e, "save_edge") else null;
    const restore = if (a.one(.restore_edge)) |e| try condition(r, e, "restore_edge") else null;
    try r.m.retention.append(r.arena, .{ .name = name, .domain = domain, .supply = .{ .primary = secondary }, .save = save, .restore = restore, .where = r.where });
}

/// `update_state_retention_rules -names {..} [-cell_type t] [-cells {..}]`.
pub fn updateRetentionRules(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { names, cell_type, cells };
    const a = try r.args(Opt, .init(.{ .names = .value, .cell_type = .value, .cells = .value }), words);
    try r.positional(a, 0);
    for (try r.globsOf(try r.required(a.one(.names), "names"))) |name| {
        for (r.m.retention.items) |k| {
            if (std.mem.eql(u8, k.name, name)) break;
        } else return r.fail(.undeclared, "{s} is no retention rule", .{name});
    }
    if (a.one(.cells)) |cells| try r.m.cells.getPtr(.retention).appendSlice(r.arena, try r.globsOf(cells));
}

/// `create_level_shifter_rule -name n [-from {..}] [-to {..}]`: read so the
/// cells its update names are shifters.
pub fn createLevelShifterRule(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, from, to, pins, exclude };
    const a = try r.args(Opt, .init(.{ .name = .value, .from = .value, .to = .value, .pins = .value, .exclude = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (c.shifters.items) |k| if (std.mem.eql(u8, k, name)) return r.fail(.redeclared, "level shifter rule {s} is declared twice", .{name});
    for ([_]?[]const u8{ a.one(.from), a.one(.to) }) |list| if (list) |l| for (try r.globsOf(l)) |d| {
        _ = try r.domain(d);
    };
    try c.shifters.append(r.arena, name);
}

/// `update_level_shifter_rules -names {..} [-location l] [-cells {..}]
/// [-prefix p]`.
pub fn updateLevelShifterRules(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { names, location, cells, prefix };
    const a = try r.args(Opt, .init(.{ .names = .value, .location = .value, .cells = .value, .prefix = .value }), words);
    try r.positional(a, 0);
    for (try r.globsOf(try r.required(a.one(.names), "names"))) |name| {
        if (!oneOf(name, c.shifters.items)) return r.fail(.undeclared, "{s} is no level shifter rule", .{name});
    }
    if (a.one(.cells)) |cells| try r.m.cells.getPtr(.level_shifter).appendSlice(r.arena, try r.globsOf(cells));
}

/// `create_power_switch_rule -name sw -domain PD -external_power_net n |
/// -external_ground_net g`: a switch from the external net to the domain's
/// primary power (a header) or ground (a footer).
pub fn createPowerSwitchRule(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, domain, external_power_net, external_ground_net };
    const a = try r.args(Opt, .init(.{ .name = .value, .domain = .value, .external_power_net = .value, .external_ground_net = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    for (c.switches.items) |k| if (std.mem.eql(u8, k.name, name)) return r.fail(.redeclared, "power switch rule {s} is declared twice", .{name});
    const domain = try r.domain(try r.required(a.one(.domain), "domain"));
    const power = a.one(.external_power_net);
    const ground = a.one(.external_ground_net);
    if ((power == null) == (ground == null)) return r.fail(.missing_option, "needs one of -external_power_net and -external_ground_net", .{});
    try c.switches.append(r.arena, .{ .name = name, .domain = domain, .external = try r.net((power orelse ground).?), .ground = ground != null, .where = r.where });
}

/// `update_power_switch_rule -name sw [-enable_condition_1 e]
/// [-enable_condition_2 e] [-cells {..}] [-prefix p]`: the switch's
/// controls and cells.
pub fn updatePowerSwitchRule(c: *Cpf, words: []const []const u8) Error!void {
    const r = c.r;
    const Opt = enum { name, enable_condition_1, enable_condition_2, cells, prefix };
    const a = try r.args(Opt, .init(.{ .name = .value, .enable_condition_1 = .value, .enable_condition_2 = .value, .cells = .value, .prefix = .value }), words);
    try r.positional(a, 0);
    const name = try r.required(a.one(.name), "name");
    const s = for (c.switches.items) |*k| {
        if (std.mem.eql(u8, k.name, name)) break k;
    } else return r.fail(.undeclared, "{s} is no power switch rule", .{name});
    for ([_]?[]const u8{ a.one(.enable_condition_1), a.one(.enable_condition_2) }) |e| if (e) |expr| {
        try s.control.append(r.arena, try condition(r, expr, "enable_condition"));
    };
    if (a.one(.cells)) |cells| try r.m.cells.getPtr(.power_switch).appendSlice(r.arena, try r.globsOf(cells));
}

// ---- private ----

fn oneOf(word: []const u8, words: []const []const u8) bool {
    for (words) |w| if (std.mem.eql(u8, w, word)) return true;
    return false;
}

/// The one domain a `-from` or `-to` list names; several are refused.
fn single(r: *Reader, value: []const u8, comptime option: []const u8) Error!u32 {
    const items = try r.globsOf(value);
    if (items.len != 1) return r.fail(.not_lowered, "-" ++ option ++ " {s}: one domain is lowered", .{value});
    return r.domain(items[0]);
}

fn primary(r: *Reader, old: u32, net: u32, domain: []const u8) Error!u32 {
    if (old != none and old != net) return r.fail(.contradiction, "power domain {s} is given two primary nets of one role", .{domain});
    return net;
}

/// A condition or edge on one net, `net` or `!net`: the net. Any other
/// expression is refused.
fn condition(r: *Reader, expr: []const u8, comptime option: []const u8) Error![]const u8 {
    const trimmed = std.mem.trim(u8, expr, " \t");
    const net = std.mem.trimStart(u8, if (trimmed.len > 0 and trimmed[0] == '!') trimmed[1..] else trimmed, " \t");
    if (net.len == 0) return r.fail(.bad_value, "-" ++ option ++ " {s}", .{expr});
    for (net) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '/' or ch == '[' or ch == ']' or ch == '.'))
        return r.fail(.not_lowered, "-" ++ option ++ " {s}: one net or its negation is lowered", .{expr});
    return net;
}
