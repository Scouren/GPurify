//! LEF58_AREA's exceptions to a minimum area (DRC-017): which merged
//! figures a stated exception takes out of the rule. In: the layer merged
//! (`mergeLayer`: `s.p.layer_out`, decomposed into `s.rects` CSR by figure
//! when rectilinear) and the row's `AreaExcept`. Out: one flag per figure,
//! set where the rule does not hold the figure. The readings are
//! GPurify's, from LEF58_AREA's one-sentence definitions; each is stated on
//! its `AreaExcept` field and in docs/src/reference/drc/dimension.md.
//!
//! Contents:
//! - `pub fn exemptInto(c: *const Ctx, e: AreaExcept, out: *std.ArrayList(bool)) Error!bool`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Polygon = geom.Polygon;
const rects = @import("../../rects.zig");
const SortedRects = rects.SortedRects;
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// One flag per merged figure into `out`, set where a stated exception
/// covers the figure. False (refused) when `EXCEPTMINWIDTH` or
/// `EXCEPTMINSIZE` is stated on a layer with a slanted edge: what fits
/// inside such a figure is not read.
pub fn exemptInto(c: *const Ctx, e: rows.AreaExcept, out: *std.ArrayList(bool)) Error!bool {
    const gpa = c.gpa;
    const s = c.s;
    const figures = &s.p.layer_out;
    const n = figures.len();
    try out.resize(gpa, n);
    @memset(out.items, false);
    const rectilinear = n == 0 or s.rect_start.items.len == n + 1;
    if (!rectilinear and (e.min_width != null or e.min_size != null)) return false;
    for (out.items, 0..) |*exempt, f| {
        const poly = figures.get(@intCast(f));
        if (rectangle(poly)) |b| {
            if (e.rectangle) exempt.* = true;
            if (e.rect_width) |w| if (@min(b.xhi - b.xlo, b.yhi - b.ylo) > w) {
                exempt.* = true;
            };
        }
        if (e.edge_length) |least| if (hasEdgeWithin(poly, least, e.edge_length_max)) {
            exempt.* = true;
        };
    }
    if (e.min_width == null and e.min_size == null) return true;
    // Each figure's rectangles, labelled by figure, to find what a box
    // that fits lies in.
    var by_figure: SortedRects = .{};
    defer by_figure.deinit(gpa);
    {
        const labels = try gpa.alloc(u32, s.rects.items.len);
        defer gpa.free(labels);
        for (0..n) |f| @memset(labels[s.rect_start.items[f]..s.rect_start.items[f + 1]], @intCast(f));
        try by_figure.build(gpa, s.rects.items, labels);
    }
    var fit: std.ArrayList(Bbox) = .empty;
    defer fit.deinit(gpa);
    // A figure a box of the size fits in is one EXCEPTMINSIZE exempts; one
    // a square of `min_width` fits in is one EXCEPTMINWIDTH holds.
    var wide: std.ArrayList(bool) = .empty;
    defer wide.deinit(gpa);
    if (e.min_width) |w| {
        try wide.resize(gpa, n);
        @memset(wide.items, false);
        try scratch.wideRectsInto(gpa, figures, w, &fit);
        markHosts(&by_figure, fit.items, wide.items);
        for (out.items, wide.items) |*exempt, is_wide| if (!is_wide) {
            exempt.* = true;
        };
    }
    if (e.min_size) |row| for (c.rs.classes.get(row)) |k| {
        assert(k[0] <= k[1]);
        try scratch.fitRectsInto(gpa, figures, k[0], k[1], &fit);
        markHosts(&by_figure, fit.items, out.items);
        if (k[0] == k[1]) continue;
        try scratch.fitRectsInto(gpa, figures, k[1], k[0], &fit);
        markHosts(&by_figure, fit.items, out.items);
    };
    return true;
}

// ---- private ----

/// The figure's box when it is an axis-aligned rectangle (one ring, four
/// corners), else null.
fn rectangle(poly: Polygon) ?Bbox {
    if (poly.ringCount() != 1) return null;
    const ring = poly.outer();
    if (ring.xs.len != 4) return null;
    const b = Bbox.ofPoints(ring.xs, ring.ys);
    for (ring.xs, ring.ys) |x, y| {
        if (!((x == b.xlo or x == b.xhi) and (y == b.ylo or y == b.yhi))) return null;
    }
    return b;
}

/// Whether an edge of the figure, holes included, is at least `least` long
/// and, when `most` is given, at most `most` long; compared squared, so a
/// slanted edge is measured exactly.
fn hasEdgeWithin(poly: Polygon, least: Dbu, most: ?Dbu) bool {
    const lo2 = geom.mulWide(least, least);
    const hi2 = if (most) |m| geom.mulWide(m, m) else std.math.maxInt(i128);
    for (0..poly.ringCount()) |k| {
        const ring = poly.ring(@intCast(k));
        const len = ring.xs.len;
        for (0..len) |i| {
            const j = (i + 1) % len;
            const dx = ring.xs[j] - ring.xs[i];
            const dy = ring.ys[j] - ring.ys[i];
            const d2 = geom.mulWide(dx, dx) + geom.mulWide(dy, dy);
            if (lo2 <= d2 and d2 <= hi2) return true;
        }
    }
    return false;
}

/// Sets `flags[f]` for each figure `f` a box of `boxes` lies in: the
/// figure one of its rectangles shares area with (figures never touch, so
/// a box inside the layer lies in one).
fn markHosts(by_figure: *const SortedRects, boxes: []const Bbox, flags: []bool) void {
    for (boxes) |b| {
        var hits = by_figure.overlapping(b);
        if (hits.next()) |h| flags[h.label] = true;
    }
}
