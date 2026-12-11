//! OASIS wire primitives: bytes at a cursor → the values SEMI P39 encodes:
//! unsigned and signed integers of any length (§7.2, §7.3), the eight real
//! forms (§7.3), the three string kinds (§7.4), 1-, 2-, 3- and g-deltas
//! (§7.5) and the six point-list types (§7.7). Every value is read exactly
//! or refused: an integer past 64 bits or past its field is
//! `ValueOutOfRange`, a coordinate past ±`max_coord` is
//! `CoordinateOutOfRange`, never a wrap. A refusal names the record being
//! read and its offset (`Cursor.fail`).
//!
//! Contents:
//! - `pub const max_coord`, `pub const StringKind = enum { a, b, n }`
//! - `pub const Cursor`, `Cursor.fail(c: *const Cursor, err: Error) Error`,
//!   `Cursor.byte(c: *Cursor) Error!u8`, `Cursor.uint(c: *Cursor) Error!u64`,
//!   `Cursor.narrow(c: *const Cursor, comptime T: type, v: u64) Error!T`,
//!   `Cursor.sint(c: *Cursor) Error!i64`, `Cursor.length(c: *Cursor) Error!i64`,
//!   `Cursor.coord(c: *const Cursor, v: i64, bound: i64) Error!i64`, `Cursor.add(c: *const Cursor, a: i64, b: i64) Error!i64`,
//!   `Cursor.real(c: *Cursor) Error!f64`, `Cursor.realOf(c: *Cursor, form: u64) Error!f64`,
//!   `Cursor.string(c: *Cursor, kind: StringKind) Error![]const u8`, `Cursor.take(c: *Cursor, n: u64) Error![]const u8`,
//!   `Cursor.gdelta(c: *Cursor) Error![2]i64`,
//!   `Cursor.pointList(c: *Cursor, gpa: Allocator, polygon: bool, out: *std.ArrayList([2]i64)) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const gds = @import("../gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;

/// The largest |coordinate| a position or vertex may have in its cell's own
/// frame: the store's domain, so every sum the reader and the flattener form
/// stays far inside `i64`.
pub const max_coord: i64 = geom.max_abs_dbu;

/// The three string kinds (§7.4): `a` printable ASCII and space, `b` any
/// bytes, `n` printable ASCII without space, never empty.
pub const StringKind = enum { a, b, n };

/// A read position in one byte stream (the file, or one `CBLOCK`'s
/// inflated bytes) and the record a refusal is about.
pub const Cursor = struct {
    bytes: []const u8,
    at: usize,
    diag: *Diagnostic,
    /// The record being read, and its offset in the file (its `CBLOCK`'s
    /// when it is inside one).
    record: u8 = 0,
    record_at: usize = 0,

    /// `err`, with the record and its offset in `diag`.
    pub fn fail(c: *const Cursor, err: Error) Error {
        c.diag.format = .oasis;
        c.diag.record = c.record;
        c.diag.offset = c.record_at;
        return err;
    }

    /// The next byte; `Truncated` at the end of the stream.
    pub fn byte(c: *Cursor) Error!u8 {
        if (c.at >= c.bytes.len) return c.fail(error.Truncated);
        defer c.at += 1;
        return c.bytes[c.at];
    }

    /// An unsigned integer (§7.2): seven bits a byte, least significant
    /// first, the top bit set on every byte but the last. Any length; a
    /// value past 64 bits is `ValueOutOfRange`.
    pub fn uint(c: *Cursor) Error!u64 {
        var v: u64 = 0;
        var shift: u32 = 0;
        // Bounded by the stream: every pass consumes a byte.
        while (true) {
            const b = try c.byte();
            const bits: u64 = b & 0x7f;
            if (bits != 0) {
                if (shift >= 64 or (bits << @intCast(shift)) >> @intCast(shift) != bits) return c.fail(error.ValueOutOfRange);
                v |= bits << @intCast(shift);
            }
            if (b & 0x80 == 0) return v;
            shift +|= 7;
        }
    }

    /// `v` as a `T`, or `ValueOutOfRange`.
    pub fn narrow(c: *const Cursor, comptime T: type, v: u64) Error!T {
        return std.math.cast(T, v) orelse c.fail(error.ValueOutOfRange);
    }

    /// A signed integer (§7.3): an unsigned one whose bit 0 is the sign.
    pub fn sint(c: *Cursor) Error!i64 {
        const v = try c.uint();
        const magnitude: i64 = @intCast(v >> 1);
        return if (v & 1 == 0) magnitude else -magnitude;
    }

    /// An unsigned length (a width, height, half-width, radius or space)
    /// within `max_coord`.
    pub fn length(c: *Cursor) Error!i64 {
        const v = try c.uint();
        if (v > max_coord) return c.coordFail(std.math.cast(i64, v) orelse std.math.maxInt(i64));
        return @intCast(v);
    }

    /// `v` when |v| <= `bound`, else `CoordinateOutOfRange` naming it.
    pub fn coord(c: *const Cursor, v: i64, bound: i64) Error!i64 {
        if (v > bound or v < -bound) return c.coordFail(v);
        return v;
    }

    /// `a + b` within `max_coord`; both are within twice it, so the sum
    /// cannot wrap.
    pub fn add(c: *const Cursor, a: i64, b: i64) Error!i64 {
        assert(@abs(a) <= 4 * max_coord and @abs(b) <= 4 * max_coord);
        return c.coord(a + b, max_coord);
    }

    /// A real (§7.3): its form, then the form's data.
    pub fn real(c: *Cursor) Error!f64 {
        return c.realOf(try c.uint());
    }

    /// A real of form `form`: 0/1 a whole number, 2/3 its reciprocal, 4/5 a
    /// ratio (odd forms negative), 6 an IEEE single, 7 an IEEE double, both
    /// little-endian.
    pub fn realOf(c: *Cursor, form: u64) Error!f64 {
        const sign: f64 = if (form & 1 == 1) -1.0 else 1.0;
        return switch (form) {
            0, 1 => sign * @as(f64, @floatFromInt(try c.uint())),
            2, 3 => sign / @as(f64, @floatFromInt(try c.uint())),
            4, 5 => blk: {
                const num: f64 = @floatFromInt(try c.uint());
                break :blk sign * num / @as(f64, @floatFromInt(try c.uint()));
            },
            6 => @floatCast(@as(f32, @bitCast(std.mem.readInt(u32, (try c.take(4))[0..4], .little)))),
            7 => @bitCast(std.mem.readInt(u64, (try c.take(8))[0..8], .little)),
            else => c.fail(error.UnsupportedRecord),
        };
    }

    /// A string of `kind`: its length, then its bytes, each in the kind's set.
    pub fn string(c: *Cursor, kind: StringKind) Error![]const u8 {
        const s = try c.take(try c.uint());
        const ok = switch (kind) {
            .b => true,
            .a => for (s) |ch| (if (ch < 0x20 or ch > 0x7e) break false) else true,
            .n => s.len > 0 and for (s) |ch| (if (ch < 0x21 or ch > 0x7e) break false) else true,
        };
        return if (ok) s else c.fail(error.UnsupportedRecord);
    }

    /// The next `n` bytes; `Truncated` past the end.
    pub fn take(c: *Cursor, n: u64) Error![]const u8 {
        if (n > c.bytes.len - c.at) return c.fail(error.Truncated);
        const len: usize = @intCast(n);
        defer c.at += len;
        return c.bytes[c.at..][0..len];
    }

    /// A g-delta (§7.5.5): form 1, an octangular direction and magnitude in
    /// one unsigned integer (bit 0 clear); form 2, x in one (bit 0 set, bit
    /// 1 its sign) and y a signed integer after it.
    pub fn gdelta(c: *Cursor) Error![2]i64 {
        const v = try c.uint();
        if (v & 1 == 0) return octangular(@intCast((v >> 1) & 7), @intCast(v >> 4));
        const x: i64 = @intCast(v >> 2);
        return .{ if (v & 2 != 0) -x else x, try c.sint() };
    }

    /// A point list (§7.7): its type and count, then the deltas, appended to
    /// `out` (cleared) as offsets from the element's position, that position
    /// itself not included. Types 0 and 1 alternate horizontal and vertical
    /// 1-deltas, 2 is 2-deltas, 3 is 3-deltas, 4 is g-deltas, 5 is g-deltas
    /// each added to the delta before it. For a polygon (`polygon`), types 0
    /// and 1 imply the last vertex that closes the ring square, and need an
    /// even count.
    pub fn pointList(c: *Cursor, gpa: Allocator, polygon: bool, out: *std.ArrayList([2]i64)) Error!void {
        const kind = try c.uint();
        const n = try c.uint();
        // Every delta takes a byte at least: a count past the stream is a truncation.
        if (n > c.bytes.len - c.at) return c.fail(error.Truncated);
        if (kind > 5) return c.fail(error.UnsupportedRecord);
        if (polygon and kind <= 1 and n % 2 != 0) return c.fail(error.UnsupportedRecord);
        out.clearRetainingCapacity();
        var p: [2]i64 = .{ 0, 0 };
        var d: [2]i64 = .{ 0, 0 };
        for (0..@intCast(n)) |i| {
            const step: [2]i64 = switch (kind) {
                0, 1 => blk: {
                    const along = try c.sint();
                    break :blk if ((i % 2 == 0) == (kind == 0)) .{ along, 0 } else .{ 0, along };
                },
                2 => blk: {
                    const v = try c.uint();
                    break :blk octangular(@intCast(v & 3), @intCast(v >> 2));
                },
                3 => blk: {
                    const v = try c.uint();
                    break :blk octangular(@intCast(v & 7), @intCast(v >> 3));
                },
                4 => try c.gdelta(),
                5 => blk: {
                    const g = try c.gdelta();
                    d = .{ try c.coord(d[0] +| g[0], 2 * max_coord), try c.coord(d[1] +| g[1], 2 * max_coord) };
                    break :blk d;
                },
                else => unreachable, // refused above
            };
            p = .{ try c.coord(p[0] +| step[0], 2 * max_coord), try c.coord(p[1] +| step[1], 2 * max_coord) };
            try out.append(gpa, p);
        }
        // The implied vertex goes the way the next delta would.
        if (polygon and kind <= 1 and n > 0) try out.append(gpa, if (kind == 0) .{ 0, p[1] } else .{ p[0], 0 });
        assert(out.items.len >= n);
    }

    // ---- private ----

    fn coordFail(c: *const Cursor, v: i64) Error {
        c.diag.coordinate = v;
        return c.fail(error.CoordinateOutOfRange);
    }
};

// ---- private ----

/// The step of a 2-, 3- or form-1 g-delta: direction 0 east, 1 north, 2
/// west, 3 south, 4 north-east, 5 north-west, 6 south-west, 7 south-east,
/// `magnitude` along each axis it moves on.
fn octangular(direction: u3, magnitude: u62) [2]i64 {
    const m: i64 = magnitude;
    return switch (direction) {
        0 => .{ m, 0 },
        1 => .{ 0, m },
        2 => .{ -m, 0 },
        3 => .{ 0, -m },
        4 => .{ m, m },
        5 => .{ -m, m },
        6 => .{ -m, -m },
        7 => .{ m, -m },
    };
}

// ---- tests ----

test "integers read as the spec's examples, any length, and refuse past 64 bits" {
    // Oracle: SEMI P39 §7.2-7.3's worked encodings: 127 is 0x7F, 128 is
    // 0x80 0x01, 16383 is 0xFF 0x7F; signed 1 is 0x02, -1 is 0x03, -64 is
    // 0x81 0x01. A zero padded with continuation bytes is still zero (how
    // KLayout pads END), and 2^64 is past every field.
    var diag: Diagnostic = .{};
    const cases = [_]struct { []const u8, u64 }{ .{ &.{0x7f}, 127 }, .{ &.{ 0x80, 0x01 }, 128 }, .{ &.{ 0xff, 0x7f }, 16383 }, .{ &.{ 0x80, 0x80, 0x80, 0x00 }, 0 } };
    for (cases) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        try std.testing.expectEqual(k[1], try c.uint());
        try std.testing.expectEqual(k[0].len, c.at);
    }
    const signed = [_]struct { []const u8, i64 }{ .{ &.{0x02}, 1 }, .{ &.{0x03}, -1 }, .{ &.{ 0x81, 0x01 }, -64 } };
    for (signed) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        try std.testing.expectEqual(k[1], try c.sint());
    }
    var max: Cursor = .{ .bytes = &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 }, .at = 0, .diag = &diag };
    try std.testing.expectEqual(std.math.maxInt(u64), try max.uint());
    var past: Cursor = .{ .bytes = &.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02 }, .at = 0, .diag = &diag, .record = 20, .record_at = 7 };
    try std.testing.expectError(error.ValueOutOfRange, past.uint());
    try std.testing.expectEqual(@as(u16, 20), diag.record);
    try std.testing.expectEqual(@as(usize, 7), diag.offset);
    var cut: Cursor = .{ .bytes = &.{0x80}, .at = 0, .diag = &diag };
    try std.testing.expectError(error.Truncated, cut.uint());
}

test "every real form reads its value" {
    // Oracle: SEMI P39 §7.3: form 0 is +n, 1 is -n, 2 is +1/n, 3 is -1/n,
    // 4 is +a/b, 5 is -a/b, 6 and 7 IEEE single and double little-endian;
    // the IEEE bytes are 0.5f (0x3F000000) and 0.1 (0x3FB999999999999A).
    var diag: Diagnostic = .{};
    const cases = [_]struct { []const u8, f64 }{
        .{ &.{ 0, 5 }, 5 },               .{ &.{ 1, 5 }, -5 },                                               .{ &.{ 2, 4 }, 0.25 },
        .{ &.{ 3, 4 }, -0.25 },           .{ &.{ 4, 3, 4 }, 0.75 },                                          .{ &.{ 5, 3, 4 }, -0.75 },
        .{ &.{ 6, 0, 0, 0, 0x3f }, 0.5 }, .{ &.{ 7, 0x9a, 0x99, 0x99, 0x99, 0x99, 0x99, 0xb9, 0x3f }, 0.1 },
    };
    for (cases) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        try std.testing.expectEqual(k[1], try c.real());
        try std.testing.expectEqual(k[0].len, c.at);
    }
    var bad: Cursor = .{ .bytes = &.{8}, .at = 0, .diag = &diag };
    try std.testing.expectError(error.UnsupportedRecord, bad.real());
}

test "strings hold to their kind" {
    // Oracle: SEMI P39 §7.4's character sets: an n-string has no space and
    // is not empty, an a-string is printable, a b-string is any bytes.
    var diag: Diagnostic = .{};
    const cases = [_]struct { []const u8, StringKind, bool }{
        .{ "\x03TOP", .n, true },    .{ "\x03T P", .n, false },  .{ "\x00", .n, false }, .{ "\x03T P", .a, true },
        .{ "\x02\x01A", .a, false }, .{ "\x02\x01A", .b, true }, .{ "\x00", .a, true },
    };
    for (cases) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        if (k[2]) {
            try std.testing.expectEqualStrings(k[0][1..], try c.string(k[1]));
        } else try std.testing.expectError(error.UnsupportedRecord, c.string(k[1]));
    }
    var long: Cursor = .{ .bytes = "\x05AB", .at = 0, .diag = &diag };
    try std.testing.expectError(error.Truncated, long.string(.b));
}

test "every point-list type gives the vertices KLayout reads from it" {
    // Oracle: KLayout 0.30.12 reading the same bytes (probe files built by
    // hand, read with `begin_shapes_rec`): a polygon of type 0 [100, 50]
    // is the 100 x 50 box, its fourth vertex implied; type 1 [50, 100] the
    // same box drawn up first; type 2 east 100, north 50, west 100; type 3
    // east 100, north-east 50, west 150; type 4 (100,0), north-east 50,
    // (-150,0), south 50; type 5 (100,0), (-100,50), (-100,0) summed.
    const gpa = std.testing.allocator;
    var diag: Diagnostic = .{};
    var out: std.ArrayList([2]i64) = .empty;
    defer out.deinit(gpa);
    const cases = [_]struct { []const u8, []const [2]i64 }{
        .{ &.{ 0, 2, 200, 1, 100 }, &.{ .{ 100, 0 }, .{ 100, 50 }, .{ 0, 50 } } },
        .{ &.{ 1, 2, 100, 200, 1 }, &.{ .{ 0, 50 }, .{ 100, 50 }, .{ 100, 0 } } },
        .{ &.{ 2, 3, 0x90, 0x03, 0xc9, 0x01, 0x92, 0x03 }, &.{ .{ 100, 0 }, .{ 100, 50 }, .{ 0, 50 } } },
        .{ &.{ 3, 3, 0xa0, 0x06, 0x94, 0x03, 0xb2, 0x09 }, &.{ .{ 100, 0 }, .{ 150, 50 }, .{ 0, 50 } } },
        .{ &.{ 4, 4, 0x91, 0x03, 0x00, 0xa8, 0x06, 0xdb, 0x04, 0x00, 0xa6, 0x06 }, &.{ .{ 100, 0 }, .{ 150, 50 }, .{ 0, 50 }, .{ 0, 0 } } },
        .{ &.{ 5, 3, 0x91, 0x03, 0x00, 0x93, 0x03, 0x64, 0x93, 0x03, 0x00 }, &.{ .{ 100, 0 }, .{ 100, 50 }, .{ 0, 100 } } },
    };
    for (cases) |k| {
        var c: Cursor = .{ .bytes = k[0], .at = 0, .diag = &diag };
        try c.pointList(gpa, true, &out);
        try std.testing.expectEqualSlices([2]i64, k[1], out.items);
        try std.testing.expectEqual(k[0].len, c.at);
    }
    // KLayout calls an odd type-0 polygon list illegal; a path's is read as is.
    var odd: Cursor = .{ .bytes = &.{ 0, 3, 200, 1, 100, 80 }, .at = 0, .diag = &diag };
    try std.testing.expectError(error.UnsupportedRecord, odd.pointList(gpa, true, &out));
    var path: Cursor = .{ .bytes = &.{ 0, 3, 200, 1, 100, 81 }, .at = 0, .diag = &diag };
    try path.pointList(gpa, false, &out);
    try std.testing.expectEqualSlices([2]i64, &.{ .{ 100, 0 }, .{ 100, 50 }, .{ 60, 50 } }, out.items);
}
