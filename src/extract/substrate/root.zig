//! Substrate network (catalog PEX-013, report P30): the coupling through
//! the silicon between the nets that touch it, the taps and wells, and
//! from each to the backside. In: the network, the layout and its
//! per-polygon net column, the deck's `pex_substrate` profile and port
//! layers, its `pex_contact` resistivities, `pex_junction` wells and
//! diffusions, `pex_doping` and `pex_trench` regions, the die's extent.
//! Out: `substrate_resistance` elements between the ports' nodes and from
//! each to ground, and a `junction_cap` from each junction's net to the
//! node on its silicon side. Ported from crates/extract/src/substrate.rs
//! (`add_into`, the model and its limits); the junctions, films and
//! regions are new. The solve is solve.zig, the layout on its grid
//! ports.zig, the noise on the network noise.zig.
//!
//! A contact port is every shape on the port layers, grouped by net: each
//! net's shapes are one contact on the silicon's top face, ideal or behind
//! its layer's specific contact resistivity. A junction port is one well
//! or diffusion (ports.zig): a doped volume to its depth whose boundary is
//! one node, joined to its net through the junction's capacitance at its
//! reverse bias, `C = (A·C_area + P·C_side) / (1 + V/φ)^m` (the SPICE
//! diode's depletion law; the abrupt junction is `m = ½`, the linearly
//! graded `m = ⅓`, Sze, Physics of Semiconductor Devices, §2.3). That node
//! is a new node on the junction's net, at the end of its run. The rest of
//! the top face and the die's sides carry no current; a trench cell
//! carries none, a doped region's cells their own resistivity. The network
//! written is `Y` as resistors: `R_pq = −1/Y_pq` between two ports and
//! `1/Σ_q Y_pq` to a grounded backside. Quasi-static: the silicon's own
//! capacitance (its dielectric relaxation) is out; the current crowding at
//! a contact's edge is resolved to the grid, which at `level` reads a 1 µm
//! contact 1.4 % low.
//!
//! Contents:
//! - `pub const Profile`, `Backside`, `Lines`, `Admittance`, `Override`, `Medium`, `Error`, `Refusal`, `max_lines`, `no_port`, `linesInto`, `admittanceInto` (solve.zig)
//! - `pub const noise` (noise.zig), `pub const max_regions` (ports.zig)
//! - `pub const level: u32`
//! - `pub const Contact = struct { layer, resistivity }`, `pub const Junction = struct`, `pub const Region = struct { layer, depth, resistivity }`, `pub const Model = struct`
//! - `pub const Solved = struct`, `Solved.empty`, `deinit`, `junctionCount`
//! - `pub fn junctionCapacitance(j: Junction, area: f64, perimeter: f64) f64`
//! - `pub fn solveInto(gpa: Allocator, threads: u16, store: *const GeometryStore, poly_net: []const u32, model: Model, domain: Bbox, grid: Grid, network: ?*const ParasiticNetwork, keep_face: bool, out: *Solved, refusal: *Refusal) Error!void`
//! - `pub fn addInto(gpa: Allocator, threads: u16, network: *ParasiticNetwork, store: *const GeometryStore, poly_net: []const u32, model: Model, domain: Bbox, grid: Grid, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const none = @import("../stack.zig").none;
const network_mod = @import("../network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const solve = @import("solve.zig");
const ports = @import("ports.zig");
const Shape = ports.Shape;
pub const noise = @import("noise.zig");

pub const Profile = solve.Profile;

pub const Backside = solve.Backside;

pub const Lines = solve.Lines;

pub const Admittance = solve.Admittance;

pub const Override = solve.Override;

pub const Medium = solve.Medium;

pub const Error = solve.Error;

pub const Refusal = solve.Refusal;

pub const max_lines = solve.max_lines;

pub const no_port = solve.no_port;

pub const linesInto = solve.linesInto;

pub const admittanceInto = solve.admittanceInto;

pub const max_regions = ports.max_regions;

/// The refinement level the engine extracts at.
pub const level: u32 = 2;

/// A port layer's contacts behind a specific contact resistivity, Ω·µm².
pub const Contact = struct { layer: LayerId, resistivity: f64 };

/// A junction layer: its shapes are doped volumes `depth` µm deep; zero-bias
/// capacitance per µm² of area and per µm of sidewall perimeter, fF; the
/// grading coefficient `m`, the built-in potential `φ` and the reverse bias
/// `V`, volts. All positive but the bias, which is at least 0.
pub const Junction = struct {
    layer: LayerId,
    depth: f64,
    area: f64,
    sidewall: f64,
    grading: f64,
    potential: f64,
    bias: f64,
};

/// A region layer: under its shapes, down to `depth` µm, the silicon has
/// `resistivity` Ω·µm, `inf` for an insulator (a trench).
pub const Region = struct { layer: LayerId, depth: f64, resistivity: f64 };

/// Everything the deck says about the silicon.
pub const Model = struct {
    profile: Profile,
    /// The contact layers.
    ports: []const LayerId,
    contacts: []const Contact = &.{},
    junctions: []const Junction = &.{},
    regions: []const Region = &.{},
};

/// A solve: its ports (contacts first, then junctions), their admittance,
/// the grid and, on request, each port's top-face potential.
pub const Solved = struct {
    /// Each port's net.
    net: std.ArrayList(u32) = .empty,
    /// How many ports are contacts; the rest are junctions.
    contacts: u32 = 0,
    /// Each junction port's capacitance (fF) and junction row.
    junction_ff: std.ArrayList(f64) = .empty,
    junction_row: std.ArrayList(u32) = .empty,
    admittance: Admittance = .empty,
    lines: Lines = .empty,
    /// `[p * nx * ny + i * ny + j]`, V with port `p` at 1 V; empty unless
    /// asked.
    face: std.ArrayList(f64) = .empty,

    pub const empty: Solved = .{};

    pub fn deinit(s: *Solved, gpa: Allocator) void {
        s.net.deinit(gpa);
        s.junction_ff.deinit(gpa);
        s.junction_row.deinit(gpa);
        s.admittance.deinit(gpa);
        s.lines.deinit(gpa);
        s.face.deinit(gpa);
    }

    pub fn junctionCount(s: *const Solved) usize {
        assert(s.junction_ff.items.len == s.net.items.len - s.contacts);
        return s.junction_ff.items.len;
    }
};

/// A junction's capacitance, fF, over `area` µm² and `perimeter` µm at its
/// bias (module doc).
pub fn junctionCapacitance(j: Junction, area: f64, perimeter: f64) f64 {
    assert(j.potential > 0.0 and j.bias >= 0.0 and area >= 0.0 and perimeter >= 0.0);
    return (area * j.area + perimeter * j.sidewall) / std.math.pow(f64, 1.0 + j.bias / j.potential, j.grading);
}

/// Solves `model` over the layout under `domain` into `out` (cleared
/// first): no ports leaves it empty. With `network`, a shape whose net has
/// no node there is no port. Asserts `poly_net` is the store's. Errors: as
/// `linesInto` and `admittanceInto`.
pub fn solveInto(gpa: Allocator, threads: u16, store: *const GeometryStore, poly_net: []const u32, model: Model, domain: Bbox, grid: Grid, network: ?*const ParasiticNetwork, keep_face: bool, out: *Solved, refusal: *Refusal) Error!void {
    assert(poly_net.len == store.polyCount());
    assert(model.regions.len <= max_regions);
    out.deinit(gpa);
    out.* = .empty;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    // Contacts: each port net's shapes, numbered by net.
    var contacts: std.ArrayList(Shape) = .empty;
    for (model.ports) |layer| try shapesOn(arena, store, poly_net, network, layer, &contacts);
    std.mem.sortUnstable(Shape, contacts.items, {}, Shape.less);
    const contact_port = try arena.alloc(u32, contacts.items.len);
    const contact_g = try arena.alloc(f64, contacts.items.len);
    for (contacts.items, contact_port, contact_g, 0..) |s, *p, *g, k| {
        if (k == 0 or contacts.items[k - 1].net != s.net) try out.net.append(gpa, s.net);
        p.* = @intCast(out.net.items.len - 1);
        const layer = store.polyLayer(s.poly);
        g.* = for (model.contacts) |c| {
            if (c.layer == layer) break 1.0 / c.resistivity;
        } else 0.0;
    }
    out.contacts = @intCast(out.net.items.len);
    const junctions = try arena.alloc([]const Shape, model.junctions.len);
    const junction_depth = try arena.alloc(f64, model.junctions.len);
    var any_junction = false;
    for (model.junctions, junctions, junction_depth) |j, *list, *depth| {
        var shapes: std.ArrayList(Shape) = .empty;
        try shapesOn(arena, store, poly_net, network, j.layer, &shapes);
        std.mem.sortUnstable(Shape, shapes.items, {}, Shape.less);
        list.* = shapes.items;
        depth.* = j.depth;
        any_junction = any_junction or shapes.items.len > 0;
    }
    if (contacts.items.len == 0 and !any_junction) return;
    const regions = try arena.alloc([]const PolyId, model.regions.len);
    const region = try arena.alloc(Override, model.regions.len);
    for (model.regions, regions, region) |r, *list, *o| {
        const on = store.polysOnLayer(r.layer);
        const polys = try arena.alloc(PolyId, on.end - on.start);
        for (polys, on.start..) |*poly, row| poly.* = @fromBackingInt(@intCast(row));
        list.* = polys;
        o.* = .{ .depth = r.depth, .resistivity = r.resistivity };
    }
    // Every shape's edges are lines; every depth a depth break.
    var xs: std.ArrayList(f64) = .empty;
    var ys: std.ArrayList(f64) = .empty;
    var depths: std.ArrayList(f64) = .empty;
    for (contacts.items) |s| try edgesOf(arena, store, s.poly, per_um, &xs, &ys);
    for (junctions, model.junctions) |list, j| {
        for (list) |s| try edgesOf(arena, store, s.poly, per_um, &xs, &ys);
        if (list.len > 0) try depths.append(arena, j.depth);
    }
    for (regions, model.regions) |list, r| {
        for (list) |poly| try edgesOf(arena, store, poly, per_um, &xs, &ys);
        if (list.len > 0) try depths.append(arena, r.depth);
    }
    const um = [4]f64{ @as(f64, @floatFromInt(domain.xlo)) / per_um, @as(f64, @floatFromInt(domain.ylo)) / per_um, @as(f64, @floatFromInt(domain.xhi)) / per_um, @as(f64, @floatFromInt(domain.yhi)) / per_um };
    try linesInto(gpa, model.profile, um, xs.items, ys.items, depths.items, level, &out.lines, refusal);
    var raster: ports.Raster = .{};
    try ports.rasterInto(arena, store, per_um, &out.lines, .{ .contacts = contacts.items, .contact_port = contact_port, .contact_g = contact_g, .junctions = junctions, .junction_depth = junction_depth, .regions = regions, .region = region, .first_junction = out.contacts }, &raster);
    const found = raster.junctions;
    for (found.net.items, found.row.items, found.area.items, found.perimeter.items) |net, row, area, perimeter| {
        try out.net.append(gpa, net);
        try out.junction_row.append(gpa, row);
        try out.junction_ff.append(gpa, junctionCapacitance(model.junctions[row], area, perimeter));
    }
    const medium: Medium = .{ .held = raster.held, .held_depth = raster.held_depth, .film_port = raster.film_port, .film_g = raster.film_g, .column = raster.column, .columns = raster.columns };
    try admittanceInto(gpa, threads, model.profile, &out.lines, medium, @intCast(out.net.items.len), &out.admittance, if (keep_face) &out.face else null);
    assert(out.admittance.ports == out.net.items.len);
}

/// Solves `model` and appends its network: resistors between the ports'
/// nodes and from each to ground (a grounded backside only), and each
/// junction's capacitance from its net's first node to a new node on its
/// net; then restores canonical order. A shape on no net, or on a net with
/// no node, is no port. Errors: as `solveInto`.
pub fn addInto(gpa: Allocator, threads: u16, network: *ParasiticNetwork, store: *const GeometryStore, poly_net: []const u32, model: Model, domain: Bbox, grid: Grid, refusal: *Refusal) Error!void {
    var solved: Solved = .empty;
    defer solved.deinit(gpa);
    try solveInto(gpa, threads, store, poly_net, model, domain, grid, network, false, &solved, refusal);
    const count = solved.net.items.len;
    if (count == 0) return;
    const nodes = try gpa.alloc(NodeId, count);
    defer gpa.free(nodes);
    const junction_layer = try gpa.alloc(LayerId, solved.junctionCount());
    defer gpa.free(junction_layer);
    for (junction_layer, solved.junction_row.items) |*layer, row| layer.* = model.junctions[row].layer;
    try appendNodesInto(gpa, network, solved.net.items[solved.contacts..], junction_layer, nodes[solved.contacts..]);
    // After the new nodes, which renumber the old.
    for (solved.net.items[0..solved.contacts], nodes[0..solved.contacts]) |net, *node| node.* = network.firstNode(net).?;
    for (solved.contacts..count) |p| {
        const net_node = network.firstNode(solved.net.items[p]).?;
        try network.push(gpa, net_node, nodes[p], .junction_cap, solved.junction_ff.items[p - solved.contacts]);
    }
    const y = &solved.admittance;
    for (0..count) |p| {
        for (p + 1..count) |q| {
            const g = y.between(p, q);
            if (g > 0.0) try network.push(gpa, nodes[p], nodes[q], .substrate_resistance, 1.0 / g);
        }
        // A floating backside leaves a rounding residue, not a path.
        const g = y.toBackside(p);
        if (model.profile.backside == .grounded and g > 0.0) try network.push(gpa, nodes[p], .ground, .substrate_resistance, 1.0 / g);
    }
    try network.sortCanonical(gpa);
}

// ---- private ----

/// Appends `layer`'s shapes on a net (with `network`, a net with a node)
/// to `out`.
fn shapesOn(arena: Allocator, store: *const GeometryStore, poly_net: []const u32, network: ?*const ParasiticNetwork, layer: LayerId, out: *std.ArrayList(Shape)) Allocator.Error!void {
    const on = store.polysOnLayer(layer);
    for (on.start..on.end) |row| {
        const net = poly_net[row];
        if (net == none) continue;
        if (network) |n| if (n.firstNode(net) == null) continue;
        try out.append(arena, .{ .net = net, .poly = @fromBackingInt(@intCast(row)) });
    }
}

/// Appends `poly`'s vertices, µm, to the line breaks.
fn edgesOf(arena: Allocator, store: *const GeometryStore, poly: PolyId, per_um: f64, xs: *std.ArrayList(f64), ys: *std.ArrayList(f64)) Allocator.Error!void {
    const ring = store.polyVerts(poly);
    for (ring.xs, ring.ys) |x, y| {
        try xs.append(arena, @as(f64, @floatFromInt(x)) / per_um);
        try ys.append(arena, @as(f64, @floatFromInt(y)) / per_um);
    }
}

/// Appends one node to the end of each of `nets`' runs (on `layers`),
/// in order, into `out`, renumbering every node after it in the elements
/// and the device rows. Asserts each net has a node.
fn appendNodesInto(gpa: Allocator, network: *ParasiticNetwork, nets: []const u32, layers: []const LayerId, out: []NodeId) Allocator.Error!void {
    assert(nets.len == layers.len and nets.len == out.len);
    if (nets.len == 0) return;
    const old = network.nodeCount();
    const old_net = try gpa.dupe(u32, network.node_net.items);
    defer gpa.free(old_net);
    const old_layer = try gpa.dupe(LayerId, network.node_layer.items);
    defer gpa.free(old_layer);
    // The new rows in (net, request) order: a stable sort of the requests.
    const order = try gpa.alloc(u32, nets.len);
    defer gpa.free(order);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    std.mem.sort(u32, order, nets, struct {
        fn less(n: []const u32, a: u32, b: u32) bool {
            return n[a] < n[b];
        }
    }.less);
    const moved = try gpa.alloc(u32, old);
    defer gpa.free(moved);
    try network.node_net.resize(gpa, old + nets.len);
    try network.node_layer.resize(gpa, old + nets.len);
    var next: usize = 0;
    var row: usize = 0;
    for (0..old) |i| {
        moved[i] = @intCast(row);
        network.node_net.items[row] = old_net[i];
        network.node_layer.items[row] = old_layer[i];
        row += 1;
        // After a net's last old node, its new ones.
        const last_of_net = i + 1 == old or old_net[i + 1] != old_net[i];
        while (last_of_net and next < order.len and nets[order[next]] == old_net[i]) : (next += 1) {
            network.node_net.items[row] = old_net[i];
            network.node_layer.items[row] = layers[order[next]];
            out[order[next]] = .at(row);
            row += 1;
        }
    }
    assert(next == order.len and row == old + nets.len);
    for ([2][]NodeId{ network.from.items, network.to.items }) |column| for (column) |*node| {
        if (node.* != .ground) node.* = .at(moved[@backingInt(node.*)]);
    };
    for (network.inner_node.items) |*node| node.* = .at(moved[@backingInt(node.*)]);
}

// ---- tests ----

test {
    _ = solve;
    _ = ports;
    _ = noise;
    _ = @import("modes.zig");
    _ = @import("operator.zig");
}
