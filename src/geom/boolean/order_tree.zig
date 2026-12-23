//! An ordered list of rows with a search by position: a treap over row ids,
//! its links in columns. In: where a row goes, as the row before it. Out: a
//! row's neighbours in one read, and the last row a test holds for in
//! `O(log n)` expected steps. The priorities are a hash of the row, so the
//! same calls build the same tree.
//!
//! Contents:
//! - `pub const none: u32`
//! - `pub const OrderTree = struct`, `OrderTree.init(gpa: Allocator, rows: usize) Allocator.Error!OrderTree`,
//!   `OrderTree.deinit`, `OrderTree.insertAfter(t: *OrderTree, before: u32, row: u32) void`,
//!   `OrderTree.removeAfter(t: *OrderTree, before: u32, row: u32) void`, `OrderTree.after(t: *const OrderTree, row: u32) u32`,
//!   `OrderTree.last(t: *const OrderTree, context: anytype) u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// No row.
pub const none: u32 = std.math.maxInt(u32);

/// Rows `0..n` of `init`, each in the list or not.
pub const OrderTree = struct {
    links: []Links,
    root: u32 = none,
    first: u32 = none,

    pub fn init(gpa: Allocator, rows: usize) Allocator.Error!OrderTree {
        assert(rows < none);
        const links = try gpa.alloc(Links, rows);
        @memset(links, .{});
        return .{ .links = links };
    }

    pub fn deinit(t: *OrderTree, gpa: Allocator) void {
        gpa.free(t.links);
        t.* = undefined;
    }

    /// Puts `row`, not in the list, right after `before`, which is, or
    /// first for `none`.
    pub fn insertAfter(t: *OrderTree, before: u32, row: u32) void {
        const l = t.links;
        assert(before != row);
        const next = t.after(before);
        l[row] = .{ .next = next };
        if (before == none) t.first = row else l[before].next = row;
        // The free place between two neighbours: right of the lower one, or
        // left of the upper one, whichever has no child there.
        if (t.root == none) {
            t.root = row;
        } else if (before != none and l[before].high == none) {
            l[before].high = row;
            l[row].up = before;
        } else {
            assert(l[next].low == none);
            l[next].low = row;
            l[row].up = next;
        }
        while (l[row].up != none and priority(l[row].up) < priority(row)) t.rotateUp(row);
    }

    /// Takes `row` out of the list; `before` is the row before it, or `none`.
    pub fn removeAfter(t: *OrderTree, before: u32, row: u32) void {
        const l = t.links;
        assert(t.after(before) == row);
        while (l[row].low != none and l[row].high != none) {
            t.rotateUp(if (priority(l[row].low) > priority(l[row].high)) l[row].low else l[row].high);
        }
        const child = if (l[row].low != none) l[row].low else l[row].high;
        t.hang(l[row].up, row, child);
        if (before == none) t.first = l[row].next else l[before].next = l[row].next;
        l[row] = .{};
    }

    /// The row after `row`, the first for `none`; `none` past the last.
    pub fn after(t: *const OrderTree, row: u32) u32 {
        return if (row == none) t.first else t.links[row].next;
    }

    /// The last row `context.under(row)` holds for, or `none`. It holds for
    /// a run of rows from the first and for none after.
    pub fn last(t: *const OrderTree, context: anytype) u32 {
        var found = none;
        var at = t.root;
        while (at != none) {
            if (context.under(at)) {
                found = at;
                at = t.links[at].high;
            } else at = t.links[at].low;
        }
        return found;
    }

    /// Makes `child` (or `none`) the child of `up` that `was` is, or the root.
    fn hang(t: *OrderTree, up: u32, was: u32, child: u32) void {
        const l = t.links;
        if (up == none) {
            t.root = child;
        } else if (l[up].low == was) {
            l[up].low = child;
        } else {
            assert(l[up].high == was);
            l[up].high = child;
        }
        if (child != none) l[child].up = up;
    }

    /// Exchanges `row` and the row above it, keeping the order.
    fn rotateUp(t: *OrderTree, row: u32) void {
        const l = t.links;
        const up = l[row].up;
        t.hang(l[up].up, up, row);
        const moved = if (l[up].low == row) l[row].high else l[row].low;
        if (l[up].low == row) {
            l[up].low = moved;
            l[row].high = up;
        } else {
            l[up].high = moved;
            l[row].low = up;
        }
        if (moved != none) l[moved].up = up;
        l[up].up = row;
    }
};

/// One row's links; the four are read together on every step of a search or
/// a rotation.
const Links = struct {
    low: u32 = none,
    high: u32 = none,
    up: u32 = none,
    /// The next row of the list.
    next: u32 = none,

    comptime {
        assert(@sizeOf(Links) == 16);
    }
};

// ---- private ----

/// Fibonacci hashing: distinct for distinct rows, spread for neighbours.
fn priority(row: u32) u32 {
    const mixed = (row ^ (row >> 15)) *% 0x9E37_79B1;
    return (mixed ^ (mixed >> 14)) *% 0x85EB_CA77;
}

// ---- tests ----

test "an order tree answers as a scanned list" {
    // Oracle: model. A plain array holding the rows in order, searched by a
    // scan, over random insertions and removals; the height bound is the
    // treap's expected `O(log n)` with room to spare.
    const gpa = std.testing.allocator;
    const rows = 300;
    var tree: OrderTree = try .init(gpa, rows);
    defer tree.deinit(gpa);
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for (0..4000) |_| {
        const row = random.uintLessThan(u32, rows);
        if (std.mem.indexOfScalar(u32, list.items, row)) |i| {
            tree.removeAfter(if (i > 0) list.items[i - 1] else none, row);
            _ = list.orderedRemove(i);
        } else {
            const i = random.uintAtMost(usize, list.items.len);
            tree.insertAfter(if (i > 0) list.items[i - 1] else none, row);
            try list.insert(gpa, i, row);
        }
        var at = tree.after(none);
        for (list.items) |want| {
            try std.testing.expectEqual(want, at);
            at = tree.after(at);
        }
        try std.testing.expectEqual(none, at);
        const cut = random.uintAtMost(usize, list.items.len);
        const Context = struct {
            list: []const u32,
            cut: usize,
            steps: *u32,
            fn under(c: @This(), r: u32) bool {
                c.steps.* += 1;
                return std.mem.indexOfScalar(u32, c.list, r).? < c.cut;
            }
        };
        var steps: u32 = 0;
        try std.testing.expectEqual(if (cut > 0) list.items[cut - 1] else none, tree.last(Context{ .list = list.items, .cut = cut, .steps = &steps }));
        try std.testing.expect(steps <= 40);
    }
}
