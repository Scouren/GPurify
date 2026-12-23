//! The boolean sweep for rectilinear operands. In: two flat ring tables,
//! every edge horizontal or vertical. Out: the rings of `op(a, b)`, outers
//! counter-clockwise and holes clockwise, in the connected corner model
//! (`boolean.unionInto`).
//!
//! A line sweeps over the distinct x. The cut under it is the y at which an
//! operand's winding changes, each with the two windings above it. A vertical
//! edge changes the windings over its own span only, so a step visits the
//! part of the cut its edges span and no more; where the result changes there
//! is a piece of vertical boundary. A horizontal piece is never stored: it
//! links the vertical it starts at to the vertical it ends at, so the rings
//! are read off the verticals.
//!
//! Contents:
//! - `pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const flat = @import("../flat_rings.zig");
const Rings = flat.Rings;
const Op = flat.Op;
const RankSet = @import("rank_set.zig").RankSet;

/// No vertical.
const none: u32 = std.math.maxInt(u32);

/// One end of a vertical edge: at `x`, from `y` upwards, the winding of
/// `operand` grows by one (`up`) or drops by one. Coordinates are ranks in
/// the axes. Ascending as an integer is ascending by `(x, y)`.
const Event = packed struct(u64) {
    up: bool,
    operand: u1,
    y: u31,
    x: u31,

    fn lessThan(_: void, a: Event, b: Event) bool {
        return @as(u64, @bitCast(a)) < @as(u64, @bitCast(b));
    }
};

/// One y of the cut, by its rank.
const Level = struct {
    /// Each operand's winding from this y up to the next one of the cut.
    wind: [2]i32,
    /// The vertical at the left end of the boundary running along this y;
    /// no meaning while none does.
    link: u32,

    comptime {
        assert(@sizeOf(Level) == 12);
    }
};

/// One vertical boundary piece as walked, interior on its left, and the
/// vertical the walk reaches after it. Coordinates are ranks.
const Vertical = struct {
    x: u32,
    from: u32,
    to: u32,
    next: u32 = none,

    comptime {
        assert(@sizeOf(Vertical) == 16);
    }
};

/// Whether the result covers the two sides of the sweep line.
const Sides = struct {
    left: bool,
    right: bool,

    fn boundary(s: Sides) bool {
        return s.left != s.right;
    }
};

/// The vertical edges of one operand in ring order, each `{ x, from y, to y }`.
const Verticals = struct {
    rings: *const Rings,
    ring: usize = 0,
    /// The next edge's first vertex, within the ring.
    at: usize = 0,

    fn next(it: *Verticals) ?[3]i64 {
        const xs = it.rings.xs.items;
        const ys = it.rings.ys.items;
        while (it.ring < it.rings.count()) : (it.ring += 1) {
            const lo, const hi = it.rings.range(it.ring);
            while (lo + it.at < hi) {
                const i = lo + it.at;
                const j = if (i + 1 < hi) i + 1 else lo;
                it.at += 1;
                if (xs[i] == xs[j]) return .{ xs[i], ys[i], ys[j] };
            }
            it.at = 0;
        }
        return null;
    }
};

const Sweep = struct {
    /// The distinct x and y of the vertical edges, ascending.
    xs: std.ArrayList(i64) = .empty,
    ys: std.ArrayList(i64) = .empty,
    events: std.ArrayList(Event) = .empty,
    /// The y of the cut, and the state of each: by y rank.
    active: RankSet = .empty,
    cut: []Level = &.{},
    /// Ascending by `(x, lower y)`.
    verticals: std.ArrayList(Vertical) = .empty,
    /// Twice the result's area, in a Debug build.
    area2: i128 = 0,
    /// The covered length of the sweep line, in a Debug build.
    covered: i128 = 0,
    /// Levels of the cut looked at, in a test build: the bound's count.
    visited: if (builtin.is_test) u64 else void = if (builtin.is_test) 0 else {},

    fn deinit(s: *Sweep, gpa: Allocator) void {
        s.xs.deinit(gpa);
        s.ys.deinit(gpa);
        s.verticals.deinit(gpa);
        s.dropCut(gpa);
    }

    /// Frees what only the sweep reads.
    fn dropCut(s: *Sweep, gpa: Allocator) void {
        s.events.clearAndFree(gpa);
        s.active.deinit(gpa);
        gpa.free(s.cut);
        s.cut = &.{};
    }
};

/// The rings of `op(a, b)` into `out` (cleared and refilled), each starting
/// at its leftmost, then lowest vertical, in the order of those.
///
/// Work: `O(n log n + k)` for `n` edges and the `k` places where a vertical
/// edge crosses a y of the cut, a horizontal edge of either operand. Memory:
/// `O(n)`, whatever `k` is. Each operand has under `2^31` vertical edges,
/// both together under `2^31` distinct x and y.
pub fn combineInto(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, out: *Rings) Allocator.Error!void {
    var s: Sweep = .{};
    defer s.deinit(gpa);
    try run(gpa, a, b, op, &s, out);
}

// ---- private ----

fn run(gpa: Allocator, a: *const Rings, b: *const Rings, op: Op, s: *Sweep, out: *Rings) Allocator.Error!void {
    try eventsInto(gpa, .{ a, b }, s);
    s.active = try .init(gpa, s.ys.items.len);
    s.cut = try gpa.alloc(Level, s.ys.items.len);
    switch (op) {
        inline else => |known| try sweep(gpa, s, known),
    }
    s.dropCut(gpa);
    try ringsInto(gpa, s, out);
    if (builtin.mode == .debug) assert(ringsArea2(out) == s.area2);
}

/// Both axes and the sorted events of every vertical edge.
fn eventsInto(gpa: Allocator, operands: [2]*const Rings, s: *Sweep) Allocator.Error!void {
    var edges: usize = 0;
    for (operands) |rings| {
        var it: Verticals = .{ .rings = rings };
        while (it.next()) |_| edges += 1;
    }
    try s.xs.ensureTotalCapacityPrecise(gpa, edges);
    try s.ys.ensureTotalCapacityPrecise(gpa, 2 * edges);
    for (operands) |rings| {
        var it: Verticals = .{ .rings = rings };
        while (it.next()) |e| {
            s.xs.appendAssumeCapacity(e[0]);
            s.ys.appendSliceAssumeCapacity(e[1..3]);
        }
    }
    try distinct(gpa, &s.xs);
    try distinct(gpa, &s.ys);
    assert(s.xs.items.len <= std.math.maxInt(u31) and s.ys.items.len <= std.math.maxInt(u31));

    try s.events.ensureTotalCapacityPrecise(gpa, 2 * edges);
    for (operands, 0..) |rings, operand| {
        var it: Verticals = .{ .rings = rings };
        while (it.next()) |e| {
            const x = rankOf(s.xs.items, e[0]);
            // Material is on the left of the walk: an upward edge takes one
            // from the winding on its right, over the span between its ends.
            s.events.appendAssumeCapacity(.{ .x = x, .y = rankOf(s.ys.items, e[1]), .operand = @intCast(operand), .up = false });
            s.events.appendAssumeCapacity(.{ .x = x, .y = rankOf(s.ys.items, e[2]), .operand = @intCast(operand), .up = true });
        }
    }
    std.mem.sortUnstable(Event, s.events.items, {}, Event.lessThan);
}

/// Sorts `list`, drops its repeats and gives back the space they took.
fn distinct(gpa: Allocator, list: *std.ArrayList(i64)) Allocator.Error!void {
    std.mem.sortUnstable(i64, list.items, {}, std.sort.asc(i64));
    var kept: usize = 0;
    for (list.items) |v| {
        if (kept > 0 and list.items[kept - 1] == v) continue;
        list.items[kept] = v;
        kept += 1;
    }
    list.shrinkRetainingCapacity(kept);
    const exact = try gpa.dupe(i64, list.items);
    list.deinit(gpa);
    list.* = .fromOwnedSlice(exact);
}

/// The rank of `v`, which is in `axis`.
fn rankOf(axis: []const i64, v: i64) u31 {
    const rank = std.sort.lowerBound(i64, axis, v, struct {
        fn order(want: i64, have: i64) std.math.Order {
            return std.math.order(want, have);
        }
    }.order);
    assert(axis[rank] == v);
    return @intCast(rank);
}

/// Every step of the sweep line, left to right, into `s.verticals`.
fn sweep(gpa: Allocator, s: *Sweep, comptime op: Op) Allocator.Error!void {
    const events = s.events.items;
    var at: usize = 0;
    while (at < events.len) {
        const x = events[at].x;
        if (builtin.mode == .debug and x > 0) s.area2 += 2 * s.covered * (s.xs.items[x] - s.xs.items[x - 1]);
        while (at < events.len and events[at].x == x) at = try span(gpa, s, op, at);
    }
    // Every edge takes back at one end what it adds at the other.
    assert(s.covered == 0);
    assert(s.ys.items.len == 0 or !s.active.has(0) and s.active.above(0) == null);
}

/// One maximal stretch of the sweep line where a winding changes, from the
/// event `first` up; returns the first event past it. The cut there is
/// rewritten to the windings right of the line, and each vertical boundary
/// piece on it is appended and linked.
fn span(gpa: Allocator, s: *Sweep, comptime op: Op, first: usize) Allocator.Error!usize {
    const events = s.events.items;
    const x = events[first].x;
    var at = first;
    var y: u32 = events[first].y;
    // The windings just below `y`, left and right of the line.
    var left: [2]i32 = if (s.active.below(y)) |b| s.cut[b].wind else .{ 0, 0 };
    var right = left;
    var below: Sides = .{ .left = covers(op, left), .right = covers(op, right) };
    // Right minus left, here and up to the next event.
    var change: [2]i32 = .{ 0, 0 };
    var open: u32 = none;
    while (true) {
        if (builtin.is_test) s.visited += 1;
        const in_cut = s.active.has(y);
        if (in_cut) left = s.cut[y].wind;
        while (at < events.len and events[at].x == x and events[at].y == y) : (at += 1) {
            change[events[at].operand] += if (events[at].up) 1 else -1;
        }
        const was = right;
        right = .{ left[0] + change[0], left[1] + change[1] };
        const above: Sides = .{ .left = covers(op, left), .right = covers(op, right) };
        if (!std.meta.eql(above, below)) open = try corner(gpa, s, x, y, below, above, open);
        if (!std.mem.eql(i32, &right, &was)) {
            if (!in_cut) s.active.insert(y);
            s.cut[y].wind = right;
        } else if (in_cut) {
            s.active.remove(y);
        }
        if (change[0] == 0 and change[1] == 0) break;
        // A winding is still changed, so an event that ends it lies ahead.
        assert(at < events.len and events[at].x == x);
        const next = @min(s.active.above(y) orelse none, events[at].y);
        if (builtin.mode == .debug) {
            const gained = @as(i32, @intFromBool(above.right)) - @intFromBool(above.left);
            s.covered += gained * @as(i128, s.ys.items[next] - s.ys.items[y]);
        }
        below = above;
        y = next;
    }
    assert(open == none);
    return at;
}

fn covers(comptime op: Op, wind: [2]i32) bool {
    return op.apply(wind[0] != 0, wind[1] != 0);
}

/// The boundary at `(x, y)`, where the sides `below` and `above` differ:
/// ends the vertical `open` arriving from below (`none` when none does),
/// starts the one leaving upwards, and links the horizontals that end and
/// start here. Returns the vertical now open, or `none`.
fn corner(gpa: Allocator, s: *Sweep, x: u32, y: u32, below: Sides, above: Sides, open: u32) Allocator.Error!u32 {
    assert((open != none) == below.boundary());
    assert(below.left != above.left or below.right != above.right);
    if (below.boundary()) {
        const v = &s.verticals.items[open];
        // Material on the left runs up, on the right down.
        if (below.left) v.to = y else v.from = y;
    }
    const started: u32 = if (above.boundary()) @intCast(s.verticals.items.len) else none;
    if (above.boundary()) try s.verticals.append(gpa, .{ .x = x, .from = y, .to = y });
    // Neither side has a vertical: both horizontals are one, passing through.
    if (open == none and started == none) return none;

    // Which vertical each horizontal turns into. Two verticals meet here only
    // at a pinch, two quadrants of material touching at the corner. The walk
    // takes the right turn: it stays with the material across the corner and
    // keeps the two empty quadrants apart.
    const pinch = open != none and started != none;
    const only = if (open != none) open else started;
    const from_left = if (!pinch) only else if (below.left) started else open;
    const from_right = if (!pinch) only else if (below.left) open else started;
    if (below.left != above.left) {
        const v = s.verticals.items;
        const far = s.cut[y].link;
        // Material above runs right, to here; material below runs left.
        const tail, const head = if (above.left) .{ far, from_left } else .{ from_left, far };
        assert(v[tail].next == none);
        v[tail].next = head;
    }
    if (below.right != above.right) s.cut[y].link = from_right;
    return started;
}

/// Follows `next` from each vertical not yet on a ring, into `out` (cleared
/// and refilled). `next` is a permutation, so every walk closes; its cycles
/// are the boundaries a figure has against each empty component: its outer
/// ring, or a hole.
fn ringsInto(gpa: Allocator, s: *Sweep, out: *Rings) Allocator.Error!void {
    const verticals = s.verticals.items;
    try out.reset(gpa);
    try out.xs.ensureTotalCapacityPrecise(gpa, 2 * verticals.len);
    try out.ys.ensureTotalCapacityPrecise(gpa, 2 * verticals.len);
    for (0..verticals.len) |seed| {
        // A walked vertical has its `next` taken.
        if (verticals[seed].next == none) continue;
        var cur = seed;
        while (true) {
            const v = verticals[cur];
            assert(v.next != none and v.from != v.to);
            verticals[cur].next = none;
            const x = s.xs.items[v.x];
            out.xs.appendSliceAssumeCapacity(&.{ x, x });
            out.ys.appendSliceAssumeCapacity(&.{ s.ys.items[v.from], s.ys.items[v.to] });
            if (v.next == seed) break;
            cur = v.next;
        }
        try out.closeRing(gpa);
    }
    // A vertical on no ring is area missing from the result.
    assert(out.xs.items.len == 2 * verticals.len);
}

fn ringsArea2(r: *const Rings) i128 {
    var total: i128 = 0;
    for (0..r.count()) |k| {
        const lo, const hi = r.range(k);
        for (lo..hi) |i| {
            const j = if (i + 1 == hi) lo else i + 1;
            total += @as(i128, r.xs.items[i]) * r.ys.items[j] - @as(i128, r.xs.items[j]) * r.ys.items[i];
        }
    }
    return total;
}

// ---- tests ----

fn pushRect(gpa: Allocator, r: *Rings, x0: i64, y0: i64, x1: i64, y1: i64) Allocator.Error!void {
    if (r.start.items.len == 0) try r.reset(gpa);
    try r.xs.appendSlice(gpa, &.{ x0, x1, x1, x0 });
    try r.ys.appendSlice(gpa, &.{ y0, y0, y1, y1 });
    try r.closeRing(gpa);
}

fn visits(a: *const Rings, b: *const Rings, op: Op) !u64 {
    const gpa = std.testing.allocator;
    var s: Sweep = .{};
    defer s.deinit(gpa);
    var out: Rings = .{};
    defer out.deinit(gpa);
    try run(gpa, a, b, op, &s, &out);
    return s.visited;
}

test "the sweep looks at each edge's own span of the cut and nothing else" {
    // Oracle: a count by hand. `side x side` separate cells, operand `a`
    // drawing a square in each and `b` a bar crossing its left and right edge
    // at mid height. Each of the four distinct x of a cell column has two
    // ends per cell (8 a cell), and each of the square's two verticals meets
    // the bar's two horizontals once (4 a cell): 12 levels a cell, however
    // many cells there are. A sweep that reads its whole cut at every step
    // looks at a number growing with `side^2 * side`.
    const gpa = std.testing.allocator;
    for ([_]usize{ 4, 16, 64 }) |side| {
        var a: Rings = .{};
        defer a.deinit(gpa);
        var b: Rings = .{};
        defer b.deinit(gpa);
        for (0..side) |i| for (0..side) |j| {
            // Each cell column has its own y, so no two cells share a level.
            const x: i64 = @intCast(i * 100);
            const y: i64 = @intCast(j * 100 + i);
            try pushRect(gpa, &a, x + 10, y, x + 50, y + 30);
            try pushRect(gpa, &b, x, y + 10, x + 60, y + 20);
        };
        for ([_]Op{ .unite, .intersect, .subtract }) |op| {
            try std.testing.expectEqual(@as(u64, 12 * side * side), try visits(&a, &b, op));
        }
    }
}
