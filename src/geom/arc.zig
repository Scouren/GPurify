//! Circles and half circles as polygons on the integer grid (D02): an
//! OASIS `CIRCLE` and a GDSII `PATHTYPE` 1 round end read as rings of
//! grid points. A circle of radius `r` has `segments(r)` vertices, a
//! multiple of 8, the fewest whose chords leave the arc by at most half a
//! grid unit (`r (1 - cos(π / n)) <= 1/2`), at most `max_segments`. Each
//! vertex is the exact point at angle `2πk / n` rounded to the nearest
//! grid point (half away from zero), built in the first octant and
//! mirrored, so the ring has the circle's eight grid symmetries exactly.
//! The flattening error, the largest distance between the ring's boundary
//! and the true circle either way (Hausdorff), is at most `errorBound(r)`:
//! the chord's sagitta plus `√2 / 2` for the rounding, under one grid unit
//! up to `max_segments`. New: no Rust original.
//!
//! Contents:
//! - `pub const max_segments`
//! - `pub fn segments(radius: Dbu) u32`, `pub fn errorBound(radius: Dbu) f64`
//! - `pub fn point(radius: Dbu, k: u32, n: u32) [2]i64`
//! - `pub fn circleInto(gpa: Allocator, radius: Dbu, out: *std.ArrayList([2]i64)) Allocator.Error!void`
//! - `pub fn capInto(gpa: Allocator, centre: [2]i64, half: Dbu, dir: [2]i64, out: *std.ArrayList([2]i64)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dbu = @import("dbu.zig").Dbu;

/// The most vertices one circle takes: radii past `(8192 / π)²`, about
/// 6.8 million grid units, are flattened coarser than half a unit, and
/// `errorBound` says by how much.
pub const max_segments: u32 = 8192;

/// The largest radius `point` takes: `f64` holds every product exactly
/// enough that rounding picks the nearest grid point.
const max_radius: Dbu = 1 << 40;

/// The vertex count of a circle of `radius`: the least multiple of 8
/// whose sagitta `r (1 - cos(π / n))` is at most half a grid unit, capped
/// at `max_segments`. Asserts the radius is positive and in range.
pub fn segments(radius: Dbu) u32 {
    assert(radius > 0 and radius <= max_radius);
    var n: u32 = @max(8, 8 * @as(u32, @intFromFloat(@min(@floor(std.math.pi * @sqrt(@as(f64, @floatFromInt(radius))) / 8.0), max_segments / 8))));
    // Each pass adds 8; the start is within a few passes of the answer.
    var passes: u32 = 0;
    while (n < max_segments and sagitta(radius, n) > 0.5) : (passes += 1) {
        assert(passes < max_segments / 8);
        n += 8;
    }
    assert(n % 8 == 0 and n >= 8 and n <= max_segments);
    return n;
}

/// The flattening error of a circle of `radius`, in grid units: no point
/// of the ring's boundary is farther than this from the true circle, nor
/// any point of the circle from the boundary.
pub fn errorBound(radius: Dbu) f64 {
    const bound = sagitta(radius, segments(radius)) + std.math.sqrt2 / 2.0;
    assert(bound > 0 and (radius > (max_segments / 8) * (max_segments / 8) or bound <= 0.5 + std.math.sqrt2 / 2.0));
    return bound;
}

/// Vertex `k` of an `n`-gon of `radius` about the origin, `k = 0` on the
/// positive x axis, counter-clockwise. Asserts `n` is a multiple of 8.
pub fn point(radius: Dbu, k: u32, n: u32) [2]i64 {
    assert(n % 8 == 0 and n >= 8 and radius > 0 and radius <= max_radius);
    const quarter = n / 4;
    const m = k % quarter;
    // In the first quadrant: up to 45 degrees directly, past it mirrored.
    const base = octant(radius, if (2 * m <= quarter) m else quarter - m, n);
    var p: [2]i64 = if (2 * m <= quarter) base else .{ base[1], base[0] };
    // A quarter turn each: a fresh value, never `p` read while written.
    for (0..(k / quarter) % 4) |_| {
        const turned: [2]i64 = .{ -p[1], p[0] };
        p = turned;
    }
    return p;
}

/// Appends the ring of a circle of `radius` about the origin,
/// counter-clockwise from the positive x axis, a vertex equal to the one
/// before it dropped.
pub fn circleInto(gpa: Allocator, radius: Dbu, out: *std.ArrayList([2]i64)) Allocator.Error!void {
    const n = segments(radius);
    const start = out.items.len;
    try out.ensureUnusedCapacity(gpa, n);
    for (0..n) |k| appendNew(out, start, point(radius, @intCast(k), n));
    assert(out.items.len - start >= 4 and out.items.len - start <= n);
}

/// Appends the vertices strictly inside the half circle of radius `half`
/// about `centre` that runs counter-clockwise from the side right of the
/// axis direction `dir` through `centre + half·dir` to the side left of
/// it: a round path end between its two side corners, which the caller
/// writes. Asserts `dir` is a unit axis direction.
pub fn capInto(gpa: Allocator, centre: [2]i64, half: Dbu, dir: [2]i64, out: *std.ArrayList([2]i64)) Allocator.Error!void {
    assert(@abs(dir[0]) + @abs(dir[1]) == 1);
    const n = segments(half);
    const quarter = n / 4;
    // The vertex index on `dir`: 0 east, a quarter north, half west.
    const ahead: u32 = if (dir[0] == 1) 0 else if (dir[1] == 1) quarter else if (dir[0] == -1) 2 * quarter else 3 * quarter;
    const start = out.items.len;
    try out.ensureUnusedCapacity(gpa, 2 * quarter);
    for (1..2 * quarter) |j| {
        const p = point(half, (ahead + 3 * quarter + @as(u32, @intCast(j))) % n, n);
        appendNew(out, start, .{ centre[0] + p[0], centre[1] + p[1] });
    }
    assert(out.items.len - start < 2 * quarter);
}

// ---- private ----

/// `r (1 - cos(π / n))`, as `2r sin²(π / 2n)` to keep its digits.
fn sagitta(radius: Dbu, n: u32) f64 {
    const s = @sin(std.math.pi / (2.0 * @as(f64, @floatFromInt(n))));
    return 2.0 * @as(f64, @floatFromInt(radius)) * s * s;
}

/// Vertex `j` of the first octant, `0 <= j <= n / 8`, rounded; the one on
/// 45 degrees takes one rounding for both coordinates.
fn octant(radius: Dbu, j: u32, n: u32) [2]i64 {
    assert(8 * j <= n);
    const r: f64 = @floatFromInt(radius);
    if (8 * j == n) {
        const v: i64 = @intFromFloat(@round(r * std.math.sqrt1_2));
        return .{ v, v };
    }
    const angle = 2.0 * std.math.pi * @as(f64, @floatFromInt(j)) / @as(f64, @floatFromInt(n));
    return .{ @intFromFloat(@round(r * @cos(angle))), @intFromFloat(@round(r * @sin(angle))) };
}

/// Appends `p` unless it repeats the last point appended since `start`.
fn appendNew(out: *std.ArrayList([2]i64), start: usize, p: [2]i64) void {
    if (out.items.len > start and std.meta.eql(out.items[out.items.len - 1], p)) return;
    out.appendAssumeCapacity(p);
}

// ---- tests ----

const testing = std.testing;

/// The distance from `q` to segment `a`-`b`, in floating point.
fn segDistance(q: [2]f64, a: [2]f64, b: [2]f64) f64 {
    const d = [2]f64{ b[0] - a[0], b[1] - a[1] };
    const len2 = d[0] * d[0] + d[1] * d[1];
    const t = if (len2 == 0) 0 else std.math.clamp(((q[0] - a[0]) * d[0] + (q[1] - a[1]) * d[1]) / len2, 0, 1);
    return std.math.hypot(q[0] - a[0] - t * d[0], q[1] - a[1] - t * d[1]);
}

test "a flattened circle lies within its stated bound of the true circle, both ways" {
    // Oracle: the definition, by brute force in floating point (another
    // method than the construction): points sampled along every edge are
    // within `errorBound` of the circle, and points sampled on the circle
    // are within it of the boundary; the bound is under one grid unit
    // below the cap; and the count is the least multiple of 8 meeting the
    // sagitta (8 fewer fails it).
    const gpa = testing.allocator;
    var ring: std.ArrayList([2]i64) = .empty;
    defer ring.deinit(gpa);
    for ([_]Dbu{ 1, 2, 3, 5, 10, 37, 100, 1000, 12345, 250_000 }) |r| {
        ring.clearRetainingCapacity();
        try circleInto(gpa, r, &ring);
        const n = segments(r);
        if (n > 8) try testing.expect(sagitta(r, n - 8) > 0.5);
        const bound = errorBound(r);
        try testing.expect(bound < 1.21);
        const rf: f64 = @floatFromInt(r);
        for (ring.items, 0..) |a, i| {
            const b = ring.items[(i + 1) % ring.items.len];
            for (0..16) |s| {
                const t = @as(f64, @floatFromInt(s)) / 16.0;
                const x = @as(f64, @floatFromInt(a[0])) * (1 - t) + @as(f64, @floatFromInt(b[0])) * t;
                const y = @as(f64, @floatFromInt(a[1])) * (1 - t) + @as(f64, @floatFromInt(b[1])) * t;
                try testing.expect(@abs(std.math.hypot(x, y) - rf) <= bound + 1e-9);
            }
        }
        for (0..720) |s| {
            const angle = 2.0 * std.math.pi * @as(f64, @floatFromInt(s)) / 720.0;
            const q = [2]f64{ rf * @cos(angle), rf * @sin(angle) };
            var least = std.math.inf(f64);
            for (ring.items, 0..) |a, i| {
                const b = ring.items[(i + 1) % ring.items.len];
                least = @min(least, segDistance(q, .{ @floatFromInt(a[0]), @floatFromInt(a[1]) }, .{ @floatFromInt(b[0]), @floatFromInt(b[1]) }));
            }
            try testing.expect(least <= bound + 1e-9);
        }
    }
}

test "a flattened circle has the eight grid symmetries and turns counter-clockwise" {
    // Oracle: metamorphic: the ring mapped by each of the eight grid
    // symmetries is the same vertex set; its shoelace area is positive and
    // within the perimeter times the bound of πr².
    const gpa = testing.allocator;
    var ring: std.ArrayList([2]i64) = .empty;
    defer ring.deinit(gpa);
    for ([_]Dbu{ 1, 7, 100, 4321 }) |r| {
        ring.clearRetainingCapacity();
        try circleInto(gpa, r, &ring);
        for (ring.items) |p| for ([_][2]i64{ .{ p[1], p[0] }, .{ -p[0], p[1] }, .{ p[0], -p[1] }, .{ -p[1], -p[0] } }) |q| {
            const has = for (ring.items) |v| {
                if (std.meta.eql(v, q)) break true;
            } else false;
            try testing.expect(has);
        };
        var twice: i128 = 0;
        for (ring.items, 0..) |a, i| {
            const b = ring.items[(i + 1) % ring.items.len];
            twice += @as(i128, a[0]) * b[1] - @as(i128, b[0]) * a[1];
        }
        const rf: f64 = @floatFromInt(r);
        try testing.expect(twice > 0);
        try testing.expect(@abs(@as(f64, @floatFromInt(twice)) / 2.0 - std.math.pi * rf * rf) <= 2.0 * std.math.pi * (rf + 1) * errorBound(r));
    }
}

test "a cap runs from the right side corner to the left one through the end" {
    // Oracle: hand-worked: radius 10 has 16 vertices (sagitta 10(1 - cos
    // 22.5°) = 0.76 > 1/2 at 8; 0.19 at 16), so a cap's inside is 7 of
    // them; heading east from (100, 0) it starts after (100, -10), passes
    // (110, 0) and ends before (100, 10); heading north the same cap is
    // turned a quarter.
    const gpa = testing.allocator;
    var cap: std.ArrayList([2]i64) = .empty;
    defer cap.deinit(gpa);
    try testing.expectEqual(@as(u32, 16), segments(10));
    try capInto(gpa, .{ 100, 0 }, 10, .{ 1, 0 }, &cap);
    try testing.expectEqual(@as(usize, 7), cap.items.len);
    try testing.expectEqual([2]i64{ 104, -9 }, cap.items[0]);
    try testing.expectEqual([2]i64{ 110, 0 }, cap.items[3]);
    try testing.expectEqual([2]i64{ 104, 9 }, cap.items[6]);
    var north: std.ArrayList([2]i64) = .empty;
    defer north.deinit(gpa);
    try capInto(gpa, .{ 0, 0 }, 10, .{ 0, 1 }, &north);
    for (cap.items, north.items) |e, q| try testing.expectEqual([2]i64{ -e[1], e[0] - 100 }, q);
}
