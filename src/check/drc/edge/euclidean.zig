//! KLayout's Euclidean edge-pair checks in the forms the gf180mcu foundry
//! deck writes (D01): an edge layer's edges against an outer layer
//! (`Edges#enclosed(euclidian)`, ESD.4a), an inner layer's shapes against
//! an outer layer's (`Region#enclosed` and `#enclosing`, euclidian,
//! shielded: PL.4, SB.6, SB.7, DF.6), and one layer's shapes against
//! another's across the space between them (`Region#separation`, euclidian,
//! shielded: PL.5b). In: the store's edges and
//! merged figures at the eight directions, each with its material on the
//! left. Out: one finding per pair KLayout reports, at the middle of the
//! pair's nearest points (of the gap, for two axis edges of one direction),
//! the distance between the paired parts floored. The pair relation and the
//! shielding are inside_pair.zig's port of KLayout's own code.
//!
//! Contents:
//! - `pub fn edges(c: *const Ctx, r: rows.EdgeEnclosure) Error!Verdict`
//! - `pub fn regions(c: *const Ctx, r: rows.EuclideanEnclosure) Error!Verdict`
//! - `pub fn separation(c: *const Ctx, r: rows.TwoLayers) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Seg = geom.Seg;
const Polygon = geom.Polygon;
const LayerId = geom.LayerId;
const ValidatedLayer = geom.ValidatedLayer;
const Allocator = std.mem.Allocator;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const segBbox = rects.segBbox;
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const octilinear = @import("octilinear.zig");
const inside_pair = @import("inside_pair.zig");
const Pair = inside_pair.Pair;

/// A pair one subject shape's edge `own` forms with the other layer's edge
/// `near`, by index into the shape's lists.
const Found = struct { own: u32, near: u32, pair: Pair };

/// Which of KLayout's checks: the inner layer taken shape by shape against
/// the outer, the outer against the inner, or the first against the second
/// across the space between them.
const Form = enum { enclosed, enclosing, separated };

/// Each edge of `r.edges` that KLayout's `Edges#enclosed(euclidian)` pairs
/// with an edge of `r.outer`'s merged boundary closer than the limit, one
/// finding per pair (gf180mcu ESD.4a): the two run within 90 degrees of
/// the same way, each part on the inner side of the other edge. Edge
/// collections shield nothing. `examined` counts the pairs within reach.
pub fn edges(c: *const Ctx, r: rows.EdgeEnclosure) Error!Verdict {
    const gpa = c.gpa;
    const list = c.store.edgesOnLayer(r.edges);
    const drawn = try c.s.p.validated.getAny(gpa, c.store, r.outer) orelse return report.refused;
    if (octilinear.anglesOf(list) == .other or !drawn.isOctilinear()) return report.refused;
    var figures: ValidatedLayer = .empty;
    defer figures.deinit(gpa);
    try geom.derive.mergeInto(gpa, drawn, &figures);
    var examined: u64 = 0;
    for (list) |e| {
        if (e.a.eql(e.b)) continue;
        const near = segBbox(e);
        for (figures.bboxes(), 0..) |box, k| {
            if (!box.within(near, r.limit)) continue;
            const poly = figures.get(@intCast(k));
            for (0..poly.ringCount()) |ri| {
                const ring = poly.ring(@intCast(ri));
                for (0..ring.xs.len) |i| {
                    const f = geom.ops.ringEdge(ring.xs, ring.ys, i);
                    if (!segBbox(f).within(near, r.limit)) continue;
                    examined += 1;
                    const pair = inside_pair.insidePair(e, f, r.limit) orelse continue;
                    try find(c, r.edges, e, f, pair, r.limit);
                }
            }
        }
    }
    return scratch.ran(examined);
}

/// Each pair KLayout's `inner.enclosed(outer, d, euclidian)` reports
/// (`outer.enclosing(inner, d, euclidian)` when `r.by_outer`), shielded as
/// its default: the pair relation of `edges`, taken one merged shape of the
/// subject layer (inner, or outer when `by_outer`) at a time against the
/// other layer's merged edges, a pair dropped when an edge of that shape or
/// of the other layer crosses both edges joining the pair's ends. Edges of
/// the subject layer's other shapes never shield. `examined` counts the
/// pairs within reach.
pub fn regions(c: *const Ctx, r: rows.EuclideanEnclosure) Error!Verdict {
    return pairs(c, r.inner, r.outer, r.limit, if (r.by_outer) .enclosing else .enclosed);
}

/// Each pair KLayout's `a.separation(b, d, euclidian)` reports, shielded as
/// its default: an edge of one merged shape of `r.a` and an edge of `r.b`
/// whose outsides face each other across less than the limit. It is
/// `regions`' relation with `b`'s edges run the other way, so what lies
/// outside `b` counts as inside. Shapes that overlap are measured where
/// their edges face, and nowhere else: a poly crossing a diffusion is not at
/// 0, as the plain `space(a, b)` reads it. `examined` counts the pairs
/// within reach.
pub fn separation(c: *const Ctx, r: rows.TwoLayers) Error!Verdict {
    return pairs(c, r.a, r.b, r.limit, .separated);
}

// ---- private ----

/// The findings of `form` between `first` (the inner layer) and `second`,
/// reported on `first`.
fn pairs(c: *const Ctx, first: LayerId, second: LayerId, limit: Dbu, form: Form) Error!Verdict {
    const gpa = c.gpa;
    const by_outer = form == .enclosing;
    const inner_drawn = try c.s.p.validated.getAny(gpa, c.store, first) orelse return report.refused;
    const outer_drawn = try c.s.p.validated.getAny(gpa, c.store, second) orelse return report.refused;
    if (!inner_drawn.isOctilinear() or !outer_drawn.isOctilinear()) return report.refused;
    var inner: ValidatedLayer = .empty;
    defer inner.deinit(gpa);
    try geom.derive.mergeInto(gpa, inner_drawn, &inner);
    var outer: ValidatedLayer = .empty;
    defer outer.deinit(gpa);
    try geom.derive.mergeInto(gpa, outer_drawn, &outer);
    const subject = if (by_outer) &outer else &inner;
    const other = if (by_outer) &inner else &outer;
    var own: std.ArrayList(Seg) = .empty;
    defer own.deinit(gpa);
    var near: std.ArrayList(Seg) = .empty;
    defer near.deinit(gpa);
    var found: std.ArrayList(Found) = .empty;
    defer found.deinit(gpa);
    var examined: u64 = 0;
    for (subject.bboxes(), 0..) |box, k| {
        own.clearRetainingCapacity();
        near.clearRetainingCapacity();
        found.clearRetainingCapacity();
        try edgesInto(gpa, subject.get(@intCast(k)), &own);
        for (other.bboxes(), 0..) |b, j| {
            if (b.within(box, limit)) try edgesInto(gpa, other.get(@intCast(j)), &near);
        }
        if (form == .separated) for (near.items) |*f| std.mem.swap(geom.Point, &f.a, &f.b);
        for (own.items, 0..) |e, i| {
            const eb = segBbox(e);
            for (near.items, 0..) |f, j| {
                if (!segBbox(f).within(eb, limit)) continue;
                examined += 1;
                const pair = (if (by_outer) inside_pair.insidePair(f, e, limit) else inside_pair.insidePair(e, f, limit)) orelse continue;
                try found.append(gpa, .{ .own = @intCast(i), .near = @intCast(j), .pair = pair });
            }
        }
        for (found.items, 0..) |p, n| {
            if (shielded(p, own.items, near.items, form, limit)) continue;
            // KLayout returns a set: two edges giving one pair report it once.
            if (repeated(found.items[0..n], p.pair, own.items, near.items, form, limit)) continue;
            const e = own.items[p.own];
            const f = near.items[p.near];
            if (by_outer) try find(c, first, f, e, p.pair, limit) else try find(c, first, e, f, p.pair, limit);
        }
    }
    return scratch.ran(examined);
}

/// Appends every edge of `poly`'s rings, in ring order.
fn edgesInto(gpa: Allocator, poly: Polygon, out: *std.ArrayList(Seg)) Allocator.Error!void {
    for (0..poly.ringCount()) |ri| {
        const ring = poly.ring(@intCast(ri));
        try out.ensureUnusedCapacity(gpa, ring.xs.len);
        for (0..ring.xs.len) |i| out.appendAssumeCapacity(geom.ops.ringEdge(ring.xs, ring.ys, i));
    }
}

/// Whether an edge other than the pair's own two shields `p`: KLayout's
/// second scanner pass meets an edge only when its box lies closer than
/// `d` (strictly, each way) to the box of one of the pair's edges.
fn shielded(p: Found, own: []const Seg, near: []const Seg, form: Form, d: Dbu) bool {
    const eb = segBbox(own[p.own]);
    const fb = segBbox(near[p.near]);
    const subject: inside_pair.Subject = if (form == .enclosing) .outer else .inner;
    for ([2][]const Seg{ own, near }, [2]u32{ p.own, p.near }, [2]bool{ false, form == .separated }) |list, skip, turned| {
        for (list, 0..) |edge, i| {
            if (i == skip) continue;
            // The pair test takes a separated edge turned; the shield takes it as drawn.
            const q: Seg = if (turned) .{ .a = edge.b, .b = edge.a } else edge;
            const qb = segBbox(q);
            if (!scannerMeets(eb, qb, d) and !scannerMeets(fb, qb, d)) continue;
            if (inside_pair.shields(p.pair, subject, q)) return true;
        }
    }
    return false;
}

/// Whether an earlier unshielded pair of `before` has the same two parts.
fn repeated(before: []const Found, pair: Pair, own: []const Seg, near: []const Seg, form: Form, d: Dbu) bool {
    for (before) |b| {
        const same = std.meta.eql(b.pair.inner, pair.inner) and std.meta.eql(b.pair.outer, pair.outer);
        if (same and !shielded(b, own, near, form, d)) return true;
    }
    return false;
}

/// KLayout's `bs_boxes_overlap` with enlargement `d`.
fn scannerMeets(a: Bbox, b: Bbox, d: Dbu) bool {
    assert(d > 0);
    return a.xlo < b.xhi + d and b.xlo < a.xhi + d and a.ylo < b.yhi + d and b.ylo < a.yhi + d;
}

/// One finding for pair `pair` of `inner_edge` and `outer_edge`, reported on
/// `layer`.
fn find(c: *const Ctx, layer: LayerId, inner_edge: Seg, outer_edge: Seg, pair: Pair, limit: Dbu) Error!void {
    const near = geom.ops.segSegNear2(pair.inner, pair.outer);
    const class = octilinear.classOf(inner_edge).?;
    const at = if (class == octilinear.classOf(outer_edge).? and (class == .x or class == .y))
        rects.gapMidpoint(segBbox(inner_edge), segBbox(outer_edge))
    else
        geom.Point{ .x = @divFloor(near.on_p2.x + near.on_q2.x, 4), .y = @divFloor(near.on_p2.y + near.on_q2.y, 4) };
    try c.finding(layer, at, .length(geom.ops.isqrt(@divTrunc(near.d2, 2))), .length(limit), report.no_shape);
}
