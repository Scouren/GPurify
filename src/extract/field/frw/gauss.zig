//! The Gaussian surface around one conductor: where its walks start. In: the
//! scene and a conductor. Out: `Surface`, the faces of the conductor's boxes
//! each grown by one offset `g`, and those grown boxes. The surface is the
//! boundary of their union: a point drawn uniformly on all the faces counts
//! only if no other grown box of the conductor holds it strictly, and only
//! inside the window (beyond a reflecting wall the surface closes on the
//! wall, where no flux crosses). A rejected point is still a walk, of weight
//! zero, so the estimate stays unbiased with the faces' summed area as its
//! normalisation (no union area is ever computed).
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
    const accepted = !insideOther(f, box, at) and inWindow(s, at);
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

/// Whether `p` lies strictly inside a grown box other than `box`.
fn insideOther(f: *const Surface, box: u32, p: [3]f64) bool {
    for (0..f.lo[0].items.len) |b| {
        if (b == box) continue;
        var inside = true;
        for (0..3) |a| inside = inside and p[a] > f.lo[a].items[b] and p[a] < f.hi[a].items[b];
        if (inside) return true;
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

test "an L of two boxes: the offset, the faces, and the points inside the union rejected" {
    // Oracle: hand-worked geometry. Boxes [0,2]×[0,1]×[0,1] and
    // [0,1]×[1,3]×[0,1] of one conductor, alone in open space: the smallest
    // side is 1, so g = 0.5. The grown boxes are [−0.5,2.5]×[−0.5,1.5]×
    // [−0.5,1.5] and [−0.5,1.5]×[0.5,3.5]×[−0.5,1.5]; their 12 faces sum to
    // 2(3·2 + 3·2 + 2·2) + 2(2·3 + 2·2 + 3·2) = 64. A point drawn on the
    // first box's +y face at x < 1.5 lies inside the second box and is
    // rejected; at x > 1.5 it is kept. Over 4000 draws the rejected share
    // of all area is the share of faces strictly inside the other box: the
    // first's +y face over x in (−0.5, 1.5) (2·2), the second's −y face
    // (2·2) and its +x face below y = 1.5 (1·2), 10/64, within 6 standard
    // deviations.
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
    var rejected: f64 = 0.0;
    const n: f64 = 4000;
    const key = philox.keyOf(3, 0);
    for (0..4000) |i| {
        const p = sample(&f, &s, philox.block(.{ @intCast(i), 0, 2, 0 }, key));
        if (!p.accepted) rejected += 1.0;
        if (p.accepted) try std.testing.expect(!insideOther(&f, 0, p.at) and !insideOther(&f, 1, p.at));
    }
    const share = 10.0 / 64.0;
    try std.testing.expect(@abs(rejected / n - share) < 6.0 * @sqrt(share * (1.0 - share) / n));
}
