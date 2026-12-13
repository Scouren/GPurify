//! A resistor body's `w` and `l` from its drawn path (`measure path`,
//! catalog LVS-061). In: the measurer, the body (the marker polygon), its
//! two terminal shapes, and the squares a bend counts. Out: `w` and `l`.
//!
//! The body runs between two faces, the edges it shares with its two
//! terminals' regions (they abut it, as a deck's `poly not marker` heads
//! do). `w` is the mean face; the centre path is the area over `w`, which
//! is exact for a body of one width, each right-angle bend adding `w` to
//! it; and `l` is that path with each bend counted as `c` squares instead
//! of one:
//!   l = area / w - k w (1 - c)
//! so `sheet · l / w` is the corner-corrected count of squares. `k` is the
//! body's reflex corners, one per bend of a Manhattan path (a straight bar
//! has none; a bend adds one convex and one reflex corner). `c` defaults
//! to 0.559, the exact resistance of a corner square by conformal mapping
//! (Hall, "Resistance calculations for thin film patterns", Thin Solid
//! Films 1, 1967); KLayout's resistor extractor and Magic count a bend as
//! one square, which is `corner 1`. A body that is not Manhattan, has a
//! hole, does not share an edge with both terminals, or whose terminals are
//! one region, gets no `w` or `l`.
//!
//! Contents:
//! - `pub const Path = struct { width, length }`
//! - `pub const default_corner_milli: u32`
//! - `pub fn path(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId, corner_milli: u32) Allocator.Error!Path`
//! - `pub fn reflexCorners(ring: Ring) ?u32`: a Manhattan counter-clockwise ring's reflex corners; null when not Manhattan

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const DbuArea = geom.DbuArea;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const ops = geom.ops;
const Ring = ops.Ring;
const Holes = @import("../../rects.zig").Holes;
const DeviceMeasure = @import("../device.zig").DeviceMeasure;
const root = @import("root.zig");
const Measurer = root.Measurer;
const region = @import("region.zig");

/// A resistor's measures; null where the drawing does not give one.
pub const Path = struct { width: ?DeviceMeasure = null, length: ?DeviceMeasure = null };

/// Hall's corner square, 0.559 squares, in thousandths.
pub const default_corner_milli: u32 = 559;

/// `w` and `l` of the resistor whose body is `body` and whose terminals
/// are `ends` (rows of measured layers), a bend counting `corner_milli`
/// thousandths of a square (module doc). Asserts `0 < corner_milli <= 1000`.
pub fn path(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId, corner_milli: u32) Allocator.Error!Path {
    assert(corner_milli > 0 and corner_milli <= 1000);
    if (holes.holesOf(body).len != 0) return .{};
    if (!try m.loadMarker(gpa, store, holes, body)) return .{};
    if (m.gate.len() != 1) return .{};
    const outer = m.gate.get(0);
    if (outer.ringCount() != 1) return .{};
    const bends = reflexCorners(outer.ring(0)) orelse return .{};
    const a = try m.side(gpa, store, holes, ends[0], 0) orelse return .{};
    const b = try m.side(gpa, store, holes, ends[1], 1) orelse return .{};
    if (a.root == b.root or a.shared == 0 or b.shared == 0) return .{};
    // F = f1 + f2 and w = F / 2; l = A2 / F - k (F / 2)(1000 - c) / 1000
    // = (2000 A2 - k F^2 (1000 - c)) / (2000 F).
    const faces: DbuArea = a.shared + b.shared;
    const area2 = region.figureOf(&m.gate).area2;
    const num = 2000 * area2 - @as(DbuArea, bends) * faces * faces * (1000 - corner_milli);
    const den = 2000 * faces;
    if (num <= 0 or den > std.math.maxInt(u32)) return .{};
    assert(faces > 0 and area2 > 0);
    return .{ .width = root.lengthOver(faces, 2), .length = reduced(num, @intCast(den)) };
}

/// The reflex corners of a counter-clockwise ring whose every edge is
/// horizontal or vertical; null when an edge is neither. A vertex between
/// two collinear edges is no corner.
pub fn reflexCorners(ring: Ring) ?u32 {
    const n = ring.xs.len;
    assert(n >= 3);
    var reflex: u32 = 0;
    for (0..n) |i| {
        const in = ops.ringEdge(ring.xs, ring.ys, (i + n - 1) % n);
        const out = ops.ringEdge(ring.xs, ring.ys, i);
        if (in.a.x != in.b.x and in.a.y != in.b.y) return null;
        // Counter-clockwise: a right turn is a reflex corner.
        if (ops.cross(in.a, in.b, out.b) < 0) reflex += 1;
    }
    assert(reflex < n);
    return reflex;
}

// ---- private ----

/// `num / den` in lowest terms, a whole length where it divides.
fn reduced(num: DbuArea, den: u32) DeviceMeasure {
    assert(num > 0 and den > 0);
    const g = std.math.gcd(@as(u128, @intCast(num)), den);
    return root.lengthOver(@intCast(@divExact(@as(u128, @intCast(num)), g)), @intCast(den / g));
}

// ---- tests ----

test "reflex corners: a bar has none, an L one, a step two, a diagonal none at all" {
    // Oracle: the corners counted by eye on each drawn ring.
    const bar: Ring = .{ .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 2, 2 } };
    const l_shape: Ring = .{ .xs = &.{ 0, 10, 10, 2, 2, 0 }, .ys = &.{ 0, 0, 2, 2, 10, 10 } };
    const step: Ring = .{ .xs = &.{ 0, 10, 10, 20, 20, 8, 8, 0 }, .ys = &.{ 0, 0, 10, 10, 12, 12, 2, 2 } };
    const slanted: Ring = .{ .xs = &.{ 0, 10, 12, 2 }, .ys = &.{ 0, 0, 2, 2 } };
    try std.testing.expectEqual(@as(?u32, 0), reflexCorners(bar));
    try std.testing.expectEqual(@as(?u32, 1), reflexCorners(l_shape));
    try std.testing.expectEqual(@as(?u32, 2), reflexCorners(step));
    try std.testing.expectEqual(@as(?u32, null), reflexCorners(slanted));
}
