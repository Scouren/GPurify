//! Content keys for incremental state (catalog FLOW-008): the bytes a run
//! read → a 128-bit key, and one stored row → a 128-bit row hash. A key
//! never reads a path, a time or a file's metadata: two runs that read the
//! same bytes get the same key wherever the files lie.
//!
//! - `deck`: the deck's own text and every file its `include` and
//!   `layermap` lines read, in the order the deck compiler reads them,
//!   each length-prefixed (a file that cannot be read hashes as absent);
//!   a deck the binary carries hashes its text.
//! - `layout`: the layout file's bytes, streamed, then each LEF file's.
//! - `options`: a caller's canonical option text (cli/incremental.zig).
//! - `row`: one polygon row's layer and vertices, for matching a row of
//!   one run's store with the same row of the next run's.
//!
//! Cites: BLAKE3 (std.crypto.hash.Blake3) for the keys and the state's
//! digest; Wyhash under two seeds for the row hash, 128 bits wide. A row
//! hash stands for the row: two different rows with one hash would let a
//! region be reused over the wrong shape, a chance the width makes
//! negligible but not nil (a hash two rows of one store share is never
//! matched).
//!
//! Contents:
//! - `pub const Key = [16]u8`, `pub const Hasher = struct`, `Hasher.add`, `Hasher.addInt`, `Hasher.final`
//! - `pub const NamedText = struct { name, text }`
//! - `pub const Error = error{ Io, OutOfMemory }`
//! - `pub fn deck(arena: Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8, builtin: []const NamedText) Error!Key`
//! - `pub fn layout(io: std.Io, dir: std.Io.Dir, path: []const u8, lef: []const []const u8) Error!Key`
//! - `pub fn ofBytes(bytes: []const u8) Key`
//! - `pub fn row(store: *const GeometryStore, poly: PolyId) u128`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Blake3 = std.crypto.hash.Blake3;
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const PolyId = geom.PolyId;
const ingest = @import("ingest");

/// A content key: the first 16 bytes of a BLAKE3 digest.
pub const Key = [16]u8;

/// A deck the binary carries, by the name `--deck` gives it.
pub const NamedText = struct { name: []const u8, text: []const u8 };

/// `Io`: a file could not be opened or read to its end.
pub const Error = error{ Io, OutOfMemory };

/// A BLAKE3 stream whose every part is length-prefixed, so two part lists
/// hash alike only when they are equal part for part.
pub const Hasher = struct {
    b3: Blake3 = .init(.{}),

    /// Appends one part: its length (u64, little-endian), then its bytes.
    pub fn add(h: *Hasher, bytes: []const u8) void {
        h.addInt(u64, bytes.len);
        h.b3.update(bytes);
    }

    /// Appends one integer, little-endian.
    pub fn addInt(h: *Hasher, comptime T: type, v: T) void {
        var buf: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buf, v, .little);
        h.b3.update(&buf);
    }

    /// The key of every part added.
    pub fn final(h: *Hasher) Key {
        var out: Key = undefined;
        h.b3.final(&out);
        return out;
    }
};

/// The deck key (module doc): the carried deck `name` names, else the file
/// `name` and every file its include and layermap lines read, found as the
/// deck compiler finds them (`ingest.deck.Files`). `Io` when the deck file
/// itself cannot be read; an include that cannot be read hashes as absent.
pub fn deck(arena: Allocator, io: std.Io, dir: std.Io.Dir, name: []const u8, builtin: []const NamedText) Error!Key {
    var h: Hasher = .{};
    for (builtin) |b| if (std.mem.eql(u8, b.name, name)) {
        h.add("builtin");
        h.add(b.text);
        return h.final();
    };
    h.add("files");
    const text = dir.readFileAlloc(io, name, arena, .unlimited) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Io;
    var files = try ingest.deck.Files.init(arena, name, text);
    // Bounded by the deck compiler's own file limit.
    for (0..ingest.deck.include.max_files + 1) |_| {
        const path = try files.next(arena) orelse break;
        const got = dir.readFileAlloc(io, path, arena, .unlimited) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else null;
        try files.provide(arena, path, got);
    }
    assert(files.list.items.len >= 1);
    for (files.list.items) |f| {
        h.addInt(u8, @intFromBool(f.text != null));
        h.add(f.text orelse "");
    }
    return h.final();
}

/// The layout key (module doc): `path`'s bytes, then each of `lef`'s, read
/// through a 64 KiB window. `Io` when one cannot be opened or read.
pub fn layout(io: std.Io, dir: std.Io.Dir, path: []const u8, lef: []const []const u8) Error!Key {
    var h: Hasher = .{};
    var window: [64 * 1024]u8 = undefined;
    var chunk: [64 * 1024]u8 = undefined;
    for ([_][]const []const u8{ &.{path}, lef }) |list| for (list) |file_path| {
        const file = dir.openFile(io, file_path, .{}) catch return error.Io;
        defer file.close(io);
        var reader = file.reader(io, &window);
        var total: u64 = 0;
        // A file of at most 2^64 bytes, read a chunk at a time.
        while (true) {
            const n = reader.interface.readSliceShort(&chunk) catch return error.Io;
            if (n == 0) break;
            h.b3.update(chunk[0..n]);
            total += n;
        }
        h.addInt(u64, total);
    };
    return h.final();
}

/// The key of one byte string (an option text, a state body).
pub fn ofBytes(bytes: []const u8) Key {
    var h: Hasher = .{};
    h.add(bytes);
    return h.final();
}

/// Row `poly`'s hash: its layer, vertex count and vertices.
pub fn row(store: *const GeometryStore, poly: PolyId) u128 {
    const ring = store.polyVerts(poly);
    assert(ring.xs.len == ring.ys.len);
    var head: [10]u8 = undefined;
    std.mem.writeInt(u16, head[0..2], @backingInt(store.polyLayer(poly)), .little);
    std.mem.writeInt(u64, head[2..10], ring.xs.len, .little);
    var lo: std.hash.Wyhash = .init(0x6770_7572_6966_7901);
    var hi: std.hash.Wyhash = .init(0x6770_7572_6966_7902);
    for ([_]*std.hash.Wyhash{ &lo, &hi }) |w| {
        w.update(&head);
        w.update(std.mem.sliceAsBytes(ring.xs));
        w.update(std.mem.sliceAsBytes(ring.ys));
    }
    return @as(u128, hi.final()) << 64 | lo.final();
}

// ---- tests ----

test "keys hash contents, part by part" {
    // Oracle: the definition. Equal parts give equal keys; moving one byte
    // between two parts changes the key (the length prefix), and so does
    // any one-byte change.
    var a: Hasher = .{};
    a.add("ab");
    a.add("c");
    var b: Hasher = .{};
    b.add("a");
    b.add("bc");
    var c: Hasher = .{};
    c.add("ab");
    c.add("c");
    const ka = a.final();
    try std.testing.expect(!std.mem.eql(u8, &ka, &b.final()));
    try std.testing.expectEqualSlices(u8, &ka, &c.final());
    try std.testing.expect(!std.mem.eql(u8, &ofBytes("x"), &ofBytes("y")));
}
