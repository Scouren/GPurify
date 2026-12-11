//! The intent table's one writer. In: what a reader's file states, as
//! requests by name (`Builder`'s columns, appended by json.zig, the UPF
//! reader and the CPF reader alike). Out: the validated, canonically
//! ordered `DesignIntent` tables, written in two phases so a reader can
//! read what needs the supplies between them (JSON's `limits`). Canonical
//! order makes the three spellings of one intent one value: domains by
//! name bytes, supplies by interned id, states as stated, power domains and
//! switches by name, strategies by domain then name, cell globs sorted and
//! unique. Cites IEEE 1801-2015 clause 6 for what each table means.
//!
//! Contents:
//! - `pub const Builder = struct`, `deinit(b: *Builder, arena: Allocator) void`,
//!   `supplies(b: *const Builder, arena: Allocator, gpa: Allocator, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void`,
//!   `power(b: *const Builder, arena: Allocator, gpa: Allocator, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void`
//! - `pub fn checked(diag: *Diagnostic, value: ?f64, net: []const u8, comptime key: []const u8) Error!?f64`
//! - `pub const DomainReq`, `pub const SupplyReq`, `pub const FeedReq`, `pub const StateReq`, `pub const InputReq`, `pub const PowerDomainReq`,
//!   `pub const SwitchReq`, `pub const IsolationReq`, `pub const RetentionReq`, `pub const CellsReq`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const StrId = geom.StrId;
const root = @import("root.zig");
const Error = root.Error;
const Diagnostic = root.Diagnostic;
const DesignIntent = root.DesignIntent;
const Supply = root.Supply;
const Feed = root.Feed;
const SupplyRole = root.SupplyRole;
const Millivolts = root.Millivolts;
const PowerState = root.PowerState;
const PowerDomain = root.PowerDomain;
const PowerDomainId = root.PowerDomainId;
const PowerSwitch = root.PowerSwitch;
const Isolation = root.Isolation;
const Retention = root.Retention;
const CellRole = root.CellRole;
const CellModels = root.CellModels;

/// A voltage domain and its nominal voltage.
pub const DomainReq = struct { name: []const u8, voltage_mv: f64 };

/// A supply net, the domain it belongs to, its role and its feeds.
pub const SupplyReq = struct { net: []const u8, domain: []const u8, role: SupplyRole, feeds: []const FeedReq = &.{} };

/// A pad or bump feeding a supply, as JSON states it (`Feed`'s fields).
pub const FeedReq = struct {
    name: []const u8,
    x_um: f64,
    y_um: f64,
    resistance_ohm: f64 = 0,
    voltage_mv: ?f64 = null,
    max_current_ua: ?f64 = null,
};

/// A net held at a voltage in a power state.
pub const InputReq = struct { net: []const u8, voltage_mv: f64 };

/// A power state: the supplies it switches off and the inputs it holds.
pub const StateReq = struct { name: []const u8, off: []const []const u8 = &.{}, inputs: []const InputReq = &.{} };

/// A power domain: its primary supplies by net and its member globs.
pub const PowerDomainReq = struct { name: []const u8, power: ?[]const u8 = null, ground: ?[]const u8 = null, elements: []const []const u8 = &.{} };

/// A power switch from its real input net to its virtual output net.
pub const SwitchReq = struct { name: []const u8, input: []const u8, output: []const u8, control: []const []const u8 = &.{} };

/// An isolation strategy of a power domain.
pub const IsolationReq = struct { name: []const u8, domain: []const u8, supply: []const u8, enable: ?[]const u8 = null };

/// A retention strategy of a power domain.
pub const RetentionReq = struct { name: []const u8, domain: []const u8, supply: []const u8, save: ?[]const u8 = null, restore: ?[]const u8 = null };

/// The model globs of each cell role, as a file states them.
pub const CellsReq = struct {
    isolation: []const []const u8 = &.{},
    retention: []const []const u8 = &.{},
    level_shifter: []const []const u8 = &.{},
    always_on: []const []const u8 = &.{},
    power_switch: []const []const u8 = &.{},
};

/// What a file states, by name, in the order the file states it; every
/// slice in the arena `deinit` is given (or the reader's source bytes).
pub const Builder = struct {
    domains: std.ArrayList(DomainReq) = .empty,
    supply: std.ArrayList(SupplyReq) = .empty,
    states: std.ArrayList(StateReq) = .empty,
    power_domains: std.ArrayList(PowerDomainReq) = .empty,
    switches: std.ArrayList(SwitchReq) = .empty,
    isolation: std.ArrayList(IsolationReq) = .empty,
    retention: std.ArrayList(RetentionReq) = .empty,
    cells: std.EnumArray(CellRole, std.ArrayList([]const u8)) = .initFill(.empty),

    /// Frees the request lists (allocated from `arena`, which callers that
    /// drop the arena whole need not call this for).
    pub fn deinit(b: *Builder, arena: Allocator) void {
        b.domains.deinit(arena);
        b.supply.deinit(arena);
        b.states.deinit(arena);
        b.power_domains.deinit(arena);
        b.switches.deinit(arena);
        b.isolation.deinit(arena);
        b.retention.deinit(arena);
        for (&b.cells.values) |*c| c.deinit(arena);
    }

    /// Phase 1: the voltage domains (at most 64, voltages finite, names
    /// unique, each with a supply) and the supplies (each net once, in a
    /// declared domain). Interns the domain names in byte order, then the
    /// supply nets as stated. On error `out` is unchanged.
    pub fn supplies(b: *const Builder, arena: Allocator, gpa: Allocator, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void {
        const names = try arena.alloc([]const u8, b.domains.items.len);
        const volts = try arena.alloc(f64, b.domains.items.len);
        for (b.domains.items, names, volts) |d, *n, *v| {
            n.* = d.name;
            v.* = d.voltage_mv;
        }
        if (names.len > root.max_domains) return malformed(diag, "{d} domains declared; at most 64 are supported", .{names.len});
        sortDomains(names, volts);
        const voltage = try arena.alloc(Millivolts, names.len);
        for (names, volts, voltage, 0..) |name, mv, *v, k| {
            if (k > 0 and std.mem.eql(u8, names[k - 1], name)) return malformed(diag, "domain {s} is declared twice", .{name});
            if (!std.math.isFinite(mv)) return malformed(diag, "domain {s}: voltage_mv is {d} rather than a number", .{ name, mv });
            _ = try strings.intern(gpa, name); // Not stored; interning order is report order.
            v.* = .{ .raw = mv };
        }
        try readSupplies(arena, gpa, b.supply.items, names, strings, diag, out);
        out.domain_voltage = voltage;
        assert(out.supply_net.len == out.supply.len);
    }

    /// Phase 2, after `supplies`: the power states, power domains,
    /// switches, strategies and cell globs, each checked against the
    /// supplies and domains it names. On error `out`'s phase-2 tables are
    /// unchanged.
    pub fn power(b: *const Builder, arena: Allocator, gpa: Allocator, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void {
        assert(out.supply_net.len == out.supply.len);
        const states = try readStates(arena, gpa, b.states.items, strings, diag, out);
        const domains = try readPowerDomains(arena, gpa, b.power_domains.items, strings, diag, out);
        const switches = try readSwitches(arena, gpa, b.switches.items, strings, diag, out);
        var with_domains = out.*;
        with_domains.power_domains = domains;
        const isolation = try readIsolation(arena, gpa, b.isolation.items, strings, diag, &with_domains);
        const retention = try readRetention(arena, gpa, b.retention.items, strings, diag, &with_domains);
        var cells: CellModels = .initFill(&.{});
        for (std.enums.values(CellRole)) |role| cells.set(role, try globs(arena, b.cells.get(role).items, @tagName(role), diag));
        out.states = states;
        out.power_domains = domains;
        out.switches = switches;
        out.isolation = isolation;
        out.retention = retention;
        out.cells = cells;
        assert(out.power_domains.len == b.power_domains.items.len);
    }
};

/// A stated limit must be strictly positive and finite: a NaN compares
/// false against every measurement, so it would check nothing.
pub fn checked(diag: *Diagnostic, value: ?f64, net: []const u8, comptime key: []const u8) Error!?f64 {
    const v = value orelse return null;
    if (std.math.isFinite(v) and v > 0) return v;
    diag.set("net {s}: " ++ key ++ " is not a positive finite number", .{net});
    return error.BadLimit;
}

// ---- private ----

fn malformed(diag: *Diagnostic, comptime fmt: []const u8, args: anytype) Error {
    diag.set("malformed intent file: " ++ fmt, args);
    return error.Malformed;
}

fn lessBytes(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// Sorts the domain names in byte order, carrying their voltages along.
fn sortDomains(names: [][]const u8, volts: []f64) void {
    if (names.len < 2) return;
    for (1..names.len) |k| {
        var at = k;
        while (at > 0 and std.mem.order(u8, names[at - 1], names[at]) == .gt) : (at -= 1) {
            std.mem.swap([]const u8, &names[at - 1], &names[at]);
            std.mem.swap(f64, &volts[at - 1], &volts[at]);
        }
    }
}

/// `supplies`, sorted by net, and their feeds; every domain must have
/// one, no net two.
fn readSupplies(arena: Allocator, gpa: Allocator, specs: []const SupplyReq, domain_names: []const []const u8, strings: *StrTable, diag: *Diagnostic, out: *DesignIntent) Error!void {
    const Row = struct { net: StrId, supply: Supply, spec: u32 };
    const rows = try arena.alloc(Row, specs.len);
    const has_supply = try arena.alloc(bool, domain_names.len);
    @memset(has_supply, false);
    for (specs, rows, 0..) |spec, *row, k| {
        const index = for (domain_names, 0..) |name, d| {
            if (std.mem.eql(u8, name, spec.domain)) break d;
        } else return malformed(diag, "supply {s} names domain {s}, which the file does not declare", .{ spec.net, spec.domain });
        row.* = .{ .net = try strings.intern(gpa, spec.net), .supply = .{ .domain = @fromBackingInt(@as(u32, @intCast(index))), .role = spec.role }, .spec = @intCast(k) };
        has_supply[index] = true;
    }
    if (std.mem.indexOfScalar(bool, has_supply, false)) |index| {
        diag.set("domain {s} has no supply net", .{domain_names[index]});
        return error.DomainWithoutSupply;
    }
    std.mem.sort(Row, rows, {}, struct {
        fn less(_: void, a: Row, b: Row) bool {
            return @backingInt(a.net) < @backingInt(b.net);
        }
    }.less);
    const nets = try arena.alloc(StrId, rows.len);
    const supplies_ = try arena.alloc(Supply, rows.len);
    for (rows, nets, supplies_, 0..) |row, *net, *supply, k| {
        // Any repeat is refused, not only a repeat under two domains.
        if (k > 0 and rows[k - 1].net == row.net) {
            diag.set("net {s} is listed more than once in supplies", .{strings.resolve(row.net)});
            return error.DomainConflict;
        }
        net.* = row.net;
        supply.* = row.supply;
    }
    // Feeds in supply order, each supply's in file order.
    var feed_count: usize = 0;
    for (specs) |spec| feed_count += spec.feeds.len;
    const feed_net = try arena.alloc(StrId, feed_count);
    const feeds = try arena.alloc(Feed, feed_count);
    var at: usize = 0;
    for (rows) |row| {
        const spec = specs[row.spec];
        for (spec.feeds, at..) |f, k| {
            feed_net[k] = row.net;
            feeds[k] = try readFeed(gpa, f, spec.net, strings, diag);
            for (feeds[at..k]) |seen| if (seen.name == feeds[k].name) return malformed(diag, "supply {s}: feed {s} is declared twice", .{ spec.net, f.name });
        }
        at += spec.feeds.len;
    }
    assert(at == feed_count);
    out.supply_net = nets;
    out.supply = supplies_;
    out.feed_net = feed_net;
    out.feed = feeds;
}

/// One feed, checked: a name, a finite point, a resistance of zero or
/// more, a finite voltage and a positive finite current limit.
fn readFeed(gpa: Allocator, spec: FeedReq, net: []const u8, strings: *StrTable, diag: *Diagnostic) Error!Feed {
    if (spec.name.len == 0) return malformed(diag, "supply {s}: a feed has an empty name", .{net});
    const why: ?[]const u8 = if (!(std.math.isFinite(spec.x_um) and std.math.isFinite(spec.y_um)))
        "x_um or y_um is not finite"
    else if (!(std.math.isFinite(spec.resistance_ohm) and spec.resistance_ohm >= 0))
        "resistance_ohm is negative or not finite"
    else if (spec.voltage_mv != null and !std.math.isFinite(spec.voltage_mv.?))
        "voltage_mv is not finite"
    else
        null;
    if (why) |w| return malformed(diag, "supply {s}: feed {s}: {s}", .{ net, spec.name, w });
    return .{
        .name = try strings.intern(gpa, spec.name),
        .x_um = spec.x_um,
        .y_um = spec.y_um,
        .resistance_ohm = spec.resistance_ohm,
        .voltage = if (spec.voltage_mv) |v| .{ .raw = v } else null,
        .max_current_ua = try checked(diag, spec.max_current_ua, net, "feeds.max_current_ua"),
    };
}

/// `states`, in file order: names unique, `off` only declared supplies,
/// inputs finite and each held once.
fn readStates(arena: Allocator, gpa: Allocator, specs: []const StateReq, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent) Error![]const PowerState {
    const states = try arena.alloc(PowerState, specs.len);
    for (specs, states, 0..) |spec, *state, k| {
        const name = try strings.intern(gpa, spec.name);
        for (states[0..k]) |seen| if (seen.name == name) return malformed(diag, "power state {s} is declared twice", .{spec.name});
        const off = try arena.alloc(StrId, spec.off.len);
        for (spec.off, off) |net, *id| {
            id.* = try strings.intern(gpa, net);
            if (intent.supplyRole(id.*) == null) return malformed(diag, "power state {s} turns off {s}, which no supply declares", .{ spec.name, net });
        }
        const input_net = try arena.alloc(StrId, spec.inputs.len);
        const input_mv = try arena.alloc(Millivolts, spec.inputs.len);
        for (spec.inputs, input_net, input_mv, 0..) |input, *id, *v, j| {
            if (!std.math.isFinite(input.voltage_mv)) return malformed(diag, "power state {s}: input {s} has voltage_mv {d}, not a number", .{ spec.name, input.net, input.voltage_mv });
            id.* = try strings.intern(gpa, input.net);
            if (std.mem.indexOfScalar(StrId, input_net[0..j], id.*) != null) return malformed(diag, "power state {s}: input {s} is held twice", .{ spec.name, input.net });
            v.* = .{ .raw = input.voltage_mv };
        }
        state.* = .{ .name = name, .off = off, .input_net = input_net, .input_mv = input_mv };
    }
    return states;
}

/// The net `name` names, which must be a declared supply of `role`.
fn supplyOf(gpa: Allocator, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent, role: SupplyRole, comptime what: []const u8, owner: []const u8, name: []const u8) Error!StrId {
    const id = try strings.intern(gpa, name);
    const s = intent.supplyRole(id) orelse return malformed(diag, what ++ " {s}: {s} is no declared supply", .{ owner, name });
    if (s.role != role) return malformed(diag, what ++ " {s}: {s} is a {t} supply, not {t}", .{ owner, name, s.role, role });
    return id;
}

/// `power_domains`, sorted by name: names unique, primaries of their role.
fn readPowerDomains(arena: Allocator, gpa: Allocator, specs: []const PowerDomainReq, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent) Error![]const PowerDomain {
    const sorted = try arena.dupe(PowerDomainReq, specs);
    std.mem.sort(PowerDomainReq, sorted, {}, struct {
        fn less(_: void, a: PowerDomainReq, b: PowerDomainReq) bool {
            return lessBytes({}, a.name, b.name);
        }
    }.less);
    const out = try arena.alloc(PowerDomain, sorted.len);
    for (sorted, out, 0..) |spec, *d, k| {
        if (k > 0 and std.mem.eql(u8, sorted[k - 1].name, spec.name)) return malformed(diag, "power domain {s} is declared twice", .{spec.name});
        d.* = .{
            .name = try strings.intern(gpa, spec.name),
            .power = if (spec.power) |n| try supplyOf(gpa, strings, diag, intent, .power, "power domain", spec.name, n) else null,
            .ground = if (spec.ground) |n| try supplyOf(gpa, strings, diag, intent, .ground, "power domain", spec.name, n) else null,
            .elements = try globs(arena, spec.elements, spec.name, diag),
        };
    }
    return out;
}

/// `switches`, sorted by name: two distinct supplies of one role each.
fn readSwitches(arena: Allocator, gpa: Allocator, specs: []const SwitchReq, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent) Error![]const PowerSwitch {
    const sorted = try arena.dupe(SwitchReq, specs);
    std.mem.sort(SwitchReq, sorted, {}, struct {
        fn less(_: void, a: SwitchReq, b: SwitchReq) bool {
            return lessBytes({}, a.name, b.name);
        }
    }.less);
    const out = try arena.alloc(PowerSwitch, sorted.len);
    for (sorted, out, 0..) |spec, *s, k| {
        if (k > 0 and std.mem.eql(u8, sorted[k - 1].name, spec.name)) return malformed(diag, "switch {s} is declared twice", .{spec.name});
        const input = try strings.intern(gpa, spec.input);
        const role = (intent.supplyRole(input) orelse return malformed(diag, "switch {s}: {s} is no declared supply", .{ spec.name, spec.input })).role;
        const output = try supplyOf(gpa, strings, diag, intent, role, "switch", spec.name, spec.output);
        if (input == output) return malformed(diag, "switch {s}: its input and output are both {s}", .{ spec.name, spec.input });
        const control = try arena.alloc(StrId, spec.control.len);
        for (spec.control, control) |c, *id| id.* = try strings.intern(gpa, c);
        s.* = .{ .name = try strings.intern(gpa, spec.name), .input = input, .output = output, .control = control };
    }
    return out;
}

/// The row of power domain `name` among the sorted `intent.power_domains`.
fn domainOf(strings: *const StrTable, diag: *Diagnostic, intent: *const DesignIntent, comptime what: []const u8, owner: []const u8, name: []const u8) Error!PowerDomainId {
    for (intent.power_domains, 0..) |d, k| {
        if (std.mem.eql(u8, strings.resolve(d.name), name)) return @fromBackingInt(@as(u32, @intCast(k)));
    }
    return malformed(diag, what ++ " {s} names power domain {s}, which the file does not declare", .{ owner, name });
}

/// The order strategies are kept in: by domain, then name bytes.
fn lessStrategy(strings: *const StrTable, a_domain: PowerDomainId, a_name: StrId, b_domain: PowerDomainId, b_name: StrId) bool {
    if (a_domain != b_domain) return @backingInt(a_domain) < @backingInt(b_domain);
    return lessBytes({}, strings.resolve(a_name), strings.resolve(b_name));
}

/// `isolation`, sorted by domain then name; a name once per domain.
fn readIsolation(arena: Allocator, gpa: Allocator, specs: []const IsolationReq, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent) Error![]const Isolation {
    const out = try arena.alloc(Isolation, specs.len);
    for (specs, out) |spec, *s| s.* = .{
        .name = try strings.intern(gpa, spec.name),
        .domain = try domainOf(strings, diag, intent, "isolation", spec.name, spec.domain),
        .supply = try supplyOf(gpa, strings, diag, intent, .power, "isolation", spec.name, spec.supply),
        .enable = if (spec.enable) |e| try strings.intern(gpa, e) else null,
    };
    std.mem.sort(Isolation, out, strings, struct {
        fn less(s: *StrTable, a: Isolation, b: Isolation) bool {
            return lessStrategy(s, a.domain, a.name, b.domain, b.name);
        }
    }.less);
    for (out[@min(1, out.len)..], 1..) |s, k| if (s.domain == out[k - 1].domain and s.name == out[k - 1].name) {
        return malformed(diag, "isolation {s} is declared twice in one power domain", .{strings.resolve(s.name)});
    };
    return out;
}

/// `retention`, sorted by domain then name; a name once per domain.
fn readRetention(arena: Allocator, gpa: Allocator, specs: []const RetentionReq, strings: *StrTable, diag: *Diagnostic, intent: *const DesignIntent) Error![]const Retention {
    const out = try arena.alloc(Retention, specs.len);
    for (specs, out) |spec, *s| s.* = .{
        .name = try strings.intern(gpa, spec.name),
        .domain = try domainOf(strings, diag, intent, "retention", spec.name, spec.domain),
        .supply = try supplyOf(gpa, strings, diag, intent, .power, "retention", spec.name, spec.supply),
        .save = if (spec.save) |e| try strings.intern(gpa, e) else null,
        .restore = if (spec.restore) |e| try strings.intern(gpa, e) else null,
    };
    std.mem.sort(Retention, out, strings, struct {
        fn less(s: *StrTable, a: Retention, b: Retention) bool {
            return lessStrategy(s, a.domain, a.name, b.domain, b.name);
        }
    }.less);
    for (out[@min(1, out.len)..], 1..) |s, k| if (s.domain == out[k - 1].domain and s.name == out[k - 1].name) {
        return malformed(diag, "retention {s} is declared twice in one power domain", .{strings.resolve(s.name)});
    };
    return out;
}

/// `patterns` sorted by bytes with repeats dropped; an empty one refused.
fn globs(arena: Allocator, patterns: []const []const u8, owner: []const u8, diag: *Diagnostic) Error![]const []const u8 {
    const sorted = try arena.dupe([]const u8, patterns);
    std.mem.sort([]const u8, sorted, {}, lessBytes);
    var kept: usize = 0;
    for (sorted) |p| {
        if (p.len == 0) return malformed(diag, "{s}: an empty model pattern", .{owner});
        if (kept > 0 and std.mem.eql(u8, sorted[kept - 1], p)) continue;
        sorted[kept] = p;
        kept += 1;
    }
    assert(kept <= patterns.len);
    return sorted[0..kept];
}
