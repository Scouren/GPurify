//! The unit codec: a value of a run's output types → bytes and back,
//! field by field, little-endian, no padding, so equal values give equal
//! bytes whatever the thread count or the allocator. In: a type and a
//! value (`encode`), or bytes and an arena (`decode`). Out: the bytes on a
//! writer, or the value with every slice and pointer in the arena; `digest`
//! is the SHA-256 of the bytes, the content hash of a value.
//!
//! The format follows the type: an integer in its whole bytes, a float as
//! its bits, a bool as one byte, an enum as its tag integer, a packed
//! struct as its backing integer, a struct field by field, a tagged union
//! as its tag then its payload, an optional as a presence byte then the
//! value, an array element by element, a slice as a u64 length then its
//! elements, a single pointer as its pointee. `std.ArrayList` is its items
//! and `std.MultiArrayList` its length then its elements. A slice of plain
//! elements (integers and floats, structs and arrays of them with no
//! padding, open enums) is its raw bytes. `std.AutoHashMapUnmanaged` is
//! its count then its entries in ascending key order (so two equal maps
//! built in different orders give the same bytes; the sort is the one use
//! of `encode`'s `gpa`), and `geom.StrTable` its names in id order, which
//! decoding interns again. A type outside these (another hash map, a many
//! pointer, a function) is a compile error naming it.
//!
//! Decoding never trusts its input: a short read, an enum or union tag the
//! type lacks, a bool that is not 0 or 1, or a length past what is left is
//! `error.Corrupt`, never undefined behaviour. The unit file's checksum
//! (file.zig) is checked first; this is the second gate.
//!
//! Contents:
//! - `pub const Error = error{ Corrupt, OutOfMemory }`
//! - `pub const Digest = [32]u8`
//! - `pub const EncodeError = Writer.Error || Allocator.Error`
//! - `pub fn encode(gpa: Allocator, w: *Writer, comptime T: type, value: *const T) EncodeError!void`
//! - `pub fn decode(arena: Allocator, r: *Reader, comptime T: type) Error!T`
//! - `pub fn digest(gpa: Allocator, comptime T: type, value: *const T) Allocator.Error!Digest`
//! - `pub const Digesting = struct`, `Digesting.init`, `Digesting.final`: a writer whose bytes go to SHA-256

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Reader = std.Io.Reader;
const Sha256 = std.crypto.hash.sha2.Sha256;
const assert = std.debug.assert;
const StrTable = @import("geom").StrTable;

/// Why `decode` stopped: the bytes do not spell a value of the type
/// (`Corrupt`), or the arena is out of memory.
pub const Error = error{ Corrupt, OutOfMemory };

/// A SHA-256 digest.
pub const Digest = [Sha256.digest_length]u8;

/// Why `encode` stopped: the writer failed, or a hash map's sort found no
/// memory.
pub const EncodeError = Writer.Error || Allocator.Error;

/// A writer that hashes what it is given and keeps nothing: `digest`'s,
/// and the unit file's checksum (file.zig). Unbuffered.
pub const Digesting = struct {
    sha: Sha256 = .init(.{}),
    writer: Writer,

    /// A digesting writer; use it in place (`&d.writer`), never copied.
    pub fn init() Digesting {
        return .{ .writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } } };
    }

    /// The digest of every byte written.
    pub fn final(d: *Digesting) Digest {
        d.writer.flush() catch unreachable; // `drain` never fails
        assert(d.writer.end == 0);
        return d.sha.finalResult();
    }

    // ---- private ----

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const d: *Digesting = @alignCast(@fieldParentPtr("writer", w));
        d.sha.update(w.buffered());
        w.end = 0;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |s| {
            d.sha.update(s);
            n += s.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| d.sha.update(last);
        return n + last.len * splat;
    }
};

/// Writes `value` in the codec's format (module doc); `gpa` holds a hash
/// map's sorted keys while it is written, nothing after.
pub fn encode(gpa: Allocator, w: *Writer, comptime T: type, value: *const T) EncodeError!void {
    switch (@typeInfo(T)) {
        .void => {},
        .bool => try w.writeByte(@intFromBool(value.*)),
        .int => try w.writeInt(Whole(T), value.*, .little),
        .float => try w.writeInt(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value.*), .little),
        .@"enum" => |e| try encode(gpa, w, e.tag_type, &@backingInt(value.*)),
        .optional => |o| {
            try w.writeByte(@intFromBool(value.* != null));
            if (value.*) |*v| try encode(gpa, w, o.child, v);
        },
        .array => |a| if (comptime plain(a.child)) {
            try w.writeAll(std.mem.sliceAsBytes(value));
        } else for (value) |*v| try encode(gpa, w, a.child, v),
        .pointer => |p| switch (p.size) {
            .one => try encode(gpa, w, p.child, value.*),
            .slice => try encodeSlice(gpa, w, p.child, value.*),
            .many, .c => @compileError("checkpoint codec: no many or C pointers: " ++ @typeName(T)),
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("checkpoint codec: untagged union " ++ @typeName(T));
            const tag: Tag = value.*;
            try encode(gpa, w, Tag, &tag);
            switch (value.*) {
                inline else => |*payload| try encode(gpa, w, @TypeOf(payload.*), payload),
            }
        },
        .@"struct" => |s| {
            if (s.backing_integer) |B| return w.writeInt(Whole(B), @bitCast(value.*), .little);
            if (T == StrTable) {
                try encodeSlice(gpa, w, u8, value.bytes.items);
                return encodeSlice(gpa, w, u32, value.ends.items);
            }
            if (comptime arrayListChild(T)) |C| return encodeSlice(gpa, w, C, value.items);
            if (comptime hashMapOf(T)) |kv| {
                const K = kv[0];
                const keys = try gpa.alloc(K, value.count());
                defer gpa.free(keys);
                var it = value.keyIterator();
                for (keys) |*k| k.* = it.next().?.*;
                std.mem.sortUnstable(K, keys, {}, lessKey(K));
                try w.writeInt(u64, keys.len, .little);
                for (keys) |*k| {
                    try encode(gpa, w, K, k);
                    try encode(gpa, w, kv[1], value.getPtr(k.*).?);
                }
                return;
            }
            if (comptime multiChild(T)) |E| {
                try w.writeInt(u64, value.len, .little);
                for (0..value.len) |k| try encode(gpa, w, E, &value.get(k));
                return;
            }
            inline for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                if (!attrs.@"comptime") try encode(gpa, w, F, &@field(value.*, name));
            }
        },
        else => @compileError("checkpoint codec: unsupported type " ++ @typeName(T)),
    }
}

/// Reads one `T` in the codec's format, every slice and pointer in
/// `arena`. `error.Corrupt` when the bytes do not spell one (module doc).
/// `r` holds all its bytes (`Reader.fixed`): a length is checked against
/// what is buffered.
pub fn decode(arena: Allocator, r: *Reader, comptime T: type) Error!T {
    switch (@typeInfo(T)) {
        .void => return {},
        .bool => return switch (try byte(r)) {
            0 => false,
            1 => true,
            else => error.Corrupt,
        },
        .int => return std.math.cast(T, try int(r, Whole(T))) orelse error.Corrupt,
        .float => return @bitCast(try int(r, @Int(.unsigned, @bitSizeOf(T)))),
        .@"enum" => |e| {
            const raw = try decode(arena, r, e.tag_type);
            if (e.mode == .exhaustive and std.enums.fromInt(T, raw) == null) return error.Corrupt;
            return @fromBackingInt(raw);
        },
        .optional => |o| return if (try decode(arena, r, bool)) try decode(arena, r, o.child) else null,
        .array => |a| {
            var out: T = undefined;
            if (comptime plain(a.child)) {
                r.readSliceAll(std.mem.sliceAsBytes(&out)) catch return error.Corrupt;
            } else for (&out) |*v| {
                v.* = try decode(arena, r, a.child);
            }
            return out;
        },
        .pointer => |p| switch (p.size) {
            .one => {
                const one = try arena.create(p.child);
                one.* = try decode(arena, r, p.child);
                return one;
            },
            .slice => return decodeSlice(arena, r, T),
            .many, .c => @compileError("checkpoint codec: no many or C pointers: " ++ @typeName(T)),
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("checkpoint codec: untagged union " ++ @typeName(T));
            const tag = try decode(arena, r, Tag);
            switch (tag) {
                inline else => |t| {
                    const P = @FieldType(T, @tagName(t));
                    return @unionInit(T, @tagName(t), try decode(arena, r, P));
                },
            }
        },
        .@"struct" => |s| {
            if (s.backing_integer) |B| return @bitCast(std.math.cast(B, try int(r, Whole(B))) orelse return error.Corrupt);
            if (T == StrTable) {
                const bytes = try decodeSlice(arena, r, []u8);
                const ends = try decodeSlice(arena, r, []u32);
                var t: StrTable = .empty;
                var start: u32 = 0;
                for (ends) |end| {
                    if (end < start or end > bytes.len) return error.Corrupt;
                    const id = try t.intern(arena, bytes[start..end]);
                    if (@backingInt(id) + 1 != t.count()) return error.Corrupt;
                    start = end;
                }
                return t;
            }
            if (comptime arrayListChild(T)) |C| return .fromOwnedSlice(try decodeSlice(arena, r, []C));
            if (comptime hashMapOf(T)) |kv| {
                const n = try length(r, 1);
                var m: T = .empty;
                try m.ensureTotalCapacity(arena, @intCast(n));
                for (0..n) |_| {
                    const k = try decode(arena, r, kv[0]);
                    if (m.contains(k)) return error.Corrupt;
                    m.putAssumeCapacity(k, try decode(arena, r, kv[1]));
                }
                return m;
            }
            if (comptime multiChild(T)) |E| {
                const n = try length(r, 1);
                var m: T = .empty;
                try m.ensureTotalCapacity(arena, n);
                for (0..n) |_| m.appendAssumeCapacity(try decode(arena, r, E));
                return m;
            }
            var out: T = undefined;
            inline for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                if (!attrs.@"comptime") @field(out, name) = try decode(arena, r, F);
            }
            return out;
        },
        else => @compileError("checkpoint codec: unsupported type " ++ @typeName(T)),
    }
}

/// The SHA-256 of `value`'s encoding: equal values, equal digests.
pub fn digest(gpa: Allocator, comptime T: type, value: *const T) Allocator.Error!Digest {
    var d: Digesting = .init();
    encode(gpa, &d.writer, T, value) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => unreachable, // `drain` never fails
    };
    return d.final();
}

// ---- private ----

/// `T`'s whole-byte integer: `u3` travels as a `u8`.
fn Whole(comptime T: type) type {
    const i = @typeInfo(T).int;
    return @Int(i.signedness, std.mem.alignForward(u16, @max(i.bits, 8), 8));
}

/// Whether a slice of `T` may travel as its raw bytes: no padding, no
/// value its bytes cannot hold, little-endian host.
fn plain(comptime T: type) bool {
    if (builtin.cpu.arch.endian() != .little) return false;
    return switch (@typeInfo(T)) {
        .int => |i| i.bits % 8 == 0 and @sizeOf(T) * 8 == i.bits,
        .float => |f| f.bits == 32 or f.bits == 64,
        .@"enum" => |e| e.mode == .nonexhaustive and plain(e.tag_type),
        .array => |a| a.sentinel_ptr == null and plain(a.child),
        .@"struct" => |s| blk: {
            if (s.layout == .@"packed" or arrayListChild(T) != null or multiChild(T) != null or hashMapOf(T) != null or T == StrTable) break :blk false;
            var size: usize = 0;
            for (s.field_types, s.field_attrs) |F, attrs| {
                if (attrs.@"comptime" or !plain(F)) break :blk false;
                size += @sizeOf(F);
            }
            break :blk size == @sizeOf(T);
        },
        else => false,
    };
}

/// `C` when `T` is `std.ArrayList(C)`, else null.
fn arrayListChild(comptime T: type) ?type {
    if (!@hasField(T, "items") or !@hasField(T, "capacity")) return null;
    const items = @typeInfo(@FieldType(T, "items"));
    if (items != .pointer or items.pointer.size != .slice) return null;
    const C = items.pointer.child;
    return if (T == std.ArrayList(C)) C else null;
}

/// `E` when `T` is `std.MultiArrayList(E)`, else null.
fn multiChild(comptime T: type) ?type {
    if (!@hasField(T, "bytes") or !@hasField(T, "len") or !@hasDecl(T, "get")) return null;
    const E = @typeInfo(@TypeOf(T.get)).@"fn".return_type.?;
    return if (T == std.MultiArrayList(E)) E else null;
}

fn encodeSlice(gpa: Allocator, w: *Writer, comptime C: type, items: []const C) EncodeError!void {
    try w.writeInt(u64, items.len, .little);
    if (comptime plain(C)) return w.writeAll(std.mem.sliceAsBytes(items));
    for (items) |*v| try encode(gpa, w, C, v);
}

/// `.{ K, V }` when `T` is `std.AutoHashMapUnmanaged(K, V)` with an
/// integer or enum key, else null.
fn hashMapOf(comptime T: type) ?[2]type {
    if (!@hasDecl(T, "KV") or !@hasField(T, "metadata")) return null;
    const K = @FieldType(T.KV, "key");
    const V = @FieldType(T.KV, "value");
    const sortable = switch (@typeInfo(K)) {
        .int, .@"enum" => true,
        else => false,
    };
    return if (sortable and T == std.AutoHashMapUnmanaged(K, V)) .{ K, V } else null;
}

fn lessKey(comptime K: type) fn (void, K, K) bool {
    return struct {
        fn less(_: void, a: K, b: K) bool {
            return if (@typeInfo(K) == .@"enum") @backingInt(a) < @backingInt(b) else a < b;
        }
    }.less;
}

fn decodeSlice(arena: Allocator, r: *Reader, comptime S: type) Error!S {
    const p = @typeInfo(S).pointer;
    const C = p.child;
    const n = try length(r, if (comptime plain(C)) @sizeOf(C) else 1);
    const out = if (comptime p.sentinel()) |z| try arena.allocSentinel(C, n, z) else try arena.alloc(C, n);
    if (comptime plain(C)) {
        r.readSliceAll(std.mem.sliceAsBytes(out)) catch return error.Corrupt;
    } else for (out) |*v| {
        v.* = try decode(arena, r, C);
    }
    return out;
}

/// A u64 length whose elements, `least` bytes each at least, fit in what
/// is left of the reader's bytes.
fn length(r: *Reader, least: usize) Error!usize {
    assert(least >= 1);
    const n = try int(r, u64);
    const left = r.bufferedLen();
    if (n > left / least) return error.Corrupt;
    return @intCast(n);
}

fn int(r: *Reader, comptime T: type) Error!T {
    return r.takeInt(T, .little) catch error.Corrupt;
}

fn byte(r: *Reader) Error!u8 {
    return r.takeByte() catch error.Corrupt;
}

// ---- tests ----

const testing = std.testing;

test "every kind of field round-trips and a truncation or a stray tag is Corrupt" {
    // Oracle: a round trip (decode(encode(v)) == v, compared field by
    // field by std.testing.expectEqualDeep), and hand-damaged bytes.
    const Shape = union(enum) { none, box: [2]i32, name: []const u8 };
    const Id = enum(u32) { _ };
    const Color = enum(u8) { red, green };
    const Packed = packed struct(u8) { a: u3, b: u5 };
    const Row = struct { id: Id, x: i128, f: f64 };
    const All = struct {
        flag: bool,
        small: u3,
        color: Color,
        bits: Packed,
        maybe: ?u16,
        shapes: []const Shape,
        rows: []const Row,
        list: std.ArrayList(u32),
        multi: std.MultiArrayList(Row),
        one: *const Row,
        text: [:0]const u8,
    };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var multi: std.MultiArrayList(Row) = .empty;
    try multi.append(arena, .{ .id = @fromBackingInt(7), .x = -3, .f = 0.5 });
    const row: Row = .{ .id = @fromBackingInt(1), .x = std.math.maxInt(i128), .f = -0.0 };
    const value: All = .{
        .flag = true,
        .small = 5,
        .color = .green,
        .bits = .{ .a = 6, .b = 17 },
        .maybe = 300,
        .shapes = &.{ .none, .{ .box = .{ -1, 2 } }, .{ .name = "m1" } },
        .rows = &.{ row, .{ .id = @fromBackingInt(9), .x = 0, .f = 1e300 } },
        .list = .fromOwnedSlice(try arena.dupe(u32, &.{ 4, 5, 6 })),
        .multi = multi,
        .one = &row,
        .text = "metal",
    };
    var bytes: Writer.Allocating = .init(arena);
    try encode(testing.allocator, &bytes.writer, All, &value);
    var r: Reader = .fixed(bytes.written());
    const back = try decode(arena, &r, All);
    try testing.expectEqual(0, r.bufferedLen());
    try testing.expectEqual(value.flag, back.flag);
    try testing.expectEqual(value.small, back.small);
    try testing.expectEqual(value.color, back.color);
    try testing.expectEqual(value.bits, back.bits);
    try testing.expectEqual(value.maybe, back.maybe);
    try testing.expectEqualDeep(value.shapes, back.shapes);
    try testing.expectEqualDeep(value.rows, back.rows);
    try testing.expectEqualSlices(u32, value.list.items, back.list.items);
    try testing.expectEqual(value.multi.get(0), back.multi.get(0));
    try testing.expectEqual(value.one.*, back.one.*);
    try testing.expectEqualStrings(value.text, back.text);
    try testing.expectEqual(0, back.text.ptr[back.text.len]);
    // Every proper prefix is short somewhere.
    for (0..bytes.written().len) |cut| {
        var short: Reader = .fixed(bytes.written()[0..cut]);
        try testing.expectError(error.Corrupt, decode(arena, &short, All));
    }
    // An enum tag the type lacks, and a bool of 2.
    var bad_color: Reader = .fixed(&.{2});
    try testing.expectError(error.Corrupt, decode(arena, &bad_color, Color));
    var bad_bool: Reader = .fixed(&.{2});
    try testing.expectError(error.Corrupt, decode(arena, &bad_bool, bool));
}

test "equal values have equal digests and a changed field changes it" {
    // Oracle: the SHA-256 of the bytes `encode` writes, computed apart.
    const T = struct { a: u32, b: []const u8 };
    const x: T = .{ .a = 1, .b = "abc" };
    var bytes: Writer.Allocating = .init(testing.allocator);
    defer bytes.deinit();
    try encode(testing.allocator, &bytes.writer, T, &x);
    var want: Digest = undefined;
    Sha256.hash(bytes.written(), &want, .{});
    try testing.expectEqualSlices(u8, &want, &try digest(testing.allocator, T, &x));
    const y: T = .{ .a = 1, .b = "abd" };
    try testing.expect(!std.mem.eql(u8, &try digest(testing.allocator, T, &x), &try digest(testing.allocator, T, &y)));
}
