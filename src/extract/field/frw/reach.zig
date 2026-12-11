//! How far a walker may step: the L∞ distance to the nearest conductor box
//! over `W` walkers at once, and each walker's other limits (grounded walls,
//! the far side of a reflecting wall, the dielectric interfaces). In: walker
//! positions as lane columns, the scene and what `derive` found. Out: the
//! largest cube each walker may take and why.
//!
//! The box loop is the walk's hot loop: every box against `W` lanes, the
//! min and its owner kept by select, no branch (`W == 1`, plain `f64`, is
//! the scalar oracle and the row-kernel form). A cube may cross a reflecting
//! wall into the mirror image of the scene, but no image is nearer than its
//! original: the walker and the box sit on the same side of the mirror, so
//! along the mirrored axis the image is farther and along the others the
//! same. The real boxes are therefore the whole limit, and likewise a real
//! interface for a cube off an interface. A cube never crosses the far wall
//! of an axis (`Limits.cap`), so it reaches no image of an image. Only a
//! cube centred on an interface needs the mirrored interfaces: nothing real
//! need lie between it and its own image across the ceiling.
//!
//! Contents:
//! - `pub fn Nearest(comptime W: comptime_int) type`: `{ d: Lane(W), owner: [W]u32 }`
//! - `pub fn nearest(comptime W: comptime_int, s: *const Scene, p: [3]Lane(W)) Nearest(W)`: the nearest box per lane
//! - `pub const Limits = struct { ground, cap, interface, iface_dist, iface_second: ... }`, `Limits.none`
//! - `pub fn limits(s: *const Scene, d: *const Derived, p: [3]f64) Limits`
//! - `pub fn fold(s: *const Scene, p: [3]f64) [3]f64`: a point beyond a reflecting wall mirrored back in

const std = @import("std");
const assert = std.debug.assert;
const lanes = @import("../lanes.zig");
const Lane = lanes.Lane;
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;
const Derived = scene_mod.Derived;

/// One walker's limits beside the conductors.
pub const Limits = struct {
    /// Distance to the nearest grounded wall (or grounded plane); infinity
    /// in open space without one.
    ground: f64,
    /// Distance to the farther wall of the axis nearest to it among the
    /// reflecting ones: a cube may cross one wall per axis, never two.
    cap: f64,
    /// The nearest real interface, or `none`.
    interface: u32,
    /// Distance to the nearest interface (real or image).
    iface_dist: f64,
    /// Distance to the nearest interface other than `interface`.
    iface_second: f64,

    pub const none: u32 = std.math.maxInt(u32);
};

/// The nearest conductor box's L∞ distance and conductor, per lane.
pub fn Nearest(comptime W: comptime_int) type {
    return struct { d: Lane(W), owner: [W]u32 };
}

/// The nearest box to each lane's point: the hot loop.
pub fn nearest(comptime W: comptime_int, s: *const Scene, p: [3]Lane(W)) Nearest(W) {
    const zero = lanes.splat(W, 0.0);
    var d = lanes.splat(W, std.math.inf(f64));
    var owner: [W]u32 = @splat(std.math.maxInt(u32));
    const n = s.boxCount();
    assert(n > 0);
    for (0..n) |b| {
        var gap = zero;
        inline for (0..3) |a| {
            const lo = lanes.splat(W, s.lo[a].items[b]);
            const hi = lanes.splat(W, s.hi[a].items[b]);
            gap = @max(gap, @max(lo - p[a], p[a] - hi));
        }
        const o = s.owner.items[b];
        if (W == 1) {
            if (gap < d) owner[0] = o;
        } else {
            owner = @select(u32, gap < d, @as(@Vector(W, u32), @splat(o)), @as(@Vector(W, u32), owner));
        }
        d = @min(d, gap);
    }
    assert(owner[0] != std.math.maxInt(u32));
    return .{ .d = d, .owner = owner };
}

/// The limits at `p`, a point inside the domain.
pub fn limits(s: *const Scene, d: *const Derived, p: [3]f64) Limits {
    var out: Limits = .{ .ground = std.math.inf(f64), .cap = std.math.inf(f64), .interface = Limits.none, .iface_dist = std.math.inf(f64), .iface_second = std.math.inf(f64) };
    switch (s.enclosure) {
        .box => |w| for (0..3) |a| {
            const to_lo = p[a] - w.lo[a];
            const to_hi = w.hi[a] - p[a];
            assert(to_lo >= -d.snap);
            assert(to_hi >= -d.snap);
            if (w.wall[a][0] == .ground) out.ground = @min(out.ground, to_lo);
            if (w.wall[a][1] == .ground) out.ground = @min(out.ground, to_hi);
            // A cube crossing the near reflecting wall stops short of the far one.
            if (w.wall[a][0] == .reflect or w.wall[a][1] == .reflect) out.cap = @min(out.cap, @max(to_lo, to_hi));
        },
        .open => |o| if (o.ground_plane) {
            out.ground = p[2];
        },
    }
    var nearest_any = std.math.inf(f64);
    var nearest_k: usize = d.interfaces.len;
    for (d.interfaces, 0..) |f, k| {
        const dz = @abs(p[2] - f.z);
        if (dz < nearest_any) {
            nearest_any = dz;
            nearest_k = k;
        }
    }
    out.iface_dist = nearest_any;
    for (d.interfaces, 0..) |f, k| {
        if (k != nearest_k) out.iface_second = @min(out.iface_second, @abs(p[2] - f.z));
    }
    if (nearest_k < d.real_interfaces) out.interface = @intCast(nearest_k);
    assert(out.ground >= -d.snap);
    return out;
}

/// `p` with each coordinate beyond a window wall mirrored back across it;
/// unchanged in open space. A cube crosses at most one wall per axis
/// (`Limits.cap`), so one reflection each is enough.
pub fn fold(s: *const Scene, p: [3]f64) [3]f64 {
    const w = switch (s.enclosure) {
        .box => |w| w,
        .open => return p,
    };
    var q = p;
    for (0..3) |a| {
        if (q[a] < w.lo[a]) q[a] = 2.0 * w.lo[a] - q[a];
        if (q[a] > w.hi[a]) q[a] = 2.0 * w.hi[a] - q[a];
    }
    return q;
}

// ---- tests ----

test "the nearest box by L∞ distance, its owner, eight lanes against one" {
    // Oracle: hand-worked distances and the scalar instantiation. Boxes
    // [0,1]³ (conductor 0) and [3,4]×[0,1]×[0,1] (conductor 1): the point
    // (2,0.5,0.5) is 1 from both (ties keep the first), (2.5, 3, 0.5) is 2
    // from both by y, (1.5, 0.5, 2) is 1 from box 0 by z. The eight-lane
    // call returns each lane's scalar answer bit for bit.
    const gpa = std.testing.allocator;
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    try s.addBox(gpa, 1, .{ 3, 0, 0 }, .{ 4, 1, 1 });
    const pts = [_][3]f64{ .{ 2, 0.5, 0.5 }, .{ 2.5, 3, 0.5 }, .{ 1.5, 0.5, 2 }, .{ 3.2, 0.5, 1.25 }, .{ -1, -1, -1 }, .{ 5, 2, 0.5 }, .{ 0.5, 0.5, 1.5 }, .{ 2.9, 0.9, 0.9 } };
    const want = [_]f64{ 1, 2, 1, 0.25, 1, 1, 0.5, 0.1 };
    var columns: [3][8]f64 = undefined;
    for (0..3) |a| {
        for (pts, 0..) |q, k| columns[a][k] = q[a];
    }
    const all = nearest(8, &s, .{ columns[0], columns[1], columns[2] });
    const all_d: [8]f64 = all.d;
    for (pts, want, 0..) |q, d, k| {
        const one = nearest(1, &s, q);
        try std.testing.expectApproxEqAbs(d, one.d, 1e-15);
        try std.testing.expectEqual(one.d, all_d[k]);
        try std.testing.expectEqual(one.owner[0], all.owner[k]);
    }
    try std.testing.expectEqual(0, nearest(1, &s, pts[0]).owner[0]);
    try std.testing.expectEqual(1, nearest(1, &s, pts[3]).owner[0]);
}

test "a cube crossing a reflecting wall meets no image nearer than the box, and fold mirrors back" {
    // Oracle: the method of images, by hand. A box [1,2]×[0,1]×[0,1] in a
    // window with a reflecting low x wall at 0: from (0.2, 0.5, 0.5) the box
    // is 0.8 away and its image [−2,−1] 1.2, so the limit is the box's 0.8;
    // the cap is the far wall's 9.8, the ground the y and z walls' 9.5; `fold` mirrors x = −0.5 to 0.5 and
    // leaves a point inside alone.
    const gpa = std.testing.allocator;
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 1, 0, 0 }, .{ 2, 1, 1 });
    s.enclosure = .{ .box = .{ .lo = .{ 0, -10, -10 }, .hi = .{ 10, 10, 10 }, .wall = .{ .{ .reflect, .ground }, .{ .ground, .ground }, .{ .ground, .ground } } } };
    var diag: scene_mod.Diagnostic = .{};
    var d = try scene_mod.derive(gpa, &s, 1e-5, &diag);
    defer d.deinit(gpa);
    try std.testing.expectApproxEqAbs(0.8, nearest(1, &s, .{ 0.2, 0.5, 0.5 }).d, 1e-15);
    const l = limits(&s, &d, .{ 0.2, 0.5, 0.5 });
    try std.testing.expectApproxEqAbs(9.8, l.cap, 1e-15);
    // The nearest grounded wall is y or z at 10 − 0.5.
    try std.testing.expectApproxEqAbs(9.5, l.ground, 1e-15);
    try std.testing.expectEqual(Limits.none, l.interface);
    try std.testing.expectEqual([3]f64{ 0.5, 0.5, 0.5 }, fold(&s, .{ -0.5, 0.5, 0.5 }));
    try std.testing.expectEqual([3]f64{ 9.5, 0.5, 0.5 }, fold(&s, .{ 9.5, 0.5, 0.5 }));
}
