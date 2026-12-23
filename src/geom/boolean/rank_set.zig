//! A set of ranks `0..n` with ordered neighbours: a bitmap whose every 64
//! bits have one bit in the level above, set while any of them is. In: ranks.
//! Out: membership, and the member next below or above a rank, in one word per
//! level (at most six levels, and the first almost always holds the answer).
//!
//! Contents:
//! - `pub const RankSet = struct`, `RankSet.empty`, `RankSet.init(gpa: Allocator, n: usize) Allocator.Error!RankSet`,
//!   `RankSet.deinit`, `RankSet.has(s: *const RankSet, rank: u32) bool`, `RankSet.insert(s: *RankSet, rank: u32) void`,
//!   `RankSet.remove(s: *RankSet, rank: u32) void`, `RankSet.below(s: *const RankSet, rank: u32) ?u32`,
//!   `RankSet.above(s: *const RankSet, rank: u32) ?u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

/// Ranks in `0..n` for the `n` of `init`. Invariant: a bit of level `l + 1`
/// is set exactly while its word of level `l` is not zero.
pub const RankSet = struct {
    /// Every level's words, level 0 first.
    words: []u64,
    /// Level `l` is `words[level[l]..level[l + 1]]`.
    level: [max_levels + 1]u32,
    levels: u8,

    /// `64^6 > 2^32`: a `u32` rank needs no more levels.
    const max_levels = 6;

    pub const empty: RankSet = .{ .words = &.{}, .level = @splat(0), .levels = 0 };

    /// The empty set over `0..n`. `n` fits a `u32`.
    pub fn init(gpa: Allocator, n: usize) Allocator.Error!RankSet {
        assert(n <= std.math.maxInt(u32));
        if (n == 0) return .empty;
        var s: RankSet = .empty;
        var width: usize = n;
        for (0..max_levels) |l| {
            width = (width + 63) / 64;
            s.level[l + 1] = s.level[l] + @as(u32, @intCast(width));
            s.levels += 1;
            if (width == 1) break;
        }
        assert(width == 1);
        s.words = try gpa.alloc(u64, s.level[s.levels]);
        @memset(s.words, 0);
        return s;
    }

    pub fn deinit(s: *RankSet, gpa: Allocator) void {
        gpa.free(s.words);
        s.* = .empty;
    }

    pub fn has(s: *const RankSet, rank: u32) bool {
        return s.words[rank >> 6] & bit(rank) != 0;
    }

    /// Adds `rank`, a member already or not.
    pub fn insert(s: *RankSet, rank: u32) void {
        var i = rank;
        for (s.level[0..s.levels]) |base| {
            const word = &s.words[base + (i >> 6)];
            const was = word.*;
            word.* |= bit(i);
            if (was != 0) return;
            i >>= 6;
        }
    }

    /// Takes the member `rank` out.
    pub fn remove(s: *RankSet, rank: u32) void {
        assert(s.has(rank));
        var i = rank;
        for (s.level[0..s.levels]) |base| {
            const word = &s.words[base + (i >> 6)];
            word.* &= ~bit(i);
            if (word.* != 0) return;
            i >>= 6;
        }
    }

    /// The greatest member less than `rank`.
    pub fn below(s: *const RankSet, rank: u32) ?u32 {
        var i = rank;
        for (0..s.levels) |l| {
            const left = s.words[s.level[l] + (i >> 6)] & (bit(i) - 1);
            if (left != 0) {
                var found = (i & ~@as(u32, 63)) | (63 - @clz(left));
                var down = l;
                while (down > 0) {
                    down -= 1;
                    found = found << 6 | (63 - @clz(s.words[s.level[down] + found]));
                }
                return found;
            }
            i >>= 6;
        }
        return null;
    }

    /// The least member greater than `rank`.
    pub fn above(s: *const RankSet, rank: u32) ?u32 {
        var i = rank;
        for (0..s.levels) |l| {
            const left = s.words[s.level[l] + (i >> 6)] & ~(bit(i) | (bit(i) - 1));
            if (left != 0) {
                var found = (i & ~@as(u32, 63)) | @ctz(left);
                var down = l;
                while (down > 0) {
                    down -= 1;
                    found = found << 6 | @ctz(s.words[s.level[down] + found]);
                }
                return found;
            }
            i >>= 6;
        }
        return null;
    }
};

// ---- private ----

fn bit(rank: u32) u64 {
    return @as(u64, 1) << @truncate(rank);
}

// ---- tests ----

test "a rank set answers as a scanned array of flags" {
    // Oracle: model. A plain array of flags, its neighbours found by a scan,
    // over random insertions and removals; the sizes sit on both sides of one,
    // two and three levels.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    for ([_]u32{ 1, 63, 64, 65, 4096, 4097, 9000 }) |n| {
        var set: RankSet = try .init(gpa, n);
        defer set.deinit(gpa);
        const flags = try gpa.alloc(bool, n);
        defer gpa.free(flags);
        @memset(flags, false);
        for (0..600) |_| {
            const r = random.uintLessThan(u32, n);
            if (flags[r]) set.remove(r) else set.insert(r);
            flags[r] = !flags[r];
            const q = random.uintLessThan(u32, n);
            try std.testing.expectEqual(flags[q], set.has(q));
            const low: ?u32 = if (std.mem.lastIndexOfScalar(bool, flags[0..q], true)) |i| @intCast(i) else null;
            const high: ?u32 = if (std.mem.indexOfScalar(bool, flags[q + 1 ..], true)) |i| @intCast(q + 1 + i) else null;
            try std.testing.expectEqual(low, set.below(q));
            try std.testing.expectEqual(high, set.above(q));
        }
    }
}
