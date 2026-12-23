//! The area sources of a `measure` rule: `windows` (a square swept over
//! the die in steps, each window's covered area, as the `density` kind
//! sweeps it) and `layer` (the whole layer as one row: its area, its
//! perimeter, its figure count), and the area one layer covers inside each
//! figure of another (`figures(A, B)`'s `covered`). Uses the DRC family's own merges, die and
//! window kernel, so a row is what the built-in kinds see. In: a rule, the
//! DRC context. Out: `Rows`, refilled. The language:
//! docs/src/reference/deck/measure.md.
//!
//! Contents:
//! - `pub const Owners = struct`, `Owners.deinit`
//! - `pub fn windows(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered`
//! - `pub fn windowOwner(c: *const Ctx, rows: *Rows, row: u32) Allocator.Error!PolyId`
//! - `pub fn wholeLayer(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered`
//! - `pub fn coveredInto(c: *const Ctx, layer: LayerId, any: bool, out: *std.ArrayList(f64)) Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const DbuArea = geom.DbuArea;
const PolyId = geom.PolyId;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const measure = @import("ingest").deck.measure;
const report = @import("../../report.zig");
const rects = @import("../../rects.zig");
const scratch = @import("../../drc/scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const area = @import("../../drc/area/root.zig");
const density_kernel = @import("../../drc/density.zig");
const Grid = density_kernel.Grid;
const Measure = @import("root.zig").Measure;
const sources = @import("sources.zig");
const Rows = sources.Rows;
const Needed = sources.Needed;
const Gathered = sources.Gathered;

/// The windows' owner lookup, kept for one rule's findings.
pub const Owners = struct {
    gpa: Allocator,
    of: area.density.Owners,
    /// The windows, by row.
    grid: Grid,

    pub fn deinit(o: *Owners, gpa: Allocator) void {
        o.of.deinit(gpa);
    }
};

/// Each window of a `window` square swept over the die (the drawn layers'
/// extent) in `step`s: `area` the layer's area inside the window and the
/// die, `density` that over the window's area. Marked at the window's
/// centre. Skipped when nothing is drawn; refused on a slanted layer or a
/// window of 2^25 grid units or more (its area would pass 2^50).
pub fn windows(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered {
    const gpa = c.gpa;
    const layer = m.layers[0];
    assert(m.source == .windows and m.window > 0 and m.step > 0);
    const die = area.dieOf(c.store, null, c.drawn);
    if (die.isEmpty()) return .skipped;
    if (m.window >= @import("root.zig").max_within) return .refused;
    if (!try area.mergeWithin(c, layer, die)) return .refused;
    const grid = Grid.over(die, m.window, m.step, .over) orelse return .refused;
    var covered: std.ArrayList(i64) = .empty;
    defer covered.deinit(gpa);
    try density_kernel.windowAreasInto(gpa, c.s.p.device, grid, c.s.rects.items, &covered);
    assert(covered.items.len == grid.count());
    const whole = area.toF64(geom.mulWide(grid.x.side, grid.y.side));
    const at_density = measure.column(.windows, "density").?;
    const at_area = measure.column(.windows, "area").?;
    for (covered.items, 0..) |a, w| {
        if (needed[at_density]) try rows.cols[at_density].append(gpa, area.toF64(a) / whole);
        if (needed[at_area]) try rows.cols[at_area].append(gpa, area.toF64(a));
        try rows.shape_a.append(gpa, report.no_shape);
        try rows.shape_b.append(gpa, report.no_shape);
        try rows.at.append(gpa, rects.centre(grid.window(w)));
    }
    rows.owners = .{ .gpa = gpa, .grid = grid, .of = .{ .store = c.store, .layer = (try c.s.p.validated.get(gpa, c.store, layer)).? } };
    return .ok;
}

/// The shape a finding on window `row` names: the lowest outer row the
/// window holds, else the layer's lowest outer row (the `density` kind's).
pub fn windowOwner(c: *const Ctx, rows: *Rows, row: u32) Allocator.Error!PolyId {
    assert(row < rows.len());
    const o = &rows.owners.?;
    assert(row < o.grid.count());
    return o.of.owner(c.gpa, o.grid.window(row));
}

/// The whole layer as one row: `figures` its merged figures, and with
/// `manhattan` its `area` (holes excluded) and `perimeter` (holes'
/// boundaries included). Marked at the die's centre, on the layer's first
/// row; examined counts the figures. Skipped when nothing is drawn;
/// refused when the area reaches 2^53.
pub fn wholeLayer(c: *const Ctx, m: Measure, needed: Needed, rows: *Rows) Error!Gathered {
    const gpa = c.gpa;
    const layer = m.layers[0];
    assert(m.source == .layer and m.layer_count == 1);
    const die = area.dieOf(c.store, null, c.drawn);
    if (die.isEmpty()) return .skipped;
    if (!try area.mergeLayer(c, layer, !m.manhattan)) return .refused;
    const merged = &c.s.p.layer_out;
    const at_area = measure.column(.layer, "area").?;
    const at_perimeter = measure.column(.layer, "perimeter").?;
    const at_figures = measure.column(.layer, "figures").?;
    if (needed[at_area]) {
        const a: DbuArea = geom.rects.coveredArea(c.s.rects.items);
        if (a >= 1 << 53) return .refused;
        try rows.cols[at_area].append(gpa, area.toF64(a));
    }
    if (needed[at_perimeter]) {
        var length: DbuArea = 0;
        for (0..merged.len()) |f| length += perimeter(merged.get(@intCast(f)));
        if (length >= 1 << 53) return .refused;
        try rows.cols[at_perimeter].append(gpa, area.toF64(length));
    }
    if (needed[at_figures]) try rows.cols[at_figures].append(gpa, @floatFromInt(merged.len()));
    const drawn = c.store.polysOnLayer(layer);
    try rows.shape_a.append(gpa, if (drawn.len() == 0) report.no_shape else @fromBackingInt(drawn.start));
    try rows.shape_b.append(gpa, report.no_shape);
    try rows.at.append(gpa, rects.centre(die));
    try rows.weight.append(gpa, merged.len());
    return .ok;
}

/// Per figure `mergeLayer` left in `s.p.layer_out`, the area `layer` covers
/// inside it (overlapping shapes of `layer` counted once, a figure's holes
/// covering nothing), into `out` (cleared and refilled). Exact where both
/// layers are rectilinear; with a slanted edge, the area of `A and B`'s
/// figures, whose crossings between grid points are snapped, floored per
/// figure. `any` takes edges at any angle; false is refused.
pub fn coveredInto(c: *const Ctx, layer: LayerId, any: bool, out: *std.ArrayList(f64)) Error!bool {
    const gpa = c.gpa;
    const s = c.s;
    const figures = &s.p.layer_out;
    const drawn = (if (any) try s.p.validated.getAny(gpa, c.store, layer) else try s.p.validated.get(gpa, c.store, layer)) orelse return false;
    const covered = try gpa.alloc(DbuArea, figures.len());
    defer gpa.free(covered);
    @memset(covered, 0);
    // The figures' rectangles, or none where one has a slanted edge.
    const exact = s.rect_start.items.len > 0 and drawn.isRectilinear();
    if (exact) {
        assert(s.rect_start.items.len == figures.len() + 1);
        var merged: ValidatedLayer = .empty;
        defer merged.deinit(gpa);
        try geom.derive.mergeInto(gpa, drawn, &merged);
        var material: rects.SortedRects = .{};
        defer material.deinit(gpa);
        try rects.figureRectsInto(gpa, &merged, &material);
        for (covered, s.rect_start.items[0..covered.len], s.rect_start.items[1..]) |*sum, from, to| {
            for (s.rects.items[from..to]) |box| {
                var hits = material.overlapping(box);
                while (hits.next()) |h| sum.* += h.clip.area();
            }
        }
    } else {
        var common: ValidatedLayer = .empty;
        defer common.deinit(gpa);
        try geom.boolean.intersectionInto(gpa, figures, drawn, &common);
        const home = try gpa.alloc(?u32, common.len());
        defer gpa.free(home);
        try geom.derive.holdingFigures(gpa, figures, &common, home);
        // Twice the area, halved per figure at the end.
        for (home, 0..) |h, piece| covered[h.?] += twiceArea(common.get(@intCast(piece)));
        for (covered) |*sum| sum.* = @divFloor(sum.*, 2);
    }
    try out.resize(gpa, covered.len);
    for (out.items, covered) |*to, a| {
        assert(a >= 0);
        to.* = area.toF64(a);
    }
    return true;
}

// ---- private ----

/// Twice a polygon's area, its holes (clockwise) taken off.
fn twiceArea(poly: geom.Polygon) DbuArea {
    var twice: DbuArea = 0;
    for (0..poly.ringCount()) |k| {
        const ring = poly.ring(@intCast(k));
        twice += geom.ops.area2(ring.xs, ring.ys);
    }
    return twice;
}

/// A rectilinear polygon's boundary length, every ring.
fn perimeter(poly: geom.Polygon) DbuArea {
    var length: DbuArea = 0;
    for (0..poly.ringCount()) |k| {
        const ring = poly.ring(@intCast(k));
        for (ring.xs, ring.ys, 0..) |x, y, i| {
            const j = (i + 1) % ring.xs.len;
            length += @abs(ring.xs[j] - x) + @abs(ring.ys[j] - y);
        }
    }
    return length;
}
