//! Which elements of a placed array come within a halo of something: the
//! array as a lattice of one element box moved by two steps. In: the
//! lattice, a box, the halo. Out: whether neighbouring elements come within
//! the halo of each other, and the rectangle of (row, col) indices whose
//! boxes come within it of the box. Never expands the array: an axis that
//! depends on one index gives an interval of that index; an axis that
//! depends on both (a skewed two-dimensional array) answers every element,
//! which is conservative, never wrong.
//!
//! Contents:
//! - `pub const Lattice = struct`, `Lattice.elementBox(l, row: u32, col: u32) Bbox`, `Lattice.box(l) Bbox`, `Lattice.count(l) u64`
//! - `pub const Span = struct { row: [2]u32, col: [2]u32 }`, `Span.count(s) u64`
//! - `pub fn selfNear(l: Lattice, halo: Dbu) bool`
//! - `pub fn nearSpan(l: Lattice, other: Bbox, halo: Dbu) ?Span`
//! - `pub fn mergedBoxesInto(arena: Allocator, store: *const GeometryStore, layer: LayerId, out: *std.ArrayList(Bbox)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;

/// Element `(r, c)` covers `first` moved by `c·col + r·row`. Invariant:
/// `rows, cols >= 1`; `first` not empty.
pub const Lattice = struct {
    first: Bbox,
    col: [2]i64,
    row: [2]i64,
    cols: u32,
    rows: u32,

    pub fn elementBox(l: Lattice, row: u32, col: u32) Bbox {
        assert(row < l.rows and col < l.cols);
        const dx = @as(i64, col) * l.col[0] + @as(i64, row) * l.row[0];
        const dy = @as(i64, col) * l.col[1] + @as(i64, row) * l.row[1];
        return .{ .xlo = l.first.xlo + dx, .ylo = l.first.ylo + dy, .xhi = l.first.xhi + dx, .yhi = l.first.yhi + dy };
    }

    /// Every element's box: the corner elements bound the lattice.
    pub fn box(l: Lattice) Bbox {
        assert(l.rows >= 1 and l.cols >= 1);
        var out = Bbox.empty;
        for ([_]u32{ 0, l.rows - 1 }) |r| for ([_]u32{ 0, l.cols - 1 }) |c| {
            out = out.merge(l.elementBox(r, c));
        };
        return out;
    }

    pub fn count(l: Lattice) u64 {
        return @as(u64, l.rows) * l.cols;
    }
};

/// Rows `row[0]..=row[1]` by columns `col[0]..=col[1]`.
pub const Span = struct {
    row: [2]u32,
    col: [2]u32,

    pub fn count(s: Span) u64 {
        assert(s.row[0] <= s.row[1] and s.col[0] <= s.col[1]);
        return @as(u64, s.row[1] - s.row[0] + 1) * (s.col[1] - s.col[0] + 1);
    }
};

/// Which index an axis's offset depends on.
const Axis = enum { none, row, col, both };

/// Whether two different elements' boxes come within `halo` of each other.
/// Exact when each axis depends on at most one index; a skewed lattice
/// answers true.
pub fn selfNear(l: Lattice, halo: Dbu) bool {
    assert(halo >= 0);
    assert(l.rows >= 1 and l.cols >= 1);
    if (axisOf(l, 0) == .both or axisOf(l, 1) == .both) return true;
    // Each axis's offset grows with its index, so the nearest other element
    // differs by at most one in each index.
    const w = l.first.xhi - l.first.xlo + halo;
    const h = l.first.yhi - l.first.ylo + halo;
    for ([_]i64{ -1, 0, 1 }) |dr| for ([_]i64{ -1, 0, 1 }) |dc| {
        if (dr == 0 and dc == 0) continue;
        if (dr != 0 and l.rows < 2) continue;
        if (dc != 0 and l.cols < 2) continue;
        const ox = dc * l.col[0] + dr * l.row[0];
        const oy = dc * l.col[1] + dr * l.row[1];
        if (@abs(ox) <= w and @abs(oy) <= h) return true;
    };
    return false;
}

/// The elements whose boxes come within `halo` of `other` (Chebyshev, on
/// both axes, touching at 0), as one index rectangle, or null for none. A
/// skewed lattice answers every element when its box comes within reach.
pub fn nearSpan(l: Lattice, other: Bbox, halo: Dbu) ?Span {
    assert(halo >= 0);
    assert(!other.isEmpty());
    if (!l.box().within(other, halo)) return null;
    var span: Span = .{ .row = .{ 0, l.rows - 1 }, .col = .{ 0, l.cols - 1 } };
    if (axisOf(l, 0) == .both or axisOf(l, 1) == .both) return span;
    for (0..2) |a| {
        const lo_first = if (a == 0) l.first.xlo else l.first.ylo;
        const hi_first = if (a == 0) l.first.xhi else l.first.yhi;
        const lo_other = if (a == 0) other.xlo else other.ylo;
        const hi_other = if (a == 0) other.xhi else other.yhi;
        // The offsets that bring the element within reach on this axis.
        const lo = lo_other - halo - hi_first;
        const hi = hi_other + halo - lo_first;
        switch (axisOf(l, a)) {
            .none => if (0 < lo or 0 > hi) return null,
            .row => span.row = clip(span.row, l.row[a], lo, hi) orelse return null,
            .col => span.col = clip(span.col, l.col[a], lo, hi) orelse return null,
            .both => unreachable,
        }
    }
    assert(span.count() <= l.count());
    return span;
}

/// Of the boxes on `layer` of `store`, the union box of every group of two
/// or more that touch, transitively (within 0 on both axes), appended to
/// `out`. Figures that merge into one figure of a derived layer touch, so
/// their boxes do, and the merged figure's box lies inside its group's:
/// a box near the group's may pair with the merged figure, though near
/// none of the group's own boxes.
pub fn mergedBoxesInto(arena: Allocator, store: *const GeometryStore, layer: LayerId, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    const rows = store.polysOnLayer(layer);
    const n = rows.len();
    if (n < 2) return;
    var ix: geom.index.SpatialIndex = .empty;
    try ix.build(arena, store, layer);
    var pairs: std.ArrayList(geom.index.Pair) = .empty;
    try geom.index.candidatePairsInto(arena, store, &ix, 0, &pairs);
    const parent = try arena.alloc(u32, n);
    for (parent, 0..) |*p, k| p.* = @intCast(k);
    for (pairs.items) |p| {
        const a = root(parent, @backingInt(p.a) - rows.start);
        const b = root(parent, @backingInt(p.b) - rows.start);
        parent[@max(a, b)] = @min(a, b);
    }
    const box = try arena.alloc(Bbox, n);
    const size = try arena.alloc(u32, n);
    @memset(size, 0);
    for (0..n) |k| {
        const r = root(parent, @intCast(k));
        const b = store.polyBbox(@fromBackingInt(rows.start + @as(u32, @intCast(k))));
        box[r] = if (size[r] == 0) b else box[r].merge(b);
        size[r] += 1;
    }
    const before = out.items.len;
    for (box, size) |b, count| if (count >= 2) try out.append(arena, b);
    assert(out.items.len - before <= n / 2);
}

// ---- private ----

/// The root of `k`'s group, halving the path on the way.
fn root(parent: []u32, k: u32) u32 {
    var at = k;
    var steps: usize = 0;
    while (parent[at] != at) : (steps += 1) {
        assert(steps < parent.len);
        parent[at] = parent[parent[at]];
        at = parent[at];
    }
    return at;
}

/// The index an axis's offset varies with: one with more than one element
/// and a non-zero step along the axis.
fn axisOf(l: Lattice, a: usize) Axis {
    const by_row = l.rows > 1 and l.row[a] != 0;
    const by_col = l.cols > 1 and l.col[a] != 0;
    if (by_row and by_col) return .both;
    if (by_row) return .row;
    if (by_col) return .col;
    return .none;
}

/// `range` narrowed to the indices `k` with `lo <= k·step <= hi`, or null
/// when none is left. Asserts `step != 0`.
fn clip(range: [2]u32, step: i64, lo: i64, hi: i64) ?[2]u32 {
    assert(step != 0);
    const k_lo = if (step > 0) divCeil(lo, step) else divCeil(hi, step);
    const k_hi = if (step > 0) @divFloor(hi, step) else @divFloor(lo, step);
    const a = @max(k_lo, range[0]);
    const b = @min(k_hi, range[1]);
    if (a > b) return null;
    return .{ @intCast(a), @intCast(b) };
}

fn divCeil(a: i64, b: i64) i64 {
    return -@divFloor(-a, b);
}

// ---- tests ----

test "near elements and self-nearness agree with every element tried" {
    // Oracle: brute force. Every element's box is compared with the other
    // box and with every other element's, by `Bbox.within`.
    var rng = std.Random.DefaultPrng.init(20261211);
    const r = rng.random();
    for (0..3000) |_| {
        const steps = [_]i64{ 0, 3, -3, 7, -7, 10, 15, -15, 40 };
        const skew = r.uintLessThan(u8, 4) == 0;
        var l: Lattice = .{
            .first = .{ .xlo = r.intRangeAtMost(i64, -20, 20), .ylo = r.intRangeAtMost(i64, -20, 20), .xhi = 0, .yhi = 0 },
            .col = .{ steps[r.uintLessThan(usize, steps.len)], 0 },
            .row = .{ 0, steps[r.uintLessThan(usize, steps.len)] },
            .cols = r.intRangeAtMost(u32, 1, 5),
            .rows = r.intRangeAtMost(u32, 1, 5),
        };
        l.first.xhi = l.first.xlo + r.intRangeAtMost(i64, 0, 12);
        l.first.yhi = l.first.ylo + r.intRangeAtMost(i64, 0, 12);
        if (skew) l.col[1] = steps[r.uintLessThan(usize, steps.len)];
        if (r.boolean()) std.mem.swap([2]i64, &l.col, &l.row);
        const halo = r.intRangeAtMost(i64, 0, 6);
        const ox = r.intRangeAtMost(i64, -60, 60);
        const oy = r.intRangeAtMost(i64, -60, 60);
        const other: Bbox = .{ .xlo = ox, .ylo = oy, .xhi = ox + r.intRangeAtMost(i64, 0, 9), .yhi = oy + r.intRangeAtMost(i64, 0, 9) };
        const span = nearSpan(l, other, halo);
        var any_pair = false;
        for (0..l.rows) |ra| for (0..l.cols) |ca| {
            const a = l.elementBox(@intCast(ra), @intCast(ca));
            const near = a.within(other, halo);
            const inside = if (span) |s| ra >= s.row[0] and ra <= s.row[1] and ca >= s.col[0] and ca <= s.col[1] else false;
            // Never misses one; exact unless skewed.
            if (near) try std.testing.expect(inside);
            if (!skew and !near) try std.testing.expect(!inside);
            for (0..l.rows) |rb| for (0..l.cols) |cb| {
                if (ra == rb and ca == cb) continue;
                if (a.within(l.elementBox(@intCast(rb), @intCast(cb)), halo)) any_pair = true;
            };
        };
        if (any_pair) try std.testing.expect(selfNear(l, halo));
        if (!skew and !any_pair) try std.testing.expect(!selfNear(l, halo));
    }
}
