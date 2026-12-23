//! The bumps of facing dies, placed into the assembly and bonded (catalog
//! LVS-073, DRC-129; gap report L10). In: each face's shapes on its own
//! die's grid and where the die sits (`Placement`: the unit change to the
//! assembly's grid, then a GDSII reference's reflection, turn and move,
//! all in integers). Out: each face's bumps in assembly coordinates, the
//! bonded pairs, and the rows of the bond checks, one `RuleRun` each.
//!
//! A bump is a shape of any outline on a net of a bonded face's layer
//! (`bumpsInto`); two bumps of facing dies bond when their placed outlines
//! share area, decided exactly (`overlap.zig`), so touching is not bonding
//! and a one-unit overlap is (`bondedPairsInto`). A bump that bonds
//! nothing is `system.unbonded_bump` and one that bonds two or more is
//! `system.multi_bonded_bump` (`checkBonds`). With the system file's
//! limits: bonded centres too far apart, `system.bump_offset`; a facing
//! bump it does not bond too near, `system.bump_space` (`checkAlignment`);
//! bonded bumps sharing too little area, `system.bump_overlap`
//! (`checkOverlap`). Calibre 3DSTACK's public material defines the checks
//! (Siemens fact sheet 82850-D2, 2022); the limits are the packager's.
//!
//! Contents:
//! - `pub const Placement = struct`, `Placement.max_scale: i64`, `Placement.apply(p, pt: Point) Point`, `Placement.applyBox(p, b: Bbox) Bbox`
//! - `pub const Bump = struct { poly, net, at, ring }`, `pub const BumpError`
//! - `pub fn bumpsInto(gpa: Allocator, design: Design, layer: LayerId, placement: Placement, out: *std.ArrayList(Bump), bad: *PolyId) (BumpError || Allocator.Error)!void`
//! - `pub fn bondedPairsInto(gpa: Allocator, a: []const Bump, b: []const Bump, out: *std.ArrayList([2]u32)) Allocator.Error!void`
//! - `pub fn checkBonds(gpa: Allocator, faces: []const []const Bump, bonds: []const [2]u32, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun), pairs: [][]const [2]u32) Allocator.Error!void`
//! - `pub fn checkAlignment(gpa: Allocator, bonds: []const [2][]const Bump, pairs: []const []const [2]u32, limits: []const [2]?Dbu, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`
//! - `pub fn twiceShared(scratch: Allocator, a: Bump, b: Bump) Allocator.Error!overlap.TwiceArea`
//! - `pub fn checkOverlap(gpa: Allocator, bonds: []const [2][]const Bump, pairs: []const []const [2]u32, min_area: []const ?DbuArea, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Point = geom.Point;
const Ring = geom.ops.Ring;
const Seg = geom.ops.Seg;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrTable = geom.StrTable;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const rects = check.rects;
const NetId = check.topology.NetId;
const Design = check.lvs.Design;
const overlap = @import("overlap.zig");

/// Where one die sits in the assembly: its coordinates multiplied by
/// `scale` (its grid onto the assembly's), reflected in its x axis (`y`
/// to `-y`) when `mirror`, turned counter-clockwise by `quarter_turns`
/// (mod 4), then moved by `(dx, dy)`, the order a GDSII reference applies
/// them in. Invariant: `1 <= scale <= max_scale`, so a die's coordinate
/// (within ±2^40) times its scale, moved, stays inside an `i64`.
pub const Placement = struct {
    scale: i64 = 1,
    mirror: bool = false,
    quarter_turns: u8 = 0,
    dx: Dbu = 0,
    dy: Dbu = 0,

    /// The largest `scale`: `2^20`.
    pub const max_scale: i64 = 1 << 20;

    /// Asserts `1 <= scale <= max_scale`; the result may leave the layout
    /// domain (`bumpsInto` refuses a bump that does).
    pub fn apply(p: Placement, pt: Point) Point {
        assert(p.scale >= 1);
        assert(p.scale <= max_scale);
        var x = pt.x * p.scale;
        var y = pt.y * p.scale;
        if (p.mirror) y = -y;
        for (0..p.quarter_turns % 4) |_| {
            const t = x;
            x = -y;
            y = t;
        }
        return .{ .x = x + p.dx, .y = y + p.dy };
    }

    /// A quarter turn and a reflection map a box onto a box.
    pub fn applyBox(p: Placement, b: Bbox) Bbox {
        const lo = p.apply(.{ .x = b.xlo, .y = b.ylo });
        const hi = p.apply(.{ .x = b.xhi, .y = b.yhi });
        return Bbox.point(lo.x, lo.y).include(hi.x, hi.y);
    }
};

/// One bump of a face: its shape on its own die (in an assembly, counted
/// over the shapes of the dies before it too), its net there, its placed box,
/// and its placed outline, empty when the box is the outline (a
/// rectangle). The outline's slices live in `bumpsInto`'s `gpa`.
pub const Bump = struct { poly: PolyId, net: NetId, at: Bbox, ring: Ring = no_ring };

/// `Hole`: a clockwise ring, a hole of a shape (a bump is one outline);
/// `NoArea`: a ring enclosing nothing; `NoNet`: a shape on no net (the
/// layer is not a conductor); `OutOfRange`: a placed vertex past
/// ±`max_abs_dbu`, the assembly too large for its grid. The shape is in
/// the `bad` out-parameter.
pub const BumpError = error{ Hole, NoArea, NoNet, OutOfRange };

const no_ring: Ring = .{ .xs = &.{}, .ys = &.{} };

/// Every shape of `layer` as a `Bump`, placed, in store order, into `out`
/// (cleared first); a non-rectangle's outline allocated in `gpa`. A layer
/// the store does not have holds none. On an error `out` holds the bumps
/// before `bad`.
pub fn bumpsInto(gpa: Allocator, design: Design, layer: LayerId, placement: Placement, out: *std.ArrayList(Bump), bad: *PolyId) (BumpError || Allocator.Error)!void {
    out.clearRetainingCapacity();
    const store = design.store;
    if (@backingInt(layer) >= store.layerCount()) return;
    const rows = store.polysOnLayer(layer);
    for (rows.start..rows.end) |r| {
        const poly: PolyId = @fromBackingInt(@as(u32, @intCast(r)));
        bad.* = poly;
        const ring = store.polyVerts(poly);
        const b = store.polyBbox(poly);
        const doubled = geom.ops.area2(ring.xs, ring.ys);
        if (doubled < 0) return error.Hole;
        if (doubled == 0) return error.NoArea;
        const net = design.nets.netOf(poly);
        if (net == .none) return error.NoNet;
        // Every placed vertex lies within the placed box.
        const at = placement.applyBox(b);
        const m = geom.max_abs_dbu;
        if (@max(@abs(at.xlo), @abs(at.xhi), @abs(at.ylo), @abs(at.yhi)) > m) return error.OutOfRange;
        // Four vertices enclosing their box's whole area: a rectangle.
        const rectangle = ring.xs.len == 4 and doubled == 2 * b.area();
        var placed = no_ring;
        if (!rectangle) {
            const xs = try gpa.alloc(Dbu, ring.xs.len);
            const ys = try gpa.alloc(Dbu, ring.xs.len);
            for (ring.xs, ring.ys, xs, ys) |x, y, *px, *py| {
                const p = placement.apply(.{ .x = x, .y = y });
                px.* = p.x;
                py.* = p.y;
            }
            placed = .{ .xs = xs, .ys = ys };
        }
        try out.append(gpa, .{ .poly = poly, .net = net, .at = at, .ring = placed });
    }
}

/// Every `(i, j)` whose bumps `a[i]` and `b[j]` share area (touching is not
/// bonding), ascending, into `out` (cleared first). `b` is filed in a hash
/// grid whose cell is its widest bump, so the cost is linear for bumps of
/// one size; two outlines that are not both rectangles are decided by
/// `overlap.shareArea`, scratch in `gpa`.
pub fn bondedPairsInto(gpa: Allocator, a: []const Bump, b: []const Bump, out: *std.ArrayList([2]u32)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var cell: i64 = 1;
    for (b) |bump| cell = @max(cell, bump.at.width(), bump.at.height());
    var grid: std.AutoHashMapUnmanaged([2]i64, std.ArrayList(u32)) = .empty;
    defer {
        var it = grid.valueIterator();
        while (it.next()) |v| v.deinit(gpa);
        grid.deinit(gpa);
    }
    for (b, 0..) |bump, j| {
        var x = @divFloor(bump.at.xlo, cell);
        while (x <= @divFloor(bump.at.xhi, cell)) : (x += 1) {
            var y = @divFloor(bump.at.ylo, cell);
            while (y <= @divFloor(bump.at.yhi, cell)) : (y += 1) {
                const got = try grid.getOrPut(gpa, .{ x, y });
                if (!got.found_existing) got.value_ptr.* = .empty;
                try got.value_ptr.append(gpa, @intCast(j));
            }
        }
    }
    for (a, 0..) |bump, i| {
        var x = @divFloor(bump.at.xlo, cell);
        while (x <= @divFloor(bump.at.xhi, cell)) : (x += 1) {
            var y = @divFloor(bump.at.ylo, cell);
            while (y <= @divFloor(bump.at.yhi, cell)) : (y += 1) {
                const js = grid.get(.{ x, y }) orelse continue;
                for (js.items) |j| if (try bond(gpa, bump, b[j])) try out.append(gpa, .{ @intCast(i), j });
            }
        }
    }
    std.mem.sort([2]u32, out.items, {}, lessPair);
    var kept: usize = 0;
    for (out.items) |p| {
        if (kept > 0 and std.mem.eql(u32, &out.items[kept - 1], &p)) continue;
        out.items[kept] = p;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
}

/// Bonds each pair of facing faces, `bonds[k]` naming two of `faces`,
/// `pairs[k]` (in `gpa`, the caller's) the bonded pairs of bond `k`, and
/// records, at each bump's placed centre: `system.unbonded_bump` for a
/// bump bonding nothing on any die its face meets, measured 0 bumps
/// against 1, then `system.multi_bonded_bump` for one bonding two or more,
/// measured their count against 1. A face may meet several dies (an
/// interposer's): its bumps count their partners across all of them. One
/// run each, examining every bump of every face once. Asserts no bond
/// repeats a pair of faces.
pub fn checkBonds(gpa: Allocator, faces: []const []const Bump, bonds: []const [2]u32, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun), pairs: [][]const [2]u32) Allocator.Error!void {
    assert(pairs.len == bonds.len);
    // Per face, how many bumps of facing faces each of its bumps bonds.
    const partners = try gpa.alloc([]u32, faces.len);
    defer gpa.free(partners);
    @memset(partners, &.{});
    defer for (partners) |c| gpa.free(c);
    var examined: u64 = 0;
    for (faces, partners) |face, *c| {
        examined += face.len;
        c.* = try gpa.alloc(u32, face.len);
        @memset(c.*, 0);
    }
    for (bonds, pairs, 0..) |ids, *p, k| {
        assert(ids[0] != ids[1]);
        for (bonds[0..k]) |other| assert(!(@min(other[0], other[1]) == @min(ids[0], ids[1]) and @max(other[0], other[1]) == @max(ids[0], ids[1])));
        var list: std.ArrayList([2]u32) = .empty;
        try bondedPairsInto(gpa, faces[ids[0]], faces[ids[1]], &list);
        p.* = list.items;
        for (list.items) |pr| for (pr, ids) |i, f| {
            partners[f][i] += 1;
        };
    }
    for ([_][]const u8{ "system.unbonded_bump", "system.multi_bonded_bump" }, [_]bool{ false, true }) |name, many| {
        const rule = report.ruleId(strings, name);
        const before = out.len();
        for (faces, partners) |face, c| for (face, c) |bump, n| {
            if ((n == 0 and !many) or (n > 1 and many)) try out.push(gpa, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = geom.ops.centre(bump.at), .measured = .count(n), .limit = .count(1), .shape_a = bump.poly, .shape_b = report.no_shape });
        };
        try report.recordRun(gpa, runs, out, before, rule, .ran, examined);
    }
}

/// Holds each bond's bumps to its `[max offset, min space]` (grid units,
/// null where unstated; catalog DRC-129): `system.bump_offset` for bonded
/// bumps whose box centres are farther apart than the offset, at the
/// floored middle of the centres, measuring their floored distance;
/// `system.bump_space` for a bump closer than the space to a facing bump it
/// does not bond, at the middle of their gap, measuring it floored. The gap
/// of two rectangles is their boxes'; of any other outlines, exactly the
/// least distance between their edges, its middle rounded to the grid off
/// axis and 45-degree edges. A row is recorded only when some bond states
/// its limit.
///
/// ponytail: every facing pair of bumps, O(a·b) per bond; file the far face
/// in a hash grid as `bondedPairsInto` does if 10^5-bump packages make it slow.
pub fn checkAlignment(gpa: Allocator, bonds: []const [2][]const Bump, pairs: []const []const [2]u32, limits: []const [2]?Dbu, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    assert(bonds.len == pairs.len and bonds.len == limits.len);
    const any_offset = for (limits) |l| (if (l[0] != null) break true) else false;
    if (any_offset) {
        const rule = report.ruleId(strings, "system.bump_offset");
        const before = out.len();
        var examined: u64 = 0;
        for (bonds, pairs, limits) |faces, ps, l| {
            const max = l[0] orelse continue;
            for (ps) |pr| {
                examined += 1;
                const p = twice(faces[0][pr[0]].at);
                const q = twice(faces[1][pr[1]].at);
                const dx = p[0] - q[0];
                const dy = p[1] - q[1];
                // At twice the scale: 4 d² against (2 max)².
                const d4 = dx * dx + dy * dy;
                if (d4 > 4 * geom.mulWide(max, max)) try out.push(gpa, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = middle(p, q), .measured = .length(@divTrunc(geom.ops.isqrt(d4), 2)), .limit = .length(max), .shape_a = faces[0][pr[0]].poly, .shape_b = faces[1][pr[1]].poly });
            }
        }
        try report.recordRun(gpa, runs, out, before, rule, .ran, examined);
    }
    const any_space = for (limits) |l| (if (l[1] != null) break true) else false;
    if (!any_space) return;
    const rule = report.ruleId(strings, "system.bump_space");
    const before = out.len();
    var examined: u64 = 0;
    for (bonds, pairs, limits) |faces, ps, l| {
        const min = l[1] orelse continue;
        const min2 = geom.mulWide(min, min);
        examined += faces[0].len + faces[1].len;
        for (faces[0], 0..) |bump, i| for (faces[1], 0..) |other, j| {
            const pr: [2]u32 = .{ @intCast(i), @intCast(j) };
            if (std.sort.binarySearch([2]u32, ps, pr, orderPair) != null) continue;
            // Two boxes at least the limit apart hold outlines as far apart.
            if (rects.bboxGap2(bump.at, other.at) >= min2) continue;
            const gap2, const at = gapOf(bump, other);
            if (gap2 < min2) try out.push(gpa, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = at, .measured = .length(geom.ops.isqrt(gap2)), .limit = .length(min), .shape_a = bump.poly, .shape_b = other.poly });
        };
    }
    try report.recordRun(gpa, runs, out, before, rule, .ran, examined);
}

/// Twice the area two bumps whose boxes meet share, exactly.
pub fn twiceShared(scratch: Allocator, a: Bump, b: Bump) Allocator.Error!overlap.TwiceArea {
    if (a.ring.xs.len == 0 and b.ring.xs.len == 0) return .{ .floor = 2 * (a.at.intersection(b.at) orelse unreachable).area(), .inexact = false };
    var corners: [2][2][4]Dbu = undefined;
    return overlap.twiceSharedArea(scratch, ringOf(a, &corners[0]), ringOf(b, &corners[1]));
}

/// Holds each bond's bonded pairs to its least shared area (square grid
/// units, null where unstated): `system.bump_overlap` for a pair sharing
/// less, at the floored middle of their box centres, measuring the shared
/// area floored. The area is exact (`overlap.twiceSharedArea`), so a pair
/// sharing exactly the limit passes. One run when some bond states its
/// limit, examining its pairs; none otherwise.
pub fn checkOverlap(gpa: Allocator, bonds: []const [2][]const Bump, pairs: []const []const [2]u32, min_area: []const ?DbuArea, strings: *const StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    assert(bonds.len == pairs.len and bonds.len == min_area.len);
    const any = for (min_area) |m| (if (m != null) break true) else false;
    if (!any) return;
    const rule = report.ruleId(strings, "system.bump_overlap");
    const before = out.len();
    var examined: u64 = 0;
    for (bonds, pairs, min_area) |faces, ps, limit| {
        const min = limit orelse continue;
        assert(min >= 0);
        for (ps) |pr| {
            examined += 1;
            const a = faces[0][pr[0]];
            const b = faces[1][pr[1]];
            const shared = try twiceShared(gpa, a, b);
            // Bonded pairs share area; under a whole bound the floor decides.
            assert(shared.floor > 0 or shared.inexact);
            if (shared.floor < 2 * min) try out.push(gpa, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = middle(twice(a.at), twice(b.at)), .measured = .area(@divFloor(shared.floor, 2)), .limit = .area(min), .shape_a = a.poly, .shape_b = b.poly });
        }
    }
    try report.recordRun(gpa, runs, out, before, rule, .ran, examined);
}

// ---- private ----

/// Whether two bumps share area: boxes first, then the outlines exactly.
fn bond(scratch: Allocator, a: Bump, b: Bump) Allocator.Error!bool {
    const meet = a.at.intersection(b.at) orelse return false;
    if (meet.area() == 0) return false;
    if (a.ring.xs.len == 0 and b.ring.xs.len == 0) return true;
    var corners: [2][2][4]Dbu = undefined;
    return overlap.shareArea(scratch, ringOf(a, &corners[0]), ringOf(b, &corners[1]));
}

/// A bump's outline for `overlap`: its ring, or its box's corners written
/// into `corners` (which must then outlive the result).
fn ringOf(b: Bump, corners: *[2][4]Dbu) overlap.Ring {
    if (b.ring.xs.len != 0) return .{ .xs = b.ring.xs, .ys = b.ring.ys };
    corners.* = .{ .{ b.at.xlo, b.at.xhi, b.at.xhi, b.at.xlo }, .{ b.at.ylo, b.at.ylo, b.at.yhi, b.at.yhi } };
    return .{ .xs = &corners[0], .ys = &corners[1] };
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return if (a[0] != b[0]) a[0] < b[0] else a[1] < b[1];
}

fn orderPair(key: [2]u32, item: [2]u32) std.math.Order {
    return if (key[0] != item[0]) std.math.order(key[0], item[0]) else std.math.order(key[1], item[1]);
}

/// A box's centre at twice the scale.
fn twice(b: Bbox) [2]i128 {
    return .{ @as(i128, b.xlo) + b.xhi, @as(i128, b.ylo) + b.yhi };
}

/// The floored middle of two points given at twice the scale.
fn middle(p: [2]i128, q: [2]i128) Point {
    return .{ .x = @intCast(@divFloor(p[0] + q[0], 4)), .y = @intCast(@divFloor(p[1] + q[1], 4)) };
}

/// The squared gap between two bumps that share no area, floored, and the
/// middle of it.
fn gapOf(a: Bump, b: Bump) struct { DbuArea, Point } {
    if (a.ring.xs.len == 0 and b.ring.xs.len == 0) return .{ rects.bboxGap2(a.at, b.at), rects.gapMidpoint(a.at, b.at) };
    var corners: [2][2][4]Dbu = undefined;
    const p = ringOf(a, &corners[0]);
    const q = ringOf(b, &corners[1]);
    var best: geom.ops.Twice = .whole(std.math.maxInt(i128));
    var near: [2]Seg = undefined;
    for (0..p.xs.len) |i| for (0..q.xs.len) |j| {
        const e = geom.ops.ringEdge(p.xs, p.ys, i);
        const f = geom.ops.ringEdge(q.xs, q.ys, j);
        const d = geom.ops.segSegTwice2(e, f);
        if (d.lessThan(best)) {
            best = d;
            near = .{ e, f };
        }
    };
    const at = geom.ops.segSegNear2(near[0], near[1]);
    // Twice the squared gap: its floor halved is the squared gap floored.
    return .{ @divFloor(best.floor, 2), .{ .x = @divFloor(at.on_p2.x + at.on_q2.x, 4), .y = @divFloor(at.on_p2.y + at.on_q2.y, 4) } };
}
