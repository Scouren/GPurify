//! Coupling between shapes side by side on one layer. In: every region's
//! rectangles and slanted boundaries (`RectStore`), the stack, the process
//! effects. Out, into `Shares`: every pair of sidewalls that face each other
//! priced over the run they do, and every stretch of sidewall that faces
//! none, by the fringe forms (fringe.zig). On a layer the deck states no
//! fringe or height for, the walls are plates alone, `ε₀εr·t·L/S` over the
//! run `L` across the gap `S`. Ported from crates/extract/src/analytical.rs
//! (`couple_into`), which had the plates.
//!
//! Metal in the gap takes the field: from each sidewall the nearest shape
//! is the one it faces, and what stands behind that one, by any stretch of
//! the run, is not coupled over that stretch, whatever net is between. Of
//! ten sky130 met1 wires at 0.14 um FastCap gives a wire's second neighbour
//! 5 % of its nearest one's coupling, and `t·L/S` alone would give it a
//! third (docs, PEX-003).
//!
//! The rows measured are conductors, not drawn polygons: a bar drawn in
//! pieces is one region's rectangles, disjoint, so nothing is counted
//! twice. A slanted region (report P15) couples along its true boundary
//! edges, each pair of parallel facing edges with `S` their perpendicular
//! gap (trapezoid.zig `facing`); edges at different angles do not couple,
//! as boxes meeting at a corner do not. Its pairs are not shielded and it
//! shields none.
//!
//! Contents:
//! - `pub fn coupleInto(gpa: Allocator, rects: *const RectStore, problem: Problem, shares: *Shares, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const index = geom.index;
const stack_mod = @import("stack.zig");
const none = stack_mod.none;
const RectStore = @import("rects.zig").RectStore;
const trapezoid = @import("trapezoid.zig");
const Edge = trapezoid.Edge;
const Shares = @import("shares.zig").Shares;
const fringe = @import("fringe.zig");
const wire = @import("wire_fringe.zig");
const closed_form = @import("closed_form.zig");
const pattern = @import("pattern/root.zig");
const analytical = @import("analytical.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const process = @import("process/root.zig");

/// Marks a neighbour that is a slanted region, not a row.
const slanted_bit: u32 = 1 << 31;

/// What a pair of layers couples sideways by: the layer whose dielectric
/// `k`, thickness, reach and effects hold.
const Side = struct {
    layer: LayerId,
    k: f64,
    thickness_nm: f64,
    /// aF per µm of run at 1 µm of gap.
    coefficient: f64,
    /// The farthest gap that couples.
    halo: Dbu,
    effect: ?*const process.Layer,

    /// Null when `layer` has no positive coefficient or reach.
    fn of(problem: Problem, layer: LayerId) ?Side {
        const row = @backingInt(layer);
        if (row >= problem.stack.sheet_res_ohm_sq.len) return null;
        const thickness_nm = stack_mod.value(problem.stack.thickness_nm, row);
        const k = stack_mod.value(problem.stack.dielectric_k, row);
        const coefficient = closed_form.epsilon0_af_per_um * k * thickness_nm / closed_form.nm_per_um;
        const per_um: f64 = @floatFromInt(problem.grid.dbu_per_um);
        const reach = @min(thickness_nm * per_um / closed_form.nm_per_um * problem.halo, @as(f64, @floatFromInt(geom.max_abs_dbu)));
        // A NaN fails both; the reach is truncated as Rust's `as` does.
        if (!(coefficient > 0.0) or !(reach >= 1.0)) return null;
        return .{ .layer = layer, .k = k, .thickness_nm = thickness_nm, .coefficient = coefficient, .halo = @intFromFloat(reach), .effect = problem.effects.layerOf(layer) };
    }
};

/// A shape near the one looked from: its row, its box after the mask
/// shift, and the side it couples by.
const Near = struct {
    row: u32,
    box: Bbox,
    side: u32,

    /// Nearest in the direction looked in first.
    fn less(by: NearBy, a: Near, b: Near) bool {
        const at = if (by.up) [2]Dbu{ along(a.box, by.axis)[0], along(b.box, by.axis)[0] } else .{ -along(a.box, by.axis)[1], -along(b.box, by.axis)[1] };
        return at[0] < at[1] or (at[0] == at[1] and a.row < b.row);
    }
};

/// The direction a sidewall looks in: along `axis`, toward greater
/// coordinates when `up`.
const NearBy = struct { axis: u1, up: bool };

/// One layer's shapes against those that share its plane, and the lists a
/// shape's look around needs, reused.
const Plane = struct {
    gpa: Allocator,
    rects: *const RectStore,
    problem: Problem,
    refusal: *Refusal,
    shares: *Shares,
    pricer: fringe.Pricer,
    /// The layer in hand's own side in `sides`, null when it has none.
    own_side: ?u32 = null,
    sides: std.ArrayList(Side) = .empty,
    /// Per side, the layer looked at and its index.
    layers: std.ArrayList(LayerId) = .empty,
    indexes: std.ArrayList(index.SpatialIndex) = .empty,
    pairs: std.ArrayList(index.Pair) = .empty,
    near: std.ArrayList(Near) = .empty,
    /// The stretches of a sidewall no shape stands before yet, ascending.
    open: std.ArrayList([2]Dbu) = .empty,
    rest: std.ArrayList([2]Dbu) = .empty,
    /// Pairs with a slanted region (`neighbourOf`), each with its side.
    slanted: std.ArrayList(struct { side: u32, pair: [2]u32 }) = .empty,

    fn deinit(p: *Plane) void {
        for (p.indexes.items) |*i| i.deinit(p.gpa);
        inline for (.{ "sides", "layers", "indexes", "pairs", "near", "open", "rest", "slanted" }) |f| @field(p, f).deinit(p.gpa);
        p.pricer.deinit();
    }

    /// Lists `position`'s layer, and every one coplanar with it by a
    /// `pex_fill` layer, with an index of each.
    fn start(p: *Plane, position: usize) Allocator.Error!void {
        const conductors = p.problem.conductors;
        const layer = conductors[position];
        p.sides.clearRetainingCapacity();
        p.layers.clearRetainingCapacity();
        p.own_side = null;
        if (pattern.covers(p.problem.patterns, layer)) return; // the tables' own
        for (conductors, 0..) |other, i| {
            if (std.mem.findScalar(LayerId, conductors[0..i], other) != null or pattern.covers(p.problem.patterns, other)) continue;
            // In deck order, so the layer named is the same from both.
            const by = if (other == layer) layer else coplanarFill(p.problem, if (i < position) .{ other, layer } else .{ layer, other }) orelse continue;
            const side = Side.of(p.problem, by) orelse continue;
            if (other == layer) p.own_side = @intCast(p.sides.items.len);
            try p.sides.append(p.gpa, side);
            try p.layers.append(p.gpa, other);
            if (p.indexes.items.len < p.sides.items.len) try p.indexes.append(p.gpa, .empty);
            try p.indexes.items[p.sides.items.len - 1].build(p.gpa, &p.rects.store, other);
        }
    }

    /// The mask `row` is on, 0 for any on a layer whose masks do not shift.
    fn colourOf(p: *const Plane, row: u32, side: Side) u8 {
        const effect = side.effect orelse return 0;
        if (effect.colour == null or p.rects.region_colour.len == 0) return 0;
        return p.rects.region_colour[p.rects.region.items[row]];
    }

    /// `row`'s box, moved by its layer's mask shift when it is on mask 2.
    fn boxOf(p: *const Plane, row: u32, side: Side) Bbox {
        const box = p.rects.store.polyBbox(@fromBackingInt(row));
        if (p.colourOf(row, side) != 1) return box;
        const colour = side.effect.?.colour.?;
        const per_nm: f64 = @as(f64, @floatFromInt(p.problem.grid.dbu_per_um)) / 1000.0;
        const dx: Dbu = @intFromFloat(@round(colour.shift_nm[0] * per_nm));
        const dy: Dbu = @intFromFloat(@round(colour.shift_nm[1] * per_nm));
        return .{ .xlo = box.xlo + dx, .xhi = box.xhi + dx, .ylo = box.ylo + dy, .yhi = box.yhi + dy };
    }

    /// Prices row `a`'s four sidewalls: what faces it to its right and above
    /// it, so every pair is met once, from its left or lower shape, and what
    /// faces nothing on any side. A pair with a slanted region goes to
    /// `slanted`, once each. `Shorted` when a mask shift closes a gap.
    fn look(p: *Plane, a: u32) Error!void {
        const rects = p.rects;
        const own_slanted = rects.slant.items[a] != none;
        p.near.clearRetainingCapacity();
        for (p.sides.items, p.indexes.items[0..p.sides.items.len], 0..) |side, *ix, k| {
            p.pairs.clearRetainingCapacity();
            try index.pairsOfAppend(p.gpa, &rects.store, @fromBackingInt(a), ix, side.halo, &p.pairs);
            for (p.pairs.items) |pair| {
                const b = @backingInt(pair.b);
                if (b == a or rects.isAbsent(b)) continue;
                if (own_slanted or rects.slant.items[b] != none) {
                    if (a < b and !rects.sameNet(a, b)) try p.slanted.append(p.gpa, .{ .side = @intCast(k), .pair = neighbourOf(rects, pair) });
                    continue;
                }
                const own = p.boxOf(a, side);
                const box = p.boxOf(b, side);
                const run = [2]Dbu{ @min(own.xhi, box.xhi) - @max(own.xlo, box.xlo), @min(own.yhi, box.yhi) - @max(own.ylo, box.ylo) };
                // Two nets' shapes moved onto each other, or edge to edge.
                const closed = run[0] >= 0 and run[1] >= 0 and run[0] + run[1] > 0;
                if (closed and p.colourOf(a, side) != p.colourOf(b, side) and !rects.sameNet(a, b)) return p.shorted(side);
                if (run[0] > 0 or run[1] > 0) try p.near.append(p.gpa, .{ .row = b, .box = box, .side = @intCast(k) });
            }
        }
        if (own_slanted) return;
        for ([2]u1{ 0, 1 }) |axis| for ([2]bool{ true, false }) |up| try p.sidewall(a, axis, up);
    }

    fn shorted(p: *Plane, side: Side) Error {
        p.refusal.layer = side.layer;
        return error.Shorted;
    }

    /// Prices `a`'s sidewall on `axis`, the right or upper one when `up`:
    /// what it faces, nearest first, each shape taking the stretches still
    /// open, then what is left open. The left and lower walls' facing pairs
    /// were priced from the other shape.
    fn sidewall(p: *Plane, a: u32, axis: u1, up: bool) Error!void {
        std.mem.sortUnstable(Near, p.near.items, NearBy{ .axis = axis, .up = up }, Near.less);
        const own_index = p.own_side orelse return;
        const drawn = p.boxOf(a, p.sides.items[own_index]);
        p.open.clearRetainingCapacity();
        try p.open.append(p.gpa, across(drawn, axis));
        for (p.near.items) |n| {
            if (p.open.items.len == 0) return;
            const side = p.sides.items[n.side];
            const own = p.boxOf(a, side);
            const edges = if (up) [2]Dbu{ along(own, axis)[1], along(n.box, axis)[0] } else .{ along(own, axis)[0], along(n.box, axis)[1] };
            const gap = if (up) edges[1] - edges[0] else edges[0] - edges[1];
            if (gap < 0) continue;
            const span = across(n.box, axis);
            p.rest.clearRetainingCapacity();
            for (p.open.items) |o| {
                const lo = @max(o[0], span[0]);
                const hi = @min(o[1], span[1]);
                if (hi <= lo) {
                    try p.rest.append(p.gpa, o);
                    continue;
                }
                if (o[0] < lo) try p.rest.append(p.gpa, .{ o[0], lo });
                if (hi < o[1]) try p.rest.append(p.gpa, .{ hi, o[1] });
                if (gap > 0 and up) try p.facing(.{ a, n.row }, side, axis, edges, .{ lo, hi });
            }
            std.mem.swap(std.ArrayList([2]Dbu), &p.open, &p.rest);
        }
        const side = p.sides.items[own_index];
        if (!p.pricer.prices(side.layer)) return;
        const edge = along(drawn, axis)[@intFromBool(up)];
        for (p.open.items) |run| try p.pricer.price(.{
            .row = a,
            .other = null,
            .side = .{ .layer = side.layer, .k = side.k, .reach = side.halo },
            .axis = axis,
            .up = up,
            .edge = edge,
            .far = if (up) edge + side.halo else edge - side.halo,
            .run = run,
        }, p.shares);
    }

    /// Prices two sidewalls that face each other from `edges[0]` to
    /// `edges[1]` over `run`: the first wall is `rows[0]`'s upper one.
    fn facing(p: *Plane, rows: [2]u32, side: Side, axis: u1, edges: [2]Dbu, run: [2]Dbu) Error!void {
        assert(run[0] < run[1] and edges[0] < edges[1]);
        const grid = p.problem.grid;
        const gap = edges[1] - edges[0];
        const length = run[1] - run[0];
        const priced = p.pricer.prices(side.layer);
        if (priced) try p.pricer.price(.{
            .row = rows[0],
            .other = rows[1],
            .side = .{ .layer = side.layer, .k = side.k, .reach = side.halo },
            .axis = axis,
            .up = true,
            .edge = edges[0],
            .far = edges[1],
            .run = run,
        }, p.shares);
        if (p.rects.sameNet(rows[0], rows[1])) return;
        const plain = closed_form.couplingCapacitance(side.coefficient, length, gap, grid);
        const wall = blk: {
            const e = side.effect orelse break :blk plain;
            const per_um = process.lateralAfPerUm(e.profile, side.k, side.thickness_nm / closed_form.nm_per_um, closed_form.micrometres(gap, grid)) orelse break :blk plain;
            if (std.math.isInf(per_um)) return p.shorted(side);
            break :blk per_um * closed_form.micrometres(length, grid) / 1000.0;
        };
        // The fringe forms hold the walls as plates; a layer's cross-section
        // changes those and not the fringe.
        const near = wire.nearness(closed_form.micrometres(gap, grid), closed_form.micrometres(side.halo, grid));
        try p.shares.add(p.gpa, p.rects, rows, if (priced) near * (wall - plain) else wall);
    }
};

/// Adds the lateral coupling and the fringe of every sidewall to `shares`:
/// per pair of regions on one layer the sidewalls that face each other
/// within `halo` thicknesses with nothing between, and what each side's
/// fringe gives the metal over and under it (fringe.zig).
/// A `pex_fill` layer (`Problem.fill`) at another conductor layer's height
/// and thickness couples sideways to it, and stands before it, as if the two
/// were one layer: the other layer's dielectric, reach and process effects.
/// A layer's process effects (process/root.zig) move the rows of mask 2 by
/// the mask shift before anything is measured, and read the walls by the
/// layer's cross-section; `Shorted` when a shift closes a gap or sloped
/// walls meet, naming the layer. The layers the pattern tables price are
/// left to them.
pub fn coupleInto(gpa: Allocator, rects: *const RectStore, problem: Problem, shares: *Shares, refusal: *Refusal) Error!void {
    var plane: Plane = .{ .gpa = gpa, .rects = rects, .problem = problem, .refusal = refusal, .shares = shares, .pricer = .{ .gpa = gpa, .rects = rects, .problem = problem } };
    defer plane.deinit();
    try plane.pricer.start();
    var neighbours: std.ArrayList([2]u32) = .empty;
    defer neighbours.deinit(gpa);
    for (problem.conductors, 0..) |layer, position| {
        if (std.mem.findScalar(LayerId, problem.conductors[0..position], layer) != null) continue;
        try plane.start(position);
        if (plane.sides.items.len == 0) continue;
        plane.slanted.clearRetainingCapacity();
        const rows = rects.store.polysOnLayer(layer);
        for (rows.start..rows.end) |row| if (!rects.isAbsent(@intCast(row))) try plane.look(@intCast(row));
        for (plane.sides.items, 0..) |side, k| {
            neighbours.clearRetainingCapacity();
            for (plane.slanted.items) |s| if (s.side == k) try neighbours.append(gpa, s.pair);
            try slantedLateral(gpa, rects, neighbours.items, side.coefficient, side.halo, problem.grid, shares);
        }
    }
}

// ---- private ----

/// A box's extent on `axis`, and on the other one.
fn along(b: Bbox, axis: u1) [2]Dbu {
    return if (axis == 0) .{ b.xlo, b.xhi } else .{ b.ylo, b.yhi };
}

fn across(b: Bbox, axis: u1) [2]Dbu {
    return along(b, 1 - axis);
}

/// The layer whose cross-section two coplanar layers couple by when one
/// is a `pex_fill` layer at the other's height and thickness (the other,
/// or the first when both are fill); null otherwise.
fn coplanarFill(problem: Problem, layers: [2]LayerId) ?LayerId {
    const fill = [2]bool{ std.mem.findScalar(LayerId, problem.fill, layers[0]) != null, std.mem.findScalar(LayerId, problem.fill, layers[1]) != null };
    if (!fill[0] and !fill[1]) return null;
    const stack = problem.stack;
    const h = [2]f64{ stack_mod.value(stack.height_nm, @backingInt(layers[0])), stack_mod.value(stack.height_nm, @backingInt(layers[1])) };
    const t = [2]f64{ stack_mod.value(stack.thickness_nm, @backingInt(layers[0])), stack_mod.value(stack.thickness_nm, @backingInt(layers[1])) };
    if (!(t[0] > 0.0) or !std.math.isFinite(h[0]) or h[0] != h[1] or t[0] != t[1]) return null;
    return if (fill[0] and !fill[1]) layers[1] else layers[0];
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
fn slantedLateral(gpa: Allocator, rects: *const RectStore, neighbours: [][2]u32, coefficient: f64, halo: Dbu, grid: geom.Grid, shares: *Shares) Allocator.Error!void {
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
        try shares.add(gpa, rects, .{ rects.slant_row.items[pair[0]], row_b }, ff);
    }
}

fn edgesOf(rects: *const RectStore, k: u32) []const Edge {
    return rects.edges.items[rects.edge_start.items[k]..rects.edge_start.items[k + 1]];
}

fn pairLess(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
