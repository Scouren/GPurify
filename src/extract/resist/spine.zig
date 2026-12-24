//! A design's network with each region's resistance solved between its
//! terminals (the deck's `resistance path` or `resistance mesh`): the
//! analytical spine's other way to read a region (analytical.zig). In:
//! every net's regions and the problem. Out: the same canonical network
//! forms, a region's nodes at its terminals.
//!
//! A region's terminals are its pins and the via arrays landing on it
//! (terminals.zig); region.zig solves the resistance between them and
//! each negative off-diagonal of the result is one resistor. Region `i` of
//! a net is its node `i` (its anchor, its first terminal's), as with the
//! area-perimeter rectangle; the other terminals' nodes follow the net's
//! anchors, in region and terminal order. A region's ground C is split
//! evenly over its nodes, a two-terminal wire's the π model. A region with
//! one terminal carries no current: it has its node and no resistor.
//!
//! Contents:
//! - `pub const Model = enum { region, path, mesh }`
//! - `pub const Options = struct { model, cell, plate_ratio, mesh_net, pins }`
//! - `pub const max_terminals: u32`
//! - `pub const Graph = struct { a, b, g, rep }`, `deinit`
//! - `pub fn graphInto(gpa: Allocator, regions: *const Regions, terms: *const Terminals, stack: Stack, options: Options, out: *Graph, refusal: *Refusal) Error!void`
//! - `pub fn networkInto(gpa: Allocator, problem: Problem, regions: *const Regions, out: *ParasiticNetwork, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const stack_mod = @import("../stack.zig");
const Stack = stack_mod.Stack;
const Regions = @import("../conductor.zig").Regions;
const network_mod = @import("../network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const RectStore = @import("../rects.zig").RectStore;
const lateral = @import("../lateral.zig");
const Shares = @import("../shares.zig").Shares;
const overlap = @import("../overlap.zig");
const capacitors = @import("../capacitors.zig");
const analytical = @import("../analytical.zig");
const pattern = @import("../pattern/root.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const region_mod = @import("region.zig");
const terminals_mod = @import("terminals.zig");
const Terminals = terminals_mod.Terminals;

/// How every region's resistance is read.
pub const Model = enum {
    /// The rectangle of the region's area and perimeter, one resistor.
    region,
    /// Along the current path between its terminals; a region `mesh_net`
    /// or `plate_ratio` picks is meshed.
    path,
    /// Every region meshed at `cell`.
    mesh,
};

/// The deck's `resistance` line, with its nets and pins resolved.
pub const Options = struct {
    model: Model = .region,
    /// The mesh pitch, and the side of a pin's contact square; positive
    /// unless `model` is `region`.
    cell: Dbu = 0,
    /// Under `path`: a region whose width over length is at least this is
    /// meshed.
    plate_ratio: ?f64 = null,
    /// Under `path`: by net, whether its regions are meshed; shorter than
    /// the net count reads false past its end.
    mesh_net: []const bool = &.{},
    /// Where current leaves the design: a terminal at each point, on its
    /// layer.
    pins: struct { at: []const [2]Dbu = &.{}, layer: []const LayerId = &.{} } = .{},
};

/// The most terminals one region may have: its conductance matrix is
/// dense, `max_terminals²` doubles.
pub const max_terminals: u32 = 1024;

/// A conductance network over terminals: edge `i` joins terminals `a[i]`
/// and `b[i]` with `g[i]` siemens; terminal `t` is one node with terminal
/// `rep[t]` (itself, or one of its region's whose contact holds its own).
pub const Graph = struct {
    a: std.ArrayList(u32) = .empty,
    b: std.ArrayList(u32) = .empty,
    g: std.ArrayList(f64) = .empty,
    rep: std.ArrayList(u32) = .empty,

    pub fn deinit(graph: *Graph, gpa: Allocator) void {
        inline for (@typeInfo(Graph).@"struct".field_names) |f| @field(graph, f).deinit(gpa);
    }
};

/// Every region's resistance between its terminals into `out` (cleared):
/// each region of two or more terminals solved by `options`' model for it.
/// Every region's layer is described in `stack`. Errors: `TooManyTerminals`
/// for the first region past `max_terminals`, `MeshTooLarge` for the first
/// whose cells pass `grid.max_cells`, `refusal.layer` its layer.
pub fn graphInto(gpa: Allocator, regions: *const Regions, terms: *const Terminals, stack: Stack, options: Options, out: *Graph, refusal: *Refusal) Error!void {
    assert(terms.region_start.items.len == @as(usize, regions.len()) + 1);
    inline for (@typeInfo(Graph).@"struct".field_names) |f| @field(out, f).clearRetainingCapacity();
    const count = terms.count();
    try out.rep.resize(gpa, count);
    for (out.rep.items, 0..) |*r, t| r.* = @intCast(t);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var contacts: std.ArrayList(Bbox) = .empty;
    defer contacts.deinit(gpa);
    var contact_terminal: std.ArrayList(u32) = .empty;
    defer contact_terminal.deinit(gpa);
    for (0..regions.len()) |r| {
        const range = terms.ofRegion(@intCast(r));
        const k = range[1] - range[0];
        if (k < 2) continue;
        const layer = regions.layer.items[r];
        if (k > max_terminals) {
            refusal.layer = layer;
            return error.TooManyTerminals;
        }
        contacts.clearRetainingCapacity();
        contact_terminal.clearRetainingCapacity();
        for (range[0]..range[1]) |t| for (terms.contactsOf(@intCast(t))) |c| {
            try contacts.append(gpa, c);
            try contact_terminal.append(gpa, @intCast(t - range[0]));
        };
        _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        const g = try arena.alloc(f64, @as(usize, k) * k);
        const alias = try arena.alloc(u32, k);
        var cells: u64 = 0;
        const slanted = regions.isSlanted(@intCast(r));
        // A slanted region's path pitch scales from the short side of the
        // rectangle of its area and perimeter: a 45-degree bar's width.
        const run: Dbu = if (slanted) @max(@as(Dbu, @intFromFloat(@floor(regions.sides(@intCast(r))[1]))), 1) else 0;
        const region: region_mod.Region = .{
            .rects = regions.rectsOf(@intCast(r)),
            .slopes = if (slanted) regions.slopesOf(@intCast(r)) else &.{},
            .run = run,
            .contacts = contacts.items,
            .contact_terminal = contact_terminal.items,
            .terminals = k,
        };
        const sheet = stack.sheet_res_ohm_sq[@backingInt(layer)];
        region_mod.conductanceInto(arena, region, modelOf(options, regions, @intCast(r)), options.cell, sheet, g, alias, &cells) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TooManyCells => {
                refusal.layer = layer;
                return error.MeshTooLarge;
            },
        };
        for (alias, 0..) |a, i| {
            assert(alias[a] == a);
            out.rep.items[range[0] + i] = range[0] + a;
        }
        for (0..k) |i| for (i + 1..k) |j| {
            const conductance = -g[i * k + j];
            if (!(conductance > 0.0) or alias[i] != i or alias[j] != j) continue;
            try out.a.append(gpa, @intCast(range[0] + i));
            try out.b.append(gpa, @intCast(range[0] + j));
            try out.g.append(gpa, conductance);
        };
    }
}

/// Every net of `problem` into `out` (cleared, left canonical) from its
/// `regions` (nets ascending), each region's resistance by
/// `problem.resistance` (`model` not `region`). Every region's layer is
/// described. Errors: `UndescribedVia` as `analytical.extractInto` gives
/// it; `graphInto`'s.
pub fn networkInto(gpa: Allocator, problem: Problem, regions: *const Regions, out: *ParasiticNetwork, refusal: *Refusal) Error!void {
    const options = problem.resistance;
    assert(options.model != .region and options.cell > 0);
    assert(options.pins.at.len == options.pins.layer.len);
    out.clear();
    const n = regions.len();
    const anchor = try gpa.alloc(NodeId, n);
    defer gpa.free(anchor);
    for (anchor, 0..) |*a, r| a.* = .at(r);
    var rects: RectStore = .empty;
    defer rects.deinit(gpa);
    try rects.build(gpa, problem.store, problem.vias.cut, regions, anchor);
    var terms: Terminals = .{};
    defer terms.deinit(gpa);
    const points: terminals_mod.Points = .{ .at = options.pins.at, .layer = options.pins.layer, .side = options.cell };
    try terminals_mod.buildInto(gpa, &rects, n, problem, points, &terms, refusal);
    var graph: Graph = .{};
    defer graph.deinit(gpa);
    try graphInto(gpa, regions, &terms, problem.stack, options, &graph, refusal);

    // `rects.node` is each row's region until the anchors are known.
    rects.absent = problem.absent;
    var own: capacitors.Own = .{};
    defer own.deinit(gpa);
    try own.build(gpa, problem.capacitors, &refusal.layer);
    rects.own = &own;
    var shares: Shares = try .init(gpa, n);
    defer shares.deinit(gpa);
    try lateral.coupleInto(gpa, &rects, problem, &shares, refusal);
    try overlap.overlapsInto(gpa, &rects, problem, &shares);
    const node_of = try gpa.alloc(NodeId, terms.count());
    defer gpa.free(node_of);
    try nodesInto(gpa, regions, &terms, graph.rep.items, problem, &shares, anchor, node_of, out);
    for (graph.a.items, graph.b.items, graph.g.items) |a, b, g| {
        if (node_of[a] != node_of[b]) try out.push(gpa, node_of[a], node_of[b], .resistance, 1.0 / g);
    }
    for (terms.array_low.items, terms.array_high.items, terms.array_ohm.items) |low, high, ohm| {
        if (ohm > 0.0 and std.math.isFinite(ohm)) try out.push(gpa, node_of[low], node_of[high], .resistance, ohm);
    }
    // Coupling joins each region's rectangles at its anchor.
    for (rects.net.items, rects.node.items) |net, *node| {
        if (net != stack_mod.none) node.* = anchor[@backingInt(node.*)];
    }
    try shares.couplingsInto(gpa, &rects, out);
    try analytical.patternsInto(gpa, &rects, problem, out);
    try out.sortCanonical(gpa);
}

// ---- private ----

/// The model `options` gives region `r`.
fn modelOf(options: Options, regions: *const Regions, r: u32) region_mod.Model {
    assert(options.model != .region);
    if (options.model == .mesh) return .mesh;
    const net = regions.net.items[r];
    if (net < options.mesh_net.len and options.mesh_net[net]) return .mesh;
    const ratio = options.plate_ratio orelse return .path;
    assert(ratio > 0.0 and ratio <= 1.0);
    // The sides of the rectangle of the region's area and perimeter.
    const sides = regions.sides(r);
    return if (sides[0] > 0.0 and sides[1] / sides[0] >= ratio) .mesh else .path;
}

/// Every net's nodes into `out`, nets ascending: its regions' anchors,
/// then each region's other terminal nodes; each terminal's node into
/// `node_of`, each region's anchor into `anchor`; each region's ground C
/// (less what `shares` takes) split evenly over its nodes.
fn nodesInto(gpa: Allocator, regions: *const Regions, terms: *const Terminals, rep: []const u32, problem: Problem, shares: *const Shares, anchor: []NodeId, node_of: []NodeId, out: *ParasiticNetwork) Allocator.Error!void {
    const n = regions.len();
    assert(anchor.len == n and node_of.len == rep.len);
    const stack = problem.stack;
    var first: u32 = 0;
    while (first < n) {
        const net = regions.net.items[first];
        var end = first;
        while (end < n and regions.net.items[end] == net) end += 1;
        const base = out.node_net.items.len;
        for (first..end) |r| {
            anchor[r] = .at(out.node_net.items.len);
            try out.node_net.append(gpa, net);
            try out.node_layer.append(gpa, regions.layer.items[r]);
        }
        for (first..end) |r| {
            const range = terms.ofRegion(@intCast(r));
            var nodes: u32 = 1;
            if (range[1] > range[0]) {
                const head = rep[range[0]];
                node_of[head] = anchor[r];
                for (range[0]..range[1]) |t| {
                    if (rep[t] != t or t == head) continue;
                    node_of[t] = .at(out.node_net.items.len);
                    try out.node_net.append(gpa, net);
                    try out.node_layer.append(gpa, regions.layer.items[r]);
                    nodes += 1;
                }
                for (range[0]..range[1]) |t| node_of[t] = node_of[rep[t]];
            }
            const row = @backingInt(regions.layer.items[r]);
            // A table layer's ground C is the pattern lookup's, on the anchor.
            const full = if (pattern.covers(problem.patterns, regions.layer.items[r])) 0.0 else regions.groundFf(@intCast(r), stack_mod.value(stack.area_cap_af_um2, row), stack_mod.value(stack.fringe_cap_af_um, row), problem.grid);
            const ff = shares.groundOf(r, full);
            if (!(ff > 0.0 and std.math.isFinite(ff))) continue;
            const share = ff / @as(f64, @floatFromInt(nodes));
            try out.push(gpa, anchor[r], .ground, .ground_cap, share);
            for (range[0]..range[1]) |t| {
                if (rep[t] == t and t != rep[range[0]]) try out.push(gpa, node_of[t], .ground, .ground_cap, share);
            }
        }
        assert(out.node_net.items.len >= base + (end - first));
        first = end;
    }
}
