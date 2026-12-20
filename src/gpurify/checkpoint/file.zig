//! One unit file: a finished unit's bytes on disk, written so that a kill
//! at any instant leaves either the whole file or none, and read back so
//! that a flipped byte or a cut tail is caught before anything decodes.
//! In: the run's `Key`, the unit's name and label, its payload bytes. Out:
//! `<name>.unit` in the checkpoint directory (`write`), or the verified
//! header and payload (`verify`).
//!
//! Layout, in the codec's format (codec.zig): the `Header` (magic, format,
//! the key: tool version and the deck, layout, inputs and options content
//! hashes; the unit's name and label), the payload as a length-prefixed
//! byte string, then the SHA-256 of every byte before it. The checksum is
//! checked first: a file whose checksum fails is damaged whatever else it
//! says, so a flipped byte inside the key reads as damage, never as a run
//! of another deck.
//!
//! Writing: the bytes go to `<name>.unit.tmp`, which is synced to disk and
//! then renamed over `<name>.unit` (POSIX rename is atomic). Only the unit's
//! own writer touches its two names, so units of one run may be written
//! from several threads at once.
//!
//! Contents:
//! - `pub const magic`, `pub const format`, `pub const suffix`
//! - `pub const Key = struct { tool, deck, layout, inputs, options }`
//! - `pub const Header = struct { magic, format, key, name, label }`
//! - `pub const Verified = union(enum) { unit, damaged }`, `pub const Damage = enum`
//! - `pub fn encodeInto(gpa: Allocator, w: *Writer, header: *const Header, payload: []const u8) codec.EncodeError!void`
//! - `pub fn write(gpa: Allocator, io: Io, dir: Dir, header: *const Header, payload: []const u8) WriteError!void`
//! - `pub fn verify(arena: Allocator, bytes: []const u8) Allocator.Error!Verified`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Io = std.Io;
const Dir = Io.Dir;
const Writer = Io.Writer;
const Reader = Io.Reader;
const Sha256 = std.crypto.hash.sha2.Sha256;
const codec = @import("codec.zig");
const Digest = codec.Digest;

/// The first eight bytes of every unit file.
pub const magic: [8]u8 = "GPCKPT\x00\x01".*;

/// The layout version; a file of another one is refused, not read.
pub const format: u32 = 1;

/// A unit file's name is its unit's name and this.
pub const suffix = ".unit";

/// What a unit was computed from: the tool and the content hashes of the
/// deck (every file it reads), the layout (with its LEF files), the other
/// inputs (reference netlists, intent, currents, power, activity, windows,
/// labels, simulator models) and the options that can change a finding.
pub const Key = struct {
    tool: []const u8,
    deck: Digest,
    layout: Digest,
    inputs: Digest,
    options: Digest,
};

/// A unit file's header. `name` is the unit's file stem (`drc.rule.3`),
/// `label` what a note calls it (the rule id, the stage).
pub const Header = struct {
    magic: [8]u8 = magic,
    format: u32 = format,
    key: Key,
    name: []const u8,
    label: []const u8,
};

/// Why a unit file was not read.
pub const Damage = enum {
    /// Shorter than a checksum, or its bytes do not match it: a flipped
    /// byte or a cut tail.
    checksum,
    /// The checksum holds but the bytes do not spell a header and payload.
    layout,
};

/// What `verify` found: a whole unit, its header and payload in the arena,
/// or damage.
pub const Verified = union(enum) {
    unit: struct { header: Header, payload: []const u8 },
    damaged: Damage,
};

/// The errors `write` passes on: the directory's, the disk's, memory.
pub const WriteError = Dir.RenameError || Io.File.OpenError || Io.File.SyncError || Io.File.Writer.Error || Writer.Error || Allocator.Error;

/// A writer that copies every byte to two others.
const Tee = struct {
    a: *Writer,
    b: *Writer,
    writer: Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const t: *Tee = @alignCast(@fieldParentPtr("writer", w));
        assert(w.end == 0);
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |s| {
            try t.a.writeAll(s);
            try t.b.writeAll(s);
            n += s.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| {
            try t.a.writeAll(last);
            try t.b.writeAll(last);
        }
        return n + last.len * splat;
    }
};

/// The whole file's bytes for `header` and `payload`, checksum last.
pub fn encodeInto(gpa: Allocator, w: *Writer, header: *const Header, payload: []const u8) codec.EncodeError!void {
    assert(std.mem.eql(u8, &header.magic, &magic));
    assert(header.name.len != 0);
    var d: codec.Digesting = .init();
    var tee: Tee = .{ .a = w, .b = &d.writer };
    try codec.encode(gpa, &tee.writer, Header, header);
    try codec.encode(gpa, &tee.writer, []const u8, &payload);
    try tee.writer.flush();
    const sum = d.final();
    try w.writeAll(&sum);
}

/// Writes the unit atomically: `<name>.unit.tmp`, synced, renamed over
/// `<name>.unit`. On error the unit file is unchanged and the temporary
/// file may stay; the next write of the unit replaces it.
pub fn write(gpa: Allocator, io: Io, dir: Dir, header: *const Header, payload: []const u8) WriteError!void {
    var bytes: Writer.Allocating = .init(gpa);
    defer bytes.deinit();
    try encodeInto(gpa, &bytes.writer, header, payload);
    var names: [2][]const u8 = undefined;
    names[0] = try std.mem.concat(gpa, u8, &.{ header.name, suffix, ".tmp" });
    defer gpa.free(names[0]);
    names[1] = names[0][0 .. names[0].len - ".tmp".len];
    {
        var file = try dir.createFile(io, names[0], .{ .truncate = true });
        defer file.close(io);
        try file.writeStreamingAll(io, bytes.written());
        try file.sync(io);
    }
    try dir.rename(names[0], dir, names[1], io);
}

/// The header and payload of a unit file's `bytes`, or why not: the
/// checksum first, then the layout. Allocates the header's strings and the
/// payload's copy in `arena`.
pub fn verify(arena: Allocator, bytes: []const u8) Allocator.Error!Verified {
    if (bytes.len < Sha256.digest_length) return .{ .damaged = .checksum };
    const body = bytes[0 .. bytes.len - Sha256.digest_length];
    var sum: Digest = undefined;
    Sha256.hash(body, &sum, .{});
    if (!std.mem.eql(u8, &sum, bytes[body.len..])) return .{ .damaged = .checksum };
    var r: Reader = .fixed(body);
    const header = codec.decode(arena, &r, Header) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else .{ .damaged = .layout };
    const payload = codec.decode(arena, &r, []const u8) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else .{ .damaged = .layout };
    if (r.bufferedLen() != 0) return .{ .damaged = .layout };
    assert(payload.len <= body.len);
    return .{ .unit = .{ .header = header, .payload = payload } };
}

// ---- tests ----

const testing = std.testing;

test "a written unit verifies, and every flipped byte and every cut is damage" {
    // Oracle: the file's own definition (checksum over everything before
    // it): each single-byte change and each proper prefix must fail it.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const key: Key = .{ .tool = "0.1.0", .deck = @splat(1), .layout = @splat(2), .inputs = @splat(3), .options = @splat(4) };
    const header: Header = .{ .key = key, .name = "drc.rule.0", .label = "m1.w" };
    try write(testing.allocator, testing.io, tmp.dir, &header, "payload");
    const bytes = try tmp.dir.readFileAlloc(testing.io, "drc.rule.0.unit", arena, .unlimited);
    const ok = try verify(arena, bytes);
    try testing.expectEqualStrings("payload", ok.unit.payload);
    try testing.expectEqualStrings("m1.w", ok.unit.header.label);
    try testing.expectEqualDeep(key, ok.unit.header.key);
    const copy = try arena.dupe(u8, bytes);
    for (0..copy.len) |k| {
        copy[k] ^= 0x40;
        try testing.expectEqual(Verified{ .damaged = .checksum }, try verify(arena, copy));
        copy[k] ^= 0x40;
    }
    for (0..bytes.len) |cut| try testing.expect(try verify(arena, bytes[0..cut]) == .damaged);
}
