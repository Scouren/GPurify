//! Counter-based random numbers for the random walk: Philox4x32-10 (Salmon,
//! Moraes, Dror and Shaw, "Parallel random numbers: as easy as 1, 2, 3", SC
//! 2011; the Random123 reference). In: a 128-bit counter and a 64-bit key.
//! Out: four independent 32-bit words. A walk's numbers are a pure function
//! of (seed, net, walk index, step), so which thread runs a walk, and in
//! which order, cannot change a bit of it. Integer only, no state, no
//! pointers: the same body runs in a row kernel.
//!
//! Contents:
//! - `pub const Key = [2]u32`, `pub const Counter = [4]u32`
//! - `pub fn block(counter: Counter, key: Key) [4]u32`: one Philox4x32-10 block
//! - `pub fn keyOf(seed: u64, net: u32) Key`: the key of one net's walks
//! - `pub fn unit(word: u32) f64`: a word as a uniform in the open interval (0, 1)

const std = @import("std");
const assert = std.debug.assert;

/// The 64-bit key: one per (seed, net).
pub const Key = [2]u32;

/// The 128-bit counter: walk index, step, purpose, spare.
pub const Counter = [4]u32;

/// Philox4x32's round multipliers and Weyl key increments (Random123).
const m0: u32 = 0xD251_1F53;
const m1: u32 = 0xCD9E_8D57;
const w0: u32 = 0x9E37_79B9;
const w1: u32 = 0xBB67_AE85;
const rounds = 10;

/// One Philox4x32-10 block: ten rounds, the key bumped by the Weyl
/// increments between rounds.
pub fn block(counter: Counter, key: Key) [4]u32 {
    var c = counter;
    var k = key;
    for (0..rounds) |r| {
        if (r > 0) {
            k[0] +%= w0;
            k[1] +%= w1;
        }
        const p0 = @as(u64, m0) * c[0];
        const p1 = @as(u64, m1) * c[2];
        const hi0: u32 = @truncate(p0 >> 32);
        const lo0: u32 = @truncate(p0);
        const hi1: u32 = @truncate(p1 >> 32);
        const lo1: u32 = @truncate(p1);
        c = .{ hi1 ^ c[1] ^ k[0], lo1, hi0 ^ c[3] ^ k[1], lo0 };
    }
    return c;
}

/// The key of `net`'s walks under `seed`: the seed's halves, the net mixed
/// into each through a Philox block so neighbouring nets get unrelated keys.
pub fn keyOf(seed: u64, net: u32) Key {
    const lo: u32 = @truncate(seed);
    const hi: u32 = @truncate(seed >> 32);
    const mixed = block(.{ net, 0x6672_7721, lo, hi }, .{ hi, lo });
    const key: Key = .{ mixed[0], mixed[1] };
    assert(key.len == 2);
    return key;
}

/// `word` as `(word + 1/2) / 2³²`: a uniform in the open interval (0, 1),
/// never 0 or 1, so a logarithm or a division by it is always finite.
pub fn unit(word: u32) f64 {
    const u = (@as(f64, @floatFromInt(word)) + 0.5) * (1.0 / 4294967296.0);
    assert(u > 0.0);
    assert(u < 1.0);
    return u;
}

// ---- tests ----

test "Philox4x32-10 reproduces the Random123 known-answer vectors" {
    // Oracle: the published known-answer tests of Random123's
    // kat_vectors (philox4x32 10): zero counter and key, all-ones, and the
    // digits of pi. An implementation that matches all three is the
    // generator, not a lookalike.
    try std.testing.expectEqual([4]u32{ 0x6627e8d5, 0xe169c58d, 0xbc57ac4c, 0x9b00dbd8 }, block(.{ 0, 0, 0, 0 }, .{ 0, 0 }));
    const ones = std.math.maxInt(u32);
    try std.testing.expectEqual([4]u32{ 0x408f276d, 0x41c83b0e, 0xa20bc7c6, 0x6d5451fd }, block(.{ ones, ones, ones, ones }, .{ ones, ones }));
    try std.testing.expectEqual(
        [4]u32{ 0xd16cfe09, 0x94fdcceb, 0x5001e420, 0x24126ea1 },
        block(.{ 0x243f6a88, 0x85a308d3, 0x13198a2e, 0x03707344 }, .{ 0xa4093822, 0x299f31d0 }),
    );
}

test "the uniforms of many counters have the moments of U(0,1)" {
    // Oracle: a law. For n independent U(0,1) the mean is 1/2 with standard
    // error 1/sqrt(12 n) and the second moment 1/3 with standard error
    // sqrt(4/45 n); both are held to 6 standard errors (false alarm under
    // 2e-9 each). Open interval: no word maps to 0 or 1.
    const n = 1 << 16;
    var sum: f64 = 0.0;
    var sum2: f64 = 0.0;
    const key = keyOf(12345, 7);
    for (0..n / 4) |i| {
        for (block(.{ @intCast(i), 3, 0, 0 }, key)) |word| {
            const u = unit(word);
            sum += u;
            sum2 += u * u;
        }
    }
    const nf: f64 = n;
    try std.testing.expect(@abs(sum / nf - 0.5) < 6.0 / @sqrt(12.0 * nf));
    try std.testing.expect(@abs(sum2 / nf - 1.0 / 3.0) < 6.0 * @sqrt(4.0 / (45.0 * nf)));
    try std.testing.expect(unit(0) > 0.0);
    try std.testing.expect(unit(std.math.maxInt(u32)) < 1.0);
}
