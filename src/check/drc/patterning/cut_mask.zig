//! Cut-mask rules of self-aligned multi-patterning (D42): the cuts that
//! end SADP, SAQP and SALELE lines, held to their own width, length and
//! spacing. In: one cut layer, drawn or derived, and the direction of the
//! lines it cuts. Out: one finding per cut too narrow, too short or too
//! long, and one per pair of cuts too close end to end (`tip`), side by
//! side (`side`) or corner to corner (`corner`). Cites: the Siemens SAMP
//! series, "SAMP series finishes with SAMP cut mask decomposition
//! techniques" (2020-09-09), which names these kinds; their values are the
//! deck's.
//!
//! Contents:
//! - `pub fn cutMask(c: *const Ctx, r: rows.CutMask) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const Measurement = report.Measurement;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// The cuts of one layer held to one measure. Touching cuts merge first;
/// each merged cut must be a rectangle, or the rule is refused (a cut mask
/// is drawn in rectangles; a cut of any other shape has no one width and
/// length). For lines along x, a cut's width is its extent along x and its
/// length its extent along y; along y, the reverse. `width` and `length`
/// report a cut under the limit (or, `length` with `maximum`, over it) at
/// its centre, marked by its box. `tip`, `side` and `corner` report each
/// pair of cuts closer than the limit in that relation, at their boxes'
/// gap, measuring the gap (`corner`: the Euclidean distance between the
/// nearest corners, rounded down); spans that only meet at a coordinate do
/// not overlap. `examined` counts merged cuts.
pub fn cutMask(c: *const Ctx, r: rows.CutMask) Error!Verdict {
    assert(r.limit > 0);
    assert(!r.maximum or r.measure == .length);
    const shapes = c.store.polysOnLayer(r.layer);
    if (shapes.len() == 0) return .{ .outcome = .{ .skipped = .empty_layer }, .examined = 0 };
    if (!try scratch.mergedOwners(c, r.layer)) return .{ .outcome = .refused, .examined = shapes.len() };
    const figures = &c.s.p.layer_out;
    const n = figures.len();
    for (0..n) |i| if (!isRectangle(figures.get(@intCast(i)))) return .{ .outcome = .refused, .examined = n };
    const boxes = figures.bboxes();
    const owners = c.s.owners.items;
    assert(boxes.len == owners.len);
    switch (r.measure) {
        .width, .length => for (boxes, owners) |b, owner| {
            const v = if ((r.measure == .width) == r.vertical) b.height() else b.width();
            const bad = if (r.maximum) v > r.limit else v < r.limit;
            if (bad) try c.findingBox(r.layer, b, .length(v), .length(r.limit), owner);
        },
        .tip, .side, .corner => try pairs(c, r, boxes, owners),
    }
    return scratch.ran(n);
}

// ---- private ----

/// Each pair of cuts in `r.measure`'s relation closer than its limit,
/// once, lower figure first.
fn pairs(c: *const Ctx, r: rows.CutMask, boxes: []const Bbox, owners: []const PolyId) Error!void {
    const gpa = c.gpa;
    const grown = try gpa.alloc(Bbox, boxes.len);
    defer gpa.free(grown);
    for (grown, boxes) |*g, b| g.* = .{ .xlo = clamped(b.xlo - r.limit), .ylo = clamped(b.ylo - r.limit), .xhi = clamped(b.xhi + r.limit), .yhi = clamped(b.yhi + r.limit) };
    var near: std.ArrayList([2]u32) = .empty;
    defer near.deinit(gpa);
    try geom.derive.boxPairs(gpa, grown, boxes, &near);
    const limit2 = geom.mulWide(r.limit, r.limit);
    for (near.items) |pq| {
        if (pq[0] >= pq[1]) continue;
        const a = boxes[pq[0]];
        const b = boxes[pq[1]];
        // Overlap of the spans (positive) or gap between them, per axis.
        const ox = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
        const oy = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
        // Along the lines, then across them.
        const along = if (r.vertical) oy else ox;
        const across = if (r.vertical) ox else oy;
        const measured: Measurement = switch (r.measure) {
            .tip => if (along > 0 and -across < r.limit) .length(-across) else continue,
            .side => if (across > 0 and -along < r.limit) .length(-along) else continue,
            .corner => blk: {
                if (along > 0 or across > 0) continue;
                const d2: DbuArea = geom.mulWide(ox, ox) + geom.mulWide(oy, oy);
                if (d2 >= limit2) continue;
                break :blk .length(geom.ops.isqrt(d2));
            },
            .width, .length => unreachable, // `cutMask` measures these alone
        };
        // Merged cuts share no area (two may meet at a corner).
        assert(ox <= 0 or oy <= 0);
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = rects.gapMidpoint(a, b), .measured = measured, .limit = .length(r.limit), .shape_a = owners[pq[0]], .shape_b = owners[pq[1]] });
        try c.markBox(gapBox(a, b));
    }
}

/// Whether a merged figure is one rectangle: one ring whose area is its box's.
fn isRectangle(p: geom.Polygon) bool {
    if (p.ringCount() != 1) return false;
    const outer = p.outer();
    const b = p.bbox();
    return geom.ops.area2(outer.xs, outer.ys) == 2 * geom.mulWide(b.width(), b.height());
}

/// The box between two disjoint boxes: per axis, from the nearer of the
/// greater low and the lesser high to the farther.
fn gapBox(a: Bbox, b: Bbox) Bbox {
    const px = @max(a.xlo, b.xlo);
    const qx = @min(a.xhi, b.xhi);
    const py = @max(a.ylo, b.ylo);
    const qy = @min(a.yhi, b.yhi);
    return .{ .xlo = @min(px, qx), .ylo = @min(py, qy), .xhi = @max(px, qx), .yhi = @max(py, qy) };
}

fn clamped(v: Dbu) Dbu {
    return std.math.clamp(v, -geom.max_abs_dbu, geom.max_abs_dbu);
}
