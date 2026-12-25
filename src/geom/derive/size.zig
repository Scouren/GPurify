//! Derived layers that build new shapes: merge, sizing, holes, extents and
//! boxes. In: merged `ValidatedLayer`s (a boolean result or `mergeInto`'s).
//! Out: a merged layer (`extentsInto`, `boxesInto`: one box per polygon,
//! overlaps kept). Semantics follow KLayout's merged-polygon definitions;
//! exact at any angle but where a boolean snaps or rounds a vertex. Ported
//! from crates/geom/src/derive.rs (the shape builders).
//!
//! Contents:
//! - `pub const Error = error{ NotRectilinear, OutOfRange, Invalid } || Allocator.Error`
//! - `pub fn mergeInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Allocator.Error!void`
//! - `pub fn sizedInto(gpa: Allocator, a: *const ValidatedLayer, dx: Dbu, dy: Dbu, out: *ValidatedLayer) Error!void`
//! - `pub const Reach = struct { left: Dbu, right: Dbu, down: Dbu, up: Dbu }`
//! - `pub fn growInto(gpa: Allocator, a: *const ValidatedLayer, reach: Reach, out: *ValidatedLayer) Error!void`
//! - `pub fn holesInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Error!void`
//! - `pub fn extentsInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Error!void`
//! - `pub fn cornersInto(gpa: Allocator, a: *const ValidatedLayer, half: Dbu, out: *ValidatedLayer) Error!void`
//! - `pub fn boxesInto(gpa: Allocator, boxes: []const Bbox, out: *ValidatedLayer) Error!void`
//! - `pub fn complementInto(gpa: Allocator, a: *const ValidatedLayer, dx: Dbu, dy: Dbu, out: *ValidatedLayer) Error!bool`
//! - `pub fn assertMerged(gpa: Allocator, a: *const ValidatedLayer) Allocator.Error!void`
//! - `pub fn isBox(p: Polygon) bool`
//! - `pub fn pushBox(gpa: Allocator, rings: *Rings, b: Bbox) Allocator.Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("../dbu.zig");
const Dbu = dbu.Dbu;
const Bbox = @import("../bbox.zig").Bbox;
const ops = @import("../ops.zig");
const Point = ops.Point;
const store_mod = @import("../store.zig");
const GeometryStoreBuilder = store_mod.GeometryStoreBuilder;
const view = @import("../view.zig");
const ValidatedLayer = view.ValidatedLayer;
const Polygon = view.Polygon;
const boolean = @import("../boolean/root.zig");
const Rings = boolean.Rings;
const width = @import("../width.zig");

/// Why a derived layer could not be computed.
pub const Error = error{
    /// An operation that builds axis-parallel boxes was given an edge that
    /// is not horizontal or vertical (`extendedInto`, `withRectInto`).
    NotRectilinear,
    /// A grown coordinate would leave ±`max_abs_dbu`.
    OutOfRange,
    /// The rings an operation built failed validation (a box with no area).
    Invalid,
} || Allocator.Error;

/// The box `[-left, right] x [-down, up]` a layer is grown by, no side negative.
pub const Reach = struct {
    left: Dbu,
    right: Dbu,
    down: Dbu,
    up: Dbu,

    fn even(dx: Dbu, dy: Dbu) Reach {
        return .{ .left = dx, .right = dx, .down = dy, .up = dy };
    }

    /// `b` grown, refused past the coordinate domain.
    fn of(r: Reach, b: Bbox) Error!Bbox {
        return .{ .xlo = try at(b.xlo - r.left), .ylo = try at(b.ylo - r.down), .xhi = try at(b.xhi + r.right), .yhi = try at(b.yhi + r.up) };
    }
};

/// The one layer of every scratch store here.
const only: @import("../ids.zig").LayerId = @fromBackingInt(0);

/// `a` with overlapping and abutting polygons merged (KLayout merged
/// semantics).
pub fn mergeInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Allocator.Error!void {
    return boolean.unionInto(gpa, a, &.empty, out);
}

/// KLayout `sized(dx, dy)`: the Minkowski sum with the box
/// `[-dx, dx] x [-dy, dy]` when both are at least 0, the erosion by it when
/// both are at most 0; a part no wider than `2|dx|` across x (or `2|dy|`
/// across y) shrinks away. A 45-degree or skew edge moves `dx` in x and `dy`
/// in y (the box), where KLayout moves edges along their normals: the definition
/// docs/src/reference/deck/layers.md (Angled edges) gives. Asserts `dx` and
/// `dy` do not differ in sign: one axis grown and the other shrunk is no one
/// Minkowski operation. `a` is merged: a shrink reads each figure alone.
pub fn sizedInto(gpa: Allocator, a: *const ValidatedLayer, dx: Dbu, dy: Dbu, out: *ValidatedLayer) Error!void {
    assert(std.math.sign(dx) * std.math.sign(dy) >= 0);
    if (dx >= 0 and dy >= 0) return growInto(gpa, a, .even(dx, dy), out);
    if (builtin.mode == .debug) try assertMerged(gpa, a);
    // The box is one piece and the figures of a merged layer are apart, so
    // each figure shrinks by itself, and a box to a smaller box: only the
    // others need a complement. (At skew angles all do: a second merge could
    // round an eroded edge again.)
    var rings: Rings = .{};
    defer rings.deinit(gpa);
    const others = try gpa.alloc(bool, a.len());
    defer gpa.free(others);
    for (others, 0..) |*other, i| {
        const p = a.get(@intCast(i));
        other.* = !a.isOctilinear() or !isBox(p);
        if (other.*) continue;
        const b = p.bbox();
        if (b.width() > -2 * dx and b.height() > -2 * dy) try pushBox(gpa, &rings, .{ .xlo = b.xlo - dx, .ylo = b.ylo - dy, .xhi = b.xhi + dx, .yhi = b.yhi + dy });
    }
    const rest: usize = std.mem.countScalar(bool, others, true);
    if (rest == 0) return boolean.mergeRingsInto(gpa, &rings, out);
    if (rest == a.len()) return erodeInto(gpa, a, -dx, -dy, out);
    var some: ValidatedLayer = .empty;
    defer some.deinit(gpa);
    try a.selectInto(gpa, others, &some);
    var eroded: ValidatedLayer = .empty;
    defer eroded.deinit(gpa);
    try erodeInto(gpa, &some, -dx, -dy, &eroded);
    try boolean.collectRings(gpa, &eroded, &rings);
    try boolean.mergeRingsInto(gpa, &rings, out);
}

/// `a` grown by the box of `reach`: exact, since a point the sum adds lies
/// within the box of some boundary point, so the result is `a` itself
/// together with each boundary edge swept by the box. A rectangle is one
/// grown rectangle. Rows follow the boundary: rectangles cut from the whole
/// figure would grow with its vertices times its height, and an erosion
/// grows a complement, one figure with a hole per shape.
pub fn growInto(gpa: Allocator, a: *const ValidatedLayer, reach: Reach, out: *ValidatedLayer) Error!void {
    assert(@min(reach.left, reach.right, reach.down, reach.up) >= 0);
    var rings: Rings = .{};
    defer rings.deinit(gpa);
    for (0..a.len()) |i| {
        const p = a.get(@intCast(i));
        if (isBox(p)) {
            try pushBox(gpa, &rings, try reach.of(p.bbox()));
            continue;
        }
        // Outer and holes as rows: every ring adds its winding.
        for (0..p.ringCount()) |k| {
            const r = p.ring(@intCast(k));
            try rings.pushRing(gpa, r.xs, r.ys);
        }
        var it = width.polyEdges(p);
        while (it.next()) |s| {
            var xs: [6]Dbu = undefined;
            var ys: [6]Dbu = undefined;
            const n = try sweptBox(s.a, s.b, reach, &xs, &ys);
            if (n < 3) continue;
            try rings.pushRing(gpa, xs[0..n], ys[0..n]);
        }
    }
    try boolean.mergeRingsInto(gpa, &rings, out);
}

/// KLayout `holes`: every hole of `a` as a filled polygon, merged, so a hole
/// holding an island covers the island too.
pub fn holesInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Error!void {
    var rings: Rings = .{};
    defer rings.deinit(gpa);
    var xs: std.ArrayList(Dbu) = .empty;
    defer xs.deinit(gpa);
    var ys: std.ArrayList(Dbu) = .empty;
    defer ys.deinit(gpa);
    for (0..a.len()) |i| {
        const p = a.get(@intCast(i));
        for (1..p.ringCount()) |k| {
            const r = p.ring(@intCast(k));
            // Holes wind clockwise; reversed they are outers.
            xs.clearRetainingCapacity();
            ys.clearRetainingCapacity();
            try xs.appendSlice(gpa, r.xs);
            try ys.appendSlice(gpa, r.ys);
            std.mem.reverse(Dbu, xs.items);
            std.mem.reverse(Dbu, ys.items);
            try rings.pushRing(gpa, xs.items, ys.items);
        }
    }
    try boolean.mergeRingsInto(gpa, &rings, out);
}

/// KLayout `extents`: each polygon's box, one polygon per box, unmerged
/// ("The boxes will not be merged").
pub fn extentsInto(gpa: Allocator, a: *const ValidatedLayer, out: *ValidatedLayer) Error!void {
    return boxesInto(gpa, a.bboxes(), out);
}

/// KLayout `corners(90)` and `corners(-90)`, each a square reaching `half`
/// to every side of the corner, unmerged: the vertices of `a`, holes too,
/// where the boundary turns by exactly a right angle, whichever way its
/// edges run. Asserts `half > 0`.
pub fn cornersInto(gpa: Allocator, a: *const ValidatedLayer, half: Dbu, out: *ValidatedLayer) Error!void {
    assert(half > 0);
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    for (0..a.len()) |i| {
        const p = a.get(@intCast(i));
        for (0..p.ringCount()) |k| {
            const r = p.ring(@intCast(k));
            const n = r.xs.len;
            for (r.xs, r.ys, 0..) |x, y, v| {
                const from = (v + n - 1) % n;
                const to = (v + 1) % n;
                const along = @as(i128, @as(i64, x) - r.xs[from]) * (@as(i64, r.xs[to]) - x);
                const across = @as(i128, @as(i64, y) - r.ys[from]) * (@as(i64, r.ys[to]) - y);
                if (along + across != 0) continue;
                try boxes.append(gpa, try Reach.even(half, half).of(.{ .xlo = x, .ylo = y, .xhi = x, .yhi = y }));
            }
        }
    }
    return boxesInto(gpa, boxes.items, out);
}

/// One rectangle per box, unmerged. A box with no area is `error.Invalid`.
pub fn boxesInto(gpa: Allocator, boxes: []const Bbox, out: *ValidatedLayer) Error!void {
    var builder: GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    try builder.ensureUnusedCapacity(gpa, boxes.len, 4 * boxes.len);
    for (boxes) |b| _ = try builder.push(gpa, only, &.{ b.xlo, b.xhi, b.xhi, b.xlo }, &.{ b.ylo, b.ylo, b.yhi, b.yhi });
    var store: store_mod.GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try builder.finish(gpa, 1, &store, &perm);
    if (try view.validateLayer(gpa, &store, only, .rectilinear, out) != null) return error.Invalid;
}

/// `a`'s bounding box grown by `dx` each way in x and `dy` in y, minus `a`,
/// into `out`: its complement as far as that frame reaches. False, `out`
/// untouched, for an empty `a`.
pub fn complementInto(gpa: Allocator, a: *const ValidatedLayer, dx: Dbu, dy: Dbu, out: *ValidatedLayer) Error!bool {
    if (a.len() == 0) return false;
    var extent = Bbox.empty;
    for (a.bboxes()) |b| extent = extent.merge(b);
    var frame: ValidatedLayer = .empty;
    defer frame.deinit(gpa);
    try boxesInto(gpa, &.{try Reach.even(dx, dy).of(extent)}, &frame);
    try boolean.subtractionInto(gpa, &frame, a, out);
    return true;
}

/// Fails an assertion for a layer with two polygons that touch or overlap:
/// their union has fewer. Merges `a`, so for Debug builds.
pub fn assertMerged(gpa: Allocator, a: *const ValidatedLayer) Allocator.Error!void {
    var whole: ValidatedLayer = .empty;
    defer whole.deinit(gpa);
    try mergeInto(gpa, a, &whole);
    assert(whole.len() == a.len());
}

/// Whether a polygon of a merged layer is one axis box with no hole. Such a
/// ring has no collinear vertex, so four corners and only axis edges say it
/// (a diamond has four corners too).
pub fn isBox(p: Polygon) bool {
    const r = p.outer();
    if (p.ringCount() != 1 or r.xs.len != 4) return false;
    for (0..4) |v| {
        const e = ops.ringEdge(r.xs, r.ys, v);
        if (e.a.x != e.b.x and e.a.y != e.b.y) return false;
    }
    return true;
}

/// The ring of box `b`, counter-clockwise.
pub fn pushBox(gpa: Allocator, rings: *Rings, b: Bbox) Allocator.Error!void {
    try rings.pushRing(gpa, &.{ b.xlo, b.xhi, b.xhi, b.xlo }, &.{ b.ylo, b.ylo, b.yhi, b.yhi });
}

// ---- private ----

fn at(v: i64) Error!Dbu {
    return if (dbu.inDomain(v)) v else error.OutOfRange;
}

/// `a` eroded by `[-dx, dx] x [-dy, dy]`: the complement of growing its
/// complement, within a frame far enough out that its own border does not
/// erode `a`.
fn erodeInto(gpa: Allocator, a: *const ValidatedLayer, dx: Dbu, dy: Dbu, out: *ValidatedLayer) Error!void {
    var outside: ValidatedLayer = .empty;
    defer outside.deinit(gpa);
    if (!try complementInto(gpa, a, dx, dy, &outside)) return mergeInto(gpa, a, out);
    var eaten: ValidatedLayer = .empty;
    defer eaten.deinit(gpa);
    try growInto(gpa, &outside, .even(dx, dy), &eaten);
    try boolean.subtractionInto(gpa, a, &eaten, out);
}

/// The edge `p`-`q` swept by the box of `reach`: its convex hull,
/// counter-clockwise, into `xs`/`ys`; a box for an axis edge, else a hexagon
/// (a parallelogram when the box is flat). Returns the vertex count, 0 for no
/// area (an axis edge swept along itself, as `sized(d, 0)` sweeps a
/// horizontal one, or any edge by an empty box); refused past the coordinate
/// domain.
fn sweptBox(p: Point, q: Point, reach: Reach, xs: *[6]Dbu, ys: *[6]Dbu) Error!usize {
    const wide = reach.left + reach.right;
    const tall = reach.down + reach.up;
    if ((p.y == q.y or wide == 0) and tall == 0) return 0;
    if (p.x == q.x and wide == 0) return 0;
    const l, const r = if (p.x < q.x or (p.x == q.x and p.y <= q.y)) .{ p, q } else .{ q, p };
    var corners: [6][2]i64 = undefined;
    var n: usize = 6;
    if (l.x == r.x or l.y == r.y) {
        const x0 = l.x - reach.left;
        const x1 = r.x + reach.right;
        const y0 = l.y - reach.down;
        const y1 = r.y + reach.up;
        corners[0..4].* = .{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
        n = 4;
    } else if (r.y > l.y) {
        // Rising: `l` is the lower end.
        corners = .{ .{ l.x - reach.left, l.y - reach.down }, .{ l.x + reach.right, l.y - reach.down }, .{ r.x + reach.right, r.y - reach.down }, .{ r.x + reach.right, r.y + reach.up }, .{ r.x - reach.left, r.y + reach.up }, .{ l.x - reach.left, l.y + reach.up } };
    } else {
        // Falling: `l` is the upper end.
        corners = .{ .{ l.x - reach.left, l.y - reach.down }, .{ r.x - reach.left, r.y - reach.down }, .{ r.x + reach.right, r.y - reach.down }, .{ r.x + reach.right, r.y + reach.up }, .{ l.x + reach.right, l.y + reach.up }, .{ l.x - reach.left, l.y + reach.up } };
    }
    // A box flat in one axis folds two corners of the hexagon into one.
    var kept: usize = 0;
    for (corners[0..n]) |c| {
        if (kept > 0 and std.mem.eql(i64, &corners[kept - 1], &c)) continue;
        corners[kept] = c;
        kept += 1;
    }
    while (kept > 1 and std.mem.eql(i64, &corners[0], &corners[kept - 1])) kept -= 1;
    for (corners[0..kept], 0..) |c, i| {
        xs[i] = try at(c[0]);
        ys[i] = try at(c[1]);
    }
    return kept;
}
