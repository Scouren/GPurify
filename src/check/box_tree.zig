//! Boxes bounded as a tree, so that a query reads the boxes near it and not
//! all of them. In: boxes sorted by `xlo` and a query box. Out: the indices
//! of those a predicate keeps, ascending.
//!
//! Two trees answer. One is over the boxes as sorted: it parts them by `x`
//! alone, so a query tests its whole column of the layout, whatever it
//! hits. The other is over an order by place, near boxes together, whose
//! cost does not grow with the layout; it finds the indices out of order,
//! so a query it answers holds and sorts them, and past `held` of them the
//! first tree is asked instead.
//!
//! Contents:
//! - `pub const held: usize`, `pub const few: usize`
//! - `pub const Tree = struct`, `deinit`, `build(t: *Tree, gpa: Allocator, boxes: []const Bbox, order: ?[]const u32) Allocator.Error!void`
//! - `pub fn placesInto(gpa: Allocator, boxes: []const Bbox, out: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn Lookup(comptime keep: fn (Bbox, Bbox) bool) type`: `init(boxes, by_xlo, by_place, places, q)`, `next() ?u32`, `tested() u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;

/// A query with more hits than this is answered by the tree over `xlo`.
/// Measured on li1, gate and nsd shapes of a sky130 block, 6,000 to 245,000
/// boxes, ReleaseFast: by place is the faster at every count tried, to 170
/// hits, by 1.2 times (nsd, 1 hit) to 5.4 (li1, 245,000 boxes). A query that
/// passes the count has asked by place in vain, which adds a quarter to two
/// thirds to its walk whatever the count, so what bounds it is the room for
/// the hits: 64 are four cache lines.
pub const held = 64;

/// Under this many boxes the tree over `xlo` answers alone: a column of
/// them is a leaf or two.
pub const few = 64;

/// The bounds of a list of boxes, level by level from the leaves: node `i`
/// of level 0 bounds boxes `[leaf * i ..][0..leaf]` (fewer at the end), node
/// `i` of level `l > 0` bounds nodes `2i` and `2i + 1` of level `l - 1`; the
/// last level is one node.
pub const Tree = struct {
    nodes: std.ArrayList(Bbox) = .empty,
    /// Where level `l` starts in `nodes`; `level_start[levels]` is its length.
    level_start: [max_levels + 1]u32 = @splat(0),
    /// 0 exactly when there is no box.
    levels: u8 = 0,

    pub fn deinit(t: *Tree, gpa: Allocator) void {
        t.nodes.deinit(gpa);
    }

    /// Refills from `boxes`, taken in `order` where given.
    pub fn build(t: *Tree, gpa: Allocator, boxes: []const Bbox, order: ?[]const u32) Allocator.Error!void {
        const len = if (order) |o| o.len else boxes.len;
        // Level sizes: ceil(n / leaf) leaves, then halving up to one root.
        t.levels = 0;
        var count: u32 = @intCast(std.math.divCeil(usize, len, leaf) catch unreachable);
        var total: u32 = 0;
        while (count > 0) : (t.levels += 1) {
            assert(t.levels < max_levels);
            t.level_start[t.levels] = total;
            total += count;
            count = if (count == 1) 0 else std.math.divCeil(u32, count, 2) catch unreachable;
        }
        t.level_start[t.levels] = total;
        try t.nodes.resize(gpa, total);
        if (t.levels == 0) return;
        for (t.nodes.items[0..t.level_start[1]], 0..) |*node, i| {
            var box = Bbox.empty;
            for (leaf * i..@min(leaf * (i + 1), len)) |k| box = box.merge(boxes[if (order) |o| o[k] else k]);
            node.* = box;
        }
        for (1..t.levels) |l| {
            const below = t.nodes.items[t.level_start[l - 1]..t.level_start[l]];
            for (t.nodes.items[t.level_start[l]..t.level_start[l + 1]], 0..) |*node, i| {
                node.* = if (2 * i + 1 < below.len) below[2 * i].merge(below[2 * i + 1]) else below[2 * i];
            }
        }
        assert(t.level_start[t.levels] - t.level_start[t.levels - 1] == 1);
    }
};

/// Boxes per leaf: a leaf is scanned whole once its box meets a query, so a
/// few cache lines' worth.
const leaf = 8;

/// `ceil(maxInt(u32) / leaf)` leaves halve to one in at most this many levels.
const max_levels = 32;

/// What `placesInto` parts boxes along: twice the centre, and the size.
const Axis = enum { x, y, width, height };

/// The indices of `boxes` into `out` (cleared and refilled), each once, in
/// an order by place: every node of the tree built over it holds boxes
/// parted from its sibling's along one axis at their median, the axis they
/// spread furthest along. Their sizes count as axes too, so a rail as long
/// as the layout is parted from the cuts on it before it widens their nodes.
pub fn placesInto(gpa: Allocator, boxes: []const Bbox, out: *std.ArrayList(u32)) Allocator.Error!void {
    assert(boxes.len <= std.math.maxInt(u32));
    try out.resize(gpa, boxes.len);
    for (out.items, 0..) |*row, i| row.* = @intCast(i);
    part(boxes, out.items);
}

/// One query's hits: the indices of `boxes`, ascending, whose box
/// `keep(box, q)` holds for. `keep` must hold for a box whenever it holds
/// for a box inside it, so a node whose box fails holds no box that passes.
pub fn Lookup(comptime keep: fn (Bbox, Bbox) bool) type {
    return struct {
        walk: Walk(keep),
        /// How many hits were found by place, or null: `walk` finds them.
        near: ?u8 = null,
        at: u8 = 0,
        hits: [held]u32 = undefined,
        /// Boxes tested by place, nodes and boxes.
        spent: u64 = 0,

        const Self = @This();

        /// `by_xlo` is the tree over `boxes`, `by_place` the one over them
        /// in the order `places` (both empty: none).
        pub fn init(boxes: []const Bbox, by_xlo: *const Tree, by_place: *const Tree, places: []const u32, q: Bbox) Self {
            var l: Self = .{ .walk = .init(boxes, by_xlo, null, q) };
            if (places.len == 0) return l;
            assert(places.len == boxes.len);
            var found: Walk(keep) = .init(boxes, by_place, places, q);
            var count: u8 = 0;
            while (found.next()) |i| {
                if (count == held) {
                    l.spent = found.tested;
                    return l;
                }
                // Inserted in place: few, and mostly in order.
                var k = count;
                while (k > 0 and l.hits[k - 1] > i) : (k -= 1) l.hits[k] = l.hits[k - 1];
                l.hits[k] = i;
                count += 1;
            }
            l.spent = found.tested;
            l.near = count;
            return l;
        }

        pub fn next(l: *Self) ?u32 {
            const count = l.near orelse return l.walk.next();
            if (l.at == count) return null;
            l.at += 1;
            return l.hits[l.at - 1];
        }

        /// Boxes compared with the query so far: the lookup's cost.
        pub fn tested(l: *const Self) u64 {
            return l.spent + l.walk.tested;
        }
    };
}

// ---- private ----

fn key(b: Bbox, axis: Axis) i64 {
    return switch (axis) {
        .x => b.xlo + b.xhi,
        .y => b.ylo + b.yhi,
        .width => b.xhi - b.xlo,
        .height => b.yhi - b.ylo,
    };
}

/// Orders `rows` as the subtree over them wants. Recurses once a level of
/// the tree, so at most `max_levels` deep.
fn part(boxes: []const Bbox, rows: []u32) void {
    if (rows.len <= leaf) return;
    // The left child's boxes: its leaves are full and a power of two.
    var half: usize = leaf;
    while (2 * half < rows.len) half *= 2;
    var lo: [4]i64 = @splat(std.math.maxInt(i64));
    var hi: [4]i64 = @splat(std.math.minInt(i64));
    for (rows) |row| for (std.enums.values(Axis), &lo, &hi) |axis, *l, *h| {
        const k = key(boxes[row], axis);
        l.* = @min(l.*, k);
        h.* = @max(h.*, k);
    };
    var longest: Axis = .x;
    for (std.enums.values(Axis), lo, hi) |axis, l, h| {
        const at = @backingInt(longest);
        if (h - l > hi[at] - lo[at]) longest = axis;
    }
    select(boxes, rows, half, longest);
    part(boxes, rows[0..half]);
    part(boxes, rows[half..]);
}

/// Reorders `rows` so that none of the first `count` has a greater key than
/// any after them: Hoare's selection, parting by less, equal and greater.
fn select(boxes: []const Bbox, rows: []u32, count: usize, axis: Axis) void {
    assert(0 < count and count < rows.len);
    var lo: usize = 0;
    var hi: usize = rows.len;
    // Each round drops the pivot at least, and half the rows as a rule.
    for (0..rows.len) |_| {
        const ends = [3]i64{ key(boxes[rows[lo]], axis), key(boxes[rows[lo + (hi - lo) / 2]], axis), key(boxes[rows[hi - 1]], axis) };
        const pivot = @max(@min(ends[0], ends[1]), @min(@max(ends[0], ends[1]), ends[2]));
        var less = lo;
        var more = hi;
        var at = lo;
        while (at < more) switch (std.math.order(key(boxes[rows[at]], axis), pivot)) {
            .lt => {
                std.mem.swap(u32, &rows[less], &rows[at]);
                less += 1;
                at += 1;
            },
            .eq => at += 1,
            .gt => {
                more -= 1;
                std.mem.swap(u32, &rows[more], &rows[at]);
            },
        };
        assert(less < more);
        if (count < less) {
            hi = less;
        } else if (count > more) {
            lo = more;
        } else return;
    } else unreachable;
}

/// A walk of `tree` in the order it was built in, yielding the index of each
/// box `keep(box, q)` holds for.
fn Walk(comptime keep: fn (Bbox, Bbox) bool) type {
    return struct {
        boxes: []const Bbox,
        tree: *const Tree,
        order: ?[]const u32,
        q: Bbox,
        /// The next node to test, or `done`.
        level: u8,
        node: u32,
        /// The leaf being scanned.
        at: u32 = 0,
        end: u32 = 0,
        /// Boxes compared with `q` so far, nodes and boxes.
        tested: u64 = 0,

        const Self = @This();
        const done = std.math.maxInt(u8);

        fn init(boxes: []const Bbox, tree: *const Tree, order: ?[]const u32, q: Bbox) Self {
            return .{ .boxes = boxes, .tree = tree, .order = order, .q = q, .level = if (tree.levels == 0) done else tree.levels - 1, .node = 0 };
        }

        fn next(w: *Self) ?u32 {
            const t = w.tree;
            while (true) {
                // Each node and box is tested at most once.
                assert(w.tested <= t.nodes.items.len + w.boxes.len);
                while (w.at < w.end) {
                    const i = if (w.order) |o| o[w.at] else w.at;
                    w.at += 1;
                    w.tested += 1;
                    if (keep(w.boxes[i], w.q)) return i;
                }
                if (w.level == done) return null;
                w.tested += 1;
                if (!keep(t.nodes.items[t.level_start[w.level] + w.node], w.q)) {
                    w.advance();
                } else if (w.level > 0) {
                    w.level -= 1;
                    w.node *= 2;
                } else {
                    w.at = w.node * leaf;
                    w.end = @intCast(@min(@as(usize, w.at) + leaf, w.boxes.len));
                    w.advance();
                }
            }
        }

        /// To the node after the current one's subtree in walk order: its
        /// right sibling, else its nearest ancestor's.
        fn advance(w: *Self) void {
            const t = w.tree;
            while (w.level + 1 < t.levels) {
                const count = t.level_start[w.level + 1] - t.level_start[w.level];
                if (w.node % 2 == 0 and w.node + 1 < count) {
                    w.node += 1;
                    return;
                }
                w.node /= 2;
                w.level += 1;
            }
            w.level = done;
        }
    };
}
