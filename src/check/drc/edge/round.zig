//! Edge enclosure, round (D04): each edge's outside must lie in the outer
//! layer out to the limit, past the edge's ends too, so the reading is the
//! Euclidean distance from the edge to the nearest point outside the outer
//! layer on the edge's outer side (its line included). The strip reading
//! (`enclosure`) looks straight out and misses a gap that opens only
//! diagonally past an end; this one sees it. In: an edge layer (shape on
//! each edge's left) and a polygon layer, edges at any angle. Out: one
//! finding per edge read under the limit, at its midpoint, naming no shape.
//!
//! The nearest such point lies on the outer layer's merged boundary: an
//! edge reaching strictly into the edge's outer side, cut there
//! (`geom.relation.rightOfTwice2`), or a boundary run along the edge's own
//! line with the outer layer on the shape's side. When no boundary edge
//! comes within the reading, the outside is wholly in or out: the point
//! just outside the edge's midpoint is tested by ray parity, exactly, as
//! the limit of `M + εn` for `ε → 0+`. Every comparison is exact for
//! coordinates inside `geom.ops`' domain. New: no Rust original.
//!
//! Contents:
//! - `pub fn enclosureRound(c: *const Ctx, r: EdgeEnclosure) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Seg = geom.Seg;
const Polygon = geom.Polygon;
const ValidatedLayer = geom.ValidatedLayer;
const Twice = geom.ops.Twice;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// See the file header. `examined` counts edges.
pub fn enclosureRound(c: *const Ctx, r: rows.EdgeEnclosure) Error!Verdict {
    const gpa = c.gpa;
    const list = c.store.edgesOnLayer(r.edges);
    const drawn = try c.s.p.validated.getAny(gpa, c.store, r.outer) orelse return report.refused;
    var figures: ValidatedLayer = .empty;
    defer figures.deinit(gpa);
    try geom.derive.mergeInto(gpa, drawn, &figures);
    var bounds: std.ArrayList(Seg) = .empty;
    defer bounds.deinit(gpa);
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    for (0..figures.len()) |f| {
        var it = geom.width.polyEdges(figures.get(@intCast(f)));
        while (it.next()) |s| {
            if (s.a.eql(s.b)) continue;
            try bounds.append(gpa, s);
            try boxes.append(gpa, grown(rects.segBbox(s), 1));
        }
    }
    const labels = try gpa.alloc(u32, bounds.items.len);
    defer gpa.free(labels);
    for (labels, 0..) |*l, k| l.* = @intCast(k);
    var by_box: rects.SortedRects = .{};
    defer by_box.deinit(gpa);
    try by_box.build(gpa, boxes.items, labels);
    const ids = try gpa.alloc(u32, figures.len());
    defer gpa.free(ids);
    for (ids, 0..) |*l, k| l.* = @intCast(k);
    var holders: rects.SortedRects = .{};
    defer holders.deinit(gpa);
    try holders.build(gpa, figures.bboxes(), ids);
    const bound = 2 * geom.mulWide(r.limit, r.limit);
    for (list) |e| {
        if (e.a.eql(e.b)) continue;
        var best: ?Twice = null;
        var hits = by_box.overlapping(grown(rects.segBbox(e), r.limit + 1));
        while (hits.next()) |hit| {
            const d = reading(e, bounds.items[hit.label]) orelse continue;
            best = if (best) |b| b.min(d) else d;
        }
        const zero = best != null and best.?.floor == 0 and !best.?.inexact;
        const read: Twice = if (zero or !outsideCovered(&figures, &holders, e)) .whole(0) else best orelse continue;
        if (read.floor >= bound) continue;
        try c.finding(r.edges, rects.centre(rects.segBbox(e)), .length(geom.ops.isqrt(@divTrunc(read.floor, 2))), .length(r.limit), report.no_shape);
    }
    return scratch.ran(list.len);
}

// ---- private ----

fn grown(b: Bbox, by: i64) Bbox {
    assert(by >= 0);
    return .{ .xlo = b.xlo - by, .ylo = b.ylo - by, .xhi = b.xhi + by, .yhi = b.yhi + by };
}

/// How near the boundary edge `f` of the outer layer comes to `e`'s outside
/// (`e`'s right): its part strictly right of `e`'s line, cut there; or all
/// of it when it runs along `e`'s line the same way (the outer layer on the
/// shape's side, so its outside faces `e`'s). Null when `f` bounds nothing
/// there.
fn reading(e: Seg, f: Seg) ?Twice {
    assert(!e.a.eql(e.b) and !f.a.eql(f.b));
    if (geom.relation.rightOfTwice2(e, f)) |d| return d;
    if (geom.ops.cross(e.a, e.b, f.a) != 0 or geom.ops.cross(e.a, e.b, f.b) != 0) return null;
    const dot = @as(i128, e.b.x - e.a.x) * (f.b.x - f.a.x) + @as(i128, e.b.y - e.a.y) * (f.b.y - f.a.y);
    return if (dot > 0) geom.ops.segSegTwice2(e, f) else null;
}

/// Whether the point just right of `e`'s midpoint lies in the outer layer:
/// in a figure whose box holds the midpoint, by ray parity.
fn outsideCovered(figures: *const ValidatedLayer, holders: *const rects.SortedRects, e: Seg) bool {
    const mx = rects.mid(e.a.x, e.b.x);
    const my = rects.mid(e.a.y, e.b.y);
    var hits = holders.overlapping(.{ .xlo = mx - 1, .ylo = my - 1, .xhi = mx + 2, .yhi = my + 2 });
    while (hits.next()) |hit| {
        if (justRightInside(figures.get(hit.label), e)) return true;
    }
    return false;
}

/// Whether `M + εn` lies in `poly` for every small `ε > 0`, `M` the
/// midpoint of `e` and `n` its right normal: the parity of ring edges a
/// ray toward `+x` crosses, each test the sign of a polynomial in `ε` read
/// from its constant term, then its `ε` term. The point lies on no ring
/// edge once `e`'s outside meets no boundary (the caller's case), so the
/// parity is exact. Coordinates doubled keep `M` on the lattice; products
/// stay under `2^84`.
fn justRightInside(poly: Polygon, e: Seg) bool {
    const m2x: i128 = @as(i128, e.a.x) + e.b.x;
    const m2y: i128 = @as(i128, e.a.y) + e.b.y;
    const nx: i128 = e.b.y - e.a.y;
    const ny: i128 = -(@as(i128, e.b.x) - e.a.x);
    assert(nx != 0 or ny != 0);
    var odd = false;
    var it = geom.width.polyEdges(poly);
    while (it.next()) |s| {
        const ua = above(s.a.y, m2y, ny);
        if (ua == above(s.b.y, m2y, ny)) continue;
        // x of the crossing minus the point's, times `D`: `g0 + ε·g1`.
        const d: i128 = @as(i128, s.b.y) - s.a.y;
        const run: i128 = @as(i128, s.b.x) - s.a.x;
        assert(d != 0);
        const g0 = d * (2 * @as(i128, s.a.x) - m2x) + (m2y - 2 * @as(i128, s.a.y)) * run;
        const g1 = -d * nx + ny * run;
        const g = if (g0 != 0) std.math.sign(g0) else std.math.sign(g1);
        if (g * std.math.sign(d) > 0) odd = !odd;
    }
    return odd;
}

/// Whether `y` lies above `M.y + ε·ny` for small `ε > 0` (`m2y = 2·M.y`).
fn above(y: i64, m2y: i128, ny: i128) bool {
    const diff = 2 * @as(i128, y) - m2y;
    return if (diff != 0) diff > 0 else ny < 0;
}
