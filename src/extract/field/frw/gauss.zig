//! The Gaussian surface around one conductor: where its walks start. In: the
//! scene and a conductor. Out: `Surface`, the faces of the conductor's boxes
//! each grown by one offset `g`, and those grown boxes. The surface is the
//! boundary of their union: a point drawn uniformly on all the faces counts
//! only if it lies on that boundary once, and only inside the window
//! (beyond a reflecting wall the surface closes on the wall, where no flux
//! crosses). It is off the boundary when the point just outside its face
//! lies in another grown box (inside the union, or between two abutting
//! boxes), and a duplicate when an earlier box has a face in the same plane
//! facing the same way over it (two boxes with a common side grow coplanar
//! faces that overlap: counted twice, that area's flux doubles). A
//! rejected point is still a walk, of weight zero, so the estimate stays
//! unbiased with the faces' summed area as its normalisation (no union area
//! is ever computed).
//!
//! `g` is half the L∞ gap to the nearest other conductor, half the distance
//! to a grounded wall or plane, and at most half the conductor's smallest
//! box side, so the surface encloses its conductor and nothing else, and the
//! first hop's cube (of half-side `g` off an interface) is never small
//! against the conductor.
//!
//! Contents:
//! - `pub const Surface = struct`, `Surface.empty`, `deinit`, `buildInto(out, gpa, s, d, conductor) Allocator.Error!void`
//! - `pub const Point = struct { at: [3]f64, axis: u2, outward: f64, accepted: bool }`
//! - `pub fn sample(surface: *const Surface, s: *const Scene, words: [4]u32) Point`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const philox = @import("philox.zig");
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;
const Derived = scene_mod.Derived;

/// One conductor's Gaussian surface. Invariant: the face columns have one
/// entry per face (six per grown box) and `area_end` ascends to `area`.
pub const Surface = struct {
    /// The grown boxes, for the rejection test.
    lo: [3]std.ArrayList(f64) = .{ .empty, .empty, .empty },
    hi: [3]std.ArrayList(f64) = .{ .empty, .empty, .empty },
    /// Per face: the box it is a face of, its normal axis and side.
    face_box: std.ArrayList(u32) = .empty,
    face_axis: std.ArrayList(u2) = .empty,
    face_outward: std.ArrayList(f64) = .empty,
    /// Running sum of face areas, the CDF a face is drawn from.
    area_end: std.ArrayList(f64) = .empty,
    /// Every face's area summed: a walk's normalisation.
    area: f64 = 0.0,
    /// The offset.
    offset: f64 = 0.0,

    pub const empty: Surface = .{};

    pub fn deinit(f: *Surface, gpa: Allocator) void {
        for (&f.lo, &f.hi) |*l, *h| {
            l.deinit(gpa);
            h.deinit(gpa);
        }
        f.face_box.deinit(gpa);
        f.face_axis.deinit(gpa);
        f.face_outward.deinit(gpa);
        f.area_end.deinit(gpa);
    }

    /// `conductor`'s surface into `out` (cleared). Asserts the scene
    /// derived (`d`) and the conductor drawn.
    pub fn buildInto(out: *Surface, gpa: Allocator, s: *const Scene, d: *const Derived, conductor: u32) Allocator.Error!void {
        assert(conductor < s.conductors);
        for (&out.lo, &out.hi) |*l, *h| {
            l.clearRetainingCapacity();
            h.clearRetainingCapacity();
        }
        out.face_box.clearRetainingCapacity();
        out.face_axis.clearRetainingCapacity();
        out.face_outward.clearRetainingCapacity();
        out.area_end.clearRetainingCapacity();
        const g = offsetOf(s, d, conductor);
        out.offset = g;
        var total: f64 = 0.0;
        for (0..s.boxCount()) |b| {
            if (s.owner.items[b] != conductor) continue;
            const box: u32 = @intCast(out.lo[0].items.len);
            var lo: [3]f64 = undefined;
            var hi: [3]f64 = undefined;
            for (0..3) |a| {
                lo[a] = s.lo[a].items[b] - g;
                hi[a] = s.hi[a].items[b] + g;
                try out.lo[a].append(gpa, lo[a]);
                try out.hi[a].append(gpa, hi[a]);
            }
            for (0..3) |a| {
                const u = (a + 1) % 3;
                const v = (a + 2) % 3;
                const face_area = (hi[u] - lo[u]) * (hi[v] - lo[v]);
                for ([_]f64{ -1.0, 1.0 }) |side| {
                    total += face_area;
                    try out.face_box.append(gpa, box);
                    try out.face_axis.append(gpa, @intCast(a));
                    try out.face_outward.append(gpa, side);
                    try out.area_end.append(gpa, total);
                }
            }
        }
        out.area = total;
        assert(total > 0.0);
        assert(out.area_end.items.len == 6 * out.lo[0].items.len);
    }
};

/// A drawn surface point: where, the face's normal axis and outward sign,
/// and whether it lies on the surface proper (else the walk weighs zero).
pub const Point = struct { at: [3]f64, axis: u2, outward: f64, accepted: bool };

/// A point uniform over the surface's faces from one Philox block: the face
/// by area from a 64-bit draw, the point within it from the other two words.
pub fn sample(f: *const Surface, s: *const Scene, words: [4]u32) Point {
    const x = (@as(u64, words[1]) << 32) | words[0];
    const target = @as(f64, @floatFromInt(x >> 11)) * (1.0 / 9007199254740992.0) * f.area;
    const ends = f.area_end.items;
    // The first face whose running area passes the target.
    var lo: usize = 0;
    var hi: usize = ends.len - 1;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (ends[mid] > target) hi = mid else lo = mid + 1;
    }
    const face = lo;
    const box = f.face_box.items[face];
    const axis = f.face_axis.items[face];
    const outward = f.face_outward.items[face];
    var at: [3]f64 = undefined;
    const u = (@as(usize, axis) + 1) % 3;
    const v = (@as(usize, axis) + 2) % 3;
    at[axis] = if (outward > 0.0) f.hi[axis].items[box] else f.lo[axis].items[box];
    at[u] = f.lo[u].items[box] + philox.unit(words[2]) * (f.hi[u].items[box] - f.lo[u].items[box]);
    at[v] = f.lo[v].items[box] + philox.unit(words[3]) * (f.hi[v].items[box] - f.lo[v].items[box]);
    const accepted = !covered(f, box, axis, outward, at) and inWindow(s, at);
    assert(face < ends.len);
    return .{ .at = at, .axis = axis, .outward = outward, .accepted = accepted };
}

// ---- private ----

/// Half the smallest of: the L∞ gap to another conductor, the distance to a
/// grounded wall or plane, and the conductor's smallest box side.
fn offsetOf(s: *const Scene, d: *const Derived, conductor: u32) f64 {
    var g = d.min_side[conductor];
    const n = s.boxCount();
    for (0..n) |b| {
        if (s.owner.items[b] != conductor) continue;
        for (0..n) |c| {
            if (s.owner.items[c] == conductor) continue;
            var gap: f64 = 0.0;
            for (0..3) |a| gap = @max(gap, @max(s.lo[a].items[c] - s.hi[a].items[b], s.lo[a].items[b] - s.hi[a].items[c]));
            g = @min(g, gap);
        }
        switch (s.enclosure) {
            .box => |w| for (0..3) |a| {
                if (w.wall[a][0] == .ground) g = @min(g, s.lo[a].items[b] - w.lo[a]);
                if (w.wall[a][1] == .ground) g = @min(g, w.hi[a] - s.hi[a].items[b]);
            },
            .open => |o| if (o.ground_plane) {
                g = @min(g, s.lo[2].items[b]);
            },
        }
    }
    assert(g > 0.0);
    return g / 2.0;
}

/// Whether `p`, on `box`'s face normal to `axis` facing `outward`, is off
/// the union's boundary or a duplicate there (the file header's rule): for
/// another grown box over `p` across the face, the point an infinitesimal
/// step outward lies in it, or it is earlier with its face in the same
/// plane facing the same way.
fn covered(f: *const Surface, box: u32, axis: u2, outward: f64, p: [3]f64) bool {
    assert(outward == 1.0 or outward == -1.0);
    assert(box < f.lo[0].items.len);
    const x = p[axis];
    for (0..f.lo[0].items.len) |b| {
        if (b == box) continue;
        var over = true;
        for (0..3) |a| {
            if (a != axis) over = over and p[a] >= f.lo[a].items[b] and p[a] <= f.hi[a].items[b];
        }
        if (!over) continue;
        const lo = f.lo[axis].items[b];
        const hi = f.hi[axis].items[b];
        const beyond = if (outward > 0.0) lo <= x and x < hi else lo < x and x <= hi;
        const same = if (outward > 0.0) x == hi else x == lo;
        if (beyond or (same and b < box)) return true;
    }
    return false;
}

/// Whether `p` is inside a window (always, in open space).
fn inWindow(s: *const Scene, p: [3]f64) bool {
    const w = switch (s.enclosure) {
        .box => |w| w,
        .open => return true,
    };
    for (0..3) |a| {
        if (p[a] < w.lo[a] or p[a] > w.hi[a]) return false;
    }
    return true;
}

// ---- tests ----

test "an L of two boxes: the offset, the faces, and the accepted points covering the union's surface once" {
    // Oracle: hand-worked geometry and a voxel count. Boxes [0,2]×[0,1]×[0,1]
    // and [0,1]×[1,3]×[0,1] of one conductor, alone in open space: the
    // smallest side is 1, so g = 0.5. The grown boxes are [−0.5,2.5]×
    // [−0.5,1.5]×[−0.5,1.5] and [−0.5,1.5]×[0.5,3.5]×[−0.5,1.5]; their 12
    // faces sum to 2(3·2 + 3·2 + 2·2) + 2(2·3 + 2·2 + 3·2) = 64. The union's
    // surface area, counted here as the faces between filled and empty
    // half-unit voxels, is what the accepted points cover, so over 4000
    // draws the accepted share is that area over 64, within 6 standard
    // deviations. (A hand count of only the faces inside the other box,
    // 10/64 rejected, missed the coplanar overlaps of the −x and ±z faces:
    // that solve read an L of cubes 30 % high against FastCap.)
    const gpa = std.testing.allocator;
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 0, 0, 0 }, .{ 2, 1, 1 });
    try s.addBox(gpa, 0, .{ 0, 1, 0 }, .{ 1, 3, 1 });
    var diag: scene_mod.Diagnostic = .{};
    var d = try scene_mod.derive(gpa, &s, 1e-5, &diag);
    defer d.deinit(gpa);
    var f: Surface = .empty;
    defer f.deinit(gpa);
    try f.buildInto(gpa, &s, &d, 0);
    try std.testing.expectEqual(0.5, f.offset);
    try std.testing.expectEqual(12, f.area_end.items.len);
    try std.testing.expectApproxEqAbs(64.0, f.area, 1e-12);
    // Voxels of side ½ over [−1, 5]³: filled when their centre is in a box.
    const Voxel = struct {
        fn filled(i: i32, j: i32, k: i32) bool {
            const c: [3]f64 = .{ -1.0 + (@as(f64, @floatFromInt(i)) + 0.5) * 0.5, -1.0 + (@as(f64, @floatFromInt(j)) + 0.5) * 0.5, -1.0 + (@as(f64, @floatFromInt(k)) + 0.5) * 0.5 };
            const in_first = c[0] > -0.5 and c[0] < 2.5 and c[1] > -0.5 and c[1] < 1.5 and c[2] > -0.5 and c[2] < 1.5;
            const in_second = c[0] > -0.5 and c[0] < 1.5 and c[1] > 0.5 and c[1] < 3.5 and c[2] > -0.5 and c[2] < 1.5;
            return in_first or in_second;
        }
    };
    var union_area: f64 = 0.0;
    for (0..12) |i| for (0..12) |j| for (0..12) |k| {
        const v: [3]i32 = .{ @intCast(i), @intCast(j), @intCast(k) };
        if (!Voxel.filled(v[0], v[1], v[2])) continue;
        const steps = [6][3]i32{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
        for (steps) |step| {
            if (!Voxel.filled(v[0] + step[0], v[1] + step[1], v[2] + step[2])) union_area += 0.25;
        }
    };
    var accepted: f64 = 0.0;
    const n: f64 = 4000;
    const key = philox.keyOf(3, 0);
    for (0..4000) |i| {
        const p = sample(&f, &s, philox.block(.{ @intCast(i), 0, 2, 0 }, key));
        if (p.accepted) accepted += 1.0;
    }
    const share = union_area / 64.0;
    try std.testing.expectEqual(48.0, union_area);
    try std.testing.expect(@abs(accepted / n - share) < 6.0 * @sqrt(share * (1.0 - share) / n));
}
