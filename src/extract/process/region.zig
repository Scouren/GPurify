//! Each region's resistance and ground capacitance under its layer's
//! effects (report P10, P11, P12). In: the regions, the store (for mask
//! layers), the stack, the effects, the closed forms' first values. Out:
//! `ohm` and `ff` rewritten for every region of an affected layer, and
//! each region's mask in `colour`.
//!
//! With `L` and `W` the region's length and width (the rectangle of its
//! area and perimeter) and `S` its spacing (measure.zig): the bottom width
//! is `W + bias(W, S)`; the mean width less the sloped walls' `t·cot θ`;
//! the sheet the table's `sheet(W, S)`, else the region's mask's, else the
//! stack's, times `t₀ / t(density)` with a density table (the sheet of a
//! film goes as one over its thickness); `R = sheet · L / mean width`. The
//! ground capacitance gains `Ca · L · (bottom − W)` (the area term on the
//! etched bottom). Zero effects give the closed forms' own numbers.
//!
//! Contents:
//! - `pub const Regional = struct { regions, store, stack, effects, grid }`
//! - `pub fn regionsInto(gpa: Allocator, ctx: Regional, ohm: []f64, ff: []f64, colour: []u8, clamps: ?*Clamps, refusal: *Refusal) (Error || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const root = @import("root.zig");
const Effects = root.Effects;
const Clamps = root.Clamps;
const Error = root.Error;
const Refusal = root.Refusal;
const table = @import("table.zig");
const measure = @import("measure.zig");
const meanWidthLoss = @import("lateral.zig").meanWidthLoss;
const Regions = @import("../conductor.zig").Regions;
const stack_mod = @import("../stack.zig");
const Stack = stack_mod.Stack;

/// What `regionsInto` reads.
pub const Regional = struct {
    regions: *const Regions,
    store: *const GeometryStore,
    stack: Stack,
    effects: *const Effects,
    grid: Grid,
};

/// Rewrites `ohm` and `ff` (one per region, the closed forms' values) for
/// the regions of every layer `ctx.effects` names, and sets `colour` for
/// those of a layer with masks (`no_colour` elsewhere). A layer whose
/// table is read past its grid is noted in `clamps` once. Errors name the
/// layer in `refusal` (root.zig `Error`).
pub fn regionsInto(gpa: Allocator, ctx: Regional, ohm: []f64, ff: []f64, colour: []u8, clamps: ?*Clamps, refusal: *Refusal) (Error || Allocator.Error)!void {
    const regions = ctx.regions;
    const n = regions.len();
    assert(ohm.len == n and ff.len == n and colour.len == n);
    @memset(colour, root.no_colour);
    const spacing = try gpa.alloc(f64, n);
    defer gpa.free(spacing);
    const density = try gpa.alloc(f64, n);
    defer gpa.free(density);
    const per_um: f64 = @floatFromInt(ctx.grid.dbu_per_um);
    for (ctx.effects.layers) |*e| {
        refusal.layer = e.layer;
        for (0..n) |r| if (regions.layer.items[r] == e.layer and regions.isSlanted(@intCast(r))) return error.Slanted;
        const row = @backingInt(e.layer);
        const t0 = stack_mod.value(ctx.stack.thickness_nm, row) / 1000.0;
        if (e.bias != null or e.sheet != null) {
            const last = @max(lastOf(if (e.bias) |b| b.spacings else &.{}), lastOf(if (e.sheet) |s| s.spacings else &.{}));
            try measure.spacingsInto(gpa, regions, e.layer, @intFromFloat(@min(last * per_um, 1e15)), spacing);
        }
        if (e.density) |d| measure.densitiesInto(regions, e.layer, @intFromFloat(@max(1.0, d.window_nm * per_um / 1000.0)), density);
        if (e.colour) |c| if (measure.coloursInto(ctx.store, regions, e.layer, c.masks, colour) != null) return error.NoMask;
        var clamped = false;
        for (0..n) |r| {
            if (regions.layer.items[r] != e.layer) continue;
            // Lengths in database units, as the plain closed form keeps
            // them (so a zero effect is the same division); the tables
            // read µm.
            const sides = regions.sides(@intCast(r));
            if (!(sides[1] > 0.0)) continue;
            const w = sides[1] / per_um;
            const s = spacing[r] / per_um;
            var bottom = sides[1];
            if (e.bias) |b| bottom = sides[1] + read2(b, w, s, &clamped) * per_um / 1000.0;
            var t = t0;
            var sheet = ctx.stack.sheet_res_ohm_sq[row];
            if (e.sheet) |sh| sheet = read2(sh, w, s, &clamped);
            if (e.colour) |c| sheet = c.sheet_ohm_sq[colour[r]];
            if (e.density) |d| {
                const read = table.at1(d.thickness, density[r]);
                clamped = clamped or read.clamped;
                t = read.value / 1000.0;
                if (!(t > 0.0)) return error.NoThickness;
                sheet *= t0 / t;
            }
            const mean = bottom - meanWidthLoss(e.profile, t) * per_um;
            if (!(bottom > 0.0) or !(mean > 0.0)) return error.NoWidth;
            ohm[r] = sheet * (sides[0] / mean);
            // The widened area's plate capacitance, aF → fF.
            if (e.bias != null) ff[r] += stack_mod.value(ctx.stack.area_cap_af_um2, row) * (sides[0] / per_um) * ((bottom - sides[1]) / per_um) / 1000.0;
        }
        if (clamped) if (clamps) |c| try c.note(gpa, e.layer);
    }
}

// ---- private ----

fn lastOf(grid: []const f64) f64 {
    return if (grid.len == 0) 0.0 else grid[grid.len - 1];
}

fn read2(t: table.Table2, w: f64, s: f64, clamped: *bool) f64 {
    const r = table.at2(t, w, s);
    clamped.* = clamped.* or r.clamped;
    return r.value;
}
