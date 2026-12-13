//! The power-intent facts the cell-role checks read, keyed to the layout.
//! In: the design intent's power domains, switches, strategies and cell
//! globs; the devices; the labelled nets. Out: `PowerIntent`: each
//! device's cell role and power domain (by glob on its model), each
//! domain's primary nets, each strategy's nets, each switch's output. A
//! name no labelled net carries keys `.none`; a device whose model several
//! roles' globs match takes the first role in `CellRole` order.
//!
//! Contents:
//! - `pub const no_domain`, `pub const Role = enum(u8)`
//! - `pub const PowerIntent = struct`, `deinit(p: *PowerIntent, gpa: Allocator) void`,
//!   `roleOf(p: *const PowerIntent, d: usize) Role`, `isDeclared(p: *const PowerIntent) bool`
//! - `pub fn resolvePowerIntentInto(gpa: Allocator, intent: ?*const DesignIntent, ports: *const PortTable, nets: *const NetTable, devices: *const DeviceTable, strings: *const StrTable, out: *PowerIntent) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const DesignIntent = ingest.intent.DesignIntent;
const CellRole = ingest.intent.CellRole;
const net_ = @import("../../topology/net.zig");
const NetId = net_.NetId;
const NetTable = net_.NetTable;
const DeviceTable = @import("../../topology/device.zig").DeviceTable;
const PortTable = @import("../../topology/port.zig").PortTable;

/// The domain column's sentinel: a device in no declared power domain.
pub const no_domain = std.math.maxInt(u32);

/// A device's cell role: `ordinary`, or the intent's `CellRole` of the
/// same name.
pub const Role = enum(u8) { ordinary, isolation, retention, level_shifter, always_on, power_switch };

/// The intent's power tables over this layout's devices and nets.
pub const PowerIntent = struct {
    /// Per device: its role, and its power domain row or `no_domain`.
    role: std.ArrayList(Role) = .empty,
    domain: std.ArrayList(u32) = .empty,
    /// Per power domain (the intent's order): primary power and ground.
    domain_power: std.ArrayList(NetId) = .empty,
    domain_ground: std.ArrayList(NetId) = .empty,
    /// Per isolation strategy: its domain row, supply and enable.
    iso_domain: std.ArrayList(u32) = .empty,
    iso_supply: std.ArrayList(NetId) = .empty,
    iso_enable: std.ArrayList(NetId) = .empty,
    /// Per retention strategy: its domain row, supply, save and restore.
    ret_domain: std.ArrayList(u32) = .empty,
    ret_supply: std.ArrayList(NetId) = .empty,
    ret_save: std.ArrayList(NetId) = .empty,
    ret_restore: std.ArrayList(NetId) = .empty,
    /// Every switch's output net, ascending, without `.none`.
    switch_output: std.ArrayList(NetId) = .empty,
    /// Per role: the intent states some model glob for it.
    stated: std.EnumArray(Role, bool) = .initFill(false),

    /// Frees every column.
    pub fn deinit(p: *PowerIntent, gpa: Allocator) void {
        inline for (columns) |name| @field(p, name).deinit(gpa);
    }

    /// Device `d`'s role; `ordinary` past the column (an empty table).
    pub fn roleOf(p: *const PowerIntent, d: usize) Role {
        return if (d < p.role.items.len) p.role.items[d] else .ordinary;
    }

    /// The intent states a power domain, strategy, switch or cell role.
    pub fn isDeclared(p: *const PowerIntent) bool {
        const any_role = std.mem.indexOfScalar(bool, &p.stated.values, true) != null;
        return p.domain_power.items.len + p.iso_supply.items.len + p.ret_supply.items.len + p.switch_output.items.len > 0 or any_role;
    }

    const columns = .{ "role", "domain", "domain_power", "domain_ground", "iso_domain", "iso_supply", "iso_enable", "ret_domain", "ret_supply", "ret_save", "ret_restore", "switch_output" };
};

/// Refills `out` from `intent` (null or no power tables leaves it empty
/// but for one `ordinary`/`no_domain` row per device).
pub fn resolvePowerIntentInto(gpa: Allocator, intent: ?*const DesignIntent, ports: *const PortTable, nets: *const NetTable, devices: *const DeviceTable, strings: *const StrTable, out: *PowerIntent) Allocator.Error!void {
    out.deinit(gpa);
    out.* = .{};
    try out.role.appendNTimes(gpa, .ordinary, devices.len());
    try out.domain.appendNTimes(gpa, no_domain, devices.len());
    const i = intent orelse return;
    for (std.enums.values(CellRole)) |role| out.stated.set(roleFor(role), i.cells.get(role).len > 0);
    for (0..devices.len()) |d| {
        const model = strings.resolve(devices.model.items[d]);
        for (std.enums.values(CellRole)) |role| if (matchesAny(i.cells.get(role), model)) {
            out.role.items[d] = roleFor(role);
            break;
        };
        for (i.power_domains, 0..) |pd, k| if (matchesAny(pd.elements, model)) {
            out.domain.items[d] = @intCast(k);
            break;
        };
    }
    for (i.power_domains) |pd| {
        try out.domain_power.append(gpa, netNamed(ports, nets, pd.power));
        try out.domain_ground.append(gpa, netNamed(ports, nets, pd.ground));
    }
    for (i.isolation) |s| {
        try out.iso_domain.append(gpa, @backingInt(s.domain));
        try out.iso_supply.append(gpa, netNamed(ports, nets, s.supply));
        try out.iso_enable.append(gpa, netNamed(ports, nets, s.enable));
    }
    for (i.retention) |s| {
        try out.ret_domain.append(gpa, @backingInt(s.domain));
        try out.ret_supply.append(gpa, netNamed(ports, nets, s.supply));
        try out.ret_save.append(gpa, netNamed(ports, nets, s.save));
        try out.ret_restore.append(gpa, netNamed(ports, nets, s.restore));
    }
    for (i.switches) |s| {
        const net = netNamed(ports, nets, s.output);
        if (net != .none) try out.switch_output.append(gpa, net);
    }
    std.mem.sortUnstable(NetId, out.switch_output.items, {}, struct {
        fn less(_: void, a: NetId, b: NetId) bool {
            return @backingInt(a) < @backingInt(b);
        }
    }.less);
    assert(out.role.items.len == devices.len() and out.iso_supply.items.len == i.isolation.len);
}

// ---- private ----

fn roleFor(role: CellRole) Role {
    return switch (role) {
        inline else => |r| @field(Role, @tagName(r)),
    };
}

fn matchesAny(globs: []const []const u8, name: []const u8) bool {
    for (globs) |g| if (ingest.globMatches(g, name)) return true;
    return false;
}

/// The first net (in id order) whose label name is `name`, as the intent
/// map keys supplies; `.none` for a null name or one no net carries.
fn netNamed(ports: *const PortTable, nets: *const NetTable, name: ?StrId) NetId {
    const want = name orelse return .none;
    for (0..nets.netCount()) |n| {
        const net: NetId = @fromBackingInt(@as(u32, @intCast(n)));
        if (ports.nameOf(net) == want) return net;
    }
    return .none;
}
