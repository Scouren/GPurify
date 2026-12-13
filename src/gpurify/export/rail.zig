//! The supply grid ERC solves (catalog ERC-E8), written as a SPICE deck a
//! third-party rail-analysis tool or any SPICE simulator reads (P39). In:
//! the `PowerGrid` (its taps, resistors, pads, series feeds and loads) and
//! a name per layout net. Out: the deck: a comment per node naming its
//! net, position and layer; an `R` card per resistor; a `V` card per pad;
//! a `V` and an `R` card per feed behind a series resistance; an `I` card
//! per loaded node; `.op` and `.end`. New.
//!
//! Node `n<i>` is the grid's node `i`; a feed's source side is `f<k>`.
//! Volts, amperes and ohms, each in the shortest digits that read back,
//! so a simulator's operating point is the grid's own: GPurify's solve of
//! the same grid is its oracle, and ngspice's `.op` on this deck its
//! check. A load draws current out of its node into ground, a negative
//! one injects it.
//!
//! Contents:
//! - `pub fn writeSpice(w: *std.Io.Writer, grid: *const PowerGrid, net_name: []const ?[]const u8, dbu_per_um: i64) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const PowerGrid = @import("check").erc.power_grid.PowerGrid;

/// `grid` as a SPICE deck (module doc); `net_name` one per layout net
/// (null: unlabelled, written `net <id>`), positions in µm at
/// `dbu_per_um`.
pub fn writeSpice(w: *Writer, grid: *const PowerGrid, net_name: []const ?[]const u8, dbu_per_um: i64) Writer.Error!void {
    assert(dbu_per_um > 0);
    assert(grid.source_node.items.len == grid.source_voltage.items.len);
    try w.print("* gpurify supply grid: {d} nodes, {d} resistors, {d} pads, {d} series feeds\n", .{ grid.nodeCount(), grid.edgeCount(), grid.source_node.items.len, grid.tie_node.items.len });
    const um: f64 = @floatFromInt(dbu_per_um);
    for (grid.node_net.items, grid.node_at.items, grid.node_layer.items, 0..) |net, at, layer, i| {
        const n = @backingInt(net);
        try w.print("* n{d} ", .{i});
        if (n < net_name.len and net_name[n] != null) try w.writeAll(net_name[n].?) else try w.print("net {d}", .{n});
        try w.print(" at {d} {d} um layer {d}\n", .{ @as(f64, @floatFromInt(at.x)) / um, @as(f64, @floatFromInt(at.y)) / um, @backingInt(layer) });
    }
    for (grid.edge_from.items, grid.edge_to.items, grid.edge_resistance.items, 0..) |a, b, r, e| {
        assert(a < grid.nodeCount() and b < grid.nodeCount());
        try w.print("R{d} n{d} n{d} {e}\n", .{ e + 1, a, b, r.raw });
    }
    for (grid.source_node.items, grid.source_voltage.items, 0..) |node, mv, s| try w.print("V{d} n{d} 0 {e}\n", .{ s + 1, node, mv.raw / 1000.0 });
    for (grid.tie_node.items, grid.tie_voltage.items, grid.tie_resistance.items, 0..) |node, mv, r, k| {
        try w.print("VF{d} f{d} 0 {e}\n", .{ k + 1, k + 1, mv.raw / 1000.0 });
        try w.print("RF{d} f{d} n{d} {e}\n", .{ k + 1, k + 1, node, r.raw });
    }
    for (grid.node_load.items, 0..) |ua, i| if (ua.raw != 0) try w.print("I{d} n{d} 0 {e}\n", .{ i + 1, i, ua.raw * 1e-6 });
    try w.writeAll(".op\n.end\n");
}
