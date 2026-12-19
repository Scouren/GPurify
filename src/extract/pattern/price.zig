//! The lookup half of the pattern capacitance: pieces → capacitances. In:
//! the `Pieces` geometry cut (pieces.zig) and the tables. Out: one ground
//! capacitance per node and one coupling per pair of nodes, summed over
//! every piece, appended to the network. New for P01.
//!
//! Per piece kind, one plain loop over its columns:
//! - an area piece is the row's `area_cap` over the substrate, or the
//!   pair's plate over the lower conductor it meets;
//! - an edge piece's fringe goes to the conductor under the strip outside
//!   it at the pair's `fringe_down`, else to the substrate at its row's
//!   fringe (the pair's `fringe_under` when a conductor covers the edge),
//!   each scaled by what a lateral neighbour leaves of the isolated
//!   fringe; a covering conductor takes the pair's `fringe_up`; a lateral
//!   neighbour of another net takes half the pair coupling (its own edge
//!   gives the other half);
//! - a crossing corner adds the pair's `corner`.
//! A pair of nodes whose sum is not positive gets no element.
//!
//! Contents:
//! - `pub fn priceInto(gpa: Allocator, pieces: *const Pieces, t: Table, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const table_mod = @import("table.zig");
const Table = table_mod.Table;
const pieces_mod = @import("pieces.zig");
const Pieces = pieces_mod.Pieces;
const ground = pieces_mod.ground;
const self = pieces_mod.self;
const no_pair = pieces_mod.no_pair;
const network_mod = @import("../network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;

/// One contribution: aF from node `near` to node `far` (`ground`, or
/// `self`, which is no element).
const Part = struct { near: u32, far: u32, af: f64 };

/// A part's node pair and its row.
const Key = struct {
    lo: u32,
    hi: u32,
    part: u32,

    fn less(_: void, a: Key, b: Key) bool {
        return a.lo < b.lo or (a.lo == b.lo and a.hi < b.hi);
    }
};

/// Prices every piece and appends the sums to `out`: per node one
/// `ground_cap`, per pair of nodes one `coupling_cap` from the lower node,
/// in ascending (node, far node) order. A table value is aF; an element fF.
pub fn priceInto(gpa: Allocator, pieces: *const Pieces, t: Table, out: *ParasiticNetwork) Allocator.Error!void {
    var parts: std.MultiArrayList(Part) = .empty;
    defer parts.deinit(gpa);
    // Area pieces: plate to the substrate or to the conductor below.
    const area = pieces.area.slice();
    try parts.ensureUnusedCapacity(gpa, area.len);
    for (area.items(.row), area.items(.pair), area.items(.area_um2), area.items(.node), area.items(.other)) |row, pair, um2, node, other| {
        const per = if (pair == no_pair) t.area_af_um2[row] else t.plate_af_um2[pair];
        parts.appendAssumeCapacity(.{ .near = node, .far = other, .af = per * um2 });
    }
    // Edge pieces: up to three parts each.
    const edge = pieces.edge.slice();
    try parts.ensureUnusedCapacity(gpa, 3 * edge.len);
    for (0..edge.len) |i| {
        const e = edge.get(i);
        const lat = table_mod.lateral(t, e.row, e.spacing_nm);
        const isolated = t.fringe_af_um[e.row];
        const kept = if (isolated > 0.0) lat.fringe_af_um / isolated else 1.0;
        const fringe = if (e.below_pair != no_pair) t.down_af_um[e.below_pair] else if (e.above_pair != no_pair) t.under_af_um[e.above_pair] else isolated;
        parts.appendAssumeCapacity(.{ .near = e.node, .far = e.below, .af = fringe * kept * e.length_um });
        if (e.above_pair != no_pair) parts.appendAssumeCapacity(.{ .near = e.node, .far = e.above, .af = t.up_af_um[e.above_pair] * e.length_um });
        if (e.lateral != ground) parts.appendAssumeCapacity(.{ .near = e.node, .far = e.lateral, .af = 0.5 * lat.coupling_af_um * e.length_um });
    }
    const corner = pieces.corner.slice();
    try parts.ensureUnusedCapacity(gpa, 3 * corner.len);
    for (corner.items(.pair), corner.items(.count), corner.items(.upper), corner.items(.lower)) |pair, count, upper, lower| {
        const n: f64 = @floatFromInt(count);
        parts.appendAssumeCapacity(.{ .near = lower, .far = upper, .af = t.corner_af[pair] * n });
        parts.appendAssumeCapacity(.{ .near = upper, .far = ground, .af = t.corner_upper_af[pair] * n });
        parts.appendAssumeCapacity(.{ .near = lower, .far = ground, .af = t.corner_lower_af[pair] * n });
    }
    // Line ends: past their edges' fringe, to the substrate.
    const end = pieces.end.slice();
    try parts.ensureUnusedCapacity(gpa, end.len);
    for (end.items(.row), end.items(.count), end.items(.node)) |row, count, node| {
        parts.appendAssumeCapacity(.{ .near = node, .far = ground, .af = t.end_af[row] * @as(f64, @floatFromInt(count)) });
    }
    try sumInto(gpa, &parts, out);
}

// ---- private ----

/// Sums the parts by node pair (the lower node first; a ground part by its
/// node) in the order they came, a fixed fold, and appends each positive,
/// finite sum.
fn sumInto(gpa: Allocator, parts: *std.MultiArrayList(Part), out: *ParasiticNetwork) Allocator.Error!void {
    const s = parts.slice();
    const n = s.len;
    const keys = try gpa.alloc(Key, n);
    defer gpa.free(keys);
    var kept: usize = 0;
    for (s.items(.near), s.items(.far), 0..) |near, far, i| {
        if (far == self or near == far) continue;
        assert(near != ground and near != self);
        const lo = if (far == ground) near else @min(near, far);
        const hi = if (far == ground) ground else @max(near, far);
        keys[kept] = .{ .lo = lo, .hi = hi, .part = @intCast(i) };
        kept += 1;
    }
    // Stable, so equal keys fold in the order the pieces came.
    std.mem.sort(Key, keys[0..kept], {}, Key.less);
    const af = s.items(.af);
    var at: usize = 0;
    while (at < kept) {
        var end = at;
        var total: f64 = 0.0;
        while (end < kept and keys[end].lo == keys[at].lo and keys[end].hi == keys[at].hi) : (end += 1) total += af[keys[end].part];
        const ff = total / 1000.0;
        if (ff > 0.0 and std.math.isFinite(ff)) {
            const k = keys[at];
            if (k.hi == ground) try out.push(gpa, .at(k.lo), .ground, .ground_cap, ff) else try out.push(gpa, .at(k.lo), .at(k.hi), .coupling_cap, ff);
        }
        at = end;
    }
}

// ---- tests ----

test "parts on one node pair fold into one element and a non-positive sum into none" {
    // Oracle: hand-summed. Node 0's ground parts 100 + 50 aF are 0.15 fF;
    // its couplings to node 2 from either end, 30 + 20 aF, are 0.05 fF from
    // node 0; a same-net part and a pair summing to zero make nothing.
    const gpa = std.testing.allocator;
    var parts: std.MultiArrayList(Part) = .empty;
    defer parts.deinit(gpa);
    for ([_]Part{
        .{ .near = 0, .far = ground, .af = 100 },
        .{ .near = 2, .far = 0, .af = 20 },
        .{ .near = 0, .far = self, .af = 999 },
        .{ .near = 0, .far = ground, .af = 50 },
        .{ .near = 0, .far = 2, .af = 30 },
        .{ .near = 1, .far = 3, .af = 10 },
        .{ .near = 3, .far = 1, .af = -10 },
    }) |p| try parts.append(gpa, p);
    var net: ParasiticNetwork = .empty;
    defer net.deinit(gpa);
    try sumInto(gpa, &parts, &net);
    // Node 0's far nodes ascend: node 2, then the substrate (the largest id).
    try std.testing.expectEqual(2, net.elementCount());
    try std.testing.expectEqual(NodeId.at(2), net.to.items[0]);
    try std.testing.expectApproxEqRel(0.05, net.value.items[0], 1e-12);
    try std.testing.expectEqual(NodeId.ground, net.to.items[1]);
    try std.testing.expectApproxEqRel(0.15, net.value.items[1], 1e-12);
}
