//! Dummy devices beside matched units (`matching_dummies`, GF180MCU MP.4):
//! a unit at the edge of its group, along its channel, sees a different
//! neighbourhood from the units inside it unless a dummy stands where the
//! next unit would. For each unit and each of the two sides along its
//! channel: the side is closed when another unit of the group lies there
//! (its gate box beyond the unit's edge by at most `within`, the two boxes
//! overlapping across the channel); an open side needs a dummy there, the
//! same way: a transistor of the unit's model that is no unit of the group,
//! its gate on a supply the design intent declares or on a net carrying one
//! of the row's `ties` names. In: the store, nets, devices, intent, ports,
//! the group layer. Out: violations and one run per row; a row naming no
//! ties is skipped without usable intent, and a unit whose channel axis is
//! unknown refuses its row.
//!
//! Contents:
//! - `pub fn checkDummies(r: Record, design: Design, intent: *const IntentMap, ports: *const PortTable, t: *const DummiesTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const StrId = geom.StrId;
const NetId = @import("../../topology/net.zig").NetId;
const DeviceId = @import("../../topology/device.zig").DeviceId;
const PortTable = @import("../../topology/port.zig").PortTable;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const terminalNet = head.terminalNet;
const IntentMap = @import("../facts.zig").IntentMap;
const DummiesTable = @import("tables.zig").DummiesTable;
const group = @import("group.zig");
const Unit = group.Unit;

/// Every row over every group polygon. `examined` counts the units in
/// groups. A finding sits at a unit with an open side and no dummy there,
/// one per such side, measuring 0 dummies against 1.
pub fn checkDummies(r: Record, design: Design, intent: *const IntentMap, ports: *const PortTable, t: *const DummiesTable) Allocator.Error!void {
    const store = design.store;
    const devices = design.devices;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.within.items, 0..) |rule, severity, group_layer, within, row| {
        const before = r.out.len();
        const ties = t.tie.items[t.tie_start.items[row]..t.tie_start.items[row + 1]];
        if (ties.len == 0 and !intent.isUsable()) {
            try r.run(rule, before, .{ .skipped = .no_design_intent }, 0);
            continue;
        }
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        const readable = groups: for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            for (units.items) |u| {
                const along_x = group.alongX(store, u) orelse break :groups false;
                const box = store.polyBbox(u.marker);
                for ([2]i2{ -1, 1 }) |side| {
                    const closed = for (units.items) |v| {
                        if (v.device != u.device and beside(box, store.polyBbox(v.marker), along_x, side, within)) break true;
                    } else false;
                    if (closed) continue;
                    // ponytail: every device per open side; index the
                    // markers by box if groups sit among many devices.
                    const dummy = for (0..devices.len()) |d| {
                        if (devices.kind.items[d] != .mos or devices.model.items[d] != u.model) continue;
                        if (!beside(box, store.polyBbox(devices.marker.items[d]), along_x, side, within)) continue;
                        if (isUnit(units.items, @intCast(d))) continue;
                        const term = devices.terminalsOf(@as(DeviceId, @fromBackingInt(@as(u32, @intCast(d)))));
                        if (isTie(terminalNet(term.nets, term.roles, .gate), intent, ports, ties)) break true;
                    } else false;
                    if (!dummy) try r.deviceViolation(design, u.device, rule, severity, .count(0), .count(1));
                }
            }
        } else true;
        if (!readable) {
            r.out.truncate(before);
            try r.run(rule, before, .refused, 0);
            continue;
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

/// Whether box `other` lies on `side` (-1 low, +1 high) of `box` along the
/// channel axis (x when `along_x`), beyond its edge by 0 to `within`, the
/// two overlapping across the channel.
fn beside(box: Bbox, other: Bbox, along_x: bool, side: i2, within: Dbu) bool {
    assert(within >= 0);
    const lo, const hi, const o_lo, const o_hi = if (along_x) .{ box.xlo, box.xhi, other.xlo, other.xhi } else .{ box.ylo, box.yhi, other.ylo, other.yhi };
    const across = if (along_x) other.ylo < box.yhi and box.ylo < other.yhi else other.xlo < box.xhi and box.xlo < other.xhi;
    const gap = if (side > 0) o_lo - hi else lo - o_hi;
    return across and gap >= 0 and gap <= within;
}

fn isUnit(units: []const Unit, device: u32) bool {
    for (units) |u| if (u.device == device) return true;
    return false;
}

/// Whether a gate on `net` ties a dummy off: a supply the intent declares,
/// or a net carrying one of `ties`.
fn isTie(net: NetId, intent: *const IntentMap, ports: *const PortTable, ties: []const StrId) bool {
    if (net == .none) return false;
    if (intent.isUsable() and intent.supply(net) != null) return true;
    for (ports.namesOf(net)) |name| if (std.mem.indexOfScalar(StrId, ties, name) != null) return true;
    return false;
}
