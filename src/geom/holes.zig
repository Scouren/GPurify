//! Which outer ring each hole of a layer belongs to. In: the store, one
//! layer's rows split by winding. Out: an outer per hole, or the first hole
//! no outer contains. A union over a die is one outer of thousands of edges
//! with a hole per gap, so the holes of a large outer are placed in one
//! sweep over its edges, `O((edges + holes) log edges)`, and never by a scan
//! of the ring for each. Split out of view.zig, whose binding it was; the
//! binding is the same.
//!
//! Contents:
//! - `pub const not_outer: u32`
//! - `pub const Owned = struct { slot: u32, hole: PolyId }`, `Owned.lessThan`
//! - `pub fn bindInto(gpa: Allocator, store: *const GeometryStore, layer: LayerId, outers: []const PolyId, holes: []const PolyId, outer_slot: []const u32, owned: []Owned) Allocator.Error!?PolyId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("dbu.zig");
const Dbu = dbu.Dbu;
const DbuArea = dbu.DbuArea;
const ids = @import("ids.zig");
const LayerId = ids.LayerId;
const PolyId = ids.PolyId;
const ops = @import("ops.zig");
const Point = ops.Point;
const Ring = ops.Ring;
const GeometryStore = @import("store.zig").GeometryStore;
const index = @import("index.zig");

/// `outer_slot` marker for a hole row.
pub const not_outer = std.math.maxInt(u32);

/// A hole and the slot of the outer that holds it.
pub const Owned = struct {
    slot: u32,
    hole: PolyId,

    pub fn lessThan(_: void, a: Owned, b: Owned) bool {
        if (a.slot != b.slot) return a.slot < b.slot;
        return @backingInt(a.hole) < @backingInt(b.hole);
    }
};

/// Whether the ring of outer `slot` holds `at`, the first vertex of the
/// hole on the layer's row `row`.
const Ask = struct {
    at: Point,
    slot: u32,
    row: u32,

    /// By outer, then up and right: the order one outer's sweep takes them.
    fn lessThan(_: void, a: Ask, b: Ask) bool {
        if (a.slot != b.slot) return a.slot < b.slot;
        if (a.at.y != b.at.y) return a.at.y < b.at.y;
        if (a.at.x != b.at.x) return a.at.x < b.at.x;
        return a.row < b.row;
    }
};
comptime {
    assert(@sizeOf(Ask) == 24);
}

/// Up to this many edges times points, the ring is scanned for each point:
/// less than the sweep's sorting costs.
const scan_max = 4096;

/// `ops.pointInRing` for many points and one ring at once: a line goes up
/// over the ring's edges and stops at each height a point has. The upright
/// edges it crosses are counted in a tree by their `x`, so a point's
/// crossings to its right are one lookup; the slanted ones it crosses are
/// tested one by one.
const Sweep = struct {
    /// Upright edges, by their lower ends and by their upper ends.
    rising: std.ArrayList(Upright) = .empty,
    falling: std.ArrayList(Upright) = .empty,
    level: std.ArrayList(Level) = .empty,
    /// Slanted edges, by their lower ends, and those the line crosses.
    slanted: std.ArrayList(ops.Seg) = .empty,
    crossed: std.ArrayList(ops.Seg) = .empty,
    /// The upright edges' `x`, ascending, each once.
    xs: std.ArrayList(Dbu) = .empty,
    /// How many crossed edges stand at each of `xs`, as a Fenwick tree.
    tree: std.ArrayList(u32) = .empty,
    /// One per point.
    answers: std.ArrayList(Answer) = .empty,
    /// Edges and tree nodes visited, for the test of the bound.
    steps: u64 = 0,

    const Upright = struct { at: usize, y: Dbu };
    const Level = struct { y: Dbu, xlo: Dbu, xhi: Dbu };
    /// Whether the point lies on the ring, and whether it has an odd number
    /// of edges to its right. The ring holds it if either is so.
    const Answer = struct { on_ring: bool, odd: bool };

    fn deinit(s: *Sweep, gpa: Allocator) void {
        inline for (.{ &s.rising, &s.falling, &s.level, &s.slanted, &s.crossed, &s.xs, &s.tree, &s.answers }) |list| list.deinit(gpa);
    }

    /// `answers[i]` says whether `ring` holds `asks[i].at`. Asserts the asks
    /// ascend by `y`, then `x`.
    fn run(s: *Sweep, gpa: Allocator, ring: Ring, asks: []const Ask) Allocator.Error!void {
        try s.load(gpa, ring);
        try s.answers.resize(gpa, asks.len);
        var on: u32 = 0;
        var next: struct { rising: usize = 0, falling: usize = 0, level: usize = 0, slanted: usize = 0 } = .{};
        var from: usize = 0;
        while (from < asks.len) {
            const y = asks[from].at.y;
            var to = from + 1;
            while (to < asks.len and asks[to].at.y == y) to += 1;
            if (to < asks.len) assert(asks[to].at.y > y);
            const row = asks[from..to];
            const answers = s.answers.items[from..to];

            while (next.rising < s.rising.items.len and s.rising.items[next.rising].y <= y) : (next.rising += 1) {
                s.add(s.rising.items[next.rising].at, 1);
                on += 1;
            }
            while (next.falling < s.falling.items.len and s.falling.items[next.falling].y < y) : (next.falling += 1) {
                s.add(s.falling.items[next.falling].at, -1);
                on -= 1;
            }
            // Every upright edge that meets the line, its two ends with it.
            for (row, answers) |ask, *answer| {
                const at = s.lowerBound(ask.at.x);
                const here = at < s.xs.items.len and s.xs.items[at] == ask.at.x;
                answer.on_ring = here and s.under(at + 1) != s.under(at);
            }
            // An upper end is not crossed, so a vertex is counted by exactly
            // one of its two edges, as `ops.pointInRing` counts it.
            while (next.falling < s.falling.items.len and s.falling.items[next.falling].y == y) : (next.falling += 1) {
                s.add(s.falling.items[next.falling].at, -1);
                on -= 1;
            }
            for (row, answers) |ask, *answer| {
                const at = s.lowerBound(ask.at.x);
                const past = if (at < s.xs.items.len and s.xs.items[at] == ask.at.x) at + 1 else at;
                answer.odd = (on - s.under(past)) % 2 == 1;
            }
            s.levelEdges(y, row, answers, &next.level);
            try s.slantedEdges(gpa, y, row, answers, &next.slanted);
            from = to;
        }
    }

    /// The ring's edges in their lists, sorted, and the tree empty.
    fn load(s: *Sweep, gpa: Allocator, ring: Ring) Allocator.Error!void {
        const n = ring.xs.len;
        assert(n >= 3 and ring.ys.len == n);
        inline for (.{ &s.rising, &s.falling, &s.level, &s.slanted, &s.crossed, &s.xs, &s.tree }) |list| list.clearRetainingCapacity();
        for (0..n) |i| {
            const j = if (i + 1 == n) 0 else i + 1;
            const a: Point = .{ .x = ring.xs[i], .y = ring.ys[i] };
            const b: Point = .{ .x = ring.xs[j], .y = ring.ys[j] };
            if (a.x == b.x) {
                try s.xs.append(gpa, a.x);
            } else if (a.y == b.y) {
                try s.level.append(gpa, .{ .y = a.y, .xlo = @min(a.x, b.x), .xhi = @max(a.x, b.x) });
            } else try s.slanted.append(gpa, if (a.y < b.y) .{ .a = a, .b = b } else .{ .a = b, .b = a });
        }
        std.mem.sortUnstable(Dbu, s.xs.items, {}, std.sort.asc(Dbu));
        var kept: usize = 0;
        for (s.xs.items) |x| {
            if (kept > 0 and s.xs.items[kept - 1] == x) continue;
            s.xs.items[kept] = x;
            kept += 1;
        }
        s.xs.shrinkRetainingCapacity(kept);
        try s.tree.appendNTimes(gpa, 0, kept);
        for (0..n) |i| {
            const j = if (i + 1 == n) 0 else i + 1;
            if (ring.xs[i] != ring.xs[j]) continue;
            const at = s.lowerBound(ring.xs[i]);
            try s.rising.append(gpa, .{ .at = at, .y = @min(ring.ys[i], ring.ys[j]) });
            try s.falling.append(gpa, .{ .at = at, .y = @max(ring.ys[i], ring.ys[j]) });
        }
        const up = struct {
            fn upright(_: void, a: Upright, b: Upright) bool {
                return a.y < b.y;
            }
            fn level(_: void, a: Level, b: Level) bool {
                return if (a.y != b.y) a.y < b.y else a.xlo < b.xlo;
            }
            fn slanted(_: void, a: ops.Seg, b: ops.Seg) bool {
                return a.a.y < b.a.y;
            }
        };
        std.mem.sortUnstable(Upright, s.rising.items, {}, up.upright);
        std.mem.sortUnstable(Upright, s.falling.items, {}, up.upright);
        std.mem.sortUnstable(Level, s.level.items, {}, up.level);
        std.mem.sortUnstable(ops.Seg, s.slanted.items, {}, up.slanted);
        s.steps += n;
    }

    /// Marks the points of `row`, all at height `y`, that lie on a level edge.
    fn levelEdges(s: *const Sweep, y: Dbu, row: []const Ask, answers: []Answer, next: *usize) void {
        const edges = s.level.items;
        while (next.* < edges.len and edges[next.*].y < y) next.* += 1;
        // The furthest any edge starting at or before the point reaches.
        var reach: ?Dbu = null;
        for (row, answers) |ask, *answer| {
            while (next.* < edges.len and edges[next.*].y == y and edges[next.*].xlo <= ask.at.x) : (next.* += 1) {
                reach = @max(reach orelse edges[next.*].xhi, edges[next.*].xhi);
            }
            if (reach) |r| answer.on_ring = answer.on_ring or r >= ask.at.x;
        }
    }

    /// Takes the slanted edges at height `y` into account at each point of
    /// `row`: one through it holds it, one to its right is a crossing.
    fn slantedEdges(s: *Sweep, gpa: Allocator, y: Dbu, row: []const Ask, answers: []Answer, next: *usize) Allocator.Error!void {
        var kept: usize = 0;
        for (s.crossed.items) |e| {
            s.crossed.items[kept] = e;
            kept += @intFromBool(e.b.y >= y);
        }
        s.steps += s.crossed.items.len;
        s.crossed.shrinkRetainingCapacity(kept);
        while (next.* < s.slanted.items.len and s.slanted.items[next.*].a.y <= y) : (next.* += 1) {
            if (s.slanted.items[next.*].b.y >= y) try s.crossed.append(gpa, s.slanted.items[next.*]);
        }
        if (s.crossed.items.len == 0) return;
        for (row, answers) |ask, *answer| {
            for (s.crossed.items) |e| {
                const side = ops.cross(e.a, e.b, ask.at);
                answer.on_ring = answer.on_ring or side == 0;
                answer.odd = answer.odd != (side > 0 and e.b.y > y);
            }
        }
        s.steps += row.len * s.crossed.items.len;
    }

    fn lowerBound(s: *const Sweep, x: Dbu) usize {
        return std.sort.lowerBound(Dbu, s.xs.items, x, struct {
            fn order(want: Dbu, have: Dbu) std.math.Order {
                return std.math.order(want, have);
            }
        }.order);
    }

    /// Adds `by` crossed edges at `xs[at]`.
    fn add(s: *Sweep, at: usize, by: i2) void {
        var i = at + 1;
        while (i <= s.tree.items.len) : (i += i & (~i + 1)) {
            const node = &s.tree.items[i - 1];
            node.* = if (by > 0) node.* + 1 else node.* - 1;
            s.steps += 1;
        }
    }

    /// The crossed edges at `xs[0..count]`.
    fn under(s: *Sweep, count: usize) u32 {
        var total: u32 = 0;
        var i = count;
        while (i > 0) : (i -= i & (~i + 1)) {
            total += s.tree.items[i - 1];
            s.steps += 1;
        }
        return total;
    }
};

/// Binds every hole to an outer into `owned`, one row per hole of `holes`.
/// A reader stores a polygon's holes right after its outer (a GDSII keyhole,
/// a boolean's result), so the nearest outer row before a hole is its own
/// when it contains it; where shapes overlap another outer may contain it
/// too, and a smaller one would steal it. Failing that, the innermost
/// (smallest-box) outer containing it, a tie keeping the lower row.
/// Returns the first orphan hole, or null. `outer_slot` holds, per row of
/// the layer, its place in `outers`, or `not_outer`.
pub fn bindInto(gpa: Allocator, store: *const GeometryStore, layer: LayerId, outers: []const PolyId, holes: []const PolyId, outer_slot: []const u32, owned: []Owned) Allocator.Error!?PolyId {
    assert(owned.len == holes.len and outers.len + holes.len == outer_slot.len);
    const first = store.polysOnLayer(layer).start;
    const n = outer_slot.len;
    var asks: std.ArrayList(Ask) = .empty;
    defer asks.deinit(gpa);
    try asks.ensureTotalCapacityPrecise(gpa, holes.len);

    // Per row: the slot of the nearest outer row before a hole holding it.
    const own_slot = try gpa.alloc(u32, n);
    defer gpa.free(own_slot);
    @memset(own_slot, not_outer);
    var before: u32 = not_outer;
    for (outer_slot, 0..) |slot, r| {
        if (slot != not_outer) {
            before = slot;
        } else if (before != not_outer) {
            const hole: PolyId = @fromBackingInt(@intCast(first + r));
            if (askOf(store, before, outers[before], hole, @intCast(r))) |ask| asks.appendAssumeCapacity(ask);
        }
    }
    try keepInside(gpa, store, outers, &asks);
    for (asks.items) |ask| own_slot[ask.row] = ask.slot;
    if (asks.items.len == holes.len) {
        for (holes, owned) |hole, *o| o.* = .{ .slot = own_slot[@backingInt(hole) - first], .hole = hole };
        return null;
    }

    // Distance-zero candidates are every touching pair, and containment
    // implies touching.
    var idx: index.SpatialIndex = .empty;
    defer idx.deinit(gpa);
    try idx.build(gpa, store, layer);
    var pairs: std.ArrayList(index.Pair) = .empty;
    defer pairs.deinit(gpa);
    try index.candidatePairsInto(gpa, store, &idx, 0, &pairs);
    asks.clearRetainingCapacity();
    for (pairs.items) |pair| {
        const ra = @backingInt(pair.a) - first;
        const rb = @backingInt(pair.b) - first;
        const a_outer = outer_slot[ra] != not_outer;
        if (a_outer == (outer_slot[rb] != not_outer)) continue;
        const slot, const hole, const hr = if (a_outer) .{ outer_slot[ra], pair.b, rb } else .{ outer_slot[rb], pair.a, ra };
        if (own_slot[hr] != not_outer) continue;
        if (askOf(store, slot, outers[slot], hole, hr)) |ask| try asks.append(gpa, ask);
    }
    try keepInside(gpa, store, outers, &asks);

    const best_slot = try gpa.alloc(u32, n);
    defer gpa.free(best_slot);
    @memset(best_slot, not_outer);
    // Ascending slots, which are ascending rows: a tie keeps the lower one.
    for (asks.items) |ask| {
        const best = &best_slot[ask.row];
        if (best.* != not_outer) assert(best.* < ask.slot);
        if (best.* == not_outer or boxArea(store, outers[ask.slot]) < boxArea(store, outers[best.*])) best.* = ask.slot;
    }
    for (holes, owned) |hole, *o| {
        const hr = @backingInt(hole) - first;
        const slot = if (own_slot[hr] != not_outer) own_slot[hr] else best_slot[hr];
        if (slot == not_outer) return hole;
        o.* = .{ .slot = slot, .hole = hole };
    }
    return null;
}

// ---- private ----

/// Null when the outer's box does not hold the hole's, so it cannot hold it.
fn askOf(store: *const GeometryStore, slot: u32, outer: PolyId, hole: PolyId, row: u32) ?Ask {
    if (!store.polyBbox(outer).contains(store.polyBbox(hole))) return null;
    return .{ .at = store.firstVertex(hole), .slot = slot, .row = row };
}

fn boxArea(store: *const GeometryStore, outer: PolyId) DbuArea {
    return store.polyBbox(outer).area();
}

/// Drops every ask whose point its outer does not hold, and leaves the rest
/// sorted.
fn keepInside(gpa: Allocator, store: *const GeometryStore, outers: []const PolyId, asks: *std.ArrayList(Ask)) Allocator.Error!void {
    std.mem.sortUnstable(Ask, asks.items, {}, Ask.lessThan);
    var sweep: Sweep = .{};
    defer sweep.deinit(gpa);
    var kept: usize = 0;
    var from: usize = 0;
    while (from < asks.items.len) {
        const slot = asks.items[from].slot;
        var to = from + 1;
        while (to < asks.items.len and asks.items[to].slot == slot) to += 1;
        const ring = store.polyVerts(outers[slot]);
        if ((to - from) * ring.xs.len <= scan_max) {
            for (from..to) |i| {
                const ask = asks.items[i];
                asks.items[kept] = ask;
                kept += @intFromBool(ops.pointInRing(ring.xs, ring.ys, ask.at));
            }
        } else {
            try sweep.run(gpa, ring, asks.items[from..to]);
            for (from..to, sweep.answers.items) |i, answer| {
                asks.items[kept] = asks.items[i];
                kept += @intFromBool(answer.on_ring or answer.odd);
            }
        }
        from = to;
    }
    asks.shrinkRetainingCapacity(kept);
}

// ---- tests ----

test "a sweep over a ring answers as a scan of it for each point" {
    // Oracle: reference implementation, `ops.pointInRing`, on closed runs of
    // random steps over a grid of 9 by 9, crossing and touching themselves:
    // every grid point in and one step around it, so most points are level
    // with a vertex or on an edge, and the runs turn upright, level and
    // slanted.
    const gpa = std.testing.allocator;
    var random: std.Random.DefaultPrng = .init(0x5eed);
    const rng = random.random();
    var asks: std.ArrayList(Ask) = .empty;
    defer asks.deinit(gpa);
    for (0..11) |y| for (0..11) |x| {
        const at: Point = .{ .x = @as(Dbu, @intCast(x)) - 1, .y = @as(Dbu, @intCast(y)) - 1 };
        // Some points twice: two holes may start at one.
        for (0..1 + (x + y) % 2) |_| try asks.append(gpa, .{ .at = at, .slot = 0, .row = @intCast(asks.items.len) });
    };
    var sweep: Sweep = .{};
    defer sweep.deinit(gpa);
    var held: usize = 0;
    for (0..4000) |round| {
        var xs: [24]Dbu = undefined;
        var ys: [24]Dbu = undefined;
        const n = rng.intRangeAtMost(usize, 3, xs.len);
        // One run in three has no slanted edge but the one that closes it.
        const turns: u8 = if (round % 3 == 0) 2 else 3;
        var at: Point = .{ .x = 0, .y = 0 };
        for (xs[0..n], ys[0..n]) |*x, *y| {
            const how = rng.uintLessThan(u8, turns);
            if (how != 0) at.x = rng.uintLessThan(u8, 9);
            if (how != 1) at.y = rng.uintLessThan(u8, 9);
            x.* = at.x;
            y.* = at.y;
        }
        const ring: Ring = .{ .xs = xs[0..n], .ys = ys[0..n] };
        try sweep.run(gpa, ring, asks.items);
        for (asks.items, sweep.answers.items) |ask, answer| {
            const want = ops.pointInRing(ring.xs, ring.ys, ask.at);
            errdefer std.debug.print("round {d}: ({d}, {d}) in {any} {any}\n", .{ round, ask.at.x, ask.at.y, ring.xs, ring.ys });
            try std.testing.expectEqual(want, answer.on_ring or answer.odd);
            held += @intFromBool(want);
        }
    }
    try std.testing.expect(held > 100_000);
}

test "placing holes takes edges plus holes, not edges times holes" {
    // Oracle: the bound worked out by hand. A comb with a slanted tip on each
    // tooth, 4 edges a tooth, and as many holes in its spine as it has edges:
    // a line crosses 2 slanted edges at the tips and none in the spine. Each
    // upright edge and each hole walks the tree at most a few times, 12 nodes
    // deep. A scan takes edges times holes, 67 million.
    const gpa = std.testing.allocator;
    const teeth = 2048;
    var xs: std.ArrayList(Dbu) = .empty;
    defer xs.deinit(gpa);
    var ys: std.ArrayList(Dbu) = .empty;
    defer ys.deinit(gpa);
    const width = 40 * teeth;
    try xs.appendSlice(gpa, &.{ 0, width });
    try ys.appendSlice(gpa, &.{ 0, 0 });
    for (0..teeth) |k| {
        // Right to left along the top: a foot, the slanted tip, and down.
        const x: Dbu = width - 40 * @as(Dbu, @intCast(k));
        const base: Dbu = 1000 + 20 * @as(Dbu, @intCast(k));
        try xs.appendSlice(gpa, &.{ x, x - 20, x - 20, x - 40 });
        try ys.appendSlice(gpa, &.{ base + 100, base + 110, 1000, 1000 });
    }
    var asks: std.ArrayList(Ask) = .empty;
    defer asks.deinit(gpa);
    for (0..xs.items.len) |k| {
        const at: Point = .{ .x = @intCast(5 + 9 * k), .y = @intCast(10 + k % 900) };
        try asks.append(gpa, .{ .at = at, .slot = 0, .row = @intCast(k) });
    }
    std.mem.sortUnstable(Ask, asks.items, {}, Ask.lessThan);
    var sweep: Sweep = .{};
    defer sweep.deinit(gpa);
    try sweep.run(gpa, .{ .xs = xs.items, .ys = ys.items }, asks.items);
    for (sweep.answers.items) |answer| try std.testing.expect(answer.odd or answer.on_ring);
    errdefer std.debug.print("{d} steps for {d} edges and {d} holes\n", .{ sweep.steps, xs.items.len, asks.items.len });
    try std.testing.expect(sweep.steps < 64 * (xs.items.len + asks.items.len));
}
