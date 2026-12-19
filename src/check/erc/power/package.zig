//! A solved supply grid posed as an RLC `Circuit` (rlc.zig) in drop
//! coordinates, with its feeds, package and wires (catalog ERC-E11, report
//! E23). In: the grid, its static solution, a `Package` and each node's
//! decap. Out: a `Posed` circuit and the maps the walk's readers need: each
//! grid node's vertex and capacitor, each feed's node, branch and static
//! current, and each node's static package drop.
//!
//! Every feed (a declared feed of ERC-E8, or a rail's default point) is a
//! branch from its node to its target: the reference (the ideal supply,
//! zero drop), or with a package model its net's package plane. The branch
//! is the feed's series resistance (its intent tie, else none) and
//! inductance (the package's per-feed value, else its default). A feed with
//! neither is ideal: its node merges into its target, and its current is
//! Kirchhoff's law at the node (`feedCurrent`). A package model gives each
//! supply net one plane, joined to the reference by `R_pkg` and `L_pkg`,
//! with `C_pkg` from the plane to the reference. A metal edge on a layer
//! the package lists gets that layer's inductance per µm times its length;
//! a via none.
//!
//! The static drop superposes: the static solve holds every feed at its
//! source, and a plane only shifts all of its net's sources by `R_pkg`
//! times the net's DC current, so a node's total drop is its static drop,
//! plus that shift (`Posed.package_drop`), plus the walk's.
//!
//! Contents:
//! - `pub const Package = struct`
//! - `pub const Posed = struct`, `deinit`, `addPulse(p, gpa, node, start, rise, flat, fall, peak) Allocator.Error!void`,
//!   `indexPulses(p, gpa) Allocator.Error!void`
//! - `pub fn poseInto(gpa: Allocator, grid: *const PowerGrid, solution: *const PowerSolution, package: Package, decap_pf: []const f64, out: *Posed, diag: *PowerDiag) (error{UnknownFeed} || Allocator.Error)!void`
//! - `pub fn feedCurrent(p: *const Posed, grid: *const PowerGrid, walk: *const Walk, feed: u32) f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const StrId = geom.StrId;
const grid_ = @import("grid.zig");
const PowerGrid = grid_.PowerGrid;
const PowerSolution = grid_.PowerSolution;
const PowerDiag = grid_.PowerDiag;
const not_a_node = grid_.not_a_node;
const ua_per_mv_ohm = grid_.ua_per_mv_ohm;
const rlc = @import("rlc.zig");
const Circuit = rlc.Circuit;
const Walk = rlc.Walk;

/// What lies between the ideal supply and the layout, and the wires'
/// inductance. Every value at least 0 and finite (the deck's validation).
pub const Package = struct {
    /// Each feed's series inductance, nH, unless named below.
    feed_nh: f64 = 0.0,
    /// Intent feed names and their own inductance, nH; parallel.
    named_feed: []const StrId = &.{},
    named_feed_nh: []const f64 = &.{},
    /// One lumped model per supply net: Ω and nH from the ideal supply to
    /// its plane, pF from the plane to the reference. Both series values
    /// zero: no plane (`package_pf` then has nothing to hang on).
    package_ohms: f64 = 0.0,
    package_nh: f64 = 0.0,
    package_pf: f64 = 0.0,
    /// Layers whose metal edges carry inductance, and pH per µm; parallel.
    wire_layer: []const LayerId = &.{},
    wire_ph_per_um: []const f64 = &.{},
    /// Database units per µm, for edge lengths.
    dbu_per_um: u32 = 1000,
};

/// The posed circuit and its maps. Feeds: the grid's declared feeds in
/// `feed_*` order, then each default pad ascending.
pub const Posed = struct {
    circuit: Circuit = .{},
    /// Per grid node: its vertex (a merged feed's target), and its decap's
    /// capacitor row or `not_a_node`.
    vertex_of_node: std.ArrayList(u32) = .empty,
    cap_of_node: std.ArrayList(u32) = .empty,
    /// Per grid edge, its branch row, `not_a_node` when both ends merged
    /// into one vertex.
    branch_of_edge: std.ArrayList(u32) = .empty,
    /// Per feed: its node, its grid `feed_*` row (`not_a_node` for a
    /// default pad), its branch (`not_a_node` for an ideal one) and its
    /// static current, µA, delivered into the grid.
    feed_node: std.ArrayList(u32) = .empty,
    feed_row: std.ArrayList(u32) = .empty,
    feed_branch: std.ArrayList(u32) = .empty,
    feed_static_ua: std.ArrayList(f64) = .empty,
    /// Per grid node: `R_pkg` times its net's DC current, mV.
    package_drop: std.ArrayList(f64) = .empty,
    /// Per circuit pulse, its grid node; and per feed the pulses at its
    /// node (CSR, built by `indexPulses`), which an ideal feed supplies.
    pulse_node: std.ArrayList(u32) = .empty,
    feed_pulse_start: std.ArrayList(u32) = .empty,
    feed_pulse: std.ArrayList(u32) = .empty,

    pub fn deinit(p: *Posed, gpa: Allocator) void {
        p.circuit.deinit(gpa);
        inline for (@typeInfo(Posed).@"struct".field_names[1..]) |f| @field(p, f).deinit(gpa);
    }

    /// A trapezoid pulse drawn at grid node `node` (rlc.zig `Circuit.pulse`).
    pub fn addPulse(p: *Posed, gpa: Allocator, node: u32, start: f64, rise: f64, flat: f64, fall: f64, peak: f64) Allocator.Error!void {
        try p.circuit.pulse(gpa, p.vertex_of_node.items[node], start, rise, flat, fall, peak);
        try p.pulse_node.append(gpa, node);
        assert(p.pulse_node.items.len == p.circuit.pulse_vertex.items.len);
    }

    /// Lists each feed's pulses, once every pulse is added.
    pub fn indexPulses(p: *Posed, gpa: Allocator) Allocator.Error!void {
        p.feed_pulse_start.clearRetainingCapacity();
        p.feed_pulse.clearRetainingCapacity();
        try p.feed_pulse_start.append(gpa, 0);
        for (p.feed_node.items) |node| {
            for (p.pulse_node.items, 0..) |n, k| if (n == node) try p.feed_pulse.append(gpa, @intCast(k));
            try p.feed_pulse_start.append(gpa, @intCast(p.feed_pulse.items.len));
        }
        assert(p.feed_pulse_start.items.len == p.feed_node.items.len + 1);
    }
};

/// Poses `grid` (solved as `solution`) with `package` and one decap per
/// node, pF. `UnknownFeed` (`diag` the index into `named_feed`) for a name
/// no feed of the grid carries. Asserts the solution and decap fit the grid.
pub fn poseInto(gpa: Allocator, grid: *const PowerGrid, solution: *const PowerSolution, package: Package, decap_pf: []const f64, out: *Posed, diag: *PowerDiag) (error{UnknownFeed} || Allocator.Error)!void {
    const nodes = grid.nodeCount();
    assert(decap_pf.len == nodes and solution.isConsistentWith(grid));
    assert(package.named_feed.len == package.named_feed_nh.len and package.wire_layer.len == package.wire_ph_per_um.len);
    for (package.named_feed, 0..) |name, k| {
        if (std.mem.findScalar(StrId, grid.feed_name.items, name) != null) continue;
        diag.at = @intCast(k);
        return error.UnknownFeed;
    }
    out.circuit.reset();
    inline for (@typeInfo(Posed).@"struct".field_names[1..]) |f| @field(out, f).clearRetainingCapacity();
    try listFeeds(gpa, grid, solution, out);
    const feeds: u32 = @intCast(out.feed_node.items.len);
    const feed_nh = try gpa.alloc(f64, feeds);
    defer gpa.free(feed_nh);
    for (feed_nh, out.feed_row.items) |*nh, row| {
        nh.* = package.feed_nh;
        if (row == not_a_node) continue;
        const k = std.mem.findScalar(StrId, package.named_feed, grid.feed_name.items[row]) orelse continue;
        nh.* = package.named_feed_nh[k];
    }

    // One plane per net that has a feed, first seen first, when the
    // package has a series element.
    const c = &out.circuit;
    const planes = package.package_ohms > 0.0 or package.package_nh > 0.0;
    var plane_net: std.ArrayList(@TypeOf(grid.node_net.items[0])) = .empty;
    defer plane_net.deinit(gpa);
    var plane_vertex: std.ArrayList(u32) = .empty;
    defer plane_vertex.deinit(gpa);
    const target = try gpa.alloc(u32, feeds);
    defer gpa.free(target);
    for (out.feed_node.items, target) |node, *t| {
        t.* = 0;
        if (!planes) continue;
        const net = grid.node_net.items[node];
        const k = std.mem.findScalar(@TypeOf(net), plane_net.items, net) orelse blk: {
            try plane_net.append(gpa, net);
            const v = c.vertex();
            try plane_vertex.append(gpa, v);
            _ = try c.branch(gpa, v, 0, package.package_ohms, package.package_nh);
            if (package.package_pf > 0.0) _ = try c.capacitor(gpa, v, package.package_pf);
            break :blk plane_net.items.len - 1;
        };
        t.* = plane_vertex.items[k];
    }

    // Vertices: an ideal feed's node is its target; every other node its own.
    try out.vertex_of_node.appendNTimes(gpa, not_a_node, nodes);
    for (out.feed_node.items, out.feed_row.items, feed_nh, target) |node, row, nh, t| {
        if (feedOhms(grid, row) == 0.0 and nh == 0.0) out.vertex_of_node.items[node] = t;
    }
    for (out.vertex_of_node.items) |*v| if (v.* == not_a_node) {
        v.* = c.vertex();
    };
    for (out.feed_node.items, out.feed_row.items, feed_nh, target) |node, row, nh, t| {
        const v = out.vertex_of_node.items[node];
        const ohms = feedOhms(grid, row);
        const ideal = ohms == 0.0 and nh == 0.0;
        try out.feed_branch.append(gpa, if (ideal or v == t) not_a_node else try c.branch(gpa, v, t, ohms, nh));
    }
    for (grid.edge_from.items, grid.edge_to.items, grid.edge_resistance.items, grid.edge_layer.items, grid.edge_kind.items, grid.edge_length.items) |a, b, r, layer, kind, length| {
        const va = out.vertex_of_node.items[a];
        const vb = out.vertex_of_node.items[b];
        var nh: f64 = 0.0;
        if (kind == .metal) if (std.mem.findScalar(LayerId, package.wire_layer, layer)) |k| {
            const um = @as(f64, @floatFromInt(length)) / @as(f64, @floatFromInt(package.dbu_per_um));
            nh = package.wire_ph_per_um[k] * um * 1.0e-3;
        };
        try out.branch_of_edge.append(gpa, if (va == vb) not_a_node else try c.branch(gpa, va, vb, r.raw, nh));
    }
    try out.cap_of_node.appendNTimes(gpa, not_a_node, nodes);
    for (decap_pf, out.vertex_of_node.items, out.cap_of_node.items) |pf, v, *row| {
        if (pf > 0.0 and v != 0) row.* = try c.capacitor(gpa, v, pf);
    }

    // Each net's DC current through its plane, and the shift it makes.
    try out.package_drop.appendNTimes(gpa, 0.0, nodes);
    if (planes) for (plane_net.items) |net| {
        var total: f64 = 0.0;
        for (out.feed_node.items, out.feed_static_ua.items) |node, i| {
            if (grid.node_net.items[node] == net) total += i;
        }
        const shift = total * package.package_ohms / ua_per_mv_ohm;
        for (grid.node_net.items, out.package_drop.items) |n, *d| {
            if (n == net) d.* = shift;
        }
    };
    assert(out.feed_branch.items.len == feeds and out.branch_of_edge.items.len == grid.edgeCount());
}

/// Feed `feed`'s current into the grid at the walk's time, µA, the
/// dynamic part alone (add `feed_static_ua` for the total): its branch's,
/// or for an ideal feed Kirchhoff's law at its node, the pulses drawn
/// there plus what leaves through its edges and its decap.
pub fn feedCurrent(p: *const Posed, grid: *const PowerGrid, walk: *const Walk, feed: u32) f64 {
    const b = p.feed_branch.items[feed];
    if (b != not_a_node) return walk.current.items[b];
    const node = p.feed_node.items[feed];
    assert(p.feed_pulse_start.items.len == p.feed_node.items.len + 1);
    var leaving: f64 = 0.0;
    const t = walk.time();
    for (p.feed_pulse.items[p.feed_pulse_start.items[feed]..p.feed_pulse_start.items[feed + 1]]) |k| leaving += p.circuit.pulseValue(k, t);
    for (grid.edge_from.items, grid.edge_to.items, p.branch_of_edge.items) |a, e_to, row| {
        if (row == not_a_node) continue;
        // The drop network's current runs opposite the supply's.
        if (a == node) leaving -= walk.current.items[row];
        if (e_to == node) leaving += walk.current.items[row];
    }
    const cap = p.cap_of_node.items[node];
    if (cap != not_a_node) leaving -= walk.cap_current.items[cap];
    return leaving;
}

// ---- private ----

/// The grid's feeds and their static currents into `out` (see `Posed`).
fn listFeeds(gpa: Allocator, grid: *const PowerGrid, solution: *const PowerSolution, out: *Posed) Allocator.Error!void {
    const nodes = grid.nodeCount();
    for (grid.feed_node.items, solution.feed_current.items, 0..) |node, i, row| {
        try out.feed_node.append(gpa, node);
        try out.feed_row.append(gpa, @intCast(row));
        try out.feed_static_ua.append(gpa, i.raw);
    }
    // A default pad: a held node no declared ideal feed names. Its static
    // current is the outflow at its node: load, edges, less ties in.
    const leaving = try gpa.alloc(f64, nodes);
    defer gpa.free(leaving);
    for (leaving, grid.node_load.items) |*l, load| l.* = load.raw;
    for (grid.edge_from.items, grid.edge_to.items, solution.branch_current.items) |a, b, i| {
        leaving[a] += i.raw;
        leaving[b] -= i.raw;
    }
    const volts = solution.node_voltage.items;
    for (grid.tie_node.items, grid.tie_voltage.items, grid.tie_resistance.items) |n, v, r| leaving[n] -= (v.raw - volts[n].raw) * (ua_per_mv_ohm / r.raw);
    for (grid.source_node.items) |node| {
        const declared = for (grid.feed_node.items, grid.feed_tie.items) |f, t| {
            if (f == node and t == not_a_node) break true;
        } else false;
        if (declared) continue;
        try out.feed_node.append(gpa, node);
        try out.feed_row.append(gpa, not_a_node);
        try out.feed_static_ua.append(gpa, leaving[node]);
    }
}

/// A feed's series resistance, Ω: its tie's, or none.
fn feedOhms(grid: *const PowerGrid, row: u32) f64 {
    if (row == not_a_node) return 0.0;
    const tie = grid.feed_tie.items[row];
    return if (tie == not_a_node) 0.0 else grid.tie_resistance.items[tie].raw;
}
