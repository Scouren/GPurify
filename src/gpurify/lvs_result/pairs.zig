//! The cross-reference of one comparison: which layout device and net
//! pairs with which reference device and net, and how each pair stands.
//! In: the extraction, the layout graph as the comparison was given it
//! (black boxes added, must-connect nets joined), the layout's black
//! boxes, and the comparison (`Traced`). Out: a `Pairs`, one row per
//! extracted device and net and per reference graph device and net. The
//! cross-reference database writes it (KLayout's `NetlistCrossReference`
//! statuses); the LVS report counts it. No catalog row of its own: it is
//! the pairing LVS-019's verdict reads, kept.
//!
//! Contents:
//! - `pub const none: u32`, `pub const Status = enum(u8)`
//! - `pub const Pairs = struct`
//! - `pub const Origin = struct`, `Origin.netsOf(o: *const Origin, given: u32) []const u32`
//! - `pub fn layoutOriginInto(arena: Allocator, extracted: *const Extracted, given: *const lvs.Graph, box_extents: []const Bbox, store: *const GeometryStore, out: *Origin) Allocator.Error!void`
//! - `pub fn pairsInto(arena: Allocator, extracted: *const Extracted, origin: *const Origin, reference: *const lvs.Graph, traced: *const lvs.Traced, out: *Pairs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const check = @import("check");
const lvs = check.lvs;
const Extracted = @import("../extracted.zig").Extracted;

/// A row with no partner.
pub const none: u32 = std.math.maxInt(u32);

/// How one row stands after the comparison.
pub const Status = enum(u8) {
    /// Paired, and no discrepancy names the pair.
    match,
    /// Paired, and a terminal, parameter or model discrepancy names it.
    mismatch,
    /// Compared, and nothing on the other side paired with it.
    unpaired,
    /// Never compared: dropped by `lvs ignore` or `lvs filter_unused`,
    /// inside a black box, or a net a series merge consumed.
    left_out,
};

/// The pairing, per row of each side. Layout rows are extracted
/// `DeviceId`s and `NetId`s; reference rows are rows of the reference
/// graph (the top subcircuit's devices and nets, in netlist order). A
/// device pairs with one row of its partner's group (`pairsInto` says
/// which); a net with the net its partner reduced from.
pub const Pairs = struct {
    layout_device_mate: []const u32 = &.{},
    layout_device_status: []const Status = &.{},
    reference_device_mate: []const u32 = &.{},
    reference_device_status: []const Status = &.{},
    layout_net_mate: []const u32 = &.{},
    layout_net_status: []const Status = &.{},
    reference_net_mate: []const u32 = &.{},
    reference_net_status: []const Status = &.{},
};

/// The extracted rows each row of the layout graph the comparison was
/// given stands for: a device its `DeviceId` (`none` for a black box the
/// comparison added), a net the extracted nets it joins (several where a
/// must-connect join made one of them), CSR.
pub const Origin = struct {
    device: []const u32 = &.{},
    net_start: []const u32 = &.{},
    net: []const u32 = &.{},

    pub fn netsOf(o: *const Origin, given: u32) []const u32 {
        return o.net[o.net_start[given]..o.net_start[given + 1]];
    }
};

/// The columns `pairsInto` fills, every row left out until shown compared.
const Sides = struct {
    lay_dev_mate: []u32,
    lay_dev_status: []Status,
    ref_dev_mate: []u32,
    ref_dev_status: []Status,
    lay_net_mate: []u32,
    lay_net_status: []Status,
    ref_net_mate: []u32,
    ref_net_status: []Status,

    fn alloc(arena: Allocator, extracted: *const Extracted, reference: *const lvs.Graph) Allocator.Error!Sides {
        var s: Sides = undefined;
        const counts = [4]usize{ extracted.devices.len(), reference.deviceCount(), extracted.nets.netCount(), reference.netCount() };
        inline for (.{ "lay_dev", "ref_dev", "lay_net", "ref_net" }, counts) |side, n| {
            @field(s, side ++ "_mate") = try arena.alloc(u32, n);
            @memset(@field(s, side ++ "_mate"), none);
            @field(s, side ++ "_status") = try arena.alloc(Status, n);
            @memset(@field(s, side ++ "_status"), .left_out);
        }
        return s;
    }

    fn pairs(s: Sides) Pairs {
        return .{
            .layout_device_mate = s.lay_dev_mate,
            .layout_device_status = s.lay_dev_status,
            .reference_device_mate = s.ref_dev_mate,
            .reference_device_status = s.ref_dev_status,
            .layout_net_mate = s.lay_net_mate,
            .layout_net_status = s.lay_net_status,
            .reference_net_mate = s.ref_net_mate,
            .reference_net_status = s.ref_net_status,
        };
    }
};

/// The extracted rows behind `given`, the layout graph the comparison was
/// given. Black boxes (`box_extents`, one per placement, in the order they
/// were added) replace every device whose marker lies wholly inside one
/// (catalog LVS-033) and come after the kept devices; a net is recovered
/// through the terminals of the devices both sides share, and through the
/// labels a port carries. Asserts that `given` has one row per kept device
/// plus one per box, each kept row of its extracted device's model.
pub fn layoutOriginInto(arena: Allocator, extracted: *const Extracted, given: *const lvs.Graph, box_extents: []const Bbox, store: *const GeometryStore, out: *Origin) Allocator.Error!void {
    const devices = &extracted.devices;
    var device: std.ArrayList(u32) = try .initCapacity(arena, given.deviceCount());
    for (0..devices.len()) |d| {
        const extent = store.polyBbox(devices.marker.items[d]);
        const inside = for (box_extents) |e| (if (e.contains(extent)) break true) else false;
        if (!inside) device.appendAssumeCapacity(@intCast(d));
    }
    const drawn = device.items.len;
    assert(drawn + box_extents.len == given.deviceCount());
    device.appendNTimesAssumeCapacity(none, box_extents.len);
    for (device.items[0..drawn], 0..) |d, row| assert(given.device_model.items[row] == devices.model.items[d]);

    // Given net → extracted nets, as pairs, then grouped.
    var pairs: std.ArrayList([2]u32) = .empty;
    for (device.items[0..drawn], 0..) |d, row| {
        const ours = given.terminalsOf(@intCast(row)).nets;
        const theirs = devices.terminalsOf(@fromBackingInt(d)).nets;
        assert(ours.len == theirs.len);
        for (ours, theirs) |g, e| if (g != lvs.graph.no_net) try pairs.append(arena, .{ g, @backingInt(e) });
    }
    for (given.net_name.items, 0..) |name_opt, g| {
        const name = name_opt orelse continue;
        for (extracted.ports.netsOf(name)) |e| try pairs.append(arena, .{ @intCast(g), @backingInt(e) });
    }
    std.mem.sortUnstable([2]u32, pairs.items, {}, lessPair);
    const start = try arena.alloc(u32, @as(usize, given.netCount()) + 1);
    @memset(start, 0);
    var nets: std.ArrayList(u32) = try .initCapacity(arena, pairs.items.len);
    for (pairs.items, 0..) |p, k| {
        if (k > 0 and p[0] == pairs.items[k - 1][0] and p[1] == pairs.items[k - 1][1]) continue;
        start[p[0] + 1] += 1;
        nets.appendAssumeCapacity(p[1]);
    }
    for (1..start.len) |g| start[g] += start[g - 1];
    assert(start[start.len - 1] == nets.items.len);
    out.* = .{ .device = device.items, .net_start = start, .net = nets.items };
}

/// The pairing `traced` made, row by row. Of two reduced devices paired,
/// the `k`-th layout row a group stands for pairs with the `k`-th
/// reference row of its partner's group, the group's last row taking any
/// rows past it; a net with every extracted net its partner's given net
/// stands for. Asserts that `traced` concluded (its pairing is non-empty
/// or there is nothing to pair).
pub fn pairsInto(arena: Allocator, extracted: *const Extracted, origin: *const Origin, reference: *const lvs.Graph, traced: *const lvs.Traced, out: *Pairs) Allocator.Error!void {
    const ref_devices = traced.reference_row_start.items.len -| 1;
    const lay_devices = traced.layout_row_start.items.len -| 1;
    const ref_nets = traced.reference_net_origin.items.len;
    assert(traced.reference_mate.items.len == ref_devices + ref_nets);
    const s = try Sides.alloc(arena, extracted, reference);
    // Reduced devices a discrepancy names, per side.
    const differs = try arena.alloc(bool, ref_devices + lay_devices);
    @memset(differs, false);
    for (traced.found.items) |d| switch (d) {
        inline .terminal_mismatch, .parameter_mismatch, .undeclared_param, .model_mismatch => |p| {
            differs[p.ref_device] = true;
            differs[ref_devices + p.layout_device] = true;
        },
        .unpaired_device, .unpaired_net, .class_imbalance => {},
    };
    for (0..lay_devices) |k| {
        for (traced.layoutRowsOf(@intCast(k))) |row| if (origin.device[row] != none) {
            s.lay_dev_status[origin.device[row]] = .unpaired;
        };
    }
    for (0..ref_devices) |j| {
        const ref_rows = traced.referenceRowsOf(@intCast(j));
        for (ref_rows) |row| s.ref_dev_status[row] = .unpaired;
        const mate = traced.reference_mate.items[j];
        if (mate == lvs.compare.unpaired) continue;
        const status: Status = if (differs[j] or differs[ref_devices + mate]) .mismatch else .match;
        const lay_rows = traced.layoutRowsOf(mate);
        for (lay_rows, 0..) |row, k| {
            const theirs = ref_rows[@min(k, ref_rows.len - 1)];
            const d = origin.device[row];
            if (d != none) {
                s.lay_dev_mate[d] = theirs;
                s.lay_dev_status[d] = status;
            }
        }
        for (ref_rows, 0..) |row, k| {
            s.ref_dev_mate[row] = origin.device[lay_rows[@min(k, lay_rows.len - 1)]];
            s.ref_dev_status[row] = status;
        }
    }
    for (traced.layout_net_origin.items) |given| for (origin.netsOf(given)) |e| {
        s.lay_net_status[e] = .unpaired;
    };
    for (0..ref_nets) |n| {
        const row = traced.reference_net_origin.items[n];
        s.ref_net_status[row] = .unpaired;
        const mate = traced.reference_mate.items[ref_devices + n];
        if (mate == lvs.compare.unpaired) continue;
        assert(mate >= lay_devices);
        const given = traced.layout_net_origin.items[mate - lay_devices];
        const theirs = origin.netsOf(given);
        s.ref_net_status[row] = .match;
        if (theirs.len > 0) s.ref_net_mate[row] = theirs[0];
        for (theirs) |e| {
            s.lay_net_mate[e] = row;
            s.lay_net_status[e] = .match;
        }
    }
    out.* = s.pairs();
}

// ---- private ----

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
