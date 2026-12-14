//! The filament network of the selected nets. In: each net's polygons,
//! the deck's vias and stack. Out: `Builder`'s nodes and branch filaments,
//! one port per net between its two electrical ends (port.zig), and each
//! net's node span. Ported from crates/extract/src/field/henry.rs.
//!
//! Each net's shapes are merged per layer and cut into disjoint rectangles,
//! as the closed forms read them (`conductor.zig`). A region of one
//! rectangle is a filament along its long axis (short side × layer
//! thickness), its current uniform; a region of several, where the wire
//! turns or changes width and the current crowds, is a grid of cells joined
//! face to face (`grid.zig`). Layers join through vias: each cut sharing a
//! point with the net's rectangles on both its plates lands on the rectangle
//! it overlaps most on each (the lowest on a tie) and is a filament between
//! its landings carrying the layer's resistance per cut.
//!
//! Contents:
//! - `pub const Error = error{ NoSheetResistance, NoThickness, EmptyNet, Singular, InvalidGeometry, Disconnected } || Allocator.Error`
//! - `pub const Refusal = struct { layer: u16, net: u32, metres: f64 }`
//! - `pub const Problem = struct { store, nets, global, vias, stack, grid }`
//! - `pub const Role = enum { signal, return_path }`, `pub const Edge = struct { along_x, at, lo, hi }`, `pub const return_cells: f64`
//! - `pub const ReturnGrid = struct { grid, layer, box, sigma, thickness_m }`
//! - `pub const Builder = struct`, `init(gpa, problem, refusal) Builder`, `deinit(b: *Builder) void`,
//!   `addNet(b: *Builder, net: u32, keep: []const bool, role: Role) Error!void`, `checkCircuits(b: *Builder) Error!void`
//! - `pub fn keepInto(problem: Problem, keep: []bool) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const stack_mod = @import("../../stack.zig");
const Stack = stack_mod.Stack;
const Vias = stack_mod.Vias;
const NetPolys = @import("../../net_polys.zig").NetPolys;
const Regions = @import("../../conductor.zig").Regions;
const filament = @import("../filament.zig");
const Vec3 = filament.Vec3;
const henry_grid = @import("grid.zig");
const NodeKey = henry_grid.NodeKey;
const Line = henry_grid.Line;
const CellGrid = henry_grid.CellGrid;
const henry_solve = @import("solve.zig");
const FilamentSet = henry_solve.FilamentSet;
const componentsInto = henry_solve.componentsInto;
const port = @import("port.zig");

/// Why an inductance solve was refused; each names what is missing rather
/// than solving without it. `Refusal` carries the layer or net.
pub const Error = error{
    /// A selected polygon's layer (or a joining via layer) has no stack row,
    /// or a sheet resistance that is not positive and finite.
    NoSheetResistance,
    /// A selected polygon's layer has a thickness that is not positive.
    NoThickness,
    /// A selected net has no polygons off the global layers.
    EmptyNet,
    /// `Zb` or the reduced nodal admittance has an exactly zero pivot column.
    Singular,
    /// A net's shapes on a layer are not valid rectilinear rings.
    InvalidGeometry,
    /// A net's pieces do not all join through shared edges and vias (two
    /// pieces meeting only at a corner, say), so its port impedance is
    /// undefined.
    Disconnected,
} || Allocator.Error;

/// The layer or net a refusal names.
pub const Refusal = struct {
    layer: u16 = 0,
    net: u32 = 0,
    /// For a loop with no return in reach: how far the nearest return
    /// conductor is from the net's end, metres (infinite with none at all).
    metres: f64 = 0,
};

/// What the solve reads: the store and its nets, the deck's global layers
/// and vias, its stack and the grid.
pub const Problem = struct {
    store: *const GeometryStore,
    nets: *const NetPolys,
    global: []const LayerId,
    vias: Vias,
    stack: Stack,
    grid: Grid,
};

/// What a net is in the network: a signal, with a port between its two
/// electrical ends; or a return conductor, every region gridded so the
/// return current spreads where the solve puts it, refined under the
/// signals added before it, and no port of its own.
pub const Role = enum { signal, return_path };

/// A port end's edge, database units: across the axis (`along_x` true: the
/// edge is `x = at`, spanning `y` from `lo` to `hi`).
pub const Edge = struct { along_x: bool, at: f64, lo: f64, hi: f64 };

/// A return region's grid: its cells, layer, bounding box (database units)
/// and conductor (conductivity S/m, thickness m).
pub const ReturnGrid = struct { grid: CellGrid, layer: u16, box: Bbox, sigma: f64, thickness_m: f64 };

/// Cells across the narrowest signal a return conductor's grid puts under
/// each signal edge: the return current gathers under a signal over a
/// width of its height above the return, which two cells a signal width
/// resolve on the comparison's structures to FastHenry's spread.
pub const return_cells: f64 = 2.0;

/// The network every net appends to: nodes, branches, ports and each net's
/// node range for the one-circuit check. `deinit` frees every column.
pub const Builder = struct {
    gpa: Allocator,
    p: Problem,
    refusal: *Refusal,
    /// One database unit, in metres.
    scale: f64,
    nodes: std.ArrayList(Vec3) = .empty,
    set: FilamentSet = .empty,
    port_a: std.ArrayList(u32) = .empty,
    port_b: std.ArrayList(u32) = .empty,
    span_net: std.ArrayList(u32) = .empty,
    span_from: std.ArrayList(u32) = .empty,
    span_to: std.ArrayList(u32) = .empty,
    span_role: std.ArrayList(Role) = .empty,
    /// Each port end's edge, two per signal (`port_a`'s, then `port_b`'s).
    port_edge: std.ArrayList(Edge) = .empty,
    /// Every signal rectangle's edges so far, database units: the lines a
    /// return conductor's grid takes.
    edge_x: std.ArrayList(i64) = .empty,
    edge_y: std.ArrayList(i64) = .empty,
    /// The narrowest signal rectangle's short side so far.
    narrowest: i64 = std.math.maxInt(i64),
    /// Every return region's grid, kept for the loops' contacts.
    returns: std.ArrayList(ReturnGrid) = .empty,

    /// An empty network over `problem`, refusals into `refusal`.
    pub fn init(gpa: Allocator, problem: Problem, refusal: *Refusal) Builder {
        assert(problem.grid.dbu_per_um > 0);
        return .{ .gpa = gpa, .p = problem, .refusal = refusal, .scale = 1e-6 / @as(f64, @floatFromInt(problem.grid.dbu_per_um)) };
    }

    pub fn deinit(b: *Builder) void {
        b.nodes.deinit(b.gpa);
        b.set.deinit(b.gpa);
        b.port_a.deinit(b.gpa);
        b.port_b.deinit(b.gpa);
        b.span_net.deinit(b.gpa);
        b.span_from.deinit(b.gpa);
        b.span_to.deinit(b.gpa);
        b.span_role.deinit(b.gpa);
        b.port_edge.deinit(b.gpa);
        b.edge_x.deinit(b.gpa);
        b.edge_y.deinit(b.gpa);
        for (b.returns.items) |*r| r.grid.deinit(b.gpa);
        b.returns.deinit(b.gpa);
    }

    /// Appends net `net`'s nodes and filaments, a signal's port between its
    /// two electrical ends, and its node span; `keep[layer]` is false on the
    /// global layers. A return conductor is gridded under the signals added
    /// before it. Errors name the layer or net in `refusal`.
    pub fn addNet(b: *Builder, net: u32, keep: []const bool, role: Role) Error!void {
        const gpa = b.gpa;
        const first_branch = b.set.len();
        var regions: Regions = .empty;
        defer regions.deinit(gpa);
        if (try regions.pushNet(gpa, b.p.store, b.p.nets.polysOf(net), net, keep, .rectilinear)) |bad| {
            b.refusal.layer = @backingInt(bad);
            return error.InvalidGeometry;
        }
        if (regions.len() == 0) {
            b.refusal.net = net;
            return error.EmptyNet;
        }
        for (regions.layer.items) |layer| _ = try b.conductor(@backingInt(layer));

        // A region of several rectangles is gridded; one rectangle carries
        // its current uniformly, as one filament. A line's index is its
        // rectangle's index in `regions.rects`.
        const rect_count = regions.rects.items.len;
        const region_of = try gpa.alloc(u32, rect_count);
        defer gpa.free(region_of);
        const lines = try gpa.alloc(Line, rect_count);
        defer gpa.free(lines);
        const line_layer = try gpa.alloc(u16, rect_count);
        defer gpa.free(line_layer);
        const gridded = try gpa.alloc(bool, regions.len());
        defer gpa.free(gridded);
        var stops: std.ArrayList(Stop) = .empty;
        defer stops.deinit(gpa);
        for (0..regions.len()) |region| {
            const from = regions.rect_start.items[region];
            const to = regions.rect_start.items[region + 1];
            gridded[region] = role == .return_path or to - from > 1;
            for (from..to) |rect| {
                if (role == .signal) {
                    const r = regions.rects.items[rect];
                    try b.edge_x.appendSlice(gpa, &.{ r.xlo, r.xhi });
                    try b.edge_y.appendSlice(gpa, &.{ r.ylo, r.yhi });
                    b.narrowest = @min(b.narrowest, @min(r.xhi - r.xlo, r.yhi - r.ylo));
                }
                region_of[rect] = @intCast(region);
                lines[rect] = .of(regions.rects.items[rect]);
                line_layer[rect] = @backingInt(regions.layer.items[region]);
                if (!gridded[region]) try stops.appendSlice(gpa, &.{ .{ .rect = @intCast(rect), .along = lines[rect].lo }, .{ .rect = @intCast(rect), .along = lines[rect].hi } });
            }
        }

        var vias: std.ArrayList(Via) = .empty;
        defer vias.deinit(gpa);
        try b.landVias(&regions, lines, line_layer, region_of, gridded, &stops, &vias);
        std.mem.sort(Stop, stops.items, {}, Stop.lessThan);
        stops.shrinkRetainingCapacity(dedup(Stop, stops.items, stopEql));

        // Node order is the sorted key order: a function of the geometry alone.
        var keys: std.ArrayList(NodeKey) = .empty;
        defer keys.deinit(gpa);
        for (stops.items) |s| try keys.append(gpa, lines[s.rect].key(s.along, line_layer[s.rect]));
        std.mem.sort(NodeKey, keys.items, {}, NodeKey.lessThan);
        keys.shrinkRetainingCapacity(dedup(NodeKey, keys.items, NodeKey.eql));
        const base: u32 = @intCast(b.nodes.items.len);
        for (keys.items) |k| try b.nodes.append(gpa, b.position(k));
        const node_of = NodeOf{ .base = base, .keys = keys.items };

        var run: usize = 0;
        while (run < stops.items.len) {
            var end = run + 1;
            while (end < stops.items.len and stops.items[end].rect == stops.items[run].rect) end += 1;
            defer run = end;
            const rect = stops.items[run].rect;
            const line = lines[rect];
            const c = try b.conductor(line_layer[rect]);
            for (stops.items[run .. end - 1], stops.items[run + 1 .. end]) |s0, s1| {
                const n1 = node_of.of(line.key(s0.along, line_layer[rect]));
                const n2 = node_of.of(line.key(s1.along, line_layer[rect]));
                try b.set.push(gpa, b.nodes.items[n1], b.nodes.items[n2], b.metres(line.width), c[1], c[0], n1, n2);
            }
        }

        // Every gridded region's cells and the filaments between them; a
        // return region's grid moves to `returns` at the end.
        const grids = try gpa.alloc(?CellGrid, regions.len());
        defer gpa.free(grids);
        @memset(grids, null);
        defer for (grids) |*grid| if (grid.*) |*live| live.deinit(gpa);
        if (role == .return_path) try b.returns.ensureUnusedCapacity(gpa, regions.len());
        for (0..regions.len()) |region| {
            if (!gridded[region]) continue;
            const layer = @backingInt(regions.layer.items[region]);
            const c = try b.conductor(layer);
            const z = b.position(.{ .x = 0, .y = 0, .layer = layer })[2];
            const refine: henry_grid.Refine = if (role == .return_path and b.narrowest != std.math.maxInt(i64))
                .{ .xs = b.edge_x.items, .ys = b.edge_y.items, .step = @as(f64, @floatFromInt(b.narrowest)) / return_cells }
            else
                .none;
            grids[region] = try CellGrid.build(gpa, regions.rectsOf(@intCast(region)), @intCast(b.nodes.items.len), refine);
            const grid = &grids[region].?;
            for (grid.centres.items) |centre| try b.nodes.append(gpa, .{ centre[0] * b.scale, centre[1] * b.scale, z });
            try grid.filamentsInto(gpa, b.scale, c[1], c[0], b.nodes.items, &b.set);
        }
        for (vias.items) |via| {
            const n1 = resolve(via.from, node_of, grids, region_of);
            const n2 = resolve(via.to, node_of, grids, region_of);
            try b.set.pushOhm(gpa, b.nodes.items[n1], b.nodes.items[n2], b.metres(via.cut.xhi - via.cut.xlo), b.metres(via.cut.yhi - via.cut.ylo), via.ohm, n1, n2);
        }

        if (role == .signal) {
            // The port: the two rectangle ends farthest apart along the net's
            // filaments (port.zig), the lower key first; a gridded rectangle's
            // end is a terminal across its whole edge, seeded at its edge cells.
            var ends: std.ArrayList(End) = .empty;
            defer ends.deinit(gpa);
            for (lines, line_layer, 0..) |line, layer, rect| try ends.appendSlice(gpa, &.{ .{ .key = line.key(line.lo, layer), .rect = @intCast(rect) }, .{ .key = line.key(line.hi, layer), .rect = @intCast(rect) } });
            std.mem.sort(End, ends.items, {}, End.lessThan);
            ends.shrinkRetainingCapacity(dedup(End, ends.items, endEql));
            var seed_start: std.ArrayList(u32) = .empty;
            defer seed_start.deinit(gpa);
            var seed_node: std.ArrayList(u32) = .empty;
            defer seed_node.deinit(gpa);
            var seed_metres: std.ArrayList(f64) = .empty;
            defer seed_metres.deinit(gpa);
            var cells: std.ArrayList(u32) = .empty;
            defer cells.deinit(gpa);
            for (ends.items) |e| {
                try seed_start.append(gpa, @intCast(seed_node.items.len));
                const at = b.position(e.key);
                if (grids[region_of[e.rect]]) |*grid| {
                    cells.clearRetainingCapacity();
                    try grid.edgeCellsInto(gpa, regions.rects.items[e.rect], e.key, &cells);
                    for (cells.items) |flat| {
                        const node = grid.cell.items[flat];
                        try seed_node.append(gpa, node);
                        try seed_metres.append(gpa, filament.norm(b.nodes.items[node] - at));
                    }
                } else {
                    try seed_node.append(gpa, node_of.of(e.key));
                    try seed_metres.append(gpa, 0.0);
                }
            }
            try seed_start.append(gpa, @intCast(seed_node.items.len));
            const pair = try port.farthestEnds(gpa, b.nodes.items, b.set.n1.items[first_branch..], b.set.n2.items[first_branch..], .{ .start = seed_start.items, .node = seed_node.items, .metres = seed_metres.items });
            const pa = try b.terminal(ends.items[pair[0]], node_of, grids, region_of, line_layer, &regions);
            const pb = if (pair[1] == pair[0]) pa else try b.terminal(ends.items[pair[1]], node_of, grids, region_of, line_layer, &regions);
            try b.port_a.append(gpa, pa);
            try b.port_b.append(gpa, pb);
            for (pair) |k| {
                const e = ends.items[k];
                const r = regions.rects.items[e.rect];
                const along_x = lines[e.rect].along_x;
                try b.port_edge.append(gpa, .{
                    .along_x = along_x,
                    .at = @as(f64, @floatFromInt(if (along_x) e.key.x else e.key.y)) / 2.0,
                    .lo = @floatFromInt(if (along_x) r.ylo else r.xlo),
                    .hi = @floatFromInt(if (along_x) r.yhi else r.xhi),
                });
            }
        }
        try b.span_net.append(gpa, net);
        try b.span_from.append(gpa, base);
        try b.span_to.append(gpa, @intCast(b.nodes.items.len));
        try b.span_role.append(gpa, role);
        if (role == .return_path) for (grids, 0..) |*grid, region| {
            const layer = @backingInt(regions.layer.items[region]);
            var box: Bbox = .empty;
            for (regions.rectsOf(@intCast(region))) |r| box = box.merge(r);
            const c = try b.conductor(layer);
            b.returns.appendAssumeCapacity(.{ .grid = grid.*.?, .layer = layer, .box = box, .sigma = c[0], .thickness_m = c[1] });
            grid.* = null;
        };
    }

    /// Refuses as `Disconnected`, naming the net, the first net (in span
    /// order) whose nodes do not all lie in one galvanic component.
    pub fn checkCircuits(b: *Builder) Error!void {
        const nodes: u32 = @intCast(b.nodes.items.len);
        assert(b.span_net.items.len == b.span_from.items.len);
        const component = try b.gpa.alloc(u32, nodes);
        defer b.gpa.free(component);
        try componentsInto(b.gpa, b.set.n1.items, b.set.n2.items, nodes, component);
        for (b.span_net.items, b.span_from.items, b.span_to.items) |net, from, to| {
            assert(from < to);
            for (component[from..to]) |c| {
                if (c != component[from]) {
                    b.refusal.net = net;
                    return error.Disconnected;
                }
            }
        }
    }

    /// Conductivity and thickness (m) of a described layer; σ = 1/(Rsq · t)
    /// reproduces the sheet resistance through the thickness.
    fn conductor(b: *Builder, layer: u16) Error![2]f64 {
        const s = b.p.stack;
        const rows = @min(s.sheet_res_ohm_sq.len, s.thickness_nm.len, s.height_nm.len);
        const sheet = if (layer < s.sheet_res_ohm_sq.len) s.sheet_res_ohm_sq[layer] else 0.0;
        const thickness_m = (if (layer < s.thickness_nm.len) s.thickness_nm[layer] else 0.0) * 1e-9;
        if (layer >= rows or !(sheet > 0.0) or !std.math.isFinite(sheet)) {
            b.refusal.layer = layer;
            return error.NoSheetResistance;
        }
        if (!(thickness_m > 0.0)) {
            b.refusal.layer = layer;
            return error.NoThickness;
        }
        return .{ 1.0 / (sheet * thickness_m), thickness_m };
    }

    /// A node's place, metres: half a database unit per doubled unit, at the
    /// middle of its layer's thickness.
    fn position(b: *const Builder, key: NodeKey) Vec3 {
        const s = b.p.stack;
        const h = if (key.layer < s.height_nm.len) s.height_nm[key.layer] else 0.0;
        const t = if (key.layer < s.thickness_nm.len) s.thickness_nm[key.layer] else 0.0;
        const z = (h + t / 2.0) * 1e-9;
        return .{ @as(f64, @floatFromInt(key.x)) * b.scale / 2.0, @as(f64, @floatFromInt(key.y)) * b.scale / 2.0, z };
    }

    fn metres(b: *const Builder, v: Dbu) f64 {
        return @as(f64, @floatFromInt(v)) * b.scale;
    }

    /// Every via cut joining two of the net's plates, landed on each: on a
    /// gridded region the cell under the middle of what the cut and the
    /// rectangle share; on a line its centre's projection, pushed as a stop.
    // ponytail: scans every cut on the layer per net; a spatial query if selections meet chip-scale via layers.
    fn landVias(b: *Builder, regions: *const Regions, lines: []const Line, line_layer: []const u16, region_of: []const u32, gridded: []const bool, stops: *std.ArrayList(Stop), vias: *std.ArrayList(Via)) Error!void {
        const rects = regions.rects.items;
        for (b.p.vias.cut, b.p.vias.connects) |cut_layer, plates| {
            const lower = @backingInt(plates[0]);
            const upper = @backingInt(plates[1]);
            var below: Bbox = .empty;
            var above: Bbox = .empty;
            for (rects, line_layer) |r, l| {
                if (l == lower) below = below.merge(r);
                if (l == upper) above = above.merge(r);
            }
            const window = below.intersection(above) orelse continue;
            const rows = b.p.store.polysOnLayer(cut_layer);
            for (rows.start..rows.end) |row| {
                const cut = b.p.store.polyBbox(@fromBackingInt(@intCast(row)));
                if (!cut.overlaps(window)) continue;
                const a = land(rects, line_layer, lower, cut) orelse continue;
                const c = land(rects, line_layer, upper, cut) orelse continue;
                const cl = @backingInt(cut_layer);
                const sheet = b.p.stack.sheet_res_ohm_sq;
                const ohm = if (cl < sheet.len) sheet[cl] else 0.0;
                if (!(ohm > 0.0 and std.math.isFinite(ohm))) {
                    b.refusal.layer = cl;
                    return error.NoSheetResistance;
                }
                const x = cut.xlo + cut.xhi;
                const y = cut.ylo + cut.yhi;
                var landing: [2]Landing = undefined;
                for ([2]u32{ a, c }, &landing) |rect, *out| {
                    if (gridded[region_of[rect]]) {
                        const r = rects[rect];
                        const shared = cut.intersection(r) orelse r;
                        // Half a unit inside the rectangle, so a cut that only
                        // touches its edge still lands on its own cell.
                        out.* = .{ .cell = .{
                            .rect = rect,
                            .x2 = std.math.clamp(shared.xlo + shared.xhi, 2 * r.xlo + 1, 2 * r.xhi - 1),
                            .y2 = std.math.clamp(shared.ylo + shared.yhi, 2 * r.ylo + 1, 2 * r.yhi - 1),
                        } };
                    } else {
                        const along = lines[rect].project(x, y);
                        try stops.append(b.gpa, .{ .rect = rect, .along = along });
                        out.* = .{ .key = lines[rect].key(along, line_layer[rect]) };
                    }
                }
                try vias.append(b.gpa, .{ .from = landing[0], .to = landing[1], .cut = cut, .ohm = ohm });
            }
        }
    }

    /// A port end's node: on a line, its key's node; on a gridded rectangle,
    /// a new terminal node joined to every cell along that edge.
    fn terminal(b: *Builder, end: End, node_of: NodeOf, grids: []const ?CellGrid, region_of: []const u32, line_layer: []const u16, regions: *const Regions) Error!u32 {
        const grid = &(grids[region_of[end.rect]] orelse return node_of.of(end.key));
        const c = try b.conductor(line_layer[end.rect]);
        const node: u32 = @intCast(b.nodes.items.len);
        try b.nodes.append(b.gpa, b.position(end.key));
        try grid.terminalInto(b.gpa, regions.rects.items[end.rect], end.key, node, b.scale, c[1], c[0], b.nodes.items, &b.set);
        return node;
    }
};

/// Where a via cut lands: a node key on a line, or a point (doubled
/// database units) on a gridded rectangle.
const Landing = union(enum) {
    key: NodeKey,
    cell: struct { rect: u32, x2: i64, y2: i64 },
};

const Via = struct { from: Landing, to: Landing, cut: Bbox, ohm: f64 };

/// A stop on a line: the rectangle and the coordinate along its axis.
const Stop = struct {
    rect: u32,
    along: i64,

    fn lessThan(_: void, a: Stop, c: Stop) bool {
        if (a.rect != c.rect) return a.rect < c.rect;
        return a.along < c.along;
    }
};

/// A rectangle end: its node key and the rectangle.
const End = struct {
    key: NodeKey,
    rect: u32,

    fn lessThan(_: void, a: End, c: End) bool {
        const o = NodeKey.order(a.key, c.key);
        if (o != .eq) return o == .lt;
        return a.rect < c.rect;
    }
};

/// A net's line nodes: `base` plus a key's place in the sorted keys.
const NodeOf = struct {
    base: u32,
    keys: []const NodeKey,

    fn of(n: NodeOf, key: NodeKey) u32 {
        const i = std.sort.binarySearch(NodeKey, n.keys, key, orderKey) orelse unreachable;
        return n.base + @as(u32, @intCast(i));
    }

    fn orderKey(a: NodeKey, k: NodeKey) std.math.Order {
        return NodeKey.order(a, k);
    }
};

/// `keep[layer]`: the layer is not one of `problem.global`, whose shapes
/// carry no modelled current. Asserts one entry per store layer.
pub fn keepInto(problem: Problem, keep: []bool) void {
    assert(keep.len == problem.store.layerCount());
    for (keep, 0..) |*k, l| k.* = !stack_mod.isGlobal(problem.global, @fromBackingInt(@intCast(l)));
}

// ---- private ----

/// The rectangle on `layer` that `cut` overlaps most (the lowest index on a
/// tie), or null when it overlaps none.
fn land(rects: []const Bbox, line_layer: []const u16, layer: u16, cut: Bbox) ?u32 {
    var best: ?u32 = null;
    var best_area: geom.DbuArea = -1;
    for (rects, line_layer, 0..) |r, l, i| {
        if (l != layer or !cut.overlaps(r)) continue;
        const shared = if (cut.intersection(r)) |s| s.area() else 0;
        if (shared > best_area) {
            best_area = shared;
            best = @intCast(i);
        }
    }
    return best;
}

fn resolve(landing: Landing, node_of: NodeOf, grids: []const ?CellGrid, region_of: []const u32) u32 {
    return switch (landing) {
        .key => |k| node_of.of(k),
        // A cut lands inside the rectangle it overlaps.
        .cell => |c| grids[region_of[c.rect]].?.cellAt(c.x2, c.y2).?,
    };
}

fn stopEql(a: Stop, c: Stop) bool {
    return a.rect == c.rect and a.along == c.along;
}

fn endEql(a: End, c: End) bool {
    return a.rect == c.rect and NodeKey.eql(a.key, c.key);
}

/// Drops consecutive duplicates in place; returns the kept count.
fn dedup(comptime T: type, items: []T, comptime eql: fn (T, T) bool) usize {
    if (items.len == 0) return 0;
    var kept: usize = 1;
    for (items[1..]) |v| {
        if (eql(v, items[kept - 1])) continue;
        items[kept] = v;
        kept += 1;
    }
    return kept;
}
