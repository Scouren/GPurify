//! The analytical spatial joins. In: every region's rectangles and every
//! via cut as drawn, in one store (`RectStore`), each row tagged with its
//! region's net and node. Out: lateral and interlayer coupling capacitances
//! and via-array resistances, appended to the network. Ported from
//! crates/extract/src/analytical.rs (`rect_store`, `couple_into`,
//! `vias_into`).
//!
//! The joins measure conductors, not drawn polygons: a bar drawn in pieces
//! is one region's rectangles, disjoint, so nothing is counted twice.
//!
//! A slanted region's rows are its trapezoids (report P15): two plates
//! overlap by the area their trapezoids share, a cut lands where it shares
//! a point with one, and its sidewalls couple along its true boundary
//! edges, each pair of parallel facing edges `ε₀εr·t·L/S` with `S` their
//! perpendicular gap (trapezoid.zig `facing`), summed into one element per
//! region and neighbour. Edges at different angles do not couple, as boxes
//! meeting at a corner do not.
//!
//! Contents:
//! - `pub const RectStore = struct`, `RectStore.empty`, `deinit`,
//!   `build(rs: *RectStore, gpa: Allocator, store: *const GeometryStore, cut_layers: []const LayerId, regions: *const Regions, node_of: []const NodeId) Allocator.Error!void`,
//!   `touches(rs: *const RectStore, row: PolyId, box: Bbox) bool`, `holds(rs: *const RectStore, row: PolyId, x: Dbu, y: Dbu) bool`
//! - `pub fn coupleInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void`
//! - `pub fn viasInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const index = geom.index;
const stack_mod = @import("stack.zig");
const Stack = stack_mod.Stack;
const none = stack_mod.none;
const Regions = @import("conductor.zig").Regions;
const trapezoid = @import("trapezoid.zig");
const Slopes = trapezoid.Slopes;
const Trap = trapezoid.Trap;
const Edge = trapezoid.Edge;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;
const closed_form = @import("closed_form.zig");
const pattern = @import("pattern/root.zig");
const analytical = @import("analytical.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const process = @import("process/root.zig");

/// Every region's rectangles (a slanted region's trapezoids) on its layer
/// and every cut on a via layer, in one store, rows grouped by layer.
/// `net[row]` and `node[row]` are the row's region's; a cut's are `none`
/// and `ground`. `slopes[row]` is the row's trapezoid's sides (flat for a
/// rectangle or a cut), and `slant[row]` its slanted region's index in
/// `slant_row`, or `none`: slanted region `k` has row `slant_row[k]` and
/// boundary `edges[edge_start[k]..edge_start[k + 1]]`.
pub const RectStore = struct {
    store: GeometryStore = .empty,
    net: std.ArrayList(u32) = .empty,
    node: std.ArrayList(NodeId) = .empty,
    slopes: std.ArrayList(Slopes) = .empty,
    slant: std.ArrayList(u32) = .empty,
    slant_row: std.ArrayList(u32) = .empty,
    edge_start: std.ArrayList(u32) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    /// The row's region (`none` for a cut).
    region: std.ArrayList(u32) = .empty,
    /// Each region's mask (`process.no_colour` for none), set by the
    /// caller after `build`; empty: no region has one.
    region_colour: []const u8 = &.{},

    pub const empty: RectStore = .{};

    pub fn deinit(rs: *RectStore, gpa: Allocator) void {
        rs.store.deinit(gpa);
        rs.net.deinit(gpa);
        rs.node.deinit(gpa);
        rs.slopes.deinit(gpa);
        rs.slant.deinit(gpa);
        rs.slant_row.deinit(gpa);
        rs.edge_start.deinit(gpa);
        rs.edges.deinit(gpa);
        rs.region.deinit(gpa);
    }

    /// Whether `row` shares a point with `box`, boundaries included.
    pub fn touches(rs: *const RectStore, row: PolyId, box: Bbox) bool {
        const slopes = rs.slopes.items[@backingInt(row)];
        const own = rs.store.polyBbox(row);
        return if (slopes.isFlat()) own.overlaps(box) else trapezoid.touches(.of(own, slopes), box);
    }

    /// Whether `row` holds the point `(x, y)`, boundary included.
    pub fn holds(rs: *const RectStore, row: PolyId, x: Dbu, y: Dbu) bool {
        const slopes = rs.slopes.items[@backingInt(row)];
        const own = rs.store.polyBbox(row);
        if (!slopes.isFlat()) return trapezoid.holds(.of(own, slopes), x, y);
        return x >= own.xlo and x <= own.xhi and y >= own.ylo and y <= own.yhi;
    }

    /// Rebuilds from `regions` (each region's node in `node_of`) and every
    /// polygon of `store` on `cut_layers`.
    pub fn build(rs: *RectStore, gpa: Allocator, store: *const GeometryStore, cut_layers: []const LayerId, regions: *const Regions, node_of: []const NodeId) Allocator.Error!void {
        assert(node_of.len == regions.len());
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        var arrival_net: std.ArrayList(u32) = .empty;
        defer arrival_net.deinit(gpa);
        var arrival_node: std.ArrayList(NodeId) = .empty;
        defer arrival_node.deinit(gpa);
        var arrival_slopes: std.ArrayList(Slopes) = .empty;
        defer arrival_slopes.deinit(gpa);
        var arrival_slant: std.ArrayList(u32) = .empty;
        defer arrival_slant.deinit(gpa);
        var arrival_region: std.ArrayList(u32) = .empty;
        defer arrival_region.deinit(gpa);
        rs.edges.clearRetainingCapacity();
        rs.edge_start.clearRetainingCapacity();
        try rs.edge_start.append(gpa, 0);
        for (0..regions.len()) |region| {
            const slanted = regions.isSlanted(@intCast(region));
            const k: u32 = if (slanted) @intCast(rs.edge_start.items.len - 1) else none;
            if (slanted) {
                try rs.edges.appendSlice(gpa, regions.edgesOf(@intCast(region)));
                try rs.edge_start.append(gpa, @intCast(rs.edges.items.len));
            }
            for (regions.rectsOf(@intCast(region)), regions.slopesOf(@intCast(region))) |r, slopes| {
                if (slopes.isFlat()) {
                    _ = try builder.push(gpa, regions.layer.items[region], &.{ r.xlo, r.xhi, r.xhi, r.xlo }, &.{ r.ylo, r.ylo, r.yhi, r.yhi });
                } else {
                    var xs: [4]Dbu = undefined;
                    var ys: [4]Dbu = undefined;
                    const n = Trap.of(r, slopes).ringOf(&xs, &ys);
                    _ = try builder.push(gpa, regions.layer.items[region], xs[0..n], ys[0..n]);
                }
                try arrival_net.append(gpa, regions.net.items[region]);
                try arrival_node.append(gpa, node_of[region]);
                try arrival_slopes.append(gpa, slopes);
                try arrival_slant.append(gpa, k);
                try arrival_region.append(gpa, @intCast(region));
            }
        }
        const layers = try gpa.dupe(LayerId, cut_layers);
        defer gpa.free(layers);
        std.mem.sortUnstable(LayerId, layers, {}, layerLess);
        for (layers, 0..) |layer, k| {
            if (k > 0 and layers[k - 1] == layer) continue;
            const rows = store.polysOnLayer(layer);
            for (rows.start..rows.end) |row| {
                const ring = store.polyVerts(@fromBackingInt(@intCast(row)));
                _ = try builder.push(gpa, layer, ring.xs, ring.ys);
                try arrival_net.append(gpa, none);
                try arrival_node.append(gpa, .ground);
                try arrival_slopes.append(gpa, .flat);
                try arrival_slant.append(gpa, none);
                try arrival_region.append(gpa, none);
            }
        }
        var permutation: std.ArrayList(u32) = .empty;
        defer permutation.deinit(gpa);
        try builder.finish(gpa, @intCast(store.layerCount()), &rs.store, &permutation);
        try rs.net.resize(gpa, permutation.items.len);
        try rs.node.resize(gpa, permutation.items.len);
        try rs.slopes.resize(gpa, permutation.items.len);
        try rs.slant.resize(gpa, permutation.items.len);
        try rs.region.resize(gpa, permutation.items.len);
        for (permutation.items, rs.region.items) |old, *region| region.* = arrival_region.items[old];
        try rs.slant_row.resize(gpa, rs.edge_start.items.len - 1);
        @memset(rs.slant_row.items, none);
        for (permutation.items, rs.net.items, rs.node.items, rs.slopes.items, rs.slant.items, 0..) |old, *net, *node, *slopes, *slant, row| {
            net.* = arrival_net.items[old];
            node.* = arrival_node.items[old];
            slopes.* = arrival_slopes.items[old];
            slant.* = arrival_slant.items[old];
            if (slant.* != none and rs.slant_row.items[slant.*] == none) rs.slant_row.items[slant.*] = @intCast(row);
        }
        for (rs.slant_row.items) |row| assert(row != none);
    }
};

/// Marks a neighbour that is a slanted region, not a row.
const slanted_bit: u32 = 1 << 31;

/// Appends lateral coupling (same layer, facing within `halo` thicknesses,
/// `ε₀εr·t·L/S`) and interlayer coupling (overlapping plates on two
/// conductor layers, `ε₀εr·A/d`, `εr` the dielectric above the lower plate)
/// between rectangles of different nets, each pair once, lower net first.
/// A `pex_fill` layer (`Problem.fill`) at another conductor layer's height
/// and thickness couples sideways to it as if the two were one layer: the
/// other layer's dielectric, reach and process effects.
/// A non-positive or non-finite value is left out. A layer's process
/// effects (process/root.zig) move a mask-2 row by the mask shift before a
/// pair of two masks is measured, and read the pair's coupling by the
/// layer's cross-section; `Shorted` when a shift closes a gap or sloped
/// walls meet, naming the layer.
pub fn coupleInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void {
    const store = &rects.store;
    const stack = problem.stack;
    var index_a: index.SpatialIndex = .empty;
    defer index_a.deinit(gpa);
    var index_b: index.SpatialIndex = .empty;
    defer index_b.deinit(gpa);
    var pairs: std.ArrayList(index.Pair) = .empty;
    defer pairs.deinit(gpa);
    var neighbours: std.ArrayList([2]u32) = .empty;
    defer neighbours.deinit(gpa);
    const per_um: f64 = @floatFromInt(problem.grid.dbu_per_um);
    for (problem.conductors, 0..) |layer, position| {
        const row = stackRow(stack, layer) orelse continue;
        const thickness_nm = stack_mod.value(stack.thickness_nm, row);
        const coefficient = closed_form.epsilon0_af_per_um * stack_mod.value(stack.dielectric_k, row) * thickness_nm / closed_form.nm_per_um;
        const reach = @min(thickness_nm * per_um / closed_form.nm_per_um * problem.halo, @as(f64, @floatFromInt(geom.max_abs_dbu)));
        // Truncated as Rust's `as` does; a NaN or sub-unit reach is none.
        const halo: Dbu = if (reach >= 1.0) @intFromFloat(reach) else 0;
        // A table layer's couplings are the pattern lookup's.
        if (coefficient > 0.0 and halo > 0 and !pattern.covers(problem.patterns, layer)) {
            try index_a.build(gpa, store, layer);
            try index.candidatePairsInto(gpa, store, &index_a, halo, &pairs);
            try lateralInto(gpa, rects, problem, layer, pairs.items, &neighbours, out, refusal);
        }
        // Each layer pair once; lower and upper come from the stack heights.
        for (problem.conductors[position + 1 ..]) |above| {
            if (pattern.covers(problem.patterns, layer) or pattern.covers(problem.patterns, above)) continue;
            const other = stackRow(stack, above) orelse continue;
            if (coplanarFill(problem, .{ layer, above }, .{ row, other })) |metal| {
                if (halo > 0) {
                    try index_b.build(gpa, store, above);
                    try index.crossLayerPairsInto(gpa, store, layer, &index_b, halo, &pairs);
                    try lateralInto(gpa, rects, problem, metal, pairs.items, &neighbours, out, refusal);
                }
                continue;
            }
            const low_first = stack_mod.value(stack.height_nm, row) <= stack_mod.value(stack.height_nm, other);
            const lower = if (low_first) row else other;
            const upper = if (low_first) other else row;
            const gap_nm = stack_mod.value(stack.height_nm, upper) - (stack_mod.value(stack.height_nm, lower) + stack_mod.value(stack.thickness_nm, lower));
            if (!(gap_nm > 0.0)) continue;
            const k = stack_mod.value(stack.dielectric_k, lower);
            if (!(k > 0.0)) continue;
            const per_um2 = closed_form.epsilon0_af_per_um * k / (gap_nm / closed_form.nm_per_um);
            try index_b.build(gpa, store, if (low_first) above else layer);
            try index.crossLayerPairsInto(gpa, store, if (low_first) layer else above, &index_b, 0, &pairs);
            for (pairs.items) |p| {
                if (sameNet(rects, p)) continue;
                const slopes = [2]Slopes{ rects.slopes.items[@backingInt(p.a)], rects.slopes.items[@backingInt(p.b)] };
                if (!slopes[0].isFlat() or !slopes[1].isFlat()) {
                    const area = trapezoid.overlapArea(.of(store.polyBbox(p.a), slopes[0]), .of(store.polyBbox(p.b), slopes[1]));
                    if (area > 0.0) try pushCoupling(gpa, rects, p, closed_form.groundCapacitanceOf(per_um2, 0.0, area, 0.0, problem.grid), out);
                    continue;
                }
                const overlap = store.polyBbox(p.a).intersection(store.polyBbox(p.b)) orelse continue;
                if (overlap.width() <= 0 or overlap.height() <= 0) continue;
                try pushCoupling(gpa, rects, p, closed_form.groundCapacitance(per_um2, 0.0, overlap.area(), 0, problem.grid), out);
            }
        }
    }
}

/// Appends one resistor per via array: the cuts of a via row that land on
/// the same two regions, `Rcut / n`. A cut lands on the lowest region whose
/// rectangle shares a point with its box, touching included, as net
/// extraction joins; a cut missing a plate is left out, and a via into a
/// global layer joins nothing. Errors: `UndescribedVia`, naming the first
/// via row with a landed cut and no resistance per cut.
pub fn viasInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void {
    const no_region = std.math.maxInt(u32);
    const store = &rects.store;
    var plate_index: index.SpatialIndex = .empty;
    defer plate_index.deinit(gpa);
    var pairs: std.ArrayList(index.Pair) = .empty;
    defer pairs.deinit(gpa);
    // By the cut's row: the lowest node on each side; a miss keeps the sentinel.
    const landing = try gpa.alloc([2]u32, store.polyCount());
    defer gpa.free(landing);
    @memset(landing, .{ no_region, no_region });
    var arrays: std.ArrayList([2]u32) = .empty;
    defer arrays.deinit(gpa);
    // A via layer with process effects: each cut's covered area per side.
    const covered = try gpa.alloc([2]f64, store.polyCount());
    defer gpa.free(covered);
    @memset(covered, .{ 0, 0 });
    var cut_ohm: std.ArrayList(f64) = .empty;
    defer cut_ohm.deinit(gpa);
    for (problem.vias.cut, problem.vias.connects) |cut_layer, plates| {
        if (stack_mod.isGlobal(problem.global, plates[0]) or stack_mod.isGlobal(problem.global, plates[1])) continue;
        for (plates, 0..) |plate_layer, side| {
            try plate_index.build(gpa, store, plate_layer);
            try index.crossLayerPairsInto(gpa, store, cut_layer, &plate_index, 0, &pairs);
            for (pairs.items) |p| {
                if (!rects.touches(p.b, store.polyBbox(p.a))) continue;
                const slot = &landing[@backingInt(p.a)][side];
                slot.* = @min(slot.*, @backingInt(rects.node.items[@backingInt(p.b)]));
                if (store.polyBbox(p.a).intersection(store.polyBbox(p.b))) |meet| covered[@backingInt(p.a)][side] += @floatFromInt(meet.area());
            }
        }
        arrays.clearRetainingCapacity();
        cut_ohm.clearRetainingCapacity();
        const effect = problem.effects.viaOf(cut_layer);
        const law = for (problem.cut_laws) |c| (if (c.layer == cut_layer) break c.ohm_um2) else null;
        const cuts = store.polysOnLayer(cut_layer);
        for (landing[cuts.start..cuts.end], covered[cuts.start..cuts.end], cuts.start..) |*l, *cover, row| {
            defer cover.* = .{ 0, 0 };
            defer l.* = .{ no_region, no_region };
            if (l[0] == no_region or l[1] == no_region) continue;
            try arrays.append(gpa, l.*);
            if (effect == null and law == null) continue;
            if (!stack_mod.described(problem.stack, cut_layer)) continue;
            const box = store.polyBbox(@fromBackingInt(@intCast(row)));
            const area: f64 = @floatFromInt(box.area());
            const per_um: f64 = @floatFromInt(problem.grid.dbu_per_um);
            const per_cut = if (law) |ohm_um2| lawOhm(store, @fromBackingInt(@intCast(row)), ohm_um2, per_um) else problem.stack.sheet_res_ohm_sq[@backingInt(cut_layer)];
            const e = effect orelse {
                try cut_ohm.append(gpa, per_cut);
                continue;
            };
            var clamped = false;
            const ohm = process.cutOhm(e, per_cut, area / (per_um * per_um), @min(1.0, @min(cover[0], cover[1]) / area), null, &clamped) catch |err| {
                refusal.layer = cut_layer;
                return err;
            };
            if (clamped) if (problem.clamps) |c| try c.note(gpa, cut_layer);
            try cut_ohm.append(gpa, ohm);
        }
        if (arrays.items.len == 0) continue;
        if (!stack_mod.described(problem.stack, cut_layer)) {
            refusal.layer = cut_layer;
            return error.UndescribedVia;
        }
        if (effect != null or law != null) {
            try parallelInto(gpa, arrays.items, cut_ohm.items, out);
            continue;
        }
        std.mem.sortUnstable([2]u32, arrays.items, {}, pairLess);
        const per_cut = problem.stack.sheet_res_ohm_sq[@backingInt(cut_layer)];
        var at: usize = 0;
        while (at < arrays.items.len) {
            var end = at + 1;
            while (end < arrays.items.len and std.mem.eql(u32, &arrays.items[end], &arrays.items[at])) end += 1;
            const key = arrays.items[at];
            try out.push(gpa, .at(key[0]), .at(key[1]), .resistance, closed_form.viaResistance(per_cut, @intCast(end - at)));
            at = end;
        }
    }
}

// ---- private ----

/// A cut's resistance under its layer's area law: `ohm_um2` over its drawn
/// area in µm².
fn lawOhm(store: *const GeometryStore, cut: PolyId, ohm_um2: f64, per_um: f64) f64 {
    const ring = store.polyVerts(cut);
    const area = @as(f64, @floatFromInt(@abs(geom.ops.area2(ring.xs, ring.ys)))) / 2.0 / (per_um * per_um);
    assert(area > 0.0 and ohm_um2 > 0.0);
    return ohm_um2 / area;
}

/// One resistor per pair of landings: the cuts that join the same two
/// regions in parallel, `1 / Σ 1/Rᵢ`, in ascending order of the pair.
fn parallelInto(gpa: Allocator, pairs: [][2]u32, ohm: []f64, out: *ParasiticNetwork) Allocator.Error!void {
    assert(pairs.len == ohm.len);
    const order = try gpa.alloc(u32, pairs.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sortUnstable(u32, order, pairs, struct {
        fn less(p: [][2]u32, a: u32, b: u32) bool {
            return pairLess({}, p[a], p[b]) or (std.mem.eql(u32, &p[a], &p[b]) and a < b);
        }
    }.less);
    var at: usize = 0;
    while (at < order.len) {
        const key = pairs[order[at]];
        var conductance: f64 = 0.0;
        var end = at;
        while (end < order.len and std.mem.eql(u32, &pairs[order[end]], &key)) : (end += 1) conductance += 1.0 / ohm[order[end]];
        try out.push(gpa, .at(key[0]), .at(key[1]), .resistance, 1.0 / conductance);
        at = end;
    }
}

/// The two rows' boxes, the one on mask 2 moved by the layer's mask shift
/// when the two are on different masks; null when the move makes them
/// overlap or touch along an edge (the gap closed).
fn shifted(rects: *const RectStore, effect: ?*const process.Layer, a: Bbox, b: Bbox, p: index.Pair, grid: geom.Grid) ?[2]Bbox {
    const e = effect orelse return .{ a, b };
    const c = e.colour orelse return .{ a, b };
    if (rects.region_colour.len == 0) return .{ a, b };
    const ca = rects.region_colour[rects.region.items[@backingInt(p.a)]];
    const cb = rects.region_colour[rects.region.items[@backingInt(p.b)]];
    if (ca == cb) return .{ a, b };
    const per_nm: f64 = @as(f64, @floatFromInt(grid.dbu_per_um)) / 1000.0;
    const dx: Dbu = @intFromFloat(@round(c.shift_nm[0] * per_nm));
    const dy: Dbu = @intFromFloat(@round(c.shift_nm[1] * per_nm));
    var out = [2]Bbox{ a, b };
    const moved = &out[if (ca == 1) 0 else 1];
    moved.* = .{ .xlo = moved.xlo + dx, .xhi = moved.xhi + dx, .ylo = moved.ylo + dy, .yhi = moved.yhi + dy };
    // Overlapping, or touching along an edge: the shift closed the gap.
    const run_x = @min(out[0].xhi, out[1].xhi) - @max(out[0].xlo, out[1].xlo);
    const run_y = @min(out[0].yhi, out[1].yhi) - @max(out[0].ylo, out[1].ylo);
    if (run_x >= 0 and run_y >= 0 and run_x + run_y > 0) return null;
    return out;
}

/// Lateral coupling over `pairs` (same layer, or a `pex_fill` layer and
/// the coplanar `layer`), read as `layer`'s: its dielectric, thickness,
/// reach and process effects; none when it has no positive coefficient or
/// reach. `Shorted` when a shift closes a gap.
fn lateralInto(gpa: Allocator, rects: *const RectStore, problem: Problem, layer: LayerId, pairs: []const index.Pair, neighbours: *std.ArrayList([2]u32), out: *ParasiticNetwork, refusal: *Refusal) Error!void {
    const store = &rects.store;
    const row = stackRow(problem.stack, layer).?;
    const thickness_nm = stack_mod.value(problem.stack.thickness_nm, row);
    const k = stack_mod.value(problem.stack.dielectric_k, row);
    const coefficient = closed_form.epsilon0_af_per_um * k * thickness_nm / closed_form.nm_per_um;
    const reach = @min(thickness_nm * @as(f64, @floatFromInt(problem.grid.dbu_per_um)) / closed_form.nm_per_um * problem.halo, @as(f64, @floatFromInt(geom.max_abs_dbu)));
    if (!(coefficient > 0.0) or !(reach >= 1.0)) return;
    const halo: Dbu = @intFromFloat(reach);
    const effect = problem.effects.layerOf(layer);
    neighbours.clearRetainingCapacity();
    for (pairs) |p| {
        if (sameNet(rects, p)) continue;
        if (rects.slant.items[@backingInt(p.a)] != none or rects.slant.items[@backingInt(p.b)] != none) {
            try neighbours.append(gpa, neighbourOf(rects, p));
            continue;
        }
        const boxes = shifted(rects, effect, store.polyBbox(p.a), store.polyBbox(p.b), p, problem.grid) orelse {
            refusal.layer = layer;
            return error.Shorted;
        };
        const f = facing(boxes[0], boxes[1]) orelse continue;
        const plain = closed_form.couplingCapacitance(coefficient, f.run, f.gap, problem.grid);
        const per_um_run = if (effect) |e| process.lateralAfPerUm(e.profile, k, thickness_nm / closed_form.nm_per_um, closed_form.micrometres(f.gap, problem.grid)) else null;
        if (per_um_run) |v| if (std.math.isInf(v)) {
            refusal.layer = layer;
            return error.Shorted;
        };
        const ff = if (per_um_run) |v| v * closed_form.micrometres(f.run, problem.grid) / 1000.0 else plain;
        try pushCoupling(gpa, rects, p, ff, out);
    }
    try slantedLateral(gpa, rects, neighbours.items, coefficient, halo, problem.grid, out);
}

/// The layer whose cross-section two coplanar layers couple by when one
/// is a `pex_fill` layer at the other's height and thickness (the other,
/// or the first when both are fill); null otherwise.
fn coplanarFill(problem: Problem, layers: [2]LayerId, rows: [2]usize) ?LayerId {
    const fill = [2]bool{ std.mem.findScalar(LayerId, problem.fill, layers[0]) != null, std.mem.findScalar(LayerId, problem.fill, layers[1]) != null };
    if (!fill[0] and !fill[1]) return null;
    const stack = problem.stack;
    const h = [2]f64{ stack_mod.value(stack.height_nm, rows[0]), stack_mod.value(stack.height_nm, rows[1]) };
    const t = [2]f64{ stack_mod.value(stack.thickness_nm, rows[0]), stack_mod.value(stack.thickness_nm, rows[1]) };
    if (!(t[0] > 0.0) or !std.math.isFinite(h[0]) or h[0] != h[1] or t[0] != t[1]) return null;
    return if (fill[0] and !fill[1]) layers[1] else layers[0];
}

/// A layer's stack row, or null past the stack.
fn stackRow(stack: Stack, layer: LayerId) ?usize {
    const row = @backingInt(layer);
    return if (row < stack.sheet_res_ohm_sq.len) row else null;
}

/// Whether a pair is on one net, or touches a cut (no net).
fn sameNet(rects: *const RectStore, p: index.Pair) bool {
    const a = rects.net.items[@backingInt(p.a)];
    const b = rects.net.items[@backingInt(p.b)];
    return a == b or a == none or b == none;
}

/// The run two same-layer boxes share and the gap across it; null for a
/// corner, an overlap, or touching boxes.
fn facing(a: Bbox, b: Bbox) ?struct { run: Dbu, gap: Dbu } {
    const along_x = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
    const along_y = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
    if (along_x > 0 and along_y < 0) return .{ .run = along_x, .gap = -along_y };
    if (along_y > 0 and along_x < 0) return .{ .run = along_y, .gap = -along_x };
    return null;
}

/// A slanted row's pair as `[slanted region, neighbour]`: the neighbour a
/// row, or, with `slanted_bit` set, another slanted region (the pair then
/// lower index first, so each is met once).
fn neighbourOf(rects: *const RectStore, p: index.Pair) [2]u32 {
    const a = rects.slant.items[@backingInt(p.a)];
    const b = rects.slant.items[@backingInt(p.b)];
    assert(a != none or b != none);
    if (a != none and b != none) return .{ @min(a, b), slanted_bit | @max(a, b) };
    return if (a != none) .{ a, @backingInt(p.b) } else .{ b, @backingInt(p.a) };
}

/// Each slanted region's lateral coupling to each neighbour within `halo`
/// (`neighbours`, any order, repeats allowed): its boundary edges against
/// the neighbour's (a row's four sides, or a slanted region's boundary),
/// every facing pair with a perpendicular gap within `halo`, summed into
/// one element.
fn slantedLateral(gpa: Allocator, rects: *const RectStore, neighbours: [][2]u32, coefficient: f64, halo: Dbu, grid: geom.Grid, out: *ParasiticNetwork) Allocator.Error!void {
    std.mem.sortUnstable([2]u32, neighbours, {}, pairLess);
    var last: ?[2]u32 = null;
    for (neighbours) |pair| {
        if (last != null and std.mem.eql(u32, &last.?, &pair)) continue;
        last = pair;
        const own = edgesOf(rects, pair[0]);
        var sides: [4]Edge = undefined;
        const other: []const Edge = if (pair[1] & slanted_bit != 0) edgesOf(rects, pair[1] & ~slanted_bit) else blk: {
            const b = rects.store.polyBbox(@fromBackingInt(pair[1]));
            sides = .{
                .{ .x0 = b.xlo, .y0 = b.ylo, .x1 = b.xhi, .y1 = b.ylo },
                .{ .x0 = b.xhi, .y0 = b.ylo, .x1 = b.xhi, .y1 = b.yhi },
                .{ .x0 = b.xhi, .y0 = b.yhi, .x1 = b.xlo, .y1 = b.yhi },
                .{ .x0 = b.xlo, .y0 = b.yhi, .x1 = b.xlo, .y1 = b.ylo },
            };
            break :blk &sides;
        };
        var ff: f64 = 0.0;
        for (own) |e| for (other) |f| {
            const facing_pair = trapezoid.facing(e, f) orelse continue;
            if (@as(f64, @floatFromInt(facing_pair.gap)) / facing_pair.norm > @as(f64, @floatFromInt(halo))) continue;
            ff += closed_form.couplingCapacitance(coefficient, facing_pair.run, facing_pair.gap, grid);
        };
        const row_b: u32 = if (pair[1] & slanted_bit != 0) rects.slant_row.items[pair[1] & ~slanted_bit] else pair[1];
        try pushCoupling(gpa, rects, .{ .a = @fromBackingInt(rects.slant_row.items[pair[0]]), .b = @fromBackingInt(row_b) }, ff, out);
    }
}

fn edgesOf(rects: *const RectStore, k: u32) []const Edge {
    return rects.edges.items[rects.edge_start.items[k]..rects.edge_start.items[k + 1]];
}

/// One coupling element between the rows' nodes, lower net first.
fn pushCoupling(gpa: Allocator, rects: *const RectStore, p: index.Pair, ff: f64, out: *ParasiticNetwork) Allocator.Error!void {
    if (!(ff > 0.0 and std.math.isFinite(ff))) return;
    const a = @backingInt(p.a);
    const b = @backingInt(p.b);
    const a_first = rects.net.items[a] < rects.net.items[b];
    const lo = if (a_first) a else b;
    const hi = if (a_first) b else a;
    try out.push(gpa, rects.node.items[lo], rects.node.items[hi], .coupling_cap, ff);
}

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn pairLess(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
