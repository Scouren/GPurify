//! Wide-metal spacing on a layer with a 45-degree edge (gf180mcu M*.2b):
//! the axis path's reading (`root.wideDependent`), from the wide part of
//! each drawn shape to the ring of another figure's shape, with the wide
//! part taken as the foundry deck takes it (`wide45.openInto`). In: one
//! octilinear layer. Out: one violation per pair of shapes of different
//! figures closer than the limit, measured Euclidean from the exact twice
//! squared distance and floored.
//!
//! Contents:
//! - `pub fn wideDependent(c: *const Ctx, layer: LayerId, threshold: Dbu, attached: Dbu, limit: Dbu) Error!Verdict`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const Seg = geom.Seg;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const ValidatedLayer = geom.ValidatedLayer;
const ops = geom.ops;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const proximity = @import("../../proximity/root.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const wide45 = @import("../wide45.zig");

/// Each drawn polygon's wide-part edges, CSR by polygon.
const WideEdges = struct {
    segs: std.ArrayList(Seg) = .empty,
    start: std.ArrayList(u32) = .empty,

    fn deinit(w: *WideEdges, gpa: Allocator) void {
        w.segs.deinit(gpa);
        w.start.deinit(gpa);
    }

    fn of(w: *const WideEdges, poly: u32) []const Seg {
        return w.segs.items[w.start.items[poly]..w.start.items[poly + 1]];
    }
};

/// See the file header; `attached` other than 0 refuses (no deck grows a
/// wide part on a 45-degree layer). `examined` counts pairs of shapes of
/// different figures where either has a wide part.
pub fn wideDependent(c: *const Ctx, layer: LayerId, threshold: Dbu, attached: Dbu, limit: Dbu) Error!Verdict {
    const gpa = c.gpa;
    const s = &c.s.p;
    if (attached != 0) return report.refused;
    if (!try proximity.prepareAny(gpa, c.store, layer, limit, s)) return report.refused;
    const drawn = (try s.validated.getAny(gpa, c.store, layer)).?;
    if (!drawn.isOctilinear()) return report.refused;
    var wide: ValidatedLayer = .empty;
    defer wide.deinit(gpa);
    if (!try wide45.openInto(gpa, drawn, threshold, &wide)) return report.refused;
    var edges: WideEdges = .{};
    defer edges.deinit(gpa);
    try wideEdgesInto(gpa, drawn, &wide, &edges);
    const rows = c.store.polysOnLayer(layer);
    // Each ring row's drawn polygon.
    const poly_of = try gpa.alloc(u32, rows.len());
    defer gpa.free(poly_of);
    for (0..drawn.len()) |i| {
        const p = drawn.get(@intCast(i));
        for (0..p.ringCount()) |k| poly_of[@backingInt(p.row(@intCast(k))) - rows.start] = @intCast(i);
    }
    const limit2 = 2 * geom.mulWide(limit, limit);
    var examined: u64 = 0;
    for (s.pairs.items) |pair| {
        const ia = @backingInt(pair.a) - rows.start;
        const ib = @backingInt(pair.b) - rows.start;
        if (s.labels.items[ia] == s.labels.items[ib] or poly_of[ia] == poly_of[ib]) continue;
        const wide_a = edges.of(poly_of[ia]);
        const wide_b = edges.of(poly_of[ib]);
        if (wide_a.len == 0 and wide_b.len == 0) continue;
        examined += 1;
        const ring_a = c.store.polyVerts(pair.a);
        const ring_b = c.store.polyVerts(pair.b);
        const near = nearest(wide_a, ring_b, nearest(wide_b, ring_a, null)) orelse continue;
        if (near.d2 >= limit2) continue;
        const d2 = @divFloor(near.d2, 2);
        const at = try markAt(gpa, c, pair.a, pair.b, wide_a, wide_b, near, d2);
        try c.push(proximity.spacingViolation(c.rule, layer, pair.a, pair.b, .{ .d2 = d2, .at = at }, limit));
    }
    return scratch.ran(examined);
}

// ---- private ----

/// `wide` clipped to each drawn polygon, its rings' edges into `out`.
fn wideEdgesInto(gpa: Allocator, drawn: *const ValidatedLayer, wide: *const ValidatedLayer, out: *WideEdges) Error!void {
    var by_box: rects.SortedRects = .{};
    defer by_box.deinit(gpa);
    const labels = try gpa.alloc(u32, wide.len());
    defer gpa.free(labels);
    for (labels, 0..) |*l, i| l.* = @intCast(i);
    try by_box.build(gpa, wide.bboxes(), labels);
    const keep = try gpa.alloc(bool, wide.len());
    defer gpa.free(keep);
    var near: ValidatedLayer = .empty;
    defer near.deinit(gpa);
    var one: ValidatedLayer = .empty;
    defer one.deinit(gpa);
    var part: ValidatedLayer = .empty;
    defer part.deinit(gpa);
    try out.start.append(gpa, 0);
    for (0..drawn.len()) |i| {
        @memset(keep, false);
        var any = false;
        var hits = by_box.overlapping(drawn.bboxes()[i]);
        while (hits.next()) |h| {
            keep[h.label] = true;
            any = true;
        }
        if (any) {
            try wide.selectInto(gpa, keep, &near);
            try drawn.copyPolygonInto(gpa, @intCast(i), &one);
            try geom.boolean.intersectionInto(gpa, &near, &one, &part);
            for (0..part.len()) |j| {
                const p = part.get(@intCast(j));
                for (0..p.ringCount()) |k| {
                    const r = p.ring(@intCast(k));
                    for (0..r.xs.len) |e| try out.segs.append(gpa, ops.ringEdge(r.xs, r.ys, e));
                }
            }
        }
        try out.start.append(gpa, @intCast(out.segs.items.len));
    }
    assert(out.start.items.len == drawn.len() + 1);
}

/// The least of `best` and every wide edge against every ring edge, as
/// `segSegNear2` measures (twice the squared distance).
fn nearest(wide: []const Seg, ring: geom.Ring, best: ?ops.SegNear) ?ops.SegNear {
    var out = best;
    for (wide) |w| for (0..ring.xs.len) |i| {
        const n = ops.segSegNear2(w, ops.ringEdge(ring.xs, ring.ys, i));
        if (out == null or n.d2 < out.?.d2) out = n;
    };
    return out;
}

/// The marker: as the axis path marks a pair (`parts.marker`) when no
/// edge involved is slanted, else the middle of the nearest points.
fn markAt(gpa: Allocator, c: *const Ctx, a: PolyId, b: PolyId, wide_a: []const Seg, wide_b: []const Seg, near: ops.SegNear, d2: geom.DbuArea) Error!Point {
    const ring_a = c.store.polyVerts(a);
    const ring_b = c.store.polyVerts(b);
    if (slanted(wide_a) or slanted(wide_b) or ringSlanted(ring_a) or ringSlanted(ring_b)) {
        return .{ .x = @divFloor(near.on_p2.x + near.on_q2.x, 4), .y = @divFloor(near.on_p2.y + near.on_q2.y, 4) };
    }
    var n: proximity.Nearest = .{};
    defer n.deinit(gpa);
    for ([2][]const Seg{ wide_a, wide_b }, [2]geom.Ring{ ring_b, ring_a }) |ws, ring| for (ws) |w| for (0..ring.xs.len) |i| {
        try n.add(gpa, w, ops.ringEdge(ring.xs, ring.ys, i));
    };
    if (n.result()) |f| if (f.d2 == d2) return f.at;
    return rects.gapMidpoint(c.store.polyBbox(a), c.store.polyBbox(b));
}

fn slanted(segs: []const Seg) bool {
    for (segs) |e| if (e.a.x != e.b.x and e.a.y != e.b.y) return true;
    return false;
}

fn ringSlanted(r: geom.Ring) bool {
    for (0..r.xs.len) |i| {
        const e = ops.ringEdge(r.xs, r.ys, i);
        if (e.a.x != e.b.x and e.a.y != e.b.y) return true;
    }
    return false;
}
