//! Boundary pieces walked into rings. In: directed segments that meet only at
//! their ends, the material on the left of each. Out: closed rings, outers
//! counter-clockwise and holes clockwise, in the connected corner model
//! (`boolean.unionInto`). Ported from crates/geom/src/boolean/octilinear.rs.
//!
//! Contents:
//! - `pub const Piece = struct { from: P, to: P }`
//! - `pub fn link(gpa: Allocator, pieces: []const Piece, lines: []const i64, out: *Rings) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ops = @import("../ops.zig");
const Rings = @import("../flat_rings.zig").Rings;
const P = @import("../leaves.zig").P;

/// One boundary segment of the result, its material on the left.
pub const Piece = struct {
    from: P,
    to: P,

    /// Whether `o` runs the same way: parallel, not opposite; exact at any angle.
    fn sameWay(p: Piece, o: Piece) bool {
        const ax: i128 = p.to[0] - p.from[0];
        const ay: i128 = p.to[1] - p.from[1];
        const bx: i128 = o.to[0] - o.from[0];
        const by: i128 = o.to[1] - o.from[1];
        return ax * by == ay * bx and ax * bx + ay * by > 0;
    }
};

/// One ray out of a boundary point: its direction, whether it leaves the
/// point, and its piece.
const Ray = struct {
    dir: [2]i64,
    out: bool,
    piece: u32,

    fn lessThan(_: void, a: Ray, b: Ray) bool {
        return ops.angleCmp(a.dir, b.dir) == .lt;
    }
};

/// Walks boundary pieces into rings, flat into `out` (cleared and refilled).
/// Where several pieces arrive at a point, each continues along the
/// departure next counter-clockwise from the way it came in, across the
/// empty sector to its right: every empty sector stays apart and the
/// material sectors join, the connected corner model at any angle. A run of
/// collinear pieces through a point no other piece visits is one edge. A ring
/// starts at the first end of its first piece; `lines`, ascending, are the x
/// at which the pieces count as cut for that, empty for none.
pub fn link(gpa: Allocator, pieces: []const Piece, lines: []const i64, out: *Rings) Allocator.Error!void {
    const count = pieces.len;
    const by_head = try gpa.alloc(u32, count);
    defer gpa.free(by_head);
    const by_tail = try gpa.alloc(u32, count);
    defer gpa.free(by_tail);
    for (by_head, by_tail, 0..) |*h, *t, i| {
        h.* = @intCast(i);
        t.* = @intCast(i);
    }
    std.mem.sortUnstable(u32, by_head, pieces, struct {
        fn lessThan(p: []const Piece, a: u32, b: u32) bool {
            return std.mem.order(i64, &p[a].from, &p[b].from) == .lt;
        }
    }.lessThan);
    std.mem.sortUnstable(u32, by_tail, pieces, struct {
        fn lessThan(p: []const Piece, a: u32, b: u32) bool {
            return std.mem.order(i64, &p[a].to, &p[b].to) == .lt;
        }
    }.lessThan);
    const next = try gpa.alloc(u32, count);
    defer gpa.free(next);
    @memset(next, std.math.maxInt(u32));
    // Whether a piece's tail is reached by no other piece.
    const alone = try gpa.alloc(bool, count);
    defer gpa.free(alone);
    @memset(alone, true);
    var rays: std.ArrayList(Ray) = .empty;
    defer rays.deinit(gpa);

    var h: usize = 0;
    var t: usize = 0;
    while (t < count) {
        const point = pieces[by_tail[t]].to;
        var t_end = t;
        while (t_end < count and std.mem.eql(i64, &pieces[by_tail[t_end]].to, &point)) t_end += 1;
        var h_end = h;
        while (h_end < count and std.mem.eql(i64, &pieces[by_head[h_end]].from, &point)) h_end += 1;
        // A dropped piece would trace a ring of the wrong area.
        assert(h_end - h == t_end - t);
        if (t_end - t == 1) {
            next[by_tail[t]] = by_head[h];
        } else {
            rays.clearRetainingCapacity();
            for (by_tail[t..t_end]) |s| {
                const p = pieces[s];
                try rays.append(gpa, .{ .dir = .{ p.from[0] - p.to[0], p.from[1] - p.to[1] }, .out = false, .piece = s });
                alone[s] = false;
            }
            for (by_head[h..h_end]) |s| {
                const p = pieces[s];
                try rays.append(gpa, .{ .dir = .{ p.to[0] - p.from[0], p.to[1] - p.from[1] }, .out = true, .piece = s });
            }
            std.mem.sort(Ray, rays.items, {}, Ray.lessThan);
            for (rays.items, 0..) |r, k| {
                if (r.out) continue;
                const following = rays.items[(k + 1) % rays.items.len];
                // A region's boundary alternates in and out round a point.
                assert(following.out);
                next[r.piece] = following.piece;
            }
        }
        h = h_end;
        t = t_end;
    }

    try out.reset(gpa);
    const used = try gpa.alloc(bool, count);
    defer gpa.free(used);
    @memset(used, false);
    var cycle: std.ArrayList(u32) = .empty;
    defer cycle.deinit(gpa);
    for (0..count) |seed| {
        if (used[seed]) continue;
        cycle.clearRetainingCapacity();
        var cur = seed;
        while (true) {
            used[cur] = true;
            try cycle.append(gpa, @intCast(cur));
            cur = next[cur];
            if (cur == seed) break;
            // `next` is a permutation.
            assert(!used[cur]);
        }
        const c = cycle.items;
        // A line of `lines` inside the first piece parts it there, and only
        // its left end is a vertex of the part the walk starts with.
        const first = @intFromBool(pieces[seed].from[0] > pieces[seed].to[0] and anyBetween(lines, pieces[seed].to[0], pieces[seed].from[0]));
        for (0..c.len) |i| {
            const k = (i + first) % c.len;
            const s = c[k];
            const before = c[(k + c.len - 1) % c.len];
            if (alone[before] and pieces[before].sameWay(pieces[s])) continue;
            try out.push(gpa, pieces[s].from[0], pieces[s].from[1]);
        }
        try out.closeRing(gpa);
    }
}

// ---- private ----

/// Whether some value of the ascending `lines` lies strictly between two.
fn anyBetween(lines: []const i64, lo: i64, hi: i64) bool {
    const at = std.sort.partitionPoint(i64, lines, lo, struct {
        fn upTo(least: i64, line: i64) bool {
            return line <= least;
        }
    }.upTo);
    return at < lines.len and lines[at] < hi;
}
