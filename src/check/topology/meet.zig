//! Whether two store polygons share a point, holes excluded: the exact
//! re-test behind every box prune of net and device extraction. In: a
//! `GeometryStore`, its `Holes`, candidate pairs. Out: the pairs that meet.
//! Ported from crates/check/src/topology/mod.rs.
//!
//! Boundaries that share a point meet; boundaries that do not are nested or
//! apart, and one vertex decides. A large polygon (a power rail, a merged
//! well) is met by many small ones, so its boundary edges are filed once in
//! strips across the axis they cross least, and a query reads the strips
//! it spans: with `n` edges spread over the plane, about `sqrt(n)` edges a
//! query instead of `n`.
//!
//! Contents:
//! - `pub fn polysIntersect(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, a: PolyId, b: PolyId) Allocator.Error!bool`
//! - `pub fn retainIntersectingInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, pairs: []const Pair, out: *std.ArrayList(Pair)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Point = geom.Point;
const PolyId = geom.PolyId;
const Seg = geom.Seg;
const GeometryStore = geom.GeometryStore;
const Pair = geom.index.Pair;
const ops = geom.ops;
const rects = @import("../rects.zig");
const Holes = rects.Holes;

/// Edge pairs scanned directly before strips pay for themselves (a rounded
/// tuning constant, not measured).
const direct_pair_budget: usize = 1 << 10;

/// A pair too large to scan: its larger polygon, the other, and its row in
/// the output (past the end once it is known to meet).
const Large = struct {
    poly: PolyId,
    small: PolyId,
    at: u32,

    fn less(_: void, a: Large, b: Large) bool {
        if (a.poly != b.poly) return @backingInt(a.poly) < @backingInt(b.poly);
        return a.at < b.at;
    }

    fn earlier(_: void, a: Large, b: Large) bool {
        return a.at < b.at;
    }
};

/// A polygon's boundary edges, holes included, filed in equal strips along
/// one axis: strip `k` holds `edges[start[k]..start[k + 1]]`, each edge in
/// every strip its extent touches. An edge is its two store vertices.
const Strips = struct {
    axis: Axis = .x,
    lo: Dbu = 0,
    hi: Dbu = 0,
    width: Dbu = 1,
    start: std.ArrayList(u32) = .empty,
    edges: std.ArrayList([2]u32) = .empty,

    const Axis = enum { x, y };

    fn deinit(s: *Strips, gpa: Allocator) void {
        s.start.deinit(gpa);
        s.edges.deinit(gpa);
    }

    /// Refiles for `poly`: at most one strip an edge, and few enough that
    /// the edges are filed about three times at most.
    fn build(s: *Strips, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, poly: PolyId) Allocator.Error!void {
        const box = store.polyBbox(poly);
        const count = edgeCount(store, holes, poly);
        assert(count > 0);
        var span = [2]u128{ 0, 0 };
        var it: Edges = .of(store, holes, poly);
        while (it.next()) |e| {
            const g = segAt(store, e);
            span[0] += @abs(g.a.x - g.b.x);
            span[1] += @abs(g.a.y - g.b.y);
        }
        const extent = [2]u128{ @intCast(@max(box.xhi - box.xlo, 1)), @intCast(@max(box.yhi - box.ylo, 1)) };
        // The edges a line across each axis crosses on average, cross-multiplied.
        s.axis = if (span[0] * extent[1] <= span[1] * extent[0]) .x else .y;
        const k: usize = if (s.axis == .x) 0 else 1;
        s.lo = if (s.axis == .x) box.xlo else box.ylo;
        s.hi = if (s.axis == .x) box.xhi else box.yhi;
        const strips: Dbu = @intCast(@max(@min(count * extent[k] / @max(span[k], 1), count), 1));
        s.width = @divFloor(s.hi - s.lo, strips) + 1;
        const used: usize = @intCast(@divFloor(s.hi - s.lo, s.width) + 1);
        try s.start.resize(gpa, used + 1);
        @memset(s.start.items, 0);
        it = .of(store, holes, poly);
        while (it.next()) |e| {
            const r = s.stripsOf(segAt(store, e)).?;
            for (s.start.items[r[0] + 1 .. r[1] + 2]) |*n| n.* += 1;
        }
        for (1..used + 1) |i| s.start.items[i] += s.start.items[i - 1];
        try s.edges.resize(gpa, s.start.items[used]);
        // Filled from each strip's end down, which leaves `start` the ends;
        // then every one is its strip's first row.
        it = .of(store, holes, poly);
        while (it.next()) |e| {
            const r = s.stripsOf(segAt(store, e)).?;
            for (r[0]..r[1] + 1) |strip| {
                s.start.items[strip + 1] -= 1;
                s.edges.items[s.start.items[strip + 1]] = e;
            }
        }
        for (0..used) |i| s.start.items[i] = s.start.items[i + 1];
        s.start.items[used] = @intCast(s.edges.items.len);
        assert(s.start.items[0] == 0);
    }

    /// The first and last strip `g` touches; null when it is past them all.
    fn stripsOf(s: *const Strips, g: Seg) ?[2]usize {
        const from = if (s.axis == .x) @min(g.a.x, g.b.x) else @min(g.a.y, g.b.y);
        const to = if (s.axis == .x) @max(g.a.x, g.b.x) else @max(g.a.y, g.b.y);
        if (to < s.lo or from > s.hi) return null;
        return .{ @intCast(@divFloor(@max(from, s.lo) - s.lo, s.width)), @intCast(@divFloor(@min(to, s.hi) - s.lo, s.width)) };
    }

    /// Whether `small` shares a point with `poly`, the polygon filed.
    fn meets(s: *const Strips, store: *const GeometryStore, holes: *const Holes, poly: PolyId, small: PolyId) bool {
        var it: Edges = .of(store, holes, small);
        while (it.next()) |e| {
            const g = segAt(store, e);
            const r = s.stripsOf(g) orelse continue;
            for (s.edges.items[s.start.items[r[0]]..s.start.items[r[1] + 1]]) |f| if (segsMeet(g, segAt(store, f))) return true;
        }
        return s.holds(store, store.firstVertex(small)) or rects.inMaterial(store, holes, small, store.firstVertex(poly));
    }

    /// Whether the filed polygon's material holds `p`, a point on no edge
    /// of it: the parity of the edges a ray across the strip crosses, its
    /// holes' among them.
    fn holds(s: *const Strips, store: *const GeometryStore, p: Point) bool {
        const r = s.stripsOf(.{ .a = p, .b = p }) orelse return false;
        assert(r[0] == r[1]);
        const q = s.turned(p);
        var inside = false;
        for (s.edges.items[s.start.items[r[0]]..s.start.items[r[0] + 1]]) |e| {
            const g = segAt(store, e);
            const a = s.turned(g.a);
            const b = s.turned(g.b);
            // Half-open, as `ops.pointInRing`: one of a vertex's two edges.
            if ((a.y > q.y) == (b.y > q.y)) continue;
            inside = inside != ((ops.cross(a, b, q) > 0) == (b.y > a.y));
        }
        return inside;
    }

    /// `p` with the strips' axis as its `y`.
    fn turned(s: *const Strips, p: Point) Point {
        return if (s.axis == .y) p else .{ .x = p.y, .y = p.x };
    }
};

/// A polygon's boundary edges, its outer ring's then each hole's, as store
/// vertex pairs.
const Edges = struct {
    store: *const GeometryStore,
    holes: []const PolyId,
    first: u32,
    len: u32,
    at: u32 = 0,

    fn of(store: *const GeometryStore, holes: *const Holes, poly: PolyId) Edges {
        const i = @backingInt(poly);
        return .{ .store = store, .holes = holes.holesOf(poly), .first = store.poly_vert_start.items[i], .len = store.poly_vert_len.items[i] };
    }

    fn next(e: *Edges) ?[2]u32 {
        while (e.at == e.len) {
            if (e.holes.len == 0) return null;
            const i = @backingInt(e.holes[0]);
            e.holes = e.holes[1..];
            e.first = e.store.poly_vert_start.items[i];
            e.len = e.store.poly_vert_len.items[i];
            e.at = 0;
        }
        defer e.at += 1;
        return .{ e.first + e.at, e.first + if (e.at + 1 == e.len) 0 else e.at + 1 };
    }
};

/// Whether two store rows share at least one point, holes excluded. A hole
/// row is never a polygon of its own here. For many pairs of one polygon
/// use `retainIntersectingInto`, which files its edges once.
pub fn polysIntersect(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, a: PolyId, b: PolyId) Allocator.Error!bool {
    if (holes.isHole(a) or holes.isHole(b)) return false;
    const counts = [2]usize{ edgeCount(store, holes, a), edgeCount(store, holes, b) };
    if (counts[0] == 0 or counts[1] == 0) return false;
    if (counts[0] *| counts[1] <= direct_pair_budget) return meetDirect(store, holes, a, b);
    const a_larger = counts[0] > counts[1];
    var strips: Strips = .{};
    defer strips.deinit(gpa);
    try strips.build(gpa, store, holes, if (a_larger) a else b);
    return strips.meets(store, holes, if (a_larger) a else b, if (a_larger) b else a);
}

/// The pairs whose polygons really intersect, in input order, into `out`
/// (cleared and refilled).
pub fn retainIntersectingInto(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, pairs: []const Pair, out: *std.ArrayList(Pair)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var large: std.ArrayList(Large) = .empty;
    defer large.deinit(gpa);
    for (pairs) |p| {
        if (holes.isHole(p.a) or holes.isHole(p.b)) continue;
        const counts = [2]usize{ edgeCount(store, holes, p.a), edgeCount(store, holes, p.b) };
        if (counts[0] == 0 or counts[1] == 0) continue;
        if (counts[0] *| counts[1] <= direct_pair_budget) {
            if (meetDirect(store, holes, p.a, p.b)) try out.append(gpa, p);
            continue;
        }
        // In `out` until its answer is known, and taken out below on a no.
        const a_larger = counts[0] > counts[1];
        try large.append(gpa, .{ .poly = if (a_larger) p.a else p.b, .small = if (a_larger) p.b else p.a, .at = @intCast(out.items.len) });
        try out.append(gpa, p);
    }
    if (large.items.len == 0) return;
    std.mem.sortUnstable(Large, large.items, {}, Large.less);
    var strips: Strips = .{};
    defer strips.deinit(gpa);
    var filed: ?PolyId = null;
    const past = out.items.len;
    for (large.items) |*l| {
        if (filed != l.poly) try strips.build(gpa, store, holes, l.poly);
        filed = l.poly;
        if (strips.meets(store, holes, l.poly, l.small)) l.at = @intCast(past);
    }
    // The rows whose pair does not meet, taken out in one pass.
    std.mem.sortUnstable(Large, large.items, {}, Large.earlier);
    var next: usize = 0;
    var kept: usize = 0;
    for (out.items, 0..) |p, i| {
        if (next < large.items.len and large.items[next].at == i) {
            next += 1;
            continue;
        }
        out.items[kept] = p;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
}

// ---- private ----

fn segAt(store: *const GeometryStore, e: [2]u32) Seg {
    const xs = store.verts_x.items;
    const ys = store.verts_y.items;
    return .{ .a = .{ .x = xs[e[0]], .y = ys[e[0]] }, .b = .{ .x = xs[e[1]], .y = ys[e[1]] } };
}

/// `poly`'s boundary edges, holes included; 0 for a row with no vertex.
fn edgeCount(store: *const GeometryStore, holes: *const Holes, poly: PolyId) usize {
    var n = store.polyVerts(poly).xs.len;
    if (n == 0) return 0;
    for (holes.holesOf(poly)) |h| n += store.polyVerts(h).xs.len;
    return n;
}

/// `Strips.meets` by exhaustive scan, for two small polygons.
fn meetDirect(store: *const GeometryStore, holes: *const Holes, a: PolyId, b: PolyId) bool {
    var outer: Edges = .of(store, holes, a);
    while (outer.next()) |e| {
        const g = segAt(store, e);
        var inner: Edges = .of(store, holes, b);
        while (inner.next()) |f| if (segsMeet(g, segAt(store, f))) return true;
    }
    return rects.inMaterial(store, holes, b, store.firstVertex(a)) or rects.inMaterial(store, holes, a, store.firstVertex(b));
}

/// `ops.segmentsIntersect`, the boxes first: most edges read are not near.
fn segsMeet(p: Seg, q: Seg) bool {
    if (@max(p.a.x, p.b.x) < @min(q.a.x, q.b.x) or @max(q.a.x, q.b.x) < @min(p.a.x, p.b.x)) return false;
    if (@max(p.a.y, p.b.y) < @min(q.a.y, q.b.y) or @max(q.a.y, q.b.y) < @min(p.a.y, p.b.y)) return false;
    return ops.segmentsIntersect(p, q);
}

// ---- tests ----

/// A star of `n` vertices centred on `(cx, cy)`, alternating two radii so
/// edge x-extents overlap heavily.
fn star(n: usize, cx: i64, cy: i64, near: f64, far: f64, xs: []i64, ys: []i64) void {
    for (0..n) |i| {
        const radius = if (i % 2 == 0) far else near;
        const theta = std.math.tau * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        xs[i] = cx + @as(i64, @intFromFloat(@cos(theta) * radius));
        ys[i] = cy + @as(i64, @intFromFloat(@sin(theta) * radius));
    }
}

test "the reference sweep and the exhaustive scan agree on every ring pair" {
    // Oracle: differential against `ringsMeetDirect`, the exhaustive scan,
    // on star pairs either side of the pair budget, meeting and apart; and
    // the law that meeting is symmetric.
    comptime assert(8 * 8 <= direct_pair_budget and 64 * 64 > direct_pair_budget);
    const gpa = std.testing.allocator;
    var ax: [129]i64 = undefined;
    var ay: [129]i64 = undefined;
    var bx: [129]i64 = undefined;
    var by: [129]i64 = undefined;
    var saw_meeting = false;
    var saw_apart = false;
    for ([_]usize{ 3, 8, 33, 64, 129 }) |n| {
        star(n, 0, 0, 400, 1000, &ax, &ay);
        for ([_]usize{ 3, 8, 33, 64, 129 }) |m| for ([_]i64{ 0, 300, 900, 1600, 4000 }) |offset| {
            star(m, offset, 0, 80, 200, &bx, &by);
            const a: geom.Ring = .{ .xs = ax[0..n], .ys = ay[0..n] };
            const b: geom.Ring = .{ .xs = bx[0..m], .ys = by[0..m] };
            const direct = ringsMeetDirect(a, b);
            try std.testing.expectEqual(direct, try ringsMeetSweep(gpa, a, b));
            try std.testing.expectEqual(direct, try ringsMeetSweep(gpa, b, a));
            saw_meeting = saw_meeting or direct;
            saw_apart = saw_apart or !direct;
        };
    }
    try std.testing.expect(saw_meeting and saw_apart);
}

/// Test polygons on one layer: rings pushed as drawn, each hole bound to the
/// last outer ring by hand, so any-angle polygons have holes too.
const Drawn = struct {
    builder: geom.GeometryStoreBuilder = .empty,
    store: GeometryStore = .empty,
    holes: Holes = .{},
    outers: std.ArrayList(PolyId) = .empty,

    fn deinit(d: *Drawn, gpa: Allocator) void {
        d.builder.deinit(gpa);
        d.store.deinit(gpa);
        d.holes.deinit(gpa);
        d.outers.deinit(gpa);
    }

    fn ring(d: *Drawn, gpa: Allocator, hole: bool, xs: []const i64, ys: []const i64) !void {
        const row = d.holes.owner.items.len;
        _ = try d.builder.push(gpa, @fromBackingInt(0), xs, ys);
        try d.holes.owner.append(gpa, std.math.maxInt(u32));
        if (!hole) return d.outers.append(gpa, @fromBackingInt(@intCast(row)));
        const outer = d.outers.items[d.outers.items.len - 1];
        d.holes.owner.items[row] = @backingInt(outer);
        try d.holes.of_outer.append(gpa, outer);
        try d.holes.of_hole.append(gpa, @fromBackingInt(@intCast(row)));
    }

    /// A 4000 x 1000 rail at the origin with notches in its top edge and two
    /// rows of octagonal holes; `turned` swaps x and y.
    fn rail(d: *Drawn, gpa: Allocator, turned: bool) !void {
        var xs: std.ArrayList(i64) = .empty;
        defer xs.deinit(gpa);
        var ys: std.ArrayList(i64) = .empty;
        defer ys.deinit(gpa);
        try xs.appendSlice(gpa, &.{ 0, 4000 });
        try ys.appendSlice(gpa, &.{ 0, 0 });
        for (0..20) |k| {
            const x = 4000 - @as(i64, @intCast(k)) * 200;
            try xs.appendSlice(gpa, &.{ x, x - 100, x - 100, x - 200 });
            try ys.appendSlice(gpa, &.{ 1000, 1000, 900, 900 });
        }
        try d.ring(gpa, false, if (turned) ys.items else xs.items, if (turned) xs.items else ys.items);
        for (0..16) |k| {
            const x: i64 = 150 + 500 * @as(i64, @intCast(k % 8));
            const y: i64 = 150 + 400 * @as(i64, @intCast(k / 8));
            const hx = [_]i64{ x + 50, x, x, x + 50, x + 150, x + 200, x + 200, x + 150 };
            const hy = [_]i64{ y, y + 50, y + 150, y + 200, y + 200, y + 150, y + 50, y };
            try d.ring(gpa, true, if (turned) &hy else &hx, if (turned) &hx else &hy);
        }
    }

    /// A 129-point star at any angle with four star holes.
    fn burst(d: *Drawn, gpa: Allocator) !void {
        var xs: [129]i64 = undefined;
        var ys: [129]i64 = undefined;
        star(129, 2000, 500, 900, 2000, &xs, &ys);
        try d.ring(gpa, false, &xs, &ys);
        for ([4][2]i64{ .{ 1700, 500 }, .{ 2300, 500 }, .{ 2000, 200 }, .{ 2000, 800 } }) |c| {
            star(17, c[0], c[1], 60, 130, &xs, &ys);
            std.mem.reverse(i64, xs[0..17]);
            std.mem.reverse(i64, ys[0..17]);
            try d.ring(gpa, true, xs[0..17], ys[0..17]);
        }
    }

    /// `n` small shapes on a 50 unit lattice, so corners and edges often
    /// just touch: boxes, 45 degree and any-angle triangles, 40-point stars.
    fn cuts(d: *Drawn, gpa: Allocator, seed: u64, n: usize) !void {
        var prng: std.Random.DefaultPrng = .init(seed);
        const r = prng.random();
        var xs: [40]i64 = undefined;
        var ys: [40]i64 = undefined;
        for (0..n) |i| {
            const x = r.intRangeAtMost(i64, -4, 82) * 50;
            const y = r.intRangeAtMost(i64, -4, 82) * 50;
            const w = r.intRangeAtMost(i64, 1, 4) * 50;
            const h = r.intRangeAtMost(i64, 1, 4) * 50;
            switch (i % 4) {
                0 => try d.ring(gpa, false, &.{ x, x + w, x + w, x }, &.{ y, y, y + h, y + h }),
                1 => try d.ring(gpa, false, &.{ x, x + w, x }, &.{ y, y, y + w }),
                2 => try d.ring(gpa, false, &.{ x, x + w, x + 13 }, &.{ y, y + 7, y + h }),
                else => {
                    star(40, x, y, 20, 60, &xs, &ys);
                    try d.ring(gpa, false, &xs, &ys);
                },
            }
        }
        // One around everything.
        try d.ring(gpa, false, &.{ -9000, 9000, 9000, -9000 }, &.{ -9000, -9000, 9000, 9000 });
    }

    fn finish(d: *Drawn, gpa: Allocator) !void {
        var permutation: std.ArrayList(u32) = .empty;
        defer permutation.deinit(gpa);
        try d.builder.finish(gpa, 1, &d.store, &permutation);
        for (permutation.items, 0..) |old, row| assert(old == row);
    }
};

test "filed edges answer as the ring sweep does for every polygon pair, either one filed" {
    // Oracle: a reference implementation, the ring sweep this replaced
    // (`meetReference`), on rails with notches and holes both ways round, a
    // star at any angle with holes, and small shapes on a lattice that
    // makes corner and collinear touches common. Every kind of answer must
    // occur: boundaries meeting, a shape wholly inside with no edge near, a
    // shape in a hole, one around the whole polygon, and apart.
    const gpa = std.testing.allocator;
    var d: Drawn = .{};
    defer d.deinit(gpa);
    try d.rail(gpa, false);
    try d.rail(gpa, true);
    try d.burst(gpa);
    try d.cuts(gpa, 0x6d656574, 1500);
    try d.finish(gpa);
    var seen: [5]usize = @splat(0);
    var strips: Strips = .{};
    defer strips.deinit(gpa);
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(gpa);
    var want: std.ArrayList(Pair) = .empty;
    defer want.deinit(gpa);
    for (d.outers.items[0..3], 0..) |big, i| for (d.outers.items[i + 1 ..]) |small| {
        const met = try meetReference(gpa, &d.store, &d.holes, big, small);
        try strips.build(gpa, &d.store, &d.holes, big);
        try std.testing.expectEqual(met, strips.meets(&d.store, &d.holes, big, small));
        try strips.build(gpa, &d.store, &d.holes, small);
        try std.testing.expectEqual(met, strips.meets(&d.store, &d.holes, small, big));
        for ([2]Pair{ .{ .a = big, .b = small }, .{ .a = small, .b = big } }) |p| {
            try std.testing.expectEqual(met, try polysIntersect(gpa, &d.store, &d.holes, p.a, p.b));
            try pairs.append(gpa, p);
            if (met) try want.append(gpa, p);
        }
        const at = d.store.firstVertex(small);
        const inside = rects.inMaterial(&d.store, &d.holes, big, at);
        const boundary = try boundariesMeet(gpa, &d.store, &d.holes, big, small);
        const around = rects.inMaterial(&d.store, &d.holes, small, d.store.firstVertex(big));
        const kind: usize = if (boundary) 0 else if (inside) 1 else if (around) 2 else if (d.store.polyContainsPoint(big, at)) 3 else 4;
        seen[kind] += 1;
    };
    for (seen) |n| try std.testing.expect(n > 0);
    var got: std.ArrayList(Pair) = .empty;
    defer got.deinit(gpa);
    try retainIntersectingInto(gpa, &d.store, &d.holes, pairs.items, &got);
    try std.testing.expectEqualSlices(Pair, want.items, got.items);
}

test "a polygon's edges are filed about three times at most and a query reads few" {
    // Oracle: the bound worked by hand. `count` strips of an edge each once
    // and once more per strip border it crosses; the strips are no more
    // than `count * extent / span`, so borders are crossed at most `count`
    // times, and one more strip an edge for the ends. A rail's 104 + 128
    // edges in strips along it leave a 100 unit cut far fewer than them.
    const gpa = std.testing.allocator;
    var d: Drawn = .{};
    defer d.deinit(gpa);
    try d.rail(gpa, false);
    try d.rail(gpa, true);
    try d.burst(gpa);
    try d.finish(gpa);
    var strips: Strips = .{};
    defer strips.deinit(gpa);
    for (d.outers.items, [3]?Strips.Axis{ .x, .y, null }) |poly, axis| {
        try strips.build(gpa, &d.store, &d.holes, poly);
        const count = edgeCount(&d.store, &d.holes, poly);
        try std.testing.expect(strips.edges.items.len >= count and strips.edges.items.len <= 3 * count);
        if (axis) |x| {
            try std.testing.expectEqual(x, strips.axis);
            const r = strips.stripsOf(.{ .a = .{ .x = 2000, .y = 2000 }, .b = .{ .x = 2100, .y = 2100 } }).?;
            try std.testing.expect(strips.start.items[r[1] + 1] - strips.start.items[r[0]] < count / 5);
        }
    }
}
/// The reference: every ring pair by a plane sweep, then containment.
fn meetReference(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, a: PolyId, b: PolyId) Allocator.Error!bool {
    if (holes.isHole(a) or holes.isHole(b)) return false;
    const ra = store.polyVerts(a);
    const rb = store.polyVerts(b);
    if (ra.xs.len == 0 or rb.xs.len == 0) return false;
    if (try boundariesMeet(gpa, store, holes, a, b)) return true;
    // Boundaries that do not meet are nested or disjoint: one vertex decides,
    // off every boundary, so inclusive containment is strict here.
    return rects.inMaterial(store, holes, b, .{ .x = ra.xs[0], .y = ra.ys[0] }) or
        rects.inMaterial(store, holes, a, .{ .x = rb.xs[0], .y = rb.ys[0] });
}

/// Whether the two polygons' boundaries share a point, holes' edges too.
fn boundariesMeet(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, a: PolyId, b: PolyId) Allocator.Error!bool {
    for (0..holes.holesOf(a).len + 1) |i| {
        const ring_a = store.polyVerts(if (i == 0) a else holes.holesOf(a)[i - 1]);
        for (0..holes.holesOf(b).len + 1) |j| {
            const ring_b = store.polyVerts(if (j == 0) b else holes.holesOf(b)[j - 1]);
            if (try ringsMeet(gpa, ring_a, ring_b)) return true;
        }
    }
    return false;
}

/// Whether any edge of one ring meets any edge of the other, touching
/// included.
fn ringsMeet(gpa: Allocator, a: geom.Ring, b: geom.Ring) Allocator.Error!bool {
    if (a.xs.len *| b.xs.len <= direct_pair_budget) return ringsMeetDirect(a, b);
    return ringsMeetSweep(gpa, a, b);
}

/// `ringsMeet` by exhaustive pair scan; the reference implementation.
fn ringsMeetDirect(a: geom.Ring, b: geom.Ring) bool {
    for (0..a.xs.len) |i| {
        const e = ops.ringEdge(a.xs, a.ys, i);
        for (0..b.xs.len) |j| if (ops.segmentsIntersect(e, ops.ringEdge(b.xs, b.ys, j))) return true;
    }
    return false;
}

/// `ringsMeet` by plane sweep over edges ascending by left x: an entering
/// edge is tested against the other ring's live edges, then joins its own.
fn ringsMeetSweep(gpa: Allocator, a: geom.Ring, b: geom.Ring) Allocator.Error!bool {
    const rings = [2]geom.Ring{ a, b };
    var order: [2][]u32 = undefined;
    var span: [2][][2]Dbu = undefined;
    var live: [2]std.ArrayList(u32) = .{ .empty, .empty };
    defer for (&live) |*l| l.deinit(gpa);
    var made: usize = 0;
    defer for (0..made) |k| {
        gpa.free(order[k]);
        gpa.free(span[k]);
    };
    for (rings, 0..) |r, k| {
        span[k] = try gpa.alloc([2]Dbu, r.xs.len);
        order[k] = gpa.alloc(u32, r.xs.len) catch |err| {
            gpa.free(span[k]);
            return err;
        };
        made += 1;
        for (span[k], order[k], 0..) |*s, *o, i| {
            const nx = r.xs[if (i + 1 == r.xs.len) 0 else i + 1];
            s.* = .{ @min(r.xs[i], nx), @max(r.xs[i], nx) };
            o.* = @intCast(i);
        }
        std.mem.sortUnstable(u32, order[k], span[k], struct {
            fn less(sp: [][2]Dbu, x: u32, y: u32) bool {
                return sp[x][0] < sp[y][0] or (sp[x][0] == sp[y][0] and sp[x][1] < sp[y][1]);
            }
        }.less);
    }
    var next = [2]usize{ 0, 0 };
    while (next[0] < order[0].len or next[1] < order[1].len) {
        // `maxInt(i64)` is outside the domain, so a spent side never wins.
        var key: [2]i64 = undefined;
        for (&key, 0..) |*kk, k| kk.* = if (next[k] < order[k].len) span[k][order[k][next[k]]][0] else std.math.maxInt(i64);
        const sweep_x = @min(key[0], key[1]);
        for (&live, 0..) |*l, k| {
            var kept: usize = 0;
            for (l.items) |e| {
                if (span[k][e][1] < sweep_x) continue;
                l.items[kept] = e;
                kept += 1;
            }
            l.shrinkRetainingCapacity(kept);
        }
        const side: usize = if (key[0] <= key[1]) 0 else 1;
        const other = 1 - side;
        const edge = order[side][next[side]];
        next[side] += 1;
        const e = ops.ringEdge(rings[side].xs, rings[side].ys, edge);
        for (live[other].items) |j| if (ops.segmentsIntersect(e, ops.ringEdge(rings[other].xs, rings[other].ys, j))) return true;
        try live[side].append(gpa, edge);
    }
    return false;
}
