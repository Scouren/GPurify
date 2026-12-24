//! One cell's nets sorted by what a placement can do to them, and the
//! cell's closed nets cut out as a design of their own. In: a cell's
//! extraction cell by cell (`hier_lvs.Circuit`). Out: `Classes` (per net
//! of the cell's extraction its class, per net index its open slot) and
//! a `Part`: the closed nets, the devices with a terminal on one (each
//! other terminal on no net), the labels on them.
//!
//! A net class of a cell is:
//! - `open` when a parent joins it (a pin) or it joins a child's net: it
//!   is part of a net that crosses a cell boundary, traced in trace.zig;
//! - `closed` when it holds a shape or label of the cell's own and is
//!   neither: every polygon and device terminal on it lies in the cell,
//!   so it is one flat net at each placement of the cell, the same there;
//!   a net drawn only on derived layers is closed in a cell whose store
//!   brought in no child shape (every derived figure is the cell's own);
//! - `phantom` when it holds drawn shapes and every one is a child's the
//!   cell's store brought in: it joins nothing of the cell's, so it is the
//!   child's net and the child's own extraction holds it.
//! A net drawn only on derived layers in a cell that brought in child
//! shapes may be either; `classify` says `Derived` and the run goes flat.
//!
//! Six questions:
//! 1. In/out: a circuit → its classes; its extraction and classes → a part.
//! 2. How many: one class per extraction net; one slot per net index
//!    (pass-through nets included); a part as large as the cell's nets.
//! 3. How wide: nets `u32` (`NetId`), slots `u32` with `no_slot`.
//! 4. Access: by net id, in order.
//! 5. Lifetime: the ERC stage's scratch arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Class = enum(u8) { closed, open, phantom }`, `pub const no_slot`
//! - `pub const Classes = struct`, `pub fn classify(arena: Allocator, c: *const Circuit, derived_start: u16) Error!Classes`
//! - `pub const Part = struct`, `pub const Error`
//! - `pub fn closedInto(arena: Allocator, store_rows: u32, ex: *const Extracted, classes: *const Classes, out: *Part) Error!void`
//! - `pub fn copyRow(arena: Allocator, src: *const DeviceTable, d: usize, out: *DeviceTable) Allocator.Error!void`,
//!   `pub fn reverseIndex(arena: Allocator, nets: u32, attach: [][2]u32, out: *DeviceTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const topology = @import("check").topology;
const NetId = topology.net.NetId;
const NetTable = topology.net.NetTable;
const DeviceTable = topology.device.DeviceTable;
const PortTable = topology.port.PortTable;
const Circuit = @import("../hier_lvs/root.zig").Circuit;
const no_net = @import("../hier_lvs/root.zig").no_net;
const Extracted = @import("../extracted.zig").Extracted;

/// What a placement can do to a net class (module doc).
pub const Class = enum(u8) { closed, open, phantom };

/// `Classes.slot` of a net index whose class is not open.
pub const no_slot: u32 = std.math.maxInt(u32);

/// One cell's classes. Lives in the caller's arena.
pub const Classes = struct {
    /// Per net of the cell's extraction, its class's class.
    class: []const Class,
    /// Per net index of the circuit (pass-through nets too), the dense
    /// slot of its class among the cell's open classes, or `no_slot`.
    slot: []const u32,
    /// How many open classes the cell has.
    open_count: u32,
};

/// A cell's closed nets as a design of their own, on the cell's store.
/// Net `k` of the part is the `k`-th closed net of the extraction, in its
/// order (by least polygon); `old` maps back.
pub const Part = struct {
    nets: NetTable = .{},
    devices: DeviceTable = .{},
    ports: PortTable = .{},
    old: []const u32 = &.{},
};

/// `Phantom`: a device of the cell has a terminal on a phantom net, the
/// net of a child the cell never joins, so neither the cell nor the
/// child holds the whole device's nets. `Derived`: a net drawn only on
/// derived layers in a cell that brought in child shapes, which may be
/// the cell's or a child's (module doc).
pub const Error = error{ Phantom, Derived } || Allocator.Error;

/// The classes of `c`'s nets (module doc); `derived_start` is the deck's
/// first derived layer id, every lower id a drawn layer.
pub fn classify(arena: Allocator, c: *const Circuit, derived_start: u16) Error!Classes {
    assert(c.done);
    const n_ext = c.extracted.nets.netCount();
    const n_all = c.netCount();
    assert(n_ext <= n_all);
    const open = try arena.alloc(bool, n_all);
    const own = try arena.alloc(bool, n_all);
    @memset(open, false);
    @memset(own, false);
    for (c.pin.items, 0..) |p, k| if (p) {
        open[c.find(@intCast(k))] = true;
    };
    for (c.joins.items) |j| open[c.find(j.net)] = true;
    for (c.own_net) |net| if (net != no_net) {
        own[c.find(net)] = true;
    };
    for (c.extracted.ports.net.items) |net| own[c.find(@backingInt(net))] = true;
    // Drawn rows past the cell's own are the child shapes it brought in.
    var drawn_rows: u32 = 0;
    for (0..c.store.polyCount()) |row| drawn_rows += @intFromBool(@backingInt(c.store.polyLayer(@fromBackingInt(@intCast(row)))) < derived_start);
    assert(drawn_rows >= c.own_net.len);
    const brought_in = drawn_rows > c.own_net.len;
    const class = try arena.alloc(Class, n_ext);
    for (class, 0..) |*k, net| {
        const root = c.find(@intCast(net));
        k.* = if (open[root]) .open else if (own[root]) .closed else if (!drawn(c, @intCast(net), derived_start)) derived: {
            if (brought_in) return error.Derived;
            break :derived .closed;
        } else .phantom;
    }
    // Dense slots in root order, so a slot follows the class's least net.
    const root_slot = try arena.alloc(u32, n_all);
    @memset(root_slot, no_slot);
    var count: u32 = 0;
    for (0..n_all) |k| if (open[k] and c.find(@intCast(k)) == k) {
        root_slot[k] = count;
        count += 1;
    };
    const slot = try arena.alloc(u32, n_all);
    for (slot, 0..) |*s, k| s.* = root_slot[c.find(@intCast(k))];
    assert(count <= n_all);
    return .{ .class = class, .slot = slot, .open_count = count };
}

/// The closed nets of `ex` (a cell's extraction over a store of
/// `store_rows` rows) cut out into `out`: each other polygon on no net,
/// each device with a closed terminal kept with its other terminals on
/// no net, each label on a closed net kept. `Phantom` (module doc).
pub fn closedInto(arena: Allocator, store_rows: u32, ex: *const Extracted, classes: *const Classes, out: *Part) Error!void {
    const nets = &ex.nets;
    assert(classes.class.len == nets.netCount());
    assert(nets.poly_net.items.len == store_rows);
    const remap = try arena.alloc(NetId, nets.netCount());
    var old: std.ArrayList(u32) = .empty;
    for (classes.class, remap, 0..) |k, *r, net| {
        r.* = if (k == .closed) @fromBackingInt(@as(u32, @intCast(old.items.len))) else .none;
        if (k == .closed) try old.append(arena, @intCast(net));
    }
    out.old = old.items;
    const t = &out.nets;
    try t.poly_net.ensureTotalCapacity(arena, store_rows);
    for (nets.poly_net.items) |net| t.poly_net.appendAssumeCapacity(if (net == .none) .none else remap[@backingInt(net)]);
    try t.net_start.append(arena, 0);
    for (old.items) |net| {
        try t.polys.appendSlice(arena, nets.polysOf(@fromBackingInt(net)));
        try t.net_start.append(arena, @intCast(t.polys.items.len));
        try t.global_only.append(arena, nets.isGlobalOnly(@fromBackingInt(net)));
    }
    assert(t.netCount() == old.items.len);
    try devicesInto(arena, &ex.devices, classes.class, remap, @intCast(old.items.len), &out.devices);
    try portsInto(arena, &ex.ports, remap, &out.ports);
}

/// Device `d` of `src`'s row columns but its terminal nets (appended by
/// the caller first) into `out`.
pub fn copyRow(arena: Allocator, src: *const DeviceTable, d: usize, out: *DeviceTable) Allocator.Error!void {
    try out.kind.append(arena, src.kind.items[d]);
    try out.marker.append(arena, src.marker.items[d]);
    try out.model.append(arena, src.model.items[d]);
    if (d < src.recogniser.items.len) try out.recogniser.append(arena, src.recogniser.items[d]);
    try out.value.append(arena, src.value.items[d]);
    try out.terminal_start.append(arena, @intCast(out.terminal_net.items.len));
    const p = src.paramsOf(@fromBackingInt(@as(u32, @intCast(d))));
    try out.param_name.appendSlice(arena, p.names);
    try out.param_measure.appendSlice(arena, p.measures);
    try out.param_start.append(arena, @intCast(out.param_name.items.len));
    assert(out.terminal_role.items.len == out.terminal_net.items.len);
}

/// `out.net_start` over `nets` nets and `net_device`, each net's devices
/// ascending and once, from `(net, device)` pairs.
pub fn reverseIndex(arena: Allocator, nets: u32, attach: [][2]u32, out: *DeviceTable) Allocator.Error!void {
    std.mem.sortUnstable([2]u32, attach, {}, lessPair);
    try out.net_start.appendNTimes(arena, 0, @as(usize, nets) + 1);
    var prev: ?[2]u32 = null;
    for (attach) |a| {
        assert(a[0] < nets);
        if (prev != null and std.mem.eql(u32, &prev.?, &a)) continue;
        prev = a;
        out.net_start.items[a[0] + 1] += 1;
        try out.net_device.append(arena, @fromBackingInt(a[1]));
    }
    for (1..out.net_start.items.len) |i| out.net_start.items[i] += out.net_start.items[i - 1];
    assert(out.net_start.items[nets] == out.net_device.items.len);
}

// ---- private ----

/// Whether net `net` of `c`'s extraction holds a polygon on a drawn layer.
fn drawn(c: *const Circuit, net: u32, derived_start: u16) bool {
    for (c.extracted.nets.polysOf(@fromBackingInt(net))) |poly| {
        if (@backingInt(c.store.polyLayer(poly)) < derived_start) return true;
    }
    return false;
}

/// Each device with a terminal on a kept net (`remap` not `.none`), its
/// terminals remapped, in the source's order; then the nets' device lists.
fn devicesInto(arena: Allocator, src: *const DeviceTable, class: []const Class, remap: []const NetId, kept_nets: u32, out: *DeviceTable) Error!void {
    try out.terminal_start.append(arena, 0);
    try out.param_start.append(arena, 0);
    var attach: std.ArrayList([2]u32) = .empty;
    for (0..src.len()) |d| {
        const term = src.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
        var kept = false;
        for (term.nets) |net| {
            if (net == .none) continue;
            if (class[@backingInt(net)] == .phantom) return error.Phantom;
            kept = kept or remap[@backingInt(net)] != .none;
        }
        if (!kept) continue;
        const row: u32 = out.len();
        for (term.nets, term.roles) |net, role| {
            const to: NetId = if (net == .none) .none else remap[@backingInt(net)];
            try out.terminal_net.append(arena, to);
            try out.terminal_role.append(arena, role);
            if (to != .none) try attach.append(arena, .{ @backingInt(to), row });
        }
        try copyRow(arena, src, d, out);
    }
    assert(out.terminal_start.items.len == out.len() + 1);
    try reverseIndex(arena, kept_nets, attach.items, out);
}

/// The label rows on kept nets, remapped; `remap` is monotone on kept
/// nets, so both orders survive the filter.
fn portsInto(arena: Allocator, src: *const PortTable, remap: []const NetId, out: *PortTable) Allocator.Error!void {
    for (src.net.items, src.name.items, src.poly.items) |net, name, poly| {
        const to = remap[@backingInt(net)];
        if (to == .none) continue;
        try out.net.append(arena, to);
        try out.name.append(arena, name);
        try out.poly.append(arena, poly);
    }
    for (src.by_name.items, src.by_name_net.items) |name, net| {
        const to = remap[@backingInt(net)];
        if (to == .none) continue;
        try out.by_name.append(arena, name);
        try out.by_name_net.append(arena, to);
    }
    assert(out.by_name.items.len == out.net.items.len);
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
