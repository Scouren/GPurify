//! The test runner of every suite: Zig's own (`zig_test_runner.zig`, which
//! build.zig copies beside this file with its allocator's stack traces off),
//! over one shard of the tests. `GPURIFY_TEST_SHARD=k/n` in the environment
//! keeps the tests whose index is k modulo n, so build.zig runs one binary n
//! times at once and every test runs in exactly one of them; without it the
//! binary runs them all.
//!
//! Contents: `std_options`, `main`, `fuzz`: what Zig asks of a runner.

const std = @import("std");
const builtin = @import("builtin");
const zig_runner = @import("zig_test_runner.zig");

pub const std_options = zig_runner.std_options;
pub const fuzz = zig_runner.fuzz;

pub fn main(init: std.process.Init.Minimal) void {
    if (init.environ.getPosix("GPURIFY_TEST_SHARD")) |text| {
        builtin.test_functions = shardOf(text) catch std.debug.panic("GPURIFY_TEST_SHARD={s}: wanted k/n, k < n", .{text});
    }
    zig_runner.main(init);
}

// ---- private ----

/// The tests of shard `text`, `k/n`.
fn shardOf(text: []const u8) ![]const std.lang.TestFn {
    const at = std.mem.findScalar(u8, text, '/') orelse return error.InvalidShard;
    const k = try std.fmt.parseInt(usize, text[0..at], 10);
    const n = try std.fmt.parseInt(usize, text[at + 1 ..], 10);
    if (k >= n) return error.InvalidShard;
    const all = builtin.test_functions;
    var kept: std.ArrayList(std.lang.TestFn) = .empty;
    for (all, 0..) |t, i| if (i % n == k) try kept.append(std.heap.page_allocator, t);
    std.debug.assert(kept.items.len == all.len / n + @intFromBool(k < all.len % n));
    return kept.items;
}
