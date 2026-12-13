//! Exact decimals for the translated deck: a number written as GPurify
//! reads it, the grid a precision gives, and whether a length or an area
//! lies on that grid. Nothing rounds: a value off the grid is refused by
//! the caller (E3806). Cites docs/src/reference/deck/README.md (The grid).
//!
//! Contents:
//! - `pub fn text(arena: Allocator, d: Dec) Allocator.Error![]const u8`
//! - `pub fn gridOf(precision: Dec) ?Dec`
//! - `pub fn onGrid(d: Dec, precision: Dec, power: u2) bool`
//! - `pub fn negated(d: Dec) Dec`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dec = @import("../../deck/units.zig").Dec;

/// `d` in plain decimal notation, as `0.045`, `-12` or `500`.
pub fn text(arena: Allocator, d: Dec) Allocator.Error![]const u8 {
    const digits = try std.fmt.allocPrint(arena, "{d}", .{@abs(d.m)});
    const sign: []const u8 = if (d.m < 0) "-" else "";
    if (d.e >= 0) {
        const zeros = try arena.alloc(u8, if (d.m == 0) 0 else @intCast(d.e));
        @memset(zeros, '0');
        return std.fmt.allocPrint(arena, "{s}{s}{s}", .{ sign, digits, zeros });
    }
    const frac: usize = @intCast(-@as(i64, d.e));
    const padded = if (digits.len > frac) digits else blk: {
        const p = try arena.alloc(u8, frac + 1);
        @memset(p, '0');
        @memcpy(p[p.len - digits.len ..], digits);
        break :blk p;
    };
    const point = padded.len - frac;
    assert(point >= 1);
    var frac_part = padded[point..];
    while (frac_part.len > 0 and frac_part[frac_part.len - 1] == '0') frac_part = frac_part[0 .. frac_part.len - 1];
    if (frac_part.len == 0) return std.fmt.allocPrint(arena, "{s}{s}", .{ sign, padded[0..point] });
    return std.fmt.allocPrint(arena, "{s}{s}.{s}", .{ sign, padded[0..point], frac_part });
}

/// One database unit in micrometres, `1 / precision`, when that is a
/// finite decimal: `precision` a whole number of the form 2^a·5^b.
pub fn gridOf(precision: Dec) ?Dec {
    const whole = precision.integer() orelse return null;
    if (whole <= 0) return null;
    var rest = whole;
    var twos: u32 = 0;
    var fives: u32 = 0;
    while (@rem(rest, 2) == 0 and twos < 128) : (twos += 1) rest = @divExact(rest, 2);
    while (@rem(rest, 5) == 0 and fives < 64) : (fives += 1) rest = @divExact(rest, 5);
    if (rest != 1) return null;
    const k = @max(twos, fives);
    const two_part = std.math.powi(i128, 2, k - twos) catch return null;
    const five_part = std.math.powi(i128, 5, k - fives) catch return null;
    const m = std.math.mul(i128, two_part, five_part) catch return null;
    const g: Dec = .{ .m = m, .e = -@as(i32, @intCast(k)) };
    assert(g.m > 0);
    return g;
}

/// Whether `d` (micrometres to the `power`) is a whole number of database
/// units to that power, at `precision` units per micrometre.
pub fn onGrid(d: Dec, precision: Dec, power: u2) bool {
    assert(power >= 1);
    const p = precision.integer() orelse return false;
    assert(p > 0);
    var m = d.m;
    for (0..power) |_| m = std.math.mul(i128, m, p) catch return false;
    return (Dec{ .m = m, .e = d.e }).integer() != null;
}

/// `-d`.
pub fn negated(d: Dec) Dec {
    return .{ .m = -d.m, .e = d.e };
}

// ---- tests ----

test "decimals print plainly, a precision gives its grid, and the grid test is exact" {
    // Oracle: hand-derived. 45e-3 is 0.045; 1/2000 = 0.0005 and 1/1000 =
    // 0.001; 3000 has a factor 3, so no finite grid; 0.0025 µm at 2000 per
    // µm is 5 units, 0.00025 is half a unit; 0.01 µm² is 40000 units².
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("0.045", try text(a, .{ .m = 45, .e = -3 }));
    try std.testing.expectEqualStrings("-12", try text(a, .{ .m = -12, .e = 0 }));
    try std.testing.expectEqualStrings("500", try text(a, .{ .m = 5, .e = 2 }));
    try std.testing.expectEqualStrings("0.1", try text(a, .{ .m = 100, .e = -3 }));
    try std.testing.expectEqualStrings("0", try text(a, .{ .m = 0, .e = -2 }));
    const g = gridOf(.{ .m = 2000, .e = 0 }).?;
    try std.testing.expectEqualStrings("0.0005", try text(a, g));
    try std.testing.expectEqualStrings("0.001", try text(a, gridOf(.{ .m = 1, .e = 3 }).?));
    try std.testing.expectEqual(null, gridOf(.{ .m = 3000, .e = 0 }));
    try std.testing.expect(onGrid(.{ .m = 25, .e = -4 }, .{ .m = 2000, .e = 0 }, 1));
    try std.testing.expect(!onGrid(.{ .m = 25, .e = -5 }, .{ .m = 2000, .e = 0 }, 1));
    try std.testing.expect(onGrid(.{ .m = 1, .e = -2 }, .{ .m = 2000, .e = 0 }, 2));
}
