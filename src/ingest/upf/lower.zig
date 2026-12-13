//! A read UPF `Model` → intent requests on the `Builder`. In: the model
//! after the last command. Out: voltage domains, supplies, power states,
//! power domains, switches, strategies and cell globs appended to the
//! builder, or the first thing the model leaves unstated refused.
//!
//! The lowering, which docs/src/reference/design-intent.md states for
//! users:
//! - A supply net's voltage is the one ON voltage its ports' states (and
//!   its supply sets' `FULL_ON` states) give it; a switch output with none
//!   takes its input's. Two ON voltages on one net are refused (one
//!   voltage per net is what the intent table holds).
//! - A net is a ground when a domain or supply set uses it as ground (or,
//!   used by neither, when its only voltage is 0 V); a power otherwise. A
//!   ground's voltage, when stated, is 0 V; a power with none is refused.
//! - Voltage domains group the power nets by voltage, named `<mV>mV`; a
//!   ground joins the domain of the highest-voltage power it is paired
//!   with (in a domain's primaries or a supply set), or `0mV` if none.
//! - Power states, in file order: each PST row turns off the supplies
//!   whose named port state is `off`; each supply-set state whose power
//!   is `OFF` turns that set's power off.
//!
//! Contents:
//! - `pub fn lower(r: *Reader, b: *Builder) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const intent = @import("../intent/root.zig");
const Error = intent.Error;
const Builder = intent.Builder;
const model = @import("model.zig");
const Reader = model.Reader;
const Model = model.Model;
const SupplyRef = model.SupplyRef;
const PortOwner = model.PortOwner;
const Role = model.Role;
const none = model.none;

/// A power net and a ground net, either `none`.
const Pair = struct { power: u32, ground: u32 };

/// Appends everything `r.m` states to `b`, in the builder's request form.
pub fn lower(r: *Reader, b: *Builder) Error!void {
    const m = &r.m;
    const n = m.nets.items.len;
    const mv = try r.arena.alloc(?f64, n);
    const role = try r.arena.alloc(Role, n);
    @memset(mv, null);
    for (m.nets.items, role) |net, *k| k.* = net.role;
    try voltages(r, mv);
    try roles(r, role);
    for (m.switches.items) |s| if (mv[s.output] == null) {
        mv[s.output] = mv[s.input];
    };
    const domain = try r.arena.alloc([]const u8, n);
    for (0..n) |k| {
        const is_ground = role[k] == .ground or (role[k] == .unused and mv[k] != null and mv[k].? == 0);
        role[k] = if (is_ground) .ground else .power;
        if (is_ground) {
            if (mv[k]) |v| if (v != 0) return fail(r, .contradiction, "supply net {s} is a ground with an ON voltage of {d} mV", .{ m.nets.items[k].name, v });
        } else if (mv[k] == null) return fail(r, .no_voltage, "power net {s} has no ON voltage in any port or supply-set state", .{m.nets.items[k].name});
    }
    for (0..n) |k| domain[k] = if (role[k] == .power) try domainName(r, mv[k].?) else try domainName(r, groundVoltage(m, role, mv, @intCast(k)));
    for (0..n) |k| {
        try b.supply.append(r.arena, .{ .net = m.nets.items[k].name, .domain = domain[k], .role = if (role[k] == .ground) .ground else .power });
        const found = for (b.domains.items) |d| {
            if (std.mem.eql(u8, d.name, domain[k])) break true;
        } else false;
        if (!found) try b.domains.append(r.arena, .{ .name = domain[k], .voltage_mv = if (role[k] == .power) mv[k].? else groundVoltage(m, role, mv, @intCast(k)) });
    }
    if (b.domains.items.len > intent.max_domains) return fail(r, .not_lowered, "{d} supply voltages; at most {d} voltage domains are lowered", .{ b.domains.items.len, intent.max_domains });
    try states(r, b);
    try domains(r, b);
    for (m.switches.items) |s| try b.switches.append(r.arena, .{ .name = s.name, .input = m.nets.items[s.input].name, .output = m.nets.items[s.output].name, .control = s.control });
    try strategies(r, b);
    for (std.enums.values(intent.CellRole)) |c| try b.cells.getPtr(c).appendSlice(r.arena, m.cells.get(c).items);
    assert(b.supply.items.len == n);
}

// ---- private ----

fn fail(r: *Reader, code: @import("../tcl/root.zig").Code, comptime fmt: []const u8, args: anytype) Error {
    r.where.line = 0;
    return r.fail(code, fmt, args);
}

/// The net a port owner is on, or none for an unjoined supply port.
fn ownerNet(m: *const Model, owner: PortOwner) u32 {
    return switch (owner) {
        .port => |p| m.ports.items[p].net,
        .switch_input => |s| m.switches.items[s].input,
        .switch_output => |s| m.switches.items[s].output,
    };
}

/// The power and ground nets a supply reference stands for.
fn netsOf(m: *const Model, ref: SupplyRef) Pair {
    return switch (ref) {
        .net => |k| .{ .power = k, .ground = none },
        .set => |s| .{ .power = m.sets.items[s].power, .ground = m.sets.items[s].ground },
        .primary => |d| primaries(m, d),
    };
}

/// A domain's primary power and ground: its nets, else its set's.
fn primaries(m: *const Model, d: u32) Pair {
    const dom = m.domains.items[d];
    if (dom.primary_set == none) return .{ .power = dom.power, .ground = dom.ground };
    const set = m.sets.items[dom.primary_set];
    return .{ .power = if (dom.power != none) dom.power else set.power, .ground = if (dom.ground != none) dom.ground else set.ground };
}

/// Every net's one ON voltage, from port states and FULL_ON set states.
fn voltages(r: *Reader, mv: []?f64) Error!void {
    const m = &r.m;
    for (m.port_states.items) |s| {
        const net = ownerNet(m, s.owner);
        if (net == none) continue;
        try onVoltage(r, mv, net, s.mv orelse continue);
    }
    for (m.set_on.items) |s| {
        const nets = netsOf(m, s.of);
        r.where = s.where;
        if (s.power) |v| if (nets.power != none) try onVoltage(r, mv, nets.power, v);
        if (s.ground) |v| if (nets.ground != none) try onVoltage(r, mv, nets.ground, v);
    }
}

fn onVoltage(r: *Reader, mv: []?f64, net: u32, v: f64) Error!void {
    assert(std.math.isFinite(v));
    if (mv[net]) |old| if (old != v) return fail(r, .not_lowered, "supply net {s} is ON at {d} mV and at {d} mV; one voltage per net is lowered", .{ r.m.nets.items[net].name, old, v });
    mv[net] = v;
}

/// Each net's use as power or ground; both is a contradiction.
fn roles(r: *Reader, role: []Role) Error!void {
    const m = &r.m;
    for (m.domains.items, 0..) |_, d| {
        const p = primaries(m, @intCast(d));
        try use(r, role, p.power, .power);
        try use(r, role, p.ground, .ground);
    }
    for (m.sets.items) |s| {
        try use(r, role, s.power, .power);
        try use(r, role, s.ground, .ground);
    }
    for (m.isolation.items) |s| if (s.supply) |ref| try use(r, role, netsOf(m, ref).power, .power);
    for (m.retention.items) |s| if (s.supply) |ref| try use(r, role, netsOf(m, ref).power, .power);
    // A switch's output is used as its input is: a header switches a power,
    // a footer a ground. A chain of k switches settles within k passes.
    for (0..m.switches.items.len + 1) |_| for (m.switches.items) |s| {
        if (role[s.input] != .unused) try use(r, role, s.output, role[s.input]);
        if (role[s.output] != .unused) try use(r, role, s.input, role[s.output]);
    };
}

fn use(r: *Reader, role: []Role, net: u32, as: Role) Error!void {
    assert(as != .unused);
    if (net == none) return;
    if (role[net] != .unused and role[net] != as) return fail(r, .contradiction, "supply net {s} is used both as power and as ground", .{r.m.nets.items[net].name});
    role[net] = as;
}

/// The voltage of the domain a ground joins: the highest power it is
/// paired with in a domain's primaries or a supply set, else 0.
fn groundVoltage(m: *const Model, role: []const Role, mv: []const ?f64, ground: u32) f64 {
    assert(role[ground] == .ground);
    var best: f64 = 0;
    for (m.domains.items, 0..) |_, d| {
        const p = primaries(m, @intCast(d));
        if (p.ground == ground and p.power != none) best = @max(best, mv[p.power] orelse 0);
    }
    for (m.sets.items) |s| if (s.ground == ground and s.power != none) {
        best = @max(best, mv[s.power] orelse 0);
    };
    return best;
}

fn domainName(r: *Reader, mv: f64) Error![]const u8 {
    return std.fmt.allocPrint(r.arena, "{d}mV", .{mv});
}

/// Power states in file order.
fn states(r: *Reader, b: *Builder) Error!void {
    const m = &r.m;
    for (m.states.items) |s| {
        r.where = s.where;
        var off: std.ArrayList([]const u8) = .empty;
        switch (s.of) {
            .pst => |p| for (m.psts.items[p.table].supplies, p.values) |net, value| {
                if (std.mem.eql(u8, value, "*")) continue;
                const st = portState(m, net, value) orelse return r.fail(.undeclared, "power state {s}: {s} is no state of a port on {s}", .{ s.name, value, m.nets.items[net].name });
                if (st.mv == null) try off.append(r.arena, m.nets.items[net].name);
            },
            .set_off => |ref| {
                const net = netsOf(m, ref).power;
                if (net == none) return r.fail(.undeclared, "power state {s}: its supply set has no power net", .{s.name});
                try off.append(r.arena, m.nets.items[net].name);
            },
            .domains_off => |list| try modeOff(r, s.name, list, &off),
        }
        try b.states.append(r.arena, .{ .name = s.name, .off = off.items });
    }
}

/// A CPF power mode's off supplies: the primary power of each domain off
/// in it, which no domain on in it may share.
fn modeOff(r: *Reader, mode: []const u8, list: []const u32, off: *std.ArrayList([]const u8)) Error!void {
    const m = &r.m;
    for (list) |k| {
        const net = primaries(m, k).power;
        if (net == none) return r.fail(.undeclared, "power mode {s}: domain {s} is off but has no primary power net", .{ mode, m.domains.items[k].name });
        const name = m.nets.items[net].name;
        const listed = for (off.items) |o| {
            if (std.mem.eql(u8, o, name)) break true;
        } else false;
        if (!listed) try off.append(r.arena, name);
    }
    for (m.domains.items, 0..) |d, k| {
        if (std.mem.indexOfScalar(u32, list, @intCast(k)) != null) continue;
        const net = primaries(m, @intCast(k)).power;
        if (net == none) continue;
        for (off.items) |o| if (std.mem.eql(u8, o, m.nets.items[net].name))
            return r.fail(.contradiction, "power mode {s}: domain {s} is on but its primary power {s} is off with another domain", .{ mode, d.name, o });
    }
}

/// The port state named `name` on a port joined to `net`.
fn portState(m: *const Model, net: u32, name: []const u8) ?model.PortState {
    for (m.port_states.items) |s| if (ownerNet(m, s.owner) == net and std.mem.eql(u8, s.name, name)) return s;
    return null;
}

/// Power domains with their primaries; a domain with no primaries keeps
/// its elements only.
fn domains(r: *Reader, b: *Builder) Error!void {
    const m = &r.m;
    for (m.domains.items, 0..) |d, k| {
        if (d.primary_set != none) {
            const set = m.sets.items[d.primary_set];
            if ((d.power != none and set.power != none and d.power != set.power) or (d.ground != none and set.ground != none and d.ground != set.ground))
                return fail(r, .contradiction, "power domain {s}: its primary nets and its primary supply set differ", .{d.name});
        }
        const p = primaries(m, @intCast(k));
        try b.power_domains.append(r.arena, .{
            .name = d.name,
            .power = if (p.power == none) null else m.nets.items[p.power].name,
            .ground = if (p.ground == none) null else m.nets.items[p.ground].name,
            .elements = d.elements.items,
        });
    }
}

/// Isolation and retention strategies, each with its supply's power net.
fn strategies(r: *Reader, b: *Builder) Error!void {
    const m = &r.m;
    for (m.isolation.items) |s| {
        r.where = s.where;
        const supply = try strategySupply(r, s.supply, s.name, "isolation");
        try b.isolation.append(r.arena, .{ .name = s.name, .domain = m.domains.items[s.domain].name, .supply = supply, .enable = s.enable });
    }
    for (m.retention.items) |s| {
        r.where = s.where;
        const supply = try strategySupply(r, s.supply, s.name, "retention");
        try b.retention.append(r.arena, .{ .name = s.name, .domain = m.domains.items[s.domain].name, .supply = supply, .save = s.save, .restore = s.restore });
    }
}

fn strategySupply(r: *Reader, ref: ?SupplyRef, name: []const u8, comptime what: []const u8) Error![]const u8 {
    const of = ref orelse return r.fail(.missing_option, what ++ " strategy {s} states no supply (-" ++ what ++ "_power_net or -" ++ what ++ "_supply_set)", .{name});
    const net = netsOf(&r.m, of).power;
    if (net == none) return r.fail(.undeclared, what ++ " strategy {s}: its supply has no power net", .{name});
    return r.m.nets.items[net].name;
}
