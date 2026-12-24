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
//! `measure folds` reads the same body as a PDK's serpentine cell states
//! it: `b` folds, each a turn back that leaves a gap `ps` between two runs,
//! and `l` an end run: its straight part `s` and, with a fold, the turn's
//! `w` (IHP's LVS deck, `calc_res_params`: the run's inner edge plus the
//! width). A fold is an edge between two reflex corners and as long as its
//! gap, and the path through it is that gap and a corner of `w` at each end:
//!   area / w = (b + 1) s + 2 b w + (sum of the gaps),   l = s + w or s,
//! with `s` the mean straight run where they differ, so no length is lost.
//! A body with any other reflex corner (an L, a step) is not folded runs
//! and gets no measure, as above.
//!
//! Contents:
//! - `pub const Path = struct { width, length }`, `pub const Folded = struct { width, length, bends, gap }`
//! - `pub const default_corner_milli: u32`
//! - `pub fn path(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId, corner_milli: u32) Allocator.Error!Path`
//! - `pub fn folded(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId) Allocator.Error!?Folded`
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

/// A folded resistor's measures: the mean face, an end run, the folds and
/// the least gap between two runs, 0 with no fold.
pub const Folded = struct { width: DeviceMeasure, length: DeviceMeasure, bends: u32, gap: geom.Dbu };

/// Hall's corner square, 0.559 squares, in thousandths.
pub const default_corner_milli: u32 = 559;

/// `w` and `l` of the resistor whose body is `body` and whose terminals
/// are `ends` (rows of measured layers), a bend counting `corner_milli`
/// thousandths of a square (module doc). Asserts `0 < corner_milli <= 1000`.
pub fn path(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId, corner_milli: u32) Allocator.Error!Path {
    assert(corner_milli > 0 and corner_milli <= 1000);
    const faces = try facesOf(m, gpa, store, holes, body, ends) orelse return .{};
    const bends = reflexCorners(m.gate.get(0).ring(0)) orelse return .{};
    // F = f1 + f2 and w = F / 2; l = A2 / F - k (F / 2)(1000 - c) / 1000
    // = (2000 A2 - k F^2 (1000 - c)) / (2000 F).
    const area2 = region.figureOf(&m.gate).area2;
    const num = 2000 * area2 - @as(DbuArea, bends) * faces * faces * (1000 - corner_milli);
    const den = 2000 * faces;
    if (num <= 0 or den > std.math.maxInt(u32)) return .{};
    assert(faces > 0 and area2 > 0);
    return .{ .width = root.lengthOver(faces, 2), .length = reduced(num, @intCast(den)) };
}

/// The measures of the resistor whose body is `body`, read as runs folded
/// back and forth (module doc); null where it is not drawn so.
pub fn folded(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId) Allocator.Error!?Folded {
    const faces = try facesOf(m, gpa, store, holes, body, ends) orelse return null;
    const f = foldsOf(m.gate.get(0).ring(0)) orelse return null;
    // F = 2 w: s = (A2 / F - G - b F) / (b + 1), and l = s + F / 2 with a
    // fold, = (2 A2 - 2 G F - (b - 1) F^2) / (2 F (b + 1)); s without.
    const area2 = region.figureOf(&m.gate).area2;
    const num = if (f.count == 0) 2 * area2 else 2 * area2 - 2 * f.gaps * faces - (f.count - 1) * faces * faces;
    const den = 2 * faces * (f.count + 1);
    if (num <= 0 or den > std.math.maxInt(u32)) return null;
    assert(faces > 0 and area2 > 0);
    return .{ .width = root.lengthOver(faces, 2), .length = reduced(num, @intCast(den)), .bends = f.count, .gap = f.least };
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

/// Loads `body` as the measurer's gate and returns the length of its two
/// faces together; null for a body that is not one ring, or that does not
/// share an edge with two distinct ends.
fn facesOf(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, body: PolyId, ends: [2]PolyId) Allocator.Error!?DbuArea {
    if (holes.holesOf(body).len != 0) return null;
    if (!try m.loadMarker(gpa, store, holes, body)) return null;
    if (m.gate.len() != 1 or m.gate.get(0).ringCount() != 1) return null;
    const a = try m.side(gpa, store, holes, ends[0], 0) orelse return null;
    const b = try m.side(gpa, store, holes, ends[1], 1) orelse return null;
    if (a.root == b.root or a.shared == 0 or b.shared == 0) return null;
    return @as(DbuArea, a.shared) + b.shared;
}

/// A ring's folds: the edges between two reflex corners, their lengths
/// summed and the least of them. Null for a ring that is not Manhattan or
/// has a reflex corner in no fold or in two.
fn foldsOf(ring: Ring) ?struct { count: u32, gaps: DbuArea, least: geom.Dbu } {
    const corners = reflexCorners(ring) orelse return null;
    const n = ring.xs.len;
    var count: u32 = 0;
    var gaps: DbuArea = 0;
    var least: geom.Dbu = std.math.maxInt(geom.Dbu);
    for (0..n) |i| {
        const in = ops.ringEdge(ring.xs, ring.ys, (i + n - 1) % n);
        const at = ops.ringEdge(ring.xs, ring.ys, i);
        const out = ops.ringEdge(ring.xs, ring.ys, (i + 1) % n);
        if (ops.cross(in.a, in.b, at.b) >= 0 or ops.cross(at.a, at.b, out.b) >= 0) continue;
        const next = ops.ringEdge(ring.xs, ring.ys, (i + 2) % n);
        if (ops.cross(out.a, out.b, next.b) < 0) return null;
        // One coordinate of a Manhattan edge does not change.
        const gap: geom.Dbu = @intCast(@abs(at.b.x - at.a.x) + @abs(at.b.y - at.a.y));
        count += 1;
        gaps += gap;
        least = @min(least, gap);
    }
    if (corners != 2 * count) return null;
    return .{ .count = count, .gaps = gaps, .least = if (count == 0) 0 else least };
}

/// `num / den` in lowest terms, a whole length where it divides.
fn reduced(num: DbuArea, den: u32) DeviceMeasure {
    assert(num > 0 and den > 0);
    const g = std.math.gcd(@as(u128, @intCast(num)), den);
    return root.lengthOver(@intCast(@divExact(@as(u128, @intCast(num)), g)), @intCast(den / g));
}

// ---- tests ----

test "folds: each a gap between two reflex corners; an L or a step is none" {
    // Oracle: the runs and gaps drawn by hand: a U with a gap of 6, and an S
    // whose first gap is 6 and whose second is 4.
    const u: Ring = .{ .xs = &.{ 0, 2, 2, 8, 8, 10, 10, 0 }, .ys = &.{ 0, 0, 20, 20, 0, 0, 22, 22 } };
    const s: Ring = .{ .xs = &.{ 0, 2, 2, 8, 8, 16, 16, 14, 14, 10, 10, 0 }, .ys = &.{ 0, 0, 20, 20, 0, 0, 22, 22, 2, 2, 22, 22 } };
    const l_shape: Ring = .{ .xs = &.{ 0, 10, 10, 2, 2, 0 }, .ys = &.{ 0, 0, 2, 2, 10, 10 } };
    const step: Ring = .{ .xs = &.{ 0, 10, 10, 20, 20, 8, 8, 0 }, .ys = &.{ 0, 0, 10, 10, 12, 12, 2, 2 } };
    const got = [2]@TypeOf(foldsOf(u)){ foldsOf(u), foldsOf(s) };
    try std.testing.expectEqual(1, got[0].?.count);
    try std.testing.expectEqual(6, got[0].?.gaps);
    try std.testing.expectEqual(2, got[1].?.count);
    try std.testing.expectEqual(10, got[1].?.gaps);
    try std.testing.expectEqual(4, got[1].?.least);
    try std.testing.expect(foldsOf(l_shape) == null);
    try std.testing.expect(foldsOf(step) == null);
}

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
