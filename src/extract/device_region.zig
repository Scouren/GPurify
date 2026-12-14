//! Device-region (MEOL) capacitance (catalog PEX-011): the capacitance
//! inside a transistor's footprint its SPICE model leaves to extraction,
//! from the gate to the source and drain contacts and to the diffusion
//! beside it. In: the network, the MOS devices as plain columns (check's
//! `DeviceTable` rows whose model a `pex_device` line names and whose width
//! is measured, filled by the engine), and the `pex_device` lines. Out: a
//! coupling from the gate net's first node to the source net's and to the
//! drain net's. Ported from crates/extract/src/device_region.rs.
//!
//! Each side of a gate gets `(gate_contact + gate_diffusion) · W`: a finger
//! has one source and one drain side of its width, so however the width is
//! split into fingers each net totals `W` of sides. StarRC and Quantus
//! extract these from the foundry's cross-section; no open PDK publishes
//! one, so the deck states the coefficients. A side on the gate's own net
//! adds nothing.
//!
//! The gate's resistance (report P13): a model with a `gate_sheet` gives
//! each gate a node inside the device, on the gate's net, which the card's
//! gate sits on, joined to the region the gate touches by the distributed
//! gate's resistance at its contacts' positions (`gateSquares`). The
//! network records each such node in its inner rows. Not modelled:
//! trench-contact resistance.
//!
//! Contents:
//! - `pub const Mos = struct { model, width, gate, source, drain }`
//! - `pub const Gates = struct { device, model, node, squares }`
//! - `pub fn addInto(gpa: Allocator, network: *ParasiticNetwork, devices: Mos, models: []const DeviceParasitics, grid: Grid) Allocator.Error!void`
//! - `pub fn gateSquares(width: f64, length: f64, contacts: []f64) f64`
//! - `pub fn gatesInto(gpa: Allocator, network: *ParasiticNetwork, gates: Gates, models: []const DeviceParasitics) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const DeviceParasitics = ingest.deck.DeviceParasitics;
const none = @import("stack.zig").none;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;

/// The MOS devices, one row each, as parallel columns.
pub const Mos = struct {
    /// The row of `models` (the `pex_device` line) naming the device's model.
    model: []const u32,
    /// The measured gate width.
    width: []const Dbu,
    /// Each terminal's net, `none` for a terminal the device lacks.
    gate: []const u32,
    source: []const u32,
    drain: []const u32,
};

/// The gates whose resistance the network takes (report P13), one row
/// each, as parallel columns.
pub const Gates = struct {
    /// The device's row in the engine's device table, ascending.
    device: []const u32,
    /// The row of `models` naming the device's model.
    model: []const u32,
    /// The node of the region the gate terminal touches.
    node: []const NodeId,
    /// The gate's effective squares (`gateSquares`).
    squares: []const f64,
};

/// Appends every device's region capacitances, then restores canonical
/// order. A device whose gate net has no node, or a side whose net has
/// none, adds nothing; nor does a value that is not positive.
pub fn addInto(gpa: Allocator, network: *ParasiticNetwork, devices: Mos, models: []const DeviceParasitics, grid: Grid) Allocator.Error!void {
    const n = devices.model.len;
    assert(devices.width.len == n and devices.gate.len == n and devices.source.len == n and devices.drain.len == n);
    if (n == 0) return;
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    for (devices.model, devices.width, devices.gate, devices.source, devices.drain) |model, width, gate, source, drain| {
        const m = models[model];
        const ff = (m.gate_contact_af_um + m.gate_diffusion_af_um) * (@as(f64, @floatFromInt(width)) / per_um) / 1000.0;
        if (!(ff > 0.0)) continue;
        const gate_node = if (gate == none) continue else network.firstNode(gate) orelse continue;
        for ([2]u32{ source, drain }) |side| {
            if (side == none or side == gate) continue;
            const node = network.firstNode(side) orelse continue;
            try network.push(gpa, gate_node, node, .coupling_cap, ff);
        }
    }
    try network.sortCanonical(gpa);
}

/// A distributed gate's effective squares (report P13): the finger of
/// width `width` and length `length` fed at `contacts`, each a position
/// along its width from one end, clipped to the finger, all at one
/// potential. The finger is an RC line under uniform channel capacitance;
/// at low frequency it reads as one resistance in series with its whole
/// capacitance: a stretch of length `s` between two contacts gives
/// `s/(12·length)` squares, an end stretch fed from one side
/// `s/(3·length)` (Razavi, Yan and Lee, "Impact of distributed gate
/// resistance on the performance of MOS devices", IEEE TCAS-I 41(11),
/// 1994), and the stretches, each charging its own share of the
/// capacitance, combine weighted by that share squared, `(s/width)²`. No
/// contact on the finger is fed from one end: `width/(3·length)`. Sorts
/// `contacts` in place.
pub fn gateSquares(width: f64, length: f64, contacts: []f64) f64 {
    assert(width > 0.0 and length > 0.0);
    if (contacts.len == 0) return width / (3.0 * length);
    for (contacts) |*c| c.* = std.math.clamp(c.*, 0.0, width);
    std.mem.sortUnstable(f64, contacts, {}, std.sort.asc(f64));
    // Σ s³ over the stretches, an end one at 4 times an inner one's
    // weight (1/3 against 1/12).
    const first = contacts[0];
    const last = width - contacts[contacts.len - 1];
    var cubes: f64 = 4.0 * (first * first * first + last * last * last);
    for (contacts[0 .. contacts.len - 1], contacts[1..]) |a, b| cubes += (b - a) * (b - a) * (b - a);
    const squares = cubes / (12.0 * length * width * width);
    assert(squares >= 0.0 and squares <= width / (3.0 * length) * (1.0 + 1e-12));
    return squares;
}

/// Gives each gate of `gates` a node inside its device, on the gate's net
/// at the end of that net's run, joined to the region node by the
/// model's `gate_sheet` times its squares, and records it in the
/// network's inner rows; then restores canonical order. Nodes after an
/// inserted one move up, every element and row with them. A gate with no
/// region node, or whose resistance is not positive and finite, keeps its
/// terminal on the region. The network must hold no inner rows yet.
pub fn gatesInto(gpa: Allocator, network: *ParasiticNetwork, gates: Gates, models: []const DeviceParasitics) Allocator.Error!void {
    const rows = gates.device.len;
    assert(gates.model.len == rows and gates.node.len == rows and gates.squares.len == rows);
    assert(network.inner_node.items.len == 0);
    const nodes = network.nodeCount();
    const ohms = try gpa.alloc(f64, rows);
    defer gpa.free(ohms);
    // Each node's last node of its net's run, and how many device nodes
    // go in after it.
    const end = try gpa.alloc(u32, nodes);
    defer gpa.free(end);
    const after = try gpa.alloc(u32, nodes);
    defer gpa.free(after);
    @memset(after, 0);
    const net_of = network.node_net.items;
    var i: usize = nodes;
    while (i > 0) : (i -= 1) {
        const at = i - 1;
        end[at] = if (at + 1 < nodes and net_of[at + 1] == net_of[at]) end[at + 1] else @intCast(at);
    }
    var added: usize = 0;
    for (gates.model, gates.node, gates.squares, ohms, 0..) |model, node, squares, *r, row| {
        if (row > 0) assert(gates.device[row - 1] < gates.device[row]);
        r.* = models[model].gate_sheet_ohm * squares;
        if (node == .ground or !(r.* > 0.0 and std.math.isFinite(r.*))) {
            r.* = 0.0;
            continue;
        }
        after[end[@backingInt(node)]] += 1;
        added += 1;
    }
    if (added == 0) return;
    // Every allocation before the first node moves.
    try network.from.ensureUnusedCapacity(gpa, added);
    try network.to.ensureUnusedCapacity(gpa, added);
    try network.kind.ensureUnusedCapacity(gpa, added);
    try network.value.ensureUnusedCapacity(gpa, added);
    try network.inner_device.ensureUnusedCapacity(gpa, added);
    try network.inner_terminal.ensureUnusedCapacity(gpa, added);
    try network.inner_node.ensureUnusedCapacity(gpa, added);

    // Each old node's new row, and the first free slot after each run.
    const moved = try gpa.alloc(u32, nodes);
    defer gpa.free(moved);
    const slot = try gpa.alloc(u32, nodes);
    defer gpa.free(slot);
    var node_net: std.ArrayList(u32) = .empty;
    errdefer node_net.deinit(gpa);
    var node_layer: std.ArrayList(LayerId) = .empty;
    errdefer node_layer.deinit(gpa);
    try node_net.ensureTotalCapacity(gpa, nodes + added);
    try node_layer.ensureTotalCapacity(gpa, nodes + added);
    for (net_of, network.node_layer.items, after, moved, slot) |net, layer, extra, *m, *s| {
        m.* = @intCast(node_net.items.len);
        node_net.appendAssumeCapacity(net);
        node_layer.appendAssumeCapacity(layer);
        s.* = @intCast(node_net.items.len);
        node_net.appendNTimesAssumeCapacity(net, extra);
        node_layer.appendNTimesAssumeCapacity(layer, extra);
    }
    for (network.from.items, network.to.items) |*from, *to| {
        from.* = .at(moved[@backingInt(from.*)]);
        if (to.* != .ground) to.* = .at(moved[@backingInt(to.*)]);
    }
    for (gates.device, gates.node, ohms) |device, node, r| {
        if (r == 0.0) continue;
        const run_end = end[@backingInt(node)];
        const inner: NodeId = .at(slot[run_end]);
        slot[run_end] += 1;
        // The device node takes the gate region's layer.
        node_layer.items[@backingInt(inner)] = network.node_layer.items[@backingInt(node)];
        network.from.appendAssumeCapacity(.at(moved[@backingInt(node)]));
        network.to.appendAssumeCapacity(inner);
        network.kind.appendAssumeCapacity(.resistance);
        network.value.appendAssumeCapacity(r);
        network.inner_device.appendAssumeCapacity(device);
        network.inner_terminal.appendAssumeCapacity(.gate);
        network.inner_node.appendAssumeCapacity(inner);
    }
    network.node_net.deinit(gpa);
    network.node_layer.deinit(gpa);
    network.node_net = node_net;
    network.node_layer = node_layer;
    assert(network.nodeCount() == nodes + added and network.inner_node.items.len == added);
    try network.sortCanonical(gpa);
}

// ---- tests ----

test "each side of a gate gets the coefficients times its width" {
    // Oracle: the module's definition, hand-derived: 0.3 + 0.2 aF/µm over a
    // 2 µm gate is 1 aF = 0.001 fF on each side off the gate's net; a
    // device whose drain is its gate net gets its source side only.
    const gpa = std.testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 0, 0, 1, 2 });
    try n.node_layer.appendNTimes(gpa, @fromBackingInt(0), 4);
    const models = [_]DeviceParasitics{.{ .model = "nfet", .gate_contact_af_um = 0.3, .gate_diffusion_af_um = 0.2 }};
    try addInto(gpa, &n, .{ .model = &.{ 0, 0 }, .width = &.{ 2_000, 2_000 }, .gate = &.{ 0, 0 }, .source = &.{ 1, 2 }, .drain = &.{ 2, 0 } }, &models, .{ .dbu_per_um = 1000 });
    try std.testing.expectEqualSlices(NodeId, &.{ .at(0), .at(0), .at(0) }, n.from.items);
    try std.testing.expectEqualSlices(NodeId, &.{ .at(2), .at(3), .at(3) }, n.to.items);
    for (n.value.items) |v| try std.testing.expectApproxEqAbs(0.001, v, 1e-15);
}

test "gateSquares: one end W/(3L), both ends W/(12L), the middle as both ends" {
    // Oracle: the distributed gate's closed forms (Razavi, Yan and Lee,
    // IEEE TCAS-I 41(11), 1994): fed at one end W/(3L); at both ends, or
    // at its middle (two halves each fed from one end, each charging half
    // the gate: 2 · (W/2)/(3L) · (1/2)² = W/(12L)), W/(12L). A contact
    // past an end counts at that end; none is fed from one end.
    const w = 1000.0;
    const l = 150.0;
    var one = [_]f64{-200.0};
    var both = [_]f64{ 1300.0, -50.0 };
    var middle = [_]f64{500.0};
    try std.testing.expectApproxEqRel(w / (3.0 * l), gateSquares(w, l, &one), 1e-15);
    try std.testing.expectApproxEqRel(w / (12.0 * l), gateSquares(w, l, &both), 1e-15);
    try std.testing.expectApproxEqRel(w / (12.0 * l), gateSquares(w, l, &middle), 1e-15);
    try std.testing.expectApproxEqRel(w / (3.0 * l), gateSquares(w, l, &[_]f64{}), 1e-15);
}

test "gatesInto puts each gate's node at the end of its net's run and moves the later nodes up" {
    // Oracle: a hand count. Net 0 has nodes 0 and 1 (R 4 between them),
    // net 1 node 2 (C 2 to ground, coupling 3 to node 1). Device 4's gate
    // touches node 1 at 2 squares of 5 Ω: a node 2 on net 0, R 10 from
    // node 1, and net 1's node moves to 3. Device 7's gate, at 0 squares,
    // gets none and keeps its terminal on its region.
    const gpa = std.testing.allocator;
    var n: ParasiticNetwork = .empty;
    defer n.deinit(gpa);
    try n.node_net.appendSlice(gpa, &.{ 0, 0, 1 });
    try n.node_layer.appendSlice(gpa, &.{ @fromBackingInt(1), @fromBackingInt(2), @fromBackingInt(1) });
    try n.push(gpa, .at(0), .at(1), .resistance, 4.0);
    try n.push(gpa, .at(1), .at(2), .coupling_cap, 3.0);
    try n.push(gpa, .at(2), .ground, .ground_cap, 2.0);
    try n.sortCanonical(gpa);
    const models = [_]DeviceParasitics{.{ .model = "nfet", .gate_sheet_ohm = 5.0 }};
    try gatesInto(gpa, &n, .{ .device = &.{ 4, 7 }, .model = &.{ 0, 0 }, .node = &.{ .at(1), .at(2) }, .squares = &.{ 2.0, 0.0 } }, &models);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 0, 1 }, n.node_net.items);
    try std.testing.expectEqual(@as(LayerId, @fromBackingInt(2)), n.node_layer.items[2]);
    try std.testing.expectEqualSlices(NodeId, &.{ .at(0), .at(1), .at(1), .at(3) }, n.from.items);
    try std.testing.expectEqualSlices(NodeId, &.{ .at(1), .at(2), .at(3), .ground }, n.to.items);
    try std.testing.expectEqualSlices(f64, &.{ 4.0, 10.0, 3.0, 2.0 }, n.value.items);
    try std.testing.expectEqual(@as(?NodeId, .at(2)), n.innerNode(4, .gate));
    try std.testing.expectEqual(@as(?NodeId, null), n.innerNode(7, .gate));
    try std.testing.expectEqual(@as(?NodeId, null), n.innerNode(4, .source));
}
