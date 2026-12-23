//! A fill size's sites and the ones an obstacle blocks, tile by tile. In:
//! the die, one size, the line's space and stagger, and the obstacles (each
//! a rectangle list and the clearance a site keeps from it). Out: the
//! lattice and one blocked bit per site.
//!
//! Sites are `size` squares at a pitch of `size + space` from the die's
//! lower-left corner, row `k` shifted right by `k·stagger` mod the pitch,
//! each wholly inside the die. A site is blocked when it overlaps, with
//! positive area, an obstacle rectangle grown by its clearance on every
//! side (square, so a corner keeps the clearance diagonally too): the
//! union of the grown rectangles, so it does not depend on how a layer was
//! cut into rectangles.
//!
//! The lattice is cut into square tiles of `edge` sites a side. Each
//! obstacle is listed in every tile its grown rectangle can reach (the
//! tile's halo is the clearance), and each tile sets only its own sites'
//! bits, which sit in words no other tile writes (`edge` is a multiple of
//! 8, so a tile is a whole number of 64-bit words). Tiles run on `threads`
//! workers, any order: the bits are the same for every edge and every
//! thread count.
//!
//! Contents:
//! - `pub const Lattice = struct`, `Lattice.of`, `Lattice.offset`, `Lattice.site`
//! - `pub const Keep = struct { rects, clear }`, `pub const Buckets = struct`, `Buckets.of`, `Buckets.deinit`
//! - `pub const Tiling = struct`, `Tiling.deinit`, `Tiling.blocked`, `Tiling.take`, `pub const max_sites`, `pub const Error`
//! - `pub fn tilingInto(gpa: Allocator, lattice: Lattice, edge: u32, out: *Tiling) Error!void`
//! - `pub fn bucketsInto(gpa: Allocator, t: *const Tiling, keeps: []const Keep, out: *Buckets) Allocator.Error!void`
//! - `pub fn block(t: *Tiling, keeps: []const Keep, buckets: *const Buckets, threads: u16) void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const grow = @import("near.zig").grow;
const max_workers = @import("../schedule.zig").max_workers;

/// One size's sites over the die (module doc); `cols` is the longest
/// row's count, so a row that starts farther right holds one fewer.
pub const Lattice = struct {
    x0: Dbu,
    y0: Dbu,
    /// The die's right edge: no site passes it.
    xhi: Dbu,
    size: Dbu,
    pitch: Dbu,
    stagger: Dbu,
    cols: u32,
    rows: u32,

    /// The lattice of `size` squares `space` apart over `die`.
    pub fn of(die: Bbox, size: Dbu, space: Dbu, stagger: Dbu) Lattice {
        assert(size > 0 and space > 0);
        assert(stagger >= 0 and stagger < size + space);
        const pitch = size + space;
        return .{ .x0 = die.xlo, .y0 = die.ylo, .xhi = die.xhi, .size = size, .pitch = pitch, .stagger = stagger, .cols = count(die.xhi - die.xlo, size, pitch), .rows = count(die.yhi - die.ylo, size, pitch) };
    }

    /// Row `iy`'s shift right: `iy·stagger` mod the pitch.
    pub fn offset(l: Lattice, iy: u32) Dbu {
        return @intCast(@mod(@as(i128, iy) * l.stagger, l.pitch));
    }

    /// Site (`ix`, `iy`), or null where the row's shift takes it past the die.
    pub fn site(l: Lattice, ix: u32, iy: u32) ?Bbox {
        assert(ix < l.cols and iy < l.rows);
        const x = l.x0 + l.offset(iy) + @as(Dbu, ix) * l.pitch;
        const y = l.y0 + @as(Dbu, iy) * l.pitch;
        if (x + l.size > l.xhi) return null;
        return .{ .xlo = x, .ylo = y, .xhi = x + l.size, .yhi = y + l.size };
    }
};

/// Obstacle rectangles and the clearance a site keeps from each.
pub const Keep = struct { rects: []const Bbox, clear: Dbu };

/// Per tile, the obstacles whose grown rectangle can reach its sites, as
/// (keep, rectangle) pairs: tile `t` owns `items[start[t]..start[t + 1]]`.
pub const Buckets = struct {
    start: []u32 = &.{},
    items: [][2]u32 = &.{},

    /// Tile `t`'s pairs.
    pub fn of(b: *const Buckets, t: u32) []const [2]u32 {
        return b.items[b.start[t]..b.start[t + 1]];
    }

    pub fn deinit(b: *Buckets, gpa: Allocator) void {
        gpa.free(b.start);
        gpa.free(b.items);
        b.* = .{};
    }
};

/// The lattice cut into `across` by `up` tiles of `edge` sites a side,
/// and one bit per site, tile by tile: `blocked` reads it.
pub const Tiling = struct {
    lattice: Lattice,
    edge: u32,
    across: u32,
    up: u32,
    bits: std.DynamicBitSetUnmanaged = .{},

    pub fn deinit(t: *Tiling, gpa: Allocator) void {
        t.bits.deinit(gpa);
    }

    /// Whether site (`ix`, `iy`) is blocked.
    pub fn blocked(t: *const Tiling, ix: u32, iy: u32) bool {
        return t.bits.isSet(t.bit(ix, iy));
    }

    /// Blocks site (`ix`, `iy`): a square is on it.
    pub fn take(t: *Tiling, ix: u32, iy: u32) void {
        t.bits.set(t.bit(ix, iy));
    }

    // ---- private ----

    /// The tile that holds site (`ix`, `iy`).
    fn tileOf(t: *const Tiling, ix: u32, iy: u32) u32 {
        return (iy / t.edge) * t.across + ix / t.edge;
    }

    fn bit(t: *const Tiling, ix: u32, iy: u32) usize {
        assert(ix < t.lattice.cols and iy < t.lattice.rows);
        const tile: usize = t.tileOf(ix, iy);
        const local: usize = @as(usize, iy % t.edge) * t.edge + ix % t.edge;
        return tile * @as(usize, t.edge) * t.edge + local;
    }
};

/// The most sites one size may have: a bit each, 256 MiB.
pub const max_sites: u64 = 1 << 31;

/// `TooManySites`: the die over a size's pitch passes `max_sites`.
pub const Error = error{TooManySites} || Allocator.Error;

/// The tiles of one `block` call, taken by workers one at a time.
const Job = struct {
    t: *Tiling,
    keeps: []const Keep,
    buckets: *const Buckets,
    tiles: usize,
    next: std.atomic.Value(usize) = .init(0),

    fn work(job: *Job) void {
        for (0..job.tiles) |_| {
            const tile = job.next.fetchAdd(1, .monotonic);
            if (tile >= job.tiles) break;
            job.one(@intCast(tile));
        }
    }

    /// Tile `tile`'s sites within each of its obstacles' grown rectangles.
    fn one(job: *Job, tile: u32) void {
        const t = job.t;
        const l = t.lattice;
        const ty0 = (tile / t.across) * t.edge;
        const tx0 = (tile % t.across) * t.edge;
        const rows_end = @min(ty0 + t.edge, l.rows);
        const cols_end = @min(tx0 + t.edge, l.cols);
        for (job.buckets.of(tile)) |pair| {
            const k = job.keeps[pair[0]];
            const g = grow(k.rects[pair[1]], k.clear);
            const ys = hit(g.ylo, g.yhi, l.y0, l.size, l.pitch, l.rows);
            var iy: u32 = @intCast(@max(ys[0], ty0));
            while (iy < @min(ys[1], rows_end)) : (iy += 1) {
                const xs = hit(g.xlo, g.xhi, l.x0 + l.offset(iy), l.size, l.pitch, l.cols);
                var ix: u32 = @intCast(@max(xs[0], tx0));
                while (ix < @min(xs[1], cols_end)) : (ix += 1) t.bits.set(t.bit(ix, iy));
            }
        }
    }
};

/// `lattice` cut into tiles of `edge` sites a side (a multiple of 8), every
/// bit clear.
pub fn tilingInto(gpa: Allocator, lattice: Lattice, edge: u32, out: *Tiling) Error!void {
    assert(edge >= 8 and edge % 8 == 0);
    const across = std.math.divCeil(u32, @max(lattice.cols, 1), edge) catch unreachable;
    const up = std.math.divCeil(u32, @max(lattice.rows, 1), edge) catch unreachable;
    const bits = @as(u64, across) * up * edge * edge;
    if (bits > max_sites) return error.TooManySites;
    out.* = .{ .lattice = lattice, .edge = edge, .across = across, .up = up };
    out.bits = try .initEmpty(gpa, @intCast(bits));
    assert(out.bits.bit_length % 64 == 0);
}

/// Each obstacle of `keeps` listed in every tile of `t` its rectangle,
/// grown by its clearance, can reach: the rows it spans, and the columns
/// it spans under any row's shift.
pub fn bucketsInto(gpa: Allocator, t: *const Tiling, keeps: []const Keep, out: *Buckets) Allocator.Error!void {
    assert(keeps.len < std.math.maxInt(u32));
    const tiles = @as(usize, t.across) * t.up;
    const start = try gpa.alloc(u32, tiles + 1);
    errdefer gpa.free(start);
    @memset(start, 0);
    for (keeps) |k| for (k.rects) |r| {
        const span = tileSpan(t, grow(r, k.clear)) orelse continue;
        for (span[0][0]..span[0][1]) |ty| for (span[1][0]..span[1][1]) |tx| {
            start[ty * t.across + tx] += 1;
        };
    };
    var sum: u32 = 0;
    for (start) |*s| {
        const n = s.*;
        s.* = sum;
        sum += n;
    }
    const items = try gpa.alloc([2]u32, sum);
    errdefer gpa.free(items);
    const cursor = try gpa.dupe(u32, start[0..tiles]);
    defer gpa.free(cursor);
    for (keeps, 0..) |k, ki| for (k.rects, 0..) |r, ri| {
        const span = tileSpan(t, grow(r, k.clear)) orelse continue;
        for (span[0][0]..span[0][1]) |ty| for (span[1][0]..span[1][1]) |tx| {
            const tile = ty * t.across + tx;
            items[cursor[tile]] = .{ @intCast(ki), @intCast(ri) };
            cursor[tile] += 1;
        };
    };
    out.* = .{ .start = start, .items = items };
    assert(out.start[tiles] == out.items.len);
}

/// Sets the bit of every site of `t` an obstacle of `keeps` blocks, tile
/// by tile on `threads` workers.
pub fn block(t: *Tiling, keeps: []const Keep, buckets: *const Buckets, threads: u16) void {
    const tiles = @as(usize, t.across) * t.up;
    assert(buckets.start.len == tiles + 1);
    var job: Job = .{ .t = t, .keeps = keeps, .buckets = buckets, .tiles = tiles };
    const w: u16 = @intCast(@min(@max(threads, 1), max_workers, tiles));
    var pool: [max_workers]std.Thread = undefined;
    var spawned: usize = 0;
    if (!builtin.single_threaded) for (pool[0 .. w - 1]) |*th| {
        th.* = std.Thread.spawn(.{}, Job.work, .{&job}) catch break;
        spawned += 1;
    };
    job.work();
    for (pool[0..spawned]) |th| th.join();
    assert(job.next.load(.monotonic) >= tiles);
}

// ---- private ----

/// The indices `i` in `0..n` whose span `origin + i·stride .. + side`
/// overlaps `lo..hi` with positive length, as `[first, end)`.
fn hit(lo: i64, hi: i64, origin: i64, side: i64, stride: i64, n: i64) [2]i64 {
    const first = std.math.clamp(@divFloor(lo - origin - side, stride) + 1, 0, n);
    const last = @min(@divFloor(hi - origin - 1, stride), n - 1);
    return .{ first, @max(last + 1, first) };
}

/// The tiles (rows, then columns, each `[first, end)`) whose sites `g`
/// can overlap under any row's shift; null when none.
fn tileSpan(t: *const Tiling, g: Bbox) ?[2][2]u32 {
    const l = t.lattice;
    if (l.rows == 0 or l.cols == 0) return null;
    const ys = hit(g.ylo, g.yhi, l.y0, l.size, l.pitch, l.rows);
    // A shift is less than the pitch: one pitch more to the left covers it.
    const xs = hit(g.xlo - l.pitch, g.xhi, l.x0, l.size, l.pitch, l.cols);
    if (ys[0] >= ys[1] or xs[0] >= xs[1]) return null;
    return .{ .{ @intCast(@divFloor(ys[0], t.edge)), @intCast(@divFloor(ys[1] - 1, t.edge) + 1) }, .{ @intCast(@divFloor(xs[0], t.edge)), @intCast(@divFloor(xs[1] - 1, t.edge) + 1) } };
}

fn count(span: Dbu, size: Dbu, pitch: Dbu) u32 {
    return if (span < size) 0 else @intCast(@divTrunc(span - size, pitch) + 1);
}

// ---- tests ----

test "a staggered row's sites start the stagger times the row on, modulo the pitch" {
    // Oracle: hand-derived. Pitch 30 (size 10, space 20), stagger 12: rows
    // start at 0, 12, 24, 36 mod 30 = 6; a 100-wide die holds 4 sites in
    // the first row (0, 30, 60, 90) and 3 in the row starting at 24
    // (24, 54, 84, the next past 100).
    const l: Lattice = .of(.{ .xlo = 0, .ylo = 0, .xhi = 100, .yhi = 100 }, 10, 20, 12);
    try std.testing.expectEqual(@as(u32, 4), l.cols);
    try std.testing.expectEqualSlices(Dbu, &.{ 0, 12, 24, 6 }, &.{ l.offset(0), l.offset(1), l.offset(2), l.offset(3) });
    try std.testing.expectEqual(@as(?Bbox, .{ .xlo = 84, .ylo = 60, .xhi = 94, .yhi = 70 }), l.site(2, 2));
    try std.testing.expectEqual(@as(?Bbox, null), l.site(3, 2));
}
