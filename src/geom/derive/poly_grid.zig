//! One polygon's edges filed on a grid, so that asking it about a point or a
//! short edge reads the edges near them and not the whole ring: a well or a
//! rail merged across a block has thousands. In: polygons of a layer. Out:
//! whether a point is in a polygon's material, and whether an edge meets its
//! boundary. Exact at any angle; a polygon of few edges is scanned.
//!
//! Contents:
//! - `pub fn containsScaled(poly: Polygon, px: i64, py: i64, scale: i64) bool`
//! - `pub fn edgeCount(poly: Polygon) usize`
//! - `pub const PolyGrids = struct`, `PolyGrids.init(layer: *const ValidatedLayer) PolyGrids`, `PolyGrids.deinit`,
//!   `PolyGrids.contains(g: *PolyGrids, gpa: Allocator, i: u32, px: i64, py: i64, scale: i64) Allocator.Error!bool`,
//!   `PolyGrids.boundaryMeets(g: *PolyGrids, gpa: Allocator, i: u32, other: Polygon) Allocator.Error!bool`,
//!   `PolyGrids.edgeMeets(g: *PolyGrids, gpa: Allocator, i: u32, s: Seg) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Bbox = @import("../bbox.zig").Bbox;
const ops = @import("../ops.zig");
const Seg = ops.Seg;
const width = @import("../width.zig");
const view = @import("../view.zig");
const ValidatedLayer = view.ValidatedLayer;
const Polygon = view.Polygon;

/// The grids of one layer's larger polygons, each made at the first question
/// about its polygon and kept, together `O(edges)` for figures whose edges
/// are short beside them.
pub const PolyGrids = struct {
    layer: *const ValidatedLayer,
    made: std.AutoHashMapUnmanaged(u32, Grid) = .empty,

    pub fn init(layer: *const ValidatedLayer) PolyGrids {
        return .{ .layer = layer };
    }

    pub fn deinit(g: *PolyGrids, gpa: Allocator) void {
        var it = g.made.valueIterator();
        while (it.next()) |grid| grid.deinit(gpa);
        g.made.deinit(gpa);
    }

    /// `containsScaled` of polygon `i`.
    pub fn contains(g: *PolyGrids, gpa: Allocator, i: u32, px: i64, py: i64, scale: i64) Allocator.Error!bool {
        const poly = g.layer.get(i);
        const box = poly.bbox();
        if (px < box.xlo * scale or px > box.xhi * scale or py < box.ylo * scale or py > box.yhi * scale) return false;
        if (edgeCount(poly) > scanned_edges) {
            if ((try g.of(gpa, i)).contains(px, py, scale)) |inside| return inside;
        }
        return containsScaled(poly, px, py, scale);
    }

    /// Whether an edge of polygon `i` and an edge of `other` share a point.
    pub fn boundaryMeets(g: *PolyGrids, gpa: Allocator, i: u32, other: Polygon) Allocator.Error!bool {
        var it = width.polyEdges(other);
        while (it.next()) |s| if (try g.edgeMeets(gpa, i, s)) return true;
        return false;
    }

    /// Whether an edge of polygon `i` and `s` share a point.
    pub fn edgeMeets(g: *PolyGrids, gpa: Allocator, i: u32, s: Seg) Allocator.Error!bool {
        const poly = g.layer.get(i);
        if (edgeCount(poly) > scanned_edges) return (try g.of(gpa, i)).meets(s);
        var it = width.polyEdges(poly);
        while (it.next()) |t| if (ops.segmentsIntersect(s, t)) return true;
        return false;
    }

    fn of(g: *PolyGrids, gpa: Allocator, i: u32) Allocator.Error!*const Grid {
        const slot = try g.made.getOrPut(gpa, i);
        if (!slot.found_existing) {
            errdefer g.made.removeByPtr(slot.key_ptr);
            slot.value_ptr.* = try .init(gpa, g.layer.get(i));
        }
        return slot.value_ptr;
    }
};

/// A polygon of up to this many edges is scanned.
const scanned_edges = 48;

/// A cell's reference point: in the material or not, unless it lies on an
/// edge.
const Reference = packed struct(u8) { inside: bool = false, on_an_edge: bool = false, _: u6 = 0 };

/// Square cells over a polygon's box, about one per edge. Cell `(c, r)`
/// covers the points from its low corner up to, and without, the next
/// cell's; its reference point lies half a unit right of that corner and a
/// quarter above it, off every edge at a multiple of 45 degrees.
const Grid = struct {
    box: Bbox,
    cell: i64,
    nx: usize,
    ny: usize,
    edges: []Seg,
    /// CSR: cell `k` is touched by the edges `filed[start[k]..start[k + 1]]`.
    start: []u32,
    filed: []u32,
    reference: []Reference,

    fn init(gpa: Allocator, poly: Polygon) Allocator.Error!Grid {
        const n = edgeCount(poly);
        assert(n > 0 and n <= std.math.maxInt(u32));
        const box = poly.bbox();
        const w: u64 = @intCast(box.xhi - box.xlo);
        const h: u64 = @intCast(box.yhi - box.ylo);
        const cell: u64 = @max(1, std.math.sqrt(@as(u128, w) * h / n), w / n, h / n);
        var g: Grid = .{
            .box = box,
            .cell = @intCast(cell),
            .nx = @intCast(w / cell + 1),
            .ny = @intCast(h / cell + 1),
            .edges = undefined,
            .start = undefined,
            .filed = undefined,
            .reference = undefined,
        };
        const cells = g.nx * g.ny;
        // `w h / n` cells of area `cell^2`, and one more row and column.
        assert(cells <= 16 * n + 16);
        g.edges = try gpa.alloc(Seg, n);
        errdefer gpa.free(g.edges);
        var it = width.polyEdges(poly);
        for (g.edges) |*e| e.* = it.next().?;
        assert(it.next() == null);

        g.start = try gpa.alloc(u32, cells + 1);
        errdefer gpa.free(g.start);
        @memset(g.start, 0);
        for (g.edges) |e| {
            var touched = g.walk(e);
            while (touched.next()) |k| g.start[k + 1] += 1;
        }
        for (1..cells + 1) |k| g.start[k] += g.start[k - 1];
        g.filed = try gpa.alloc(u32, g.start[cells]);
        errdefer gpa.free(g.filed);
        for (g.edges, 0..) |e, i| {
            var touched = g.walk(e);
            while (touched.next()) |k| {
                g.filed[g.start[k]] = @intCast(i);
                g.start[k] += 1;
            }
        }
        // Each cursor holds its cell's end: shift right to restore offsets.
        std.mem.copyBackwards(u32, g.start[1..], g.start[0..cells]);
        g.start[0] = 0;

        g.reference = try gpa.alloc(Reference, cells);
        g.placeReferences();
        return g;
    }

    fn deinit(g: *Grid, gpa: Allocator) void {
        gpa.free(g.edges);
        gpa.free(g.start);
        gpa.free(g.filed);
        gpa.free(g.reference);
    }

    /// Fills `reference`: along a row's reference line each edge crossing it
    /// turns every reference point to its left inside out.
    fn placeReferences(g: *Grid) void {
        @memset(g.reference, .{});
        for (g.edges) |e| {
            const up = e.b.y > e.a.y;
            const lo, const hi = if (up) .{ e.a, e.b } else .{ e.b, e.a };
            if (lo.y == hi.y) continue;
            const rise: i128 = hi.y - lo.y;
            var r: usize = @intCast(@divFloor(lo.y - g.box.ylo, g.cell));
            while (r < g.ny) : (r += 1) {
                // All in quarters of a unit.
                const y: i128 = 4 * (g.box.ylo + @as(i64, @intCast(r)) * g.cell) + 1;
                if (y < 4 * lo.y) continue;
                if (y > 4 * hi.y) break;
                // The crossing right of column 0's reference point, over `rise`.
                const x = (4 * @as(i128, lo.x - g.box.xlo) - 2) * rise + (y - 4 * lo.y) * (hi.x - lo.x);
                const step = 4 * g.cell * rise;
                const c = @divFloor(x, step);
                if (c < 0) continue;
                const k = r * g.nx + @as(usize, @intCast(c));
                const on = @mod(x, step) == 0;
                g.reference[k].on_an_edge = g.reference[k].on_an_edge or on;
                if (on and c == 0) continue;
                const last = &g.reference[if (on) k - 1 else k];
                last.inside = !last.inside;
            }
        }
        // So far each point holds the crossings between it and the next.
        for (0..g.ny) |r| {
            var inside = false;
            var c = g.nx;
            while (c > 0) {
                c -= 1;
                const at = &g.reference[r * g.nx + c];
                inside = inside != at.inside;
                at.inside = inside;
            }
        }
    }

    /// Whether `(px / scale, py / scale)`, in the box and on no ring, is in
    /// the material: the crossings of a way to its cell's reference point,
    /// level and then upright. Null when that way turns on an edge, or ends
    /// on one.
    fn contains(g: *const Grid, px: i64, py: i64, scale: i64) ?bool {
        const c = @divFloor(px - g.box.xlo * scale, g.cell * scale);
        const r = @divFloor(py - g.box.ylo * scale, g.cell * scale);
        const k = @as(usize, @intCast(r)) * g.nx + @as(usize, @intCast(c));
        if (g.reference[k].on_an_edge) return null;
        var inside = g.reference[k].inside;
        const unit: i128 = 4 * scale;
        const from = [2]i128{ 4 * @as(i128, px), 4 * @as(i128, py) };
        const to = [2]i128{ unit * (g.box.xlo + c * g.cell) + 2 * scale, unit * (g.box.ylo + r * g.cell) + scale };
        const turn = [2]i128{ to[0], from[1] };
        for (g.filed[g.start[k]..g.start[k + 1]]) |i| {
            const a = [2]i128{ unit * g.edges[i].a.x, unit * g.edges[i].a.y };
            const b = [2]i128{ unit * g.edges[i].b.x, unit * g.edges[i].b.y };
            const level = (a[1] > from[1]) != (b[1] > from[1]);
            const upright = (a[0] > to[0]) != (b[0] > to[0]);
            if (!level and !upright) continue;
            const at_turn = side(a, b, turn);
            if (at_turn == 0) return null;
            if (level and (side(a, b, from) > 0) != (at_turn > 0)) inside = !inside;
            if (upright and (side(a, b, to) > 0) != (at_turn > 0)) inside = !inside;
        }
        return inside;
    }

    fn meets(g: *const Grid, s: Seg) bool {
        var touched = g.walk(s);
        while (touched.next()) |k| {
            for (g.filed[g.start[k]..g.start[k + 1]]) |i| if (ops.segmentsIntersect(s, g.edges[i])) return true;
        }
        return false;
    }

    /// The cells a segment touches, those outside the box left out.
    fn walk(g: *const Grid, s: Seg) Walk {
        const rows = g.span(@min(s.a.y, s.b.y), @max(s.a.y, s.b.y), g.box.ylo, g.ny);
        return .{ .g = g, .s = s, .row = rows[0], .rows = rows[1], .col = 0, .cols = 0 };
    }

    /// The half-open run of `n` cells from `origin` that `lo..=hi` touches.
    fn span(g: *const Grid, lo: i64, hi: i64, origin: i64, n: usize) [2]usize {
        const from = @divFloor(lo - origin, g.cell);
        const to = @divFloor(hi - origin, g.cell) + 1;
        const last: i64 = @intCast(n);
        return .{ @intCast(std.math.clamp(from, 0, last)), @intCast(std.math.clamp(to, 0, last)) };
    }
};

/// Row by row, the cells from `col` on up to `cols`.
const Walk = struct {
    g: *const Grid,
    s: Seg,
    row: usize,
    rows: usize,
    col: usize,
    cols: usize,

    fn next(w: *Walk) ?usize {
        while (w.col == w.cols) {
            if (w.row >= w.rows) return null;
            const x = w.reach();
            w.col, w.cols = w.g.span(x[0], x[1], w.g.box.xlo, w.g.nx);
            w.row += 1;
        }
        defer w.col += 1;
        return (w.row - 1) * w.g.nx + w.col;
    }

    /// The x range of the segment's part in `row`, rounded outwards.
    fn reach(w: *const Walk) [2]i64 {
        const lo, const hi = if (w.s.a.y <= w.s.b.y) .{ w.s.a, w.s.b } else .{ w.s.b, w.s.a };
        const whole = [2]i64{ @min(lo.x, hi.x), @max(lo.x, hi.x) };
        if (lo.x == hi.x or lo.y == hi.y) return whole;
        const from = w.g.box.ylo + @as(i64, @intCast(w.row)) * w.g.cell;
        const y0 = @max(lo.y, from);
        const y1 = @min(hi.y, from + w.g.cell);
        const run: i128 = hi.x - lo.x;
        const rise: i128 = hi.y - lo.y;
        const x0 = run * (y0 - lo.y);
        const x1 = run * (y1 - lo.y);
        return .{
            lo.x + @as(i64, @intCast(@divFloor(@min(x0, x1), rise))),
            lo.x + @as(i64, @intCast(-@divFloor(-@max(x0, x1), rise))),
        };
    }
};

/// Whether the point `(px / scale, py / scale)`, on none of its rings, is in
/// a polygon's material: inside its outer and no hole. Exact at any angle,
/// by the parity of every edge a `+x` ray crosses, half-open in y.
pub fn containsScaled(poly: Polygon, px: i64, py: i64, scale: i64) bool {
    const k: i128 = scale;
    const p = [2]i128{ px, py };
    var inside = false;
    var it = width.polyEdges(poly);
    while (it.next()) |s| {
        const a = [2]i128{ k * s.a.x, k * s.a.y };
        const b = [2]i128{ k * s.b.x, k * s.b.y };
        // Left of an upward edge, or right of a downward one, is where the
        // ray crosses it.
        if ((a[1] > p[1]) != (b[1] > p[1]) and (side(a, b, p) > 0) == (b[1] > a[1])) inside = !inside;
    }
    return inside;
}

/// The edges of a polygon, its holes' included.
pub fn edgeCount(poly: Polygon) usize {
    var n: usize = 0;
    for (0..poly.ringCount()) |k| n += poly.ring(@intCast(k)).xs.len;
    return n;
}

// ---- private ----

/// Positive where `p` lies left of the way `a` to `b`, 0 on its line.
fn side(a: [2]i128, b: [2]i128, p: [2]i128) i128 {
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
}

// ---- tests ----

test "a grid answers as the scan of every edge" {
    // Oracle: the scan the grid replaces: `containsScaled`, and
    // `segmentsIntersect` over every edge. A comb of 40 teeth with a hole in
    // each, drawn square, with 45-degree tips, and sheared to other angles;
    // points at the scales the relations use, those on a ring left out, and
    // edges long and short, in and past the box.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    for ([_]enum { square, chamfered, sheared }{ .square, .chamfered, .sheared }) |shape| {
        var builder: @import("../store.zig").GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        var xs: std.ArrayList(i64) = .empty;
        defer xs.deinit(gpa);
        var ys: std.ArrayList(i64) = .empty;
        defer ys.deinit(gpa);
        try xs.appendSlice(gpa, &.{ 0, 800 });
        try ys.appendSlice(gpa, &.{ 0, 0 });
        const tip: i64 = if (shape == .chamfered) 3 else 0;
        var t: i64 = 40;
        while (t > 0) {
            t -= 1;
            const x = 20 * t;
            const top = 60 + random.intRangeAtMost(i64, 0, 30);
            try xs.appendSlice(gpa, &.{ x + 20, x + 20 - tip });
            try ys.appendSlice(gpa, &.{ top - tip, top });
            if (tip == 0) {
                _ = xs.pop();
                _ = ys.pop();
            }
            try xs.appendSlice(gpa, &.{ x + 9, x + 9 });
            try ys.appendSlice(gpa, &.{ top, 50 });
            if (t > 0) {
                try xs.append(gpa, x);
                try ys.append(gpa, 50);
            } else {
                try xs.append(gpa, 0);
                try ys.append(gpa, 50);
            }
        }
        const Shear = struct {
            fn run(on: bool, x: []const i64, y: []i64) void {
                if (on) for (x, y) |px, *py| {
                    py.* = 3 * py.* + px;
                };
            }
        };
        Shear.run(shape == .sheared, xs.items, ys.items);
        _ = try builder.push(gpa, @fromBackingInt(0), xs.items, ys.items);
        for (0..40) |k| {
            const x: i64 = @intCast(20 * k + 5);
            const hx = [4]i64{ x, x, x + 7, x + 7 };
            var hy = [4]i64{ 10, 30, 30, 10 };
            Shear.run(shape == .sheared, &hx, &hy);
            _ = try builder.push(gpa, @fromBackingInt(0), &hx, &hy);
        }
        var store: @import("../store.zig").GeometryStore = .empty;
        defer store.deinit(gpa);
        var perm: std.ArrayList(u32) = .empty;
        defer perm.deinit(gpa);
        try builder.finish(gpa, 1, &store, &perm);
        var layer: ValidatedLayer = .empty;
        defer layer.deinit(gpa);
        try std.testing.expectEqual(null, try view.validateLayer(gpa, &store, @fromBackingInt(0), .any, &layer));
        try std.testing.expectEqual(@as(u32, 1), layer.len());
        const poly = layer.get(0);
        const box = poly.bbox();
        var grid: Grid = try .init(gpa, poly);
        defer grid.deinit(gpa);
        var answered: u32 = 0;
        var inside_count: u32 = 0;
        for (0..6000) |k| {
            const scale = ([_]i64{ 1, 2, 3, 8 })[k % 4];
            const px = random.intRangeAtMost(i64, box.xlo * scale, box.xhi * scale);
            const py = random.intRangeAtMost(i64, box.ylo * scale, box.yhi * scale);
            var it = width.polyEdges(poly);
            const p: Seg = .{ .a = .{ .x = px, .y = py }, .b = .{ .x = px, .y = py } };
            const on_ring = while (it.next()) |s| {
                const e: Seg = .{ .a = .{ .x = s.a.x * scale, .y = s.a.y * scale }, .b = .{ .x = s.b.x * scale, .y = s.b.y * scale } };
                if (ops.segmentsIntersect(e, p)) break true;
            } else false;
            if (on_ring) continue;
            const want = containsScaled(poly, px, py, scale);
            inside_count += @intFromBool(want);
            const got = grid.contains(px, py, scale) orelse continue;
            answered += 1;
            try std.testing.expectEqual(want, got);
        }
        // Nearly every question is answered near the point.
        try std.testing.expect(inside_count > 500 and answered > 4000);
        for (0..3000) |k| {
            const reach: i64 = if (k % 2 == 0) 6 else 500;
            const a: ops.Point = .{ .x = random.intRangeAtMost(i64, box.xlo - 30, box.xhi + 30), .y = random.intRangeAtMost(i64, box.ylo - 30, box.yhi + 30) };
            var s: Seg = .{ .a = a, .b = .{ .x = a.x + random.intRangeAtMost(i64, -reach, reach), .y = a.y + random.intRangeAtMost(i64, -reach, reach) } };
            if (k % 3 == 0) s.b.y = a.y;
            var it = width.polyEdges(poly);
            const want = while (it.next()) |e| {
                if (ops.segmentsIntersect(e, s)) break true;
            } else false;
            try std.testing.expectEqual(want, grid.meets(s));
        }
    }
}
