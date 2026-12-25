//! Devices a deck takes out of the comparison by name, as an open or as a
//! short (`lvs filter`, report id L27; Calibre's `LVS FILTER ... OPEN` and
//! `... SHORT`), and which nets reach a pad through conducting devices,
//! what `lvs filter_unused` options `k` and `p` read. In: one side's
//! graph and the deck's rows. Out: the graph rewritten in place and the
//! rows kept; or a per-net table.
//!
//! A short joins a device's conducting pins: a transistor's source and
//! drain, a resistor's, inductor's or diode's two ends, a capacitor's two
//! plates, a bipolar's emitter and collector. The joined net is the lowest
//! of its nets, with the first name among them; ports stay ports.
//!
//! Contents:
//! - `pub fn conducts(kind: DeviceKind, role: TerminalRole) bool`
//! - `pub fn padReachInto(gpa: Allocator, g: *const Graph, pad: []const bool, out: []bool) Allocator.Error!void`
//! - `pub fn filterDevices(gpa: Allocator, g: *Graph, controls: *const LvsControls, layout: bool, kept: *std.ArrayList(u32)) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const deck = @import("ingest").deck;
const DeviceKind = deck.DeviceKind;
const LvsControls = deck.LvsControls;
const LvsFilter = deck.LvsFilter;
const TerminalRole = @import("../topology/device.zig").TerminalRole;
const isEnd = @import("../topology/ends.zig").isEnd;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const no_net = graph.no_net;
const retainDevices = @import("retain.zig").retainDevices;

/// Whether a terminal of `role` on a device of `kind` carries direct
/// current through the device: a channel end, a passive's or diode's end
/// (never a capacitor's plate), an emitter or collector.
pub fn conducts(kind: DeviceKind, role: TerminalRole) bool {
    return switch (kind) {
        .mos => role == .source or role == .drain,
        .bjt => role == .emitter or role == .collector,
        .resistor, .inductor, .diode => isEnd(kind, role),
        .capacitor, .cell => false,
    };
}

/// Per net of `g`, into `out`: whether it reaches a `pad` net through
/// conducting terminals (`conducts`). A net is its own path.
pub fn padReachInto(gpa: Allocator, g: *const Graph, pad: []const bool, out: []bool) Allocator.Error!void {
    const nets = g.netCount();
    assert(pad.len == nets and out.len == nets);
    const root = try gpa.alloc(u32, nets);
    defer gpa.free(root);
    for (root, 0..) |*r, n| r.* = @intCast(n);
    for (0..g.deviceCount()) |d| {
        const t = g.terminalsOf(@intCast(d));
        var first: u32 = no_net;
        for (t.nets, t.roles) |n, role| {
            if (n == no_net or !conducts(g.device_kind.items[d], role)) continue;
            if (first == no_net) first = n else graph.join(root, first, n);
        }
    }
    @memset(out, false);
    for (pad, 0..) |p, n| if (p) {
        out[graph.find(root, @intCast(n))] = true;
    };
    for (out, 0..) |*o, n| o.* = out[graph.find(root, @intCast(n))];
    assert(nets == 0 or root[0] == 0);
}

/// Applies the deck's `lvs filter` rows for this side (`layout`, or the
/// reference) to `g`: each device a row's target covers goes, a short's
/// conducting pins joined first. The most specific row wins. Returns
/// whether anything went; then `kept` holds the rows kept, ascending.
pub fn filterDevices(gpa: Allocator, g: *Graph, controls: *const LvsControls, layout: bool, kept: *std.ArrayList(u32)) Allocator.Error!bool {
    kept.clearRetainingCapacity();
    if (controls.filter.len == 0) return false;
    const nets = g.netCount();
    const root = try gpa.alloc(u32, nets);
    defer gpa.free(root);
    for (root, 0..) |*r, n| r.* = @intCast(n);
    var shorts = false;
    for (0..g.deviceCount()) |di| {
        const d: u32 = @intCast(di);
        const kind = g.device_kind.items[d];
        const row = rowFor(controls.filter, kind, g.device_model.items[d], layout) orelse {
            try kept.append(gpa, d);
            continue;
        };
        if (row.as == .open) continue;
        const t = g.terminalsOf(d);
        var first: u32 = no_net;
        for (t.nets, t.roles) |n, role| {
            const pin = conducts(kind, role) or (kind == .capacitor and isEnd(kind, role));
            if (n == no_net or !pin) continue;
            if (first == no_net) first = n else if (graph.find(root, n) != graph.find(root, first)) {
                graph.join(root, first, n);
                shorts = true;
            }
        }
    }
    if (kept.items.len == g.deviceCount()) return false;
    if (shorts) try joinNets(gpa, g, root);
    try retainDevices(gpa, g, kept.items);
    assert(g.deviceCount() == kept.items.len);
    return true;
}

// ---- private ----

/// The most specific filter row covering a device on this side.
fn rowFor(rows: []const LvsFilter, kind: DeviceKind, model: StrId, layout: bool) ?*const LvsFilter {
    var best: ?*const LvsFilter = null;
    for (rows) |*row| {
        if (!row.sides.has(layout) or !row.target.covers(kind, model)) continue;
        if (best == null or row.target.rank() > best.?.target.rank()) best = row;
    }
    return best;
}

/// Rewrites `g`'s nets to their `root`s (each the lowest of its set):
/// survivors keep their order, origins and ports; a root with no name
/// takes the first name among its set.
fn joinNets(gpa: Allocator, g: *Graph, root: []u32) Allocator.Error!void {
    const nets = g.netCount();
    const new_net = try gpa.alloc(u32, nets);
    defer gpa.free(new_net);
    var next: u32 = 0;
    for (new_net, 0..) |*slot, n| {
        const r = graph.find(root, @intCast(n));
        if (r == n) {
            slot.* = next;
            next += 1;
        } else {
            slot.* = new_net[r];
            if (g.net_name.items[r] == null) g.net_name.items[r] = g.net_name.items[n];
        }
    }
    var kept: usize = 0;
    for (0..nets) |n| if (graph.find(root, @intCast(n)) == n) {
        g.net_name.items[kept] = g.net_name.items[n];
        if (g.net_origin.items.len == nets) g.net_origin.items[kept] = g.net_origin.items[n];
        kept += 1;
    };
    assert(kept == next);
    g.net_name.shrinkRetainingCapacity(kept);
    if (g.net_origin.items.len == nets) g.net_origin.shrinkRetainingCapacity(kept);
    for (g.terminal_net.items) |*n| {
        if (n.* < nets) n.* = new_net[n.*];
    }
    for (g.port_net.items) |*n| n.* = new_net[n.*];
    std.mem.sortUnstable(u32, g.port_net.items, {}, std.sort.asc(u32));
    var ports: usize = 0;
    for (g.port_net.items) |n| {
        if (ports > 0 and g.port_net.items[ports - 1] == n) continue;
        g.port_net.items[ports] = n;
        ports += 1;
    }
    g.port_net.shrinkRetainingCapacity(ports);
    try graph.transposeInto(gpa, g, next);
}
