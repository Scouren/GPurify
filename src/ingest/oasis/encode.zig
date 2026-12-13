//! OASIS encoding: values → the bytes `wire.zig` reads back (SEMI P39's
//! integers, reals, strings and form-2 g-deltas), and the `START` and `END`
//! records every written file opens and closes with: non-strict, no table
//! offsets, and an `END` of 256 bytes carrying the CRC32 of every byte
//! from the magic through its validation-scheme byte.
//!
//! Contents:
//! - `pub const Out`, `Out.uint(o: *Out, v: u64) Allocator.Error!void`, `Out.sint(o: *Out, v: i64) Allocator.Error!void`,
//!   `Out.string(o: *Out, s: []const u8) Allocator.Error!void`, `Out.real(o: *Out, v: f64) Allocator.Error!void`,
//!   `Out.gdelta(o: *Out, d: [2]i64) Allocator.Error!void`, `Out.start(o: *Out, unit: f64) Allocator.Error!void`,
//!   `Out.end(o: *Out) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const magic = @import("read.zig").magic;

/// Bytes being written; `bytes` is the caller's once written.
pub const Out = struct {
    gpa: Allocator,
    bytes: std.ArrayList(u8) = .empty,

    /// An unsigned integer, seven bits a byte, least significant first.
    pub fn uint(o: *Out, v: u64) Allocator.Error!void {
        var rest = v;
        // At most ten bytes: 64 bits, seven a byte.
        for (0..10) |_| {
            const low: u8 = @intCast(rest & 0x7f);
            rest >>= 7;
            if (rest == 0) return o.bytes.append(o.gpa, low);
            try o.bytes.append(o.gpa, low | 0x80);
        }
        unreachable;
    }

    /// A signed integer: the magnitude shifted up, the sign in bit 0.
    pub fn sint(o: *Out, v: i64) Allocator.Error!void {
        const magnitude = @abs(v);
        assert(magnitude < 1 << 62);
        return o.uint(magnitude << 1 | @intFromBool(v < 0));
    }

    /// A string: its length, then its bytes.
    pub fn string(o: *Out, s: []const u8) Allocator.Error!void {
        try o.uint(s.len);
        try o.bytes.appendSlice(o.gpa, s);
    }

    /// A real: a whole number as form 0 or 1, anything else as an IEEE
    /// double (form 7), so it reads back bit for bit.
    pub fn real(o: *Out, v: f64) Allocator.Error!void {
        if (v == @trunc(v) and @abs(v) < 1 << 62) {
            try o.uint(@intFromBool(v < 0));
            return o.uint(@intFromFloat(@abs(v)));
        }
        try o.uint(7);
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, @bitCast(v), .little);
        try o.bytes.appendSlice(o.gpa, &b);
    }

    /// A g-delta in form 2: x's magnitude with its sign in bit 1 and bit 0
    /// set, then y signed.
    pub fn gdelta(o: *Out, d: [2]i64) Allocator.Error!void {
        const x = @abs(d[0]);
        assert(x < 1 << 61);
        try o.uint(x << 2 | @as(u64, @intFromBool(d[0] < 0)) << 1 | 1);
        try o.sint(d[1]);
    }

    /// The magic and `START`: version 1.0, `unit` grid steps per
    /// micrometre, the table offsets here and all zero (no tables).
    pub fn start(o: *Out, unit: f64) Allocator.Error!void {
        assert(o.bytes.items.len == 0);
        try o.bytes.appendSlice(o.gpa, magic);
        try o.uint(1);
        try o.string("1.0");
        try o.real(unit);
        try o.uint(0);
        for (0..12) |_| try o.uint(0);
    }

    /// `END`: padding to 256 bytes, validation scheme 1, and the CRC32 of
    /// every byte before the signature, least significant byte first.
    pub fn end(o: *Out) Allocator.Error!void {
        const at = o.bytes.items.len;
        try o.uint(2);
        // id 1 + length 2 + padding + scheme 1 + signature 4 = 256.
        const padding = 256 - 1 - 2 - 1 - 4;
        try o.uint(padding);
        try o.bytes.appendNTimes(o.gpa, 0, padding);
        try o.uint(1);
        var sig: [4]u8 = undefined;
        std.mem.writeInt(u32, &sig, std.hash.Crc32.hash(o.bytes.items), .little);
        try o.bytes.appendSlice(o.gpa, &sig);
        assert(o.bytes.items.len - at == 256);
    }
};
