//! Rectangles by place: which of a growing set of tagged rectangles a small
//! box overlaps, for what the tiles' bits (sites.zig) cannot answer because
//! it changes as squares are taken, or is asked of a box off the lattice.
//! In: rectangles as they come. Out: the indices of those a box overlaps.
//!
//! A hash grid: each rectangle listed in every cell it overlaps.
//!
//! Contents:
//! - `pub const Near = struct`, `Near.of(die: Bbox, side: Dbu) Near`, `Near.add`, `Near.remove`, `Near.within`
//! - `pub fn overlaps(a: Bbox, b: Bbox) bool`, `pub fn grow(r: Bbox, by: Dbu) Bbox`
//! - `pub fn apart(a: Bbox, b: Bbox, space: Dbu) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;

pub const Near = struct {
    cell: Dbu,
    boxes: std.ArrayList(Bbox) = .empty,
    tags: std.ArrayList(u32) = .empty,
    cells: std.AutoHashMapUnmanaged([2]Dbu, std.ArrayList(u32)) = .empty,
    /// `within`'s result.
    hits: std.ArrayList(u32) = .empty,

    /// A grid for asking with boxes about `side` wide over `die`.
    pub fn of(die: Bbox, side: Dbu) Near {
        assert(side > 0);
        const longest = @max(die.xhi - die.xlo, die.yhi - die.ylo);
        return .{ .cell = @max(side, @divFloor(longest, max_cells) + 1) };
    }

    /// Adds `b`; its index is the count before.
    pub fn add(n: *Near, gpa: Allocator, b: Bbox, tag: u32) Allocator.Error!void {
        const at: u32 = @intCast(n.boxes.items.len);
        try n.boxes.append(gpa, b);
        try n.tags.append(gpa, tag);
        if (b.xlo >= b.xhi or b.ylo >= b.yhi) return;
        var y = @divFloor(b.ylo, n.cell);
        while (y <= @divFloor(b.yhi - 1, n.cell)) : (y += 1) {
            var x = @divFloor(b.xlo, n.cell);
            while (x <= @divFloor(b.xhi - 1, n.cell)) : (x += 1) {
                const slot = try n.cells.getOrPutValue(gpa, .{ x, y }, .empty);
                try slot.value_ptr.append(gpa, at);
            }
        }
    }

    /// Takes out rectangle `at`: `within` finds it no more, and its box is
    /// `Bbox.empty` until `boxes` gets it back.
    pub fn remove(n: *Near, at: u32) void {
        assert(!n.boxes.items[at].isEmpty());
        n.boxes.items[at] = .empty;
    }

    /// The indices of the rectangles sharing area with `b`, ascending,
    /// each once; valid until the next call.
    pub fn within(n: *Near, gpa: Allocator, b: Bbox) Allocator.Error![]const u32 {
        assert(b.xlo < b.xhi and b.ylo < b.yhi);
        n.hits.clearRetainingCapacity();
        var y = @divFloor(b.ylo, n.cell);
        while (y <= @divFloor(b.yhi - 1, n.cell)) : (y += 1) {
            var x = @divFloor(b.xlo, n.cell);
            while (x <= @divFloor(b.xhi - 1, n.cell)) : (x += 1) {
                const list = n.cells.get(.{ x, y }) orelse continue;
                for (list.items) |i| if (overlaps(n.boxes.items[i], b)) try n.hits.append(gpa, i);
            }
        }
        std.mem.sort(u32, n.hits.items, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (n.hits.items) |i| if (kept == 0 or n.hits.items[kept - 1] != i) {
            n.hits.items[kept] = i;
            kept += 1;
        };
        n.hits.shrinkRetainingCapacity(kept);
        return n.hits.items;
    }
};

/// The most cells along the longer side of a die, so a plate as large as
/// the die is listed in at most the square of this.
const max_cells = 1024;

/// Whether the two share area.
pub fn overlaps(a: Bbox, b: Bbox) bool {
    return a.xlo < b.xhi and b.xlo < a.xhi and a.ylo < b.yhi and b.ylo < a.yhi;
}

pub fn grow(r: Bbox, by: Dbu) Bbox {
    return .{ .xlo = r.xlo - by, .ylo = r.ylo - by, .xhi = r.xhi + by, .yhi = r.yhi + by };
}

/// Whether the two lie at least `space` apart, corners measured straight
/// (Euclidean), as the deck's `space` rules measure them.
pub fn apart(a: Bbox, b: Bbox, space: Dbu) bool {
    const dx: i128 = @max(a.xlo - b.xhi, b.xlo - a.xhi, 0);
    const dy: i128 = @max(a.ylo - b.yhi, b.ylo - a.yhi, 0);
    return dx * dx + dy * dy >= @as(i128, space) * space;
}

// ---- tests ----

test "the grid finds what a scan of every rectangle finds" {
    // Oracle: reference implementation, a scan over all of them, on random
    // rectangles from slivers to plates across many cells, some taken out.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng: std.Random.DefaultPrng = .init(7);
    const r = rng.random();
    var n: Near = .of(.{ .xlo = -500, .ylo = -500, .xhi = 500, .yhi = 500 }, 20);
    for (0..300) |i| {
        const x = r.intRangeAtMost(Dbu, -500, 480);
        const y = r.intRangeAtMost(Dbu, -500, 480);
        const most: Dbu = if (i % 10 == 0) 400 else 30;
        try n.add(a, .{ .xlo = x, .ylo = y, .xhi = x + r.intRangeAtMost(Dbu, 1, most), .yhi = y + r.intRangeAtMost(Dbu, 1, most) }, 0);
        if (i % 7 == 6) n.remove(@intCast(i - 3));
        const qx = r.intRangeAtMost(Dbu, -520, 500);
        const qy = r.intRangeAtMost(Dbu, -520, 500);
        const q: Bbox = .{ .xlo = qx, .ylo = qy, .xhi = qx + r.intRangeAtMost(Dbu, 1, 60), .yhi = qy + r.intRangeAtMost(Dbu, 1, 60) };
        var want: std.ArrayList(u32) = .empty;
        for (n.boxes.items, 0..) |b, k| if (b.intersection(q)) |c| if (c.xhi > c.xlo and c.yhi > c.ylo) try want.append(a, @intCast(k));
        try std.testing.expectEqualSlices(u32, want.items, try n.within(a, q));
    }
}
