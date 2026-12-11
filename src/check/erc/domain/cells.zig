//! The power-intent cell-role kinds (catalog ERC-F14): a retention
//! strategy's supply on, and its save and restore driven, while its
//! domain is off (`retention_supply`); an isolation
//! strategy's supply and enable on while its domain is off
//! (`isolation_supply`); an always-on cell on no switched supply
//! (`always_on_supply`); an ordinary cell of a power domain on that
//! domain's primary supplies and no other (`domain_supply`, which is what
//! puts a cell of a switched domain on the virtual net, not the real one).
//! IEEE 1801-2015 clause 6 (set_retention, set_isolation,
//! create_power_domain) states the intent these read. In: the design, the
//! intent keyed by net and its power tables (power/intent.zig), each power
//! state's reach, the switched nets. Out: violations and one run per row.
//! A net is "on" in a state when a power supply reaches it there. Every
//! row skips without usable intent or without the tables it reads.
//!
//! Contents:
//! - `pub fn checkRetentionSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, states: []const NetVoltage, t: *const PowerIntentTable) Allocator.Error!void`
//! - `pub fn checkIsolationSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, states: []const NetVoltage, t: *const PowerIntentTable) Allocator.Error!void`
//! - `pub fn checkAlwaysOnSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, switched: []const NetId, t: *const PowerIntentTable) Allocator.Error!void`
//! - `pub fn checkDomainSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, t: *const PowerIntentTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Severity = report.Severity;
const NetId = @import("../../topology/net.zig").NetId;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const terminalNet = head.terminalNet;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
const power_intent = @import("../power/root.zig").intent;
const PowerIntent = power_intent.PowerIntent;
const no_domain = power_intent.no_domain;
const PowerIntentTable = @import("tables.zig").PowerIntentTable;

/// Per retention strategy with a labelled supply: the states its domain is
/// off in with its supply off against 0, at the supply (the state it holds
/// is lost); the same with its save (and its restore) net undriven, at
/// that net.
/// `examined` counts those strategies. Skips without usable intent, power
/// states or a retention strategy.
pub fn checkRetentionSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, states: []const NetVoltage, t: *const PowerIntentTable) Allocator.Error!void {
    if (!intent.isUsable() or states.len == 0 or power.ret_supply.items.len == 0) return r.skipRows(&t.head);
    for (t.head.rule.items, t.head.severity.items) |rule, severity| {
        const before = r.out.len();
        var examined: u64 = 0;
        for (power.ret_supply.items, power.ret_domain.items, power.ret_save.items, power.ret_restore.items) |supply, domain, save, restore| {
            if (supply == .none) continue;
            examined += 1;
            try flag(r, design, rule, severity, supply, offIn(states, supply, power, domain));
            for ([2]NetId{ save, restore }) |control| if (control != .none) {
                try flag(r, design, rule, severity, control, offIn(states, control, power, domain));
            };
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Per isolation strategy with a labelled supply: the states its domain is
/// off in with its supply off against 0, at the supply; the same with its
/// enable undriven, at the enable. `examined` counts those strategies.
/// Skips without usable intent, power states or an isolation strategy.
pub fn checkIsolationSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, states: []const NetVoltage, t: *const PowerIntentTable) Allocator.Error!void {
    if (!intent.isUsable() or states.len == 0 or power.iso_supply.items.len == 0) return r.skipRows(&t.head);
    for (t.head.rule.items, t.head.severity.items) |rule, severity| {
        const before = r.out.len();
        var examined: u64 = 0;
        for (power.iso_supply.items, power.iso_domain.items, power.iso_enable.items) |supply, domain, enable| {
            if (supply == .none) continue;
            examined += 1;
            try flag(r, design, rule, severity, supply, offIn(states, supply, power, domain));
            if (enable != .none) try flag(r, design, rule, severity, enable, offIn(states, enable, power, domain));
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Per transistor of an always-on cell: the channel ends on a switched
/// net (one some power state turns off, or a switch's output) against 0,
/// at the device. `examined` counts those transistors. Skips without
/// usable intent or an always-on cell glob.
pub fn checkAlwaysOnSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, switched: []const NetId, t: *const PowerIntentTable) Allocator.Error!void {
    if (!intent.isUsable() or !power.stated.get(.always_on)) return r.skipRows(&t.head);
    const devices = design.devices;
    const limit = Measurement.count(0);
    for (t.head.rule.items, t.head.severity.items) |rule, severity| {
        const before = r.out.len();
        var examined: u64 = 0;
        for (power.role.items, 0..) |role, d| {
            if (role != .always_on or devices.kind.items[d] != .mos) continue;
            examined += 1;
            const term = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
            var on_switched: u32 = 0;
            for ([2]NetId{ terminalNet(term.nets, term.roles, .source), terminalNet(term.nets, term.roles, .drain) }) |end| {
                on_switched += @intFromBool(end != .none and isIn(switched, end));
            }
            const measured = Measurement.count(on_switched);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Per transistor of no cell role whose model a power domain's elements
/// match, that domain stating its primary power: the channel ends on a
/// declared supply other than the domain's primary power (for a power
/// supply) or primary ground (for a ground, when stated) against 0, at
/// the device. `examined` counts those transistors. Skips without usable
/// intent or a power domain with elements and a labelled primary power.
pub fn checkDomainSupply(r: Record, design: Design, intent: *const IntentMap, power: *const PowerIntent, t: *const PowerIntentTable) Allocator.Error!void {
    const usable_domain = for (power.domain.items) |k| {
        if (k != no_domain and power.domain_power.items[k] != .none) break true;
    } else false;
    if (!intent.isUsable() or !usable_domain) return r.skipRows(&t.head);
    const devices = design.devices;
    const limit = Measurement.count(0);
    for (t.head.rule.items, t.head.severity.items) |rule, severity| {
        const before = r.out.len();
        var examined: u64 = 0;
        for (power.role.items, power.domain.items, 0..) |role, k, d| {
            if (role != .ordinary or k == no_domain or devices.kind.items[d] != .mos) continue;
            const primary_power = power.domain_power.items[k];
            const primary_ground = power.domain_ground.items[k];
            if (primary_power == .none) continue;
            examined += 1;
            const term = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
            var wrong: u32 = 0;
            for ([2]NetId{ terminalNet(term.nets, term.roles, .source), terminalNet(term.nets, term.roles, .drain) }) |end| {
                const s = intent.supply(end) orelse continue;
                wrong += @intFromBool(switch (s.role) {
                    .power => end != primary_power,
                    .ground => primary_ground != .none and end != primary_ground,
                });
            }
            const measured = Measurement.count(wrong);
            if (measured.violates(limit, .maximum)) try r.deviceViolation(design, @intCast(d), rule, severity, measured, limit);
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

/// The states `net` is off in (no power supply reaches it), counting only
/// those in which domain `domain`'s primary power is off too (every state
/// for `no_domain`, or a domain with no labelled primary power).
fn offIn(states: []const NetVoltage, net: NetId, power: *const PowerIntent, domain: u32) u32 {
    assert(net != .none);
    const primary: NetId = if (domain == no_domain) .none else power.domain_power.items[domain];
    var off: u32 = 0;
    for (states) |*s| {
        const domain_off = primary == .none or s.powerOf(primary) == 0;
        off += @intFromBool(domain_off and s.powerOf(net) == 0);
    }
    assert(off <= states.len);
    return off;
}

/// One finding at `net` when it is off in `off` states.
fn flag(r: Record, design: Design, rule: StrId, severity: Severity, net: NetId, off: u32) Allocator.Error!void {
    const limit = Measurement.count(0);
    const measured = Measurement.count(off);
    if (measured.violates(limit, .maximum)) try r.netViolations(design, &.{@backingInt(net)}, rule, severity, measured, limit);
}

/// `net` is in the ascending `nets`.
fn isIn(nets: []const NetId, net: NetId) bool {
    return std.sort.binarySearch(NetId, nets, net, struct {
        fn order(a: NetId, b: NetId) std.math.Order {
            return std.math.order(@backingInt(a), @backingInt(b));
        }
    }.order) != null;
}
