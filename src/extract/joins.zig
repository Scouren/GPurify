//! Via resistances. In: every region's rectangles and every via cut as
//! drawn (`RectStore`). Out: one resistor per via array, appended to the
//! network. Ported from crates/extract/src/analytical.rs (`vias_into`).
//!
//! A cut lands on a slanted region where it shares a point with one of its
//! trapezoids, not with its box.
//!
//! Contents:
//! - `pub fn viasInto(gpa: Allocator, rects: *const RectStore, problem: Problem, out: *ParasiticNetwork, refusal: *Refusal) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const index = geom.index;
const stack_mod = @import("stack.zig");
const RectStore = @import("rects.zig").RectStore;
const network_mod = @import("network.zig");
const ParasiticNetwork = network_mod.ParasiticNetwork;
const closed_form = @import("closed_form.zig");
const analytical = @import("analytical.zig");
const Problem = analytical.Problem;
const Error = analytical.Error;
const Refusal = analytical.Refusal;
const process = @import("process/root.zig");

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

fn pairLess(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}
