//! The walk's world: Manhattan conductors, a horizontally stratified
//! dielectric and the enclosure. In: boxes a caller appends (metres), each
//! on a conductor; dielectric bands; an enclosure. Out: `Derived`, the
//! values every step reads, after `derive` has validated the scene once at
//! the edge (a short, a conductor on a grounded wall, an open enclosure over
//! a layered dielectric are refused here, never met mid-walk).
//!
//! Six questions, answered: boxes are rows (one per drawn rectangle, a few
//! to thousands), read by every step and never written during a solve;
//! columns are per axis because the distance loop reads one axis at a
//! time across lanes; `owner` is a `u32` conductor handle; the enclosure is
//! a closed union of two cases that exist today (a window, open space).
//!
//! The enclosure is a box whose faces are each grounded (potential 0) or
//! reflecting (zero normal field, the image of the scene beyond it), or
//! open space with the potential 0 at infinity, optionally over a grounded
//! plane at `z = 0` (the substrate, by the method of images). Open space
//! needs a homogeneous dielectric: the escape step's exterior Poisson kernel
//! is exact only there, so a layered open scene is refused.
//!
//! Contents:
//! - `pub const Wall = enum { ground, reflect }`, `pub const Window = struct`, `pub const Open = struct`, `pub const Enclosure = union(enum)`
//! - `pub const Scene = struct`, `Scene.empty`, `deinit`, `addBox(s, gpa, conductor: u32, lo: [3]f64, hi: [3]f64) Allocator.Error!void`, `boxCount(s) u32`
//! - `pub const Interface = struct { z, below, above: f64 }`
//! - `pub const Derived = struct`, `deinit`
//! - `pub const Error`, `pub const Diagnostic = struct { box: u32, other: u32 }`
//! - `pub fn derive(gpa: Allocator, s: *const Scene, capture_ratio: f64, diag: *Diagnostic) Error!Derived`
//! - `pub fn epsilonAt(s: *const Scene, z: f64) f64`: the relative permittivity of the band holding `z`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// What a window face does to the field.
pub const Wall = enum(u8) {
    /// Held at potential 0: a walk that reaches it ends on the enclosure.
    ground,
    /// Zero normal field: the scene continues as its mirror image.
    reflect,
};

/// A box enclosure, metres; `wall[axis][0]` is the low face.
pub const Window = struct { lo: [3]f64, hi: [3]f64, wall: [3][2]Wall };

/// Open space, the potential 0 at infinity; `ground_plane` adds a grounded
/// plane at `z = 0` below every conductor.
pub const Open = struct { ground_plane: bool };

/// Where the field ends.
pub const Enclosure = union(enum) { box: Window, open: Open };

/// Conductors as boxes, and the dielectric. Invariant: every column of the
/// boxes has `boxCount` entries.
pub const Scene = struct {
    lo: [3]std.ArrayList(f64) = .{ .empty, .empty, .empty },
    hi: [3]std.ArrayList(f64) = .{ .empty, .empty, .empty },
    /// The conductor each box is part of, in `0..conductors`.
    owner: std.ArrayList(u32) = .empty,
    conductors: u32 = 0,
    /// Relative permittivity in bands of height: band `i` from
    /// `band_start[i]` up to the next, the first from below everything.
    /// One band of 1 (vacuum) unless set.
    band_start: []const f64 = &.{-std.math.inf(f64)},
    band_epsilon: []const f64 = &.{1.0},
    enclosure: Enclosure = .{ .open = .{ .ground_plane = false } },

    pub const empty: Scene = .{};

    pub fn deinit(s: *Scene, gpa: Allocator) void {
        for (&s.lo, &s.hi) |*l, *h| {
            l.deinit(gpa);
            h.deinit(gpa);
        }
        s.owner.deinit(gpa);
    }

    /// Appends one box of `conductor` (raising the conductor count to
    /// include it). Asserts `lo < hi` on every axis; finite values and the
    /// rest of the geometry are checked by `derive`.
    pub fn addBox(s: *Scene, gpa: Allocator, conductor: u32, lo: [3]f64, hi: [3]f64) Allocator.Error!void {
        for (0..3) |a| assert(lo[a] < hi[a]);
        for (0..3) |a| {
            try s.lo[a].append(gpa, lo[a]);
            try s.hi[a].append(gpa, hi[a]);
        }
        try s.owner.append(gpa, conductor);
        s.conductors = @max(s.conductors, conductor + 1);
        assert(s.owner.items.len == s.lo[2].items.len);
    }

    pub fn boxCount(s: *const Scene) u32 {
        return @intCast(s.owner.items.len);
    }
};

/// A height where the permittivity changes, and the two sides' values.
pub const Interface = struct { z: f64, below: f64, above: f64 };

/// What every step reads beside the scene: the interfaces (with their
/// images across reflecting floors and ceilings), the capture and snap
/// distances, the escape sphere of open space, each conductor's smallest box
/// side. Owns `interfaces`, `real_interfaces` and `min_side`.
pub const Derived = struct {
    /// Every interface strictly inside the domain, then their mirror images
    /// across a reflecting floor or ceiling, which only limit a cube.
    interfaces: []Interface,
    /// How many leading `interfaces` are real.
    real_interfaces: u32,
    /// A walk within this distance of a conductor or a grounded wall ends
    /// there: `capture_ratio` times the smallest box side.
    capture: f64,
    /// Within this distance of an interface a walk is on it: round-off of
    /// the step that landed it there, 1e-12 of the scene's extent.
    snap: f64,
    /// Open space: the sphere every conductor (and image) sits in.
    centre: [3]f64,
    radius: f64,
    /// Each conductor's smallest box side.
    min_side: []f64,

    pub fn deinit(d: *Derived, gpa: Allocator) void {
        gpa.free(d.interfaces);
        gpa.free(d.min_side);
    }
};

/// Why a scene was refused; `Diagnostic` names the box (and the other box)
/// where it applies.
pub const Error = error{
    /// No box, or a conductor with none.
    Empty,
    /// A coordinate, the window, a permittivity or a band start not finite,
    /// or a permittivity not positive, or band starts not ascending.
    Invalid,
    /// Two conductors' boxes touch or overlap: a short, no capacitance.
    Short,
    /// A box outside the window, or touching a grounded wall or the
    /// grounded plane: shorted to the enclosure.
    OnEnclosure,
    /// Open space over a layered dielectric.
    OpenLayered,
} || Allocator.Error;

pub const Diagnostic = struct { box: u32 = 0, other: u32 = 0 };

/// The relative permittivity at height `z` of a scene's bands (the band
/// whose start is the last at or below `z`).
pub fn epsilonAt(s: *const Scene, z: f64) f64 {
    var band: usize = 0;
    while (band + 1 < s.band_start.len and s.band_start[band + 1] <= z) band += 1;
    return s.band_epsilon[band];
}

/// Validates `s` and derives what the walk reads. `capture_ratio` is the
/// capture distance over the smallest box side. Asserts `capture_ratio` in
/// (0, 0.01].
pub fn derive(gpa: Allocator, s: *const Scene, capture_ratio: f64, diag: *Diagnostic) Error!Derived {
    assert(capture_ratio > 0.0);
    assert(capture_ratio <= 0.01);
    const n = s.boxCount();
    if (n == 0) return error.Empty;
    // Every value finite, every conductor drawn, every permittivity sane.
    var drawn = try gpa.alloc(bool, s.conductors);
    defer gpa.free(drawn);
    @memset(drawn, false);
    for (0..n) |b| {
        for (0..3) |a| {
            if (!std.math.isFinite(s.lo[a].items[b]) or !std.math.isFinite(s.hi[a].items[b])) {
                diag.box = @intCast(b);
                return error.Invalid;
            }
        }
        drawn[s.owner.items[b]] = true;
    }
    for (drawn) |d| if (!d) return error.Empty;
    if (s.band_start.len != s.band_epsilon.len or s.band_start.len == 0) return error.Invalid;
    for (s.band_epsilon, 0..) |e, i| {
        if (!(e > 0.0) or !std.math.isFinite(e)) return error.Invalid;
        if (i > 0 and !(s.band_start[i] > s.band_start[i - 1])) return error.Invalid;
        if (i > 0 and !std.math.isFinite(s.band_start[i])) return error.Invalid;
    }
    try checkShorts(s, diag);
    try checkEnclosure(s, diag);

    const min_side = try gpa.alloc(f64, s.conductors);
    errdefer gpa.free(min_side);
    @memset(min_side, std.math.inf(f64));
    var smallest = std.math.inf(f64);
    var lo: [3]f64 = @splat(std.math.inf(f64));
    var hi: [3]f64 = @splat(-std.math.inf(f64));
    for (0..n) |b| {
        const o = s.owner.items[b];
        for (0..3) |a| {
            const side = s.hi[a].items[b] - s.lo[a].items[b];
            min_side[o] = @min(min_side[o], side);
            lo[a] = @min(lo[a], s.lo[a].items[b]);
            hi[a] = @max(hi[a], s.hi[a].items[b]);
        }
        smallest = @min(smallest, min_side[o]);
    }
    var extent: f64 = 0.0;
    for (0..3) |a| extent = @max(extent, hi[a] - lo[a]);
    var centre: [3]f64 = undefined;
    var radius: f64 = 0.0;
    switch (s.enclosure) {
        .box => |w| for (0..3) |a| {
            extent = @max(extent, w.hi[a] - w.lo[a]);
            centre[a] = (w.lo[a] + w.hi[a]) / 2.0;
        },
        .open => |o| {
            for (0..3) |a| centre[a] = (lo[a] + hi[a]) / 2.0;
            // Over a grounded plane the images sit below it: the sphere is
            // centred on the plane and holds both.
            if (o.ground_plane) centre[2] = 0.0;
            for (0..n) |b| {
                var r2: f64 = 0.0;
                for (0..3) |a| {
                    const far = @max(@abs(s.lo[a].items[b] - centre[a]), @abs(s.hi[a].items[b] - centre[a]));
                    r2 += far * far;
                }
                radius = @max(radius, @sqrt(r2));
            }
            extent = @max(extent, 2.0 * radius);
        },
    }
    const interfaces = try interfacesOf(gpa, s);
    assert(smallest > 0.0);
    return .{
        .interfaces = interfaces.list,
        .real_interfaces = interfaces.real,
        .capture = capture_ratio * smallest,
        .snap = 1e-12 * extent,
        .centre = centre,
        .radius = radius,
        .min_side = min_side,
    };
}

// ---- private ----

/// Refuses two conductors' boxes that touch or overlap (L∞ gap of zero).
/// O(n²) in the boxes: run once per solve.
fn checkShorts(s: *const Scene, diag: *Diagnostic) Error!void {
    const n = s.boxCount();
    for (0..n) |b| {
        for (b + 1..n) |c| {
            if (s.owner.items[b] == s.owner.items[c]) continue;
            var gap: f64 = 0.0;
            for (0..3) |a| gap = @max(gap, @max(s.lo[a].items[c] - s.hi[a].items[b], s.lo[a].items[b] - s.hi[a].items[c]));
            if (gap <= 0.0) {
                diag.box = @intCast(b);
                diag.other = @intCast(c);
                return error.Short;
            }
        }
    }
}

/// Refuses a box outside the window or on a grounded wall, open space over
/// layers, and a box on or under an open scene's grounded plane.
fn checkEnclosure(s: *const Scene, diag: *Diagnostic) Error!void {
    switch (s.enclosure) {
        .box => |w| {
            for (0..3) |a| {
                if (!std.math.isFinite(w.lo[a]) or !std.math.isFinite(w.hi[a]) or !(w.lo[a] < w.hi[a])) return error.Invalid;
            }
            for (0..s.boxCount()) |b| {
                diag.box = @intCast(b);
                for (0..3) |a| {
                    const l = s.lo[a].items[b];
                    const h = s.hi[a].items[b];
                    if (l < w.lo[a] or h > w.hi[a]) return error.OnEnclosure;
                    if (w.wall[a][0] == .ground and l <= w.lo[a]) return error.OnEnclosure;
                    if (w.wall[a][1] == .ground and h >= w.hi[a]) return error.OnEnclosure;
                }
            }
        },
        .open => |o| {
            if (s.band_epsilon.len > 1) return error.OpenLayered;
            if (o.ground_plane) for (0..s.boxCount()) |b| {
                if (s.lo[2].items[b] <= 0.0) {
                    diag.box = @intCast(b);
                    return error.OnEnclosure;
                }
            };
        },
    }
}

/// The interfaces strictly inside the domain, then (a window with a
/// reflecting floor or ceiling) their mirror images across it.
fn interfacesOf(gpa: Allocator, s: *const Scene) Allocator.Error!struct { list: []Interface, real: u32 } {
    var list: std.ArrayList(Interface) = .empty;
    errdefer list.deinit(gpa);
    const floor: f64, const ceiling: f64 = switch (s.enclosure) {
        .box => |w| .{ w.lo[2], w.hi[2] },
        .open => .{ -std.math.inf(f64), std.math.inf(f64) },
    };
    for (s.band_start[1..], 1..) |z, i| {
        if (z <= floor or z >= ceiling) continue;
        try list.append(gpa, .{ .z = z, .below = s.band_epsilon[i - 1], .above = s.band_epsilon[i] });
    }
    const real: u32 = @intCast(list.items.len);
    switch (s.enclosure) {
        .box => |w| {
            for (0..real) |k| {
                const f = list.items[k];
                if (w.wall[2][0] == .reflect) try list.append(gpa, .{ .z = 2.0 * floor - f.z, .below = f.above, .above = f.below });
                if (w.wall[2][1] == .reflect) try list.append(gpa, .{ .z = 2.0 * ceiling - f.z, .below = f.above, .above = f.below });
            }
        },
        .open => assert(real == 0),
    }
    return .{ .list = try list.toOwnedSlice(gpa), .real = real };
}

// ---- tests ----

test "a short, a box on a grounded wall and an open layered scene are refused" {
    // Oracle: construct-from-answer. Two conductors sharing a face touch
    // (gap 0); a box on a grounded floor is shorted to it; the same box on a
    // reflecting floor is legal; two bands in open space are refused.
    const gpa = std.testing.allocator;
    var diag: Diagnostic = .{};
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 0, 0, 1 }, .{ 1, 1, 2 });
    try s.addBox(gpa, 1, .{ 1, 0, 1 }, .{ 2, 1, 2 });
    try std.testing.expectError(error.Short, derive(gpa, &s, 1e-5, &diag));
    try std.testing.expectEqual(1, diag.other);

    var t: Scene = .empty;
    defer t.deinit(gpa);
    try t.addBox(gpa, 0, .{ 0, 0, 0 }, .{ 1, 1, 1 });
    t.enclosure = .{ .box = .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 2 }, .wall = .{ .{ .reflect, .reflect }, .{ .reflect, .reflect }, .{ .ground, .ground } } } };
    try std.testing.expectError(error.OnEnclosure, derive(gpa, &t, 1e-5, &diag));
    t.enclosure.box.wall[2][0] = .reflect;
    var d = try derive(gpa, &t, 1e-5, &diag);
    d.deinit(gpa);

    var u: Scene = .empty;
    defer u.deinit(gpa);
    try u.addBox(gpa, 0, .{ 0, 0, 1 }, .{ 1, 1, 2 });
    u.band_start = &.{ -std.math.inf(f64), 0.5 };
    u.band_epsilon = &.{ 3.9, 2.0 };
    try std.testing.expectError(error.OpenLayered, derive(gpa, &u, 1e-5, &diag));
}

test "interfaces inside the window and their images across a reflecting ceiling" {
    // Oracle: construct-from-answer. Bands at 0.5 and 3 in a window from 0
    // to 2 with a reflecting ceiling: 0.5 is inside, 3 is outside; its
    // image across 2 is at 3.5 with the two permittivities swapped.
    const gpa = std.testing.allocator;
    var diag: Diagnostic = .{};
    var s: Scene = .empty;
    defer s.deinit(gpa);
    try s.addBox(gpa, 0, .{ 0.2, 0.2, 1 }, .{ 0.8, 0.8, 1.5 });
    s.band_start = &.{ -std.math.inf(f64), 0.5, 3.0 };
    s.band_epsilon = &.{ 3.9, 2.0, 7.0 };
    s.enclosure = .{ .box = .{ .lo = .{ 0, 0, 0 }, .hi = .{ 1, 1, 2 }, .wall = .{ .{ .reflect, .reflect }, .{ .reflect, .reflect }, .{ .ground, .reflect } } } };
    var d = try derive(gpa, &s, 1e-5, &diag);
    defer d.deinit(gpa);
    try std.testing.expectEqual(1, d.real_interfaces);
    try std.testing.expectEqual(2, d.interfaces.len);
    try std.testing.expectEqual(Interface{ .z = 0.5, .below = 3.9, .above = 2.0 }, d.interfaces[0]);
    try std.testing.expectEqual(Interface{ .z = 3.5, .below = 2.0, .above = 3.9 }, d.interfaces[1]);
    try std.testing.expectEqual(3.9, epsilonAt(&s, 0.1));
    try std.testing.expectEqual(2.0, epsilonAt(&s, 0.5));
    try std.testing.expectApproxEqRel(5e-6, d.capture, 1e-12);
}
