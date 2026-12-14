//! Corner spacing (`LEF58_CORNERSPACING`): a convex or a concave corner of
//! a merged figure needs its width's row of space to every shape in the
//! quadrant it looks into. In: one rectilinear layer, its nets with
//! `EXCEPTSAMENET`. Out: one violation per pair of figures (one figure
//! with itself, for same-metal pairs), at the middle between the corner
//! and the nearest point found, measuring the smaller gap.
//!
//! The reading, Manhattan throughout:
//! - A corner looks diagonally away from its material: a convex corner
//!   outward, a concave corner into the notch between its two edges. Its
//!   quadrant is closed: a shape level with the corner's edge (no parallel
//!   run, LEF's "corner" case) is in it.
//! - A shape is in the quadrant when one of its edges facing back toward
//!   the corner lies wholly inside it; a shape running alongside one of the
//!   corner's edges (a positive parallel run) is for side spacing, not
//!   here. The gap to an edge is to its end nearest the corner: `dx` and
//!   `dy`.
//! - The row is the last whose width the shape at the corner exceeds: the
//!   corner touches a square of side `width + 1` inside the merged layer
//!   (a first row of width 0 holds every corner).
//! - A violation is `dx < x` and `dy < y` (one spacing: the larger axis
//!   gap under it); with `CORNERTOCORNER`, `dx² + dy² < x²`.
//! - `EXCEPTEOL`: a convex corner on an edge shorter than `eolWidth` whose
//!   two corners are convex is exempt. `MINLENGTH`: a concave corner is
//!   held only when both its edges are at least `minLength`.
//! - Same-metal pairs (one merged figure) are held unless
//!   `EXCEPTSAMEMETAL` or `EXCEPTSAMENET`; different figures on one net
//!   are skipped with `EXCEPTSAMENET`, which refuses without nets or with
//!   a figure on none.
//!
//! Contents:
//! - `pub fn cornerSpacing(c: *const Ctx, r: rows.CornerSpacing) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Point = geom.Point;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const no_net = @import("../../proximity/root.zig").no_net;
const rects = @import("../../rects.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const fe = @import("edges.zig");
const Edge = fe.Edge;

/// Rows a rule holds at most, as `rows.CornerSpacing` stores them.
const max_rows = 4;

/// One corner the rule holds: its vertex, the diagonal it looks along
/// (each ±1), its figure, and its row's two spacings.
const Corner = struct { x: i64, y: i64, sx: i64, sy: i64, figure: u32, need: [2]Dbu };

/// One corner closer to a figure than its row allows: the figures (lower
/// first), the gap measured, the limit it is held to, and the two points.
const CornerHit = struct { a: u32, b: u32, measured: Dbu, limit: Dbu, p: Point, q: Point };

/// Every held corner closer than its row to a shape in its quadrant (module
/// doc). `examined` counts the corners the rule holds.
pub fn cornerSpacing(c: *const Ctx, r: rows.CornerSpacing) Error!Verdict {
    assert(r.rows[0] != null);
    const gpa = c.gpa;
    if (!try scratch.mergedOwners(c, r.layer)) return report.refused;
    const owners = c.s.owners.items;
    // EXCEPTSAMENET: each figure's net, read off its owner.
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    if (r.except_same == .net) {
        const poly_net = c.poly_net orelse return report.refused;
        for (owners) |o| {
            const n = poly_net[@backingInt(o)];
            if (n == no_net) return report.refused;
            try nets.append(gpa, n);
        }
    }
    const drawn = (try c.s.p.validated.get(gpa, c.store, r.layer)).?;
    var wide: [max_rows]std.ArrayList(Bbox) = @splat(.empty);
    defer for (&wide) |*w| w.deinit(gpa);
    for (r.rows, &wide) |maybe, *w| {
        const row = maybe orelse break;
        if (row.width > 0) try scratch.wideRectsInto(gpa, drawn, row.width + 1, w);
    }
    var corners: std.ArrayList(Corner) = .empty;
    defer corners.deinit(gpa);
    try cornersInto(gpa, &c.s.p.layer_out, r, &wide, &corners);
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(gpa);
    try fe.figureEdgesInto(gpa, &c.s.p.layer_out, &edges);
    var hits: std.ArrayList(CornerHit) = .empty;
    defer hits.deinit(gpa);
    for (corners.items) |k| {
        // Across x, the edges facing back along x, then across y.
        for ([2]bool{ true, false }) |vertical| {
            const s_across = if (vertical) k.sx else k.sy;
            const reach = if (vertical) k.need[0] else k.need[1];
            const at_line = if (vertical) k.x else k.y;
            const first = if (s_across > 0) at_line else at_line - reach + 1;
            const last = if (s_across > 0) at_line + reach - 1 else at_line;
            var at = fe.bandStart(edges.items, vertical, s_across < 0, first);
            while (at < edges.items.len) : (at += 1) {
                const f = edges.items[at];
                if (f.vertical != vertical or f.faces_up != (s_across < 0) or f.pos > last) break;
                if (skipped(r.except_same, nets.items, k.figure, f.figure)) continue;
                const gap = gapTo(k, f) orelse continue;
                const h = judge(r.corner_to_corner, k.need, gap) orelse continue;
                const q: Point = if (vertical) .{ .x = f.pos, .y = k.y + k.sy * gap[1] } else .{ .x = k.x + k.sx * gap[0], .y = f.pos };
                try hits.append(gpa, .{ .a = @min(k.figure, f.figure), .b = @max(k.figure, f.figure), .measured = h[0], .limit = h[1], .p = .{ .x = k.x, .y = k.y }, .q = q });
            }
        }
    }
    try reportPairs(c, r.layer, owners, hits.items);
    assert(hits.items.len == 0 or corners.items.len > 0);
    return scratch.ran(corners.items.len);
}

// ---- private ----

/// The corners of the rule's type that it holds, each with its row's
/// spacings, into `out`.
fn cornersInto(gpa: Allocator, figures: *const geom.ValidatedLayer, r: rows.CornerSpacing, wide: *const [max_rows]std.ArrayList(Bbox), out: *std.ArrayList(Corner)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (0..figures.len()) |figure| {
        const poly = figures.get(@intCast(figure));
        for (0..poly.ringCount()) |k| {
            const ring = poly.ring(@intCast(k));
            const n = ring.xs.len;
            assert(n >= 4);
            for (0..n) |i| {
                const t = turn(ring, i);
                if (t.convex == r.concave) continue;
                const before = edgeLength(ring, (i + n - 1) % n);
                const after = edgeLength(ring, i);
                if (r.except_eol) |eol| if (isEnd(ring, (i + n - 1) % n, eol) or isEnd(ring, i, eol)) continue;
                if (r.min_length) |m| if (before < m or after < m) continue;
                const v: Point = .{ .x = ring.xs[i], .y = ring.ys[i] };
                const need = rowAt(r.rows, wide, v) orelse continue;
                // A concave corner looks the other way: into its notch.
                const flip: i64 = if (r.concave) -1 else 1;
                try out.append(gpa, .{ .x = v.x, .y = v.y, .sx = flip * t.sx, .sy = flip * t.sy, .figure = @intCast(figure), .need = need });
            }
        }
    }
}

/// Vertex `i` turns from edge `i - 1` into edge `i`: a left turn is
/// convex, `(sx, sy)` the diagonal into the material's outside for a
/// convex corner and into the material for a concave one.
fn turn(ring: geom.Ring, i: usize) struct { convex: bool, sx: i64, sy: i64 } {
    const n = ring.xs.len;
    const back = (i + n - 1) % n;
    const next = (i + 1) % n;
    const inx = ring.xs[i] - ring.xs[back];
    const iny = ring.ys[i] - ring.ys[back];
    const outx = ring.xs[next] - ring.xs[i];
    const outy = ring.ys[next] - ring.ys[i];
    return .{ .convex = geom.mulWide(inx, outy) > geom.mulWide(iny, outx), .sx = std.math.sign(inx - outx), .sy = std.math.sign(iny - outy) };
}

/// Edge `i`'s length (vertex `i` to `i + 1`), Manhattan.
fn edgeLength(ring: geom.Ring, i: usize) i64 {
    const j = (i + 1) % ring.xs.len;
    return @intCast(@abs(ring.xs[j] - ring.xs[i]) + @abs(ring.ys[j] - ring.ys[i]));
}

/// Edge `i` is shorter than `eol` with both its corners convex: a line end.
fn isEnd(ring: geom.Ring, i: usize, eol: Dbu) bool {
    const j = (i + 1) % ring.xs.len;
    return edgeLength(ring, i) < eol and turn(ring, i).convex and turn(ring, j).convex;
}

/// The spacings of the last row whose width the shape at `v` exceeds: a
/// row of width 0, or one of whose wide parts `v` touches; null for none.
fn rowAt(table: [max_rows]?rows.CornerRow, wide: *const [max_rows]std.ArrayList(Bbox), v: Point) ?[2]Dbu {
    var need: ?[2]Dbu = null;
    for (table, wide) |maybe, w| {
        const row = maybe orelse break;
        assert(row.x > 0 and row.y > 0);
        const holds = row.width == 0 or for (w.items) |b| {
            if (b.xlo <= v.x and v.x <= b.xhi and b.ylo <= v.y and v.y <= b.yhi) break true;
        } else false;
        if (holds) need = .{ row.x, row.y };
    }
    return need;
}

/// Whether the pair of figures `a` (the corner's) and `b` is exempt.
fn skipped(except: rows.ExceptSame, nets: []const u32, a: u32, b: u32) bool {
    if (except == .none) assert(nets.len == 0);
    if (except == .net) assert(nets.len > a and nets.len > b);
    return switch (except) {
        .none => false,
        .metal => a == b,
        .net => nets[a] == nets[b],
    };
}

/// `(dx, dy)` from corner `k` to edge `f`'s nearest end, when `f` lies
/// wholly in `k`'s closed quadrant; null otherwise. `f` faces back at the
/// corner and lies within reach across its own axis (the caller's band).
fn gapTo(k: Corner, f: Edge) ?[2]i64 {
    assert(f.hi > f.lo);
    const s_along = if (f.vertical) k.sy else k.sx;
    const along = if (f.vertical) k.y else k.x;
    // The edge runs along y (vertical) or x; it must start at or past the
    // corner's line on that axis, on the quadrant's side.
    const d_along = if (s_along > 0) f.lo - along else along - f.hi;
    if (d_along < 0) return null;
    const d_across: i64 = @intCast(@abs(f.pos - (if (f.vertical) k.x else k.y)));
    return if (f.vertical) .{ d_across, d_along } else .{ d_along, d_across };
}

/// The measured gap and its limit when `gap` breaks the row `need`: the
/// Euclidean distance against the spacing, or the larger axis gap against
/// its axis's spacing; null when it holds.
fn judge(corner_to_corner: bool, need: [2]Dbu, gap: [2]i64) ?[2]Dbu {
    assert(gap[0] >= 0 and gap[1] >= 0);
    if (corner_to_corner) {
        assert(need[0] == need[1]);
        const d2 = geom.mulWide(gap[0], gap[0]) + geom.mulWide(gap[1], gap[1]);
        if (d2 >= geom.mulWide(need[0], need[0])) return null;
        return .{ geom.ops.isqrt(d2), need[0] };
    }
    if (gap[0] >= need[0] or gap[1] >= need[1]) return null;
    return if (gap[0] >= gap[1]) .{ gap[0], need[0] } else .{ gap[1], need[1] };
}

/// One violation per pair of figures among `hits` (sorted in place): its
/// smallest gap, held to the largest limit at that gap, midway between the
/// first such corner and its nearest point.
fn reportPairs(c: *const Ctx, layer: geom.LayerId, owners: []const geom.PolyId, hits: []CornerHit) Allocator.Error!void {
    std.mem.sortUnstable(CornerHit, hits, {}, struct {
        fn less(_: void, x: CornerHit, y: CornerHit) bool {
            return std.mem.order(i64, &.{ x.a, x.b, x.measured, -x.limit, x.p.x, x.p.y, x.q.x, x.q.y }, &.{ y.a, y.b, y.measured, -y.limit, y.p.x, y.p.y, y.q.x, y.q.y }) == .lt;
        }
    }.less);
    var at: usize = 0;
    var reported: usize = 0;
    while (at < hits.len) : (reported += 1) {
        const h = hits[at];
        assert(h.measured < h.limit);
        const at_point: Point = .{ .x = rects.mid(h.p.x, h.q.x), .y = rects.mid(h.p.y, h.q.y) };
        try c.push(.{ .rule = c.rule, .layer = layer, .severity = .@"error", .at = at_point, .measured = .length(h.measured), .limit = .length(h.limit), .shape_a = owners[h.a], .shape_b = owners[h.b] });
        while (at < hits.len and hits[at].a == h.a and hits[at].b == h.b) at += 1;
    }
    assert(reported <= hits.len);
}
