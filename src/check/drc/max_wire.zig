//! Maximum spacing between wires on a routing layer (DRC-034, D18): every
//! shape of the layer (a merged figure) needs another within the limit,
//! boundary to boundary, the limit included. No public foundry rule or
//! LEF text states a value; the kind reads a deck's. In: one rectilinear
//! layer. Out: one violation per lonely figure, at the centre of its
//! lowest drawn row's box, measuring the distance to the nearest other
//! figure (rounded up to the grid), or a count of 0 neighbours against 1
//! when the layer holds no other figure.
//!
//! Contents:
//! - `pub fn maxWireSpacing(c: *const Ctx, r: MaxWireSpacing) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const report = @import("../report.zig");
const Verdict = report.Verdict;
const rects = @import("../rects.zig");
const proximity = @import("../proximity/root.zig");
const rows = @import("rows.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// Every figure of `r.layer` with another figure at most `r.limit` away.
/// `examined` counts the figures.
pub fn maxWireSpacing(c: *const Ctx, r: rows.MaxWireSpacing) Error!Verdict {
    assert(r.limit > 0);
    const gpa = c.gpa;
    const s = &c.s.p;
    if (!try proximity.prepare(gpa, c.store, r.layer, r.limit, s)) return report.refused;
    const span = c.store.polysOnLayer(r.layer);
    const labels = s.labels.items;
    assert(labels.len == span.len());
    // A label is its figure's lowest row offset: whether a pair within
    // the limit reaches another figure, per label.
    const near = try gpa.alloc(bool, span.len());
    defer gpa.free(near);
    @memset(near, false);
    const limit2 = geom.mulWide(r.limit, r.limit);
    for (s.pairs.items, s.dists.items) |p, d2| {
        const la = labels[@backingInt(p.a) - span.start];
        const lb = labels[@backingInt(p.b) - span.start];
        if (la == lb or d2 > limit2) continue;
        near[la] = true;
        near[lb] = true;
    }
    var examined: u64 = 0;
    for (labels, near, 0..) |l, close, k| {
        if (l != k) continue;
        examined += 1;
        if (close) continue;
        const own: PolyId = @fromBackingInt(span.start + l);
        // ponytail: a lonely figure's nearest neighbour, its rows against
        // every other figure's; quadratic only in the lonely figures.
        var nearest: ?geom.DbuArea = null;
        for (labels, 0..) |m, i| if (m == l) for (labels, 0..) |o, j| if (o != l) {
            const d2 = rects.polyDist2(c.store, row(span.start, i), row(span.start, j));
            nearest = if (nearest) |n| @min(n, d2) else d2;
        };
        const measured: report.Measurement, const limit: report.Measurement = if (nearest) |d2|
            .{ .length(@intCast(isqrtUp(d2))), .length(r.limit) }
        else
            .{ .count(0), .count(1) };
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = rects.centre(c.store.polyBbox(own)), .measured = measured, .limit = limit, .shape_a = own, .shape_b = report.no_shape });
    }
    return scratch.ran(examined);
}

// ---- private ----

fn row(start: u32, offset: usize) PolyId {
    return @fromBackingInt(start + @as(u32, @intCast(offset)));
}

/// The least `r` with `r * r >= n`.
fn isqrtUp(n: geom.DbuArea) geom.DbuArea {
    assert(n >= 0);
    const root: geom.DbuArea = geom.ops.isqrt(n);
    return if (root * root < n) root + 1 else root;
}
