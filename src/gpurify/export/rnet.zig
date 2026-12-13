//! SPEF's reduced nets (P32, IEEE 1481 `*R_NET`): a net a timing tool reads
//! as a pi model seen from its driver and one Elmore delay per load. In:
//! the nominal network, each net's port node, the extracted circuit
//! (`subckt_build.buildInto`) whose device terminals are the loads. Out: a
//! table of the nets that reduce, which `spef.writeSpefReduced` writes in
//! place of their `*D_NET`. New.
//!
//! A net is reduced when it is named, has its port node, carries at least
//! one device terminal (OpenSTA's reader refuses an `*R_NET` with no
//! `*RC` load), holds no coupling (a pi model has none) and has a pi model
//! (extract/pi_model.zig: no inductance, no path to ground, every node
//! reached by resistance, a realizable model). Any other net stays a
//! `*D_NET`, every element written. The driver is the net's port, the
//! only pin GPurify knows the direction of no better than any other;
//! `*CELL` then names no library cell and reads `PORT`. Each load is a
//! device terminal, `<device>:<pin>` (subckt.writePin), its delay the
//! Elmore delay from the port to the terminal's node.
//!
//! ```text
//! *R_NET A 1.234567
//! *DRIVER A
//! *CELL PORT
//! *C2_R1_C1 0.2 35.1 1.03
//! *LOADS
//! *RC M0:g 0.000021
//! *END
//! ```
//!
//! Values: the total in fixed six decimals as `*D_NET`'s, the pi model in
//! fF and Ω and the delays in ns (`*T_UNIT 1 NS`), each in the shortest
//! digits that read back.
//!
//! Contents:
//! - `pub const Reduced = struct`, `deinit`, `find`, `loadsOf`
//! - `pub const Writing = struct { table, subckt }`
//! - `pub fn reducedInto(gpa: Allocator, network: *const ParasiticNetwork, pin_node: []const NodeId, s: *const Subckt, out: *Reduced) Allocator.Error!void`
//! - `pub fn writeBlock(w: *std.Io.Writer, r: Writing, row: usize, ports: *const PortTable, strings: *const StrTable, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const geom = @import("geom");
const float = geom.float;
const StrTable = geom.StrTable;
const PortTable = @import("check").topology.PortTable;
const extract = @import("extract");
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const pi_model = extract.pi_model;
const header = @import("header.zig");
const Error = header.Error;
const Diagnostic = header.Diagnostic;
const net = @import("network.zig");
const subckt = @import("subckt.zig");
const Subckt = subckt.Subckt;

/// The nets written as `*R_NET`, ascending, each with its pi model and its
/// loads (CSR `load_start`, one longer than `net`).
pub const Reduced = struct {
    net: std.ArrayList(u32) = .empty,
    pi: std.ArrayList(pi_model.Pi) = .empty,
    load_start: std.ArrayList(u32) = .empty,
    /// The load's device, a row of the `Subckt`.
    load_device: std.ArrayList(u32) = .empty,
    /// The terminal's position on the device's card.
    load_position: std.ArrayList(u32) = .empty,
    load_elmore_fs: std.ArrayList(f64) = .empty,

    pub fn deinit(r: *Reduced, gpa: Allocator) void {
        inline for (@typeInfo(Reduced).@"struct".field_names) |f| @field(r, f).deinit(gpa);
    }

    /// The row of net `id`, if it is reduced.
    pub fn find(r: *const Reduced, id: u32) ?usize {
        return std.sort.binarySearch(u32, r.net.items, id, struct {
            fn order(a: u32, b: u32) std.math.Order {
                return std.math.order(a, b);
            }
        }.order);
    }

    /// Row `row`'s loads: their devices, positions and delays.
    pub fn loadsOf(r: *const Reduced, row: usize) struct { device: []const u32, position: []const u32, elmore_fs: []const f64 } {
        const from = r.load_start.items[row];
        const to = r.load_start.items[row + 1];
        return .{ .device = r.load_device.items[from..to], .position = r.load_position.items[from..to], .elmore_fs = r.load_elmore_fs.items[from..to] };
    }
};

/// A table and the circuit whose devices name its loads.
pub const Writing = struct { table: *const Reduced, subckt: *const Subckt };

/// Fills `out` (cleared) with every net of `network` that reduces (module
/// doc), loads in device then card order. `pin_node` is one per net,
/// `.ground` for none; `s` holds `network`'s device terminals.
pub fn reducedInto(gpa: Allocator, network: *const ParasiticNetwork, pin_node: []const NodeId, s: *const Subckt, out: *Reduced) Allocator.Error!void {
    inline for (@typeInfo(Reduced).@"struct".field_names) |f| @field(out, f).clearRetainingCapacity();
    try out.load_start.append(gpa, 0);
    const nets = network.node_net.items;
    // Every terminal on a node, as `net << 40 | device << 8 | position`.
    var terminals: std.ArrayList(u64) = .empty;
    defer terminals.deinit(gpa);
    for (0..s.deviceCount()) |d| {
        const t = s.terminalsOf(d);
        assert(t.nodes.len < 256 and d < 1 << 32);
        for (t.nodes, 0..) |node, position| if (node != .ground) {
            try terminals.append(gpa, @as(u64, nets[@backingInt(node)]) << 40 | @as(u64, d) << 8 | position);
        };
    }
    std.mem.sortUnstable(u64, terminals.items, {}, std.sort.asc(u64));
    const coupled = try gpa.alloc(bool, pin_node.len);
    defer gpa.free(coupled);
    @memset(coupled, false);
    for (network.kind.items, network.from.items, network.to.items) |kind, from, to| if (kind == .coupling_cap) {
        for ([2]NodeId{ from, to }) |end| if (end != .ground and nets[@backingInt(end)] < coupled.len) {
            coupled[nets[@backingInt(end)]] = true;
        };
    };
    var start: usize = 0;
    while (start < terminals.items.len) {
        const id: u32 = @intCast(terminals.items[start] >> 40);
        var end = start + 1;
        while (end < terminals.items.len and terminals.items[end] >> 40 == id) end += 1;
        defer start = end;
        if (id >= pin_node.len or pin_node[id] == .ground or coupled[id]) continue;
        const port = pin_node[id];
        const pi = pi_model.piOf(gpa, network, port) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Inductive, error.DcPath, error.Floating, error.Unrealizable => continue,
        };
        const mark = out.load_device.items.len;
        const kept = for (terminals.items[start..end]) |key| {
            const d: u32 = @intCast(key >> 8 & 0xffff_ffff);
            const position: u32 = @intCast(key & 0xff);
            const node = s.terminalsOf(d).nodes[position];
            const delay = pi_model.elmoreFs(gpa, network, port, node) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Inductive, error.DcPath, error.Floating, error.Unrealizable => break false,
            };
            try out.load_device.append(gpa, d);
            try out.load_position.append(gpa, position);
            try out.load_elmore_fs.append(gpa, delay);
        } else true;
        if (!kept) {
            out.load_device.shrinkRetainingCapacity(mark);
            out.load_position.shrinkRetainingCapacity(mark);
            out.load_elmore_fs.shrinkRetainingCapacity(mark);
            continue;
        }
        try out.net.append(gpa, id);
        try out.pi.append(gpa, pi);
        try out.load_start.append(gpa, @intCast(out.load_device.items.len));
    }
    assert(out.load_start.items.len == out.net.items.len + 1);
}

/// Row `row`'s `*R_NET` block through its `*END` and a blank line.
/// `Unrepresentable`: a device name a SPEF pin name cannot hold.
pub fn writeBlock(w: *Writer, r: Writing, row: usize, ports: *const PortTable, strings: *const StrTable, diag: *Diagnostic) Error!void {
    const id = r.table.net.items[row];
    const pi = r.table.pi.items[row];
    try w.writeAll("*R_NET ");
    try net.writeNetName(w, id, ports, strings, diag);
    try w.writeByte(' ');
    try float.fixed6(w, pi.total_ff);
    try w.writeAll("\n*DRIVER ");
    try net.writeNetName(w, id, ports, strings, diag);
    try w.writeAll("\n*CELL PORT\n*C2_R1_C1 ");
    for ([3]f64{ pi.near_ff, pi.res_ohm, pi.far_ff }, 0..) |v, k| {
        if (k > 0) try w.writeByte(' ');
        try float.display(w, v);
    }
    try w.writeAll("\n*LOADS\n");
    const loads = r.table.loadsOf(row);
    for (loads.device, loads.position, loads.elmore_fs) |d, position, fs| {
        const name = r.subckt.device_name.items[d];
        if (name.len == 0 or std.mem.findAny(u8, name, " \t\n:*\\") != null) {
            diag.net = id;
            diag.what = "a device whose name a SPEF pin name cannot hold";
            return error.Unrepresentable;
        }
        try w.print("*RC {s}:", .{name});
        try subckt.writePin(w, r.subckt.device_kind.items[d], position);
        try w.writeByte(' ');
        try float.display(w, fs * 1e-6);
        try w.writeByte('\n');
    }
    try w.writeAll("*END\n\n");
}
