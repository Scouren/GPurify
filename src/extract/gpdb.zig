//! The GPDB reader (P40): the bytes gpurify's export/gpdb.zig writes,
//! whose layout docs/src/reference/pex/database.md states, back into
//! networks. In: the file's bytes. Out: the net names and each network
//! with its name and temperature; or `Malformed`, saying what and at which
//! byte. New.
//!
//! Every count is checked against the bytes left before anything is
//! allocated for it, every node against its network's node count (or
//! ground on a far end), every net against the net count and every kind
//! against `Kind`, so a truncated or hostile file is refused, never read
//! past. The networks come back as written: canonical when the writer's
//! were, which `readInto` does not check.
//!
//! Contents:
//! - `pub const Error = error{Malformed} || Allocator.Error`
//! - `pub const Diagnostic = struct { at, what }`
//! - `pub const Database = struct { net_name, name, temperature_k, network, note }`
//! - `pub fn readInto(arena: Allocator, bytes: []const u8, out: *Database, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const network = @import("network.zig");
const NodeId = network.NodeId;
const Kind = network.Kind;
const ParasiticNetwork = network.ParasiticNetwork;

/// `Malformed`: the bytes are not a version-1 or version-2 GPDB file (`Diagnostic`).
pub const Error = error{Malformed} || Allocator.Error;

/// Where a malformed file went wrong: the byte offset, and what.
pub const Diagnostic = struct { at: usize = 0, what: []const u8 = "" };

/// A file's contents; every list and string in the reader's arena.
pub const Database = struct {
    /// One per layout net; empty for an unnamed one.
    net_name: std.ArrayList([]const u8) = .empty,
    /// Per network, in file order: name, temperature (null: NaN), network.
    name: std.ArrayList([]const u8) = .empty,
    temperature_k: std.ArrayList(?f64) = .empty,
    network: std.ArrayList(ParasiticNetwork) = .empty,
    /// What every network leaves out, one line each (version 2): with one,
    /// the nets it names have more capacitance than their totals.
    note: std.ArrayList([]const u8) = .empty,
};

/// A cursor over the file's bytes.
const Reader = struct {
    bytes: []const u8,
    at: usize = 0,
    diag: *Diagnostic,

    fn fail(r: *Reader, what: []const u8) error{Malformed} {
        r.diag.* = .{ .at = r.at, .what = what };
        return error.Malformed;
    }

    fn take(r: *Reader, len: usize) error{Malformed}![]const u8 {
        if (len > r.bytes.len - r.at) return r.fail("the file ends inside a field");
        defer r.at += len;
        return r.bytes[r.at..][0..len];
    }

    fn int(r: *Reader, comptime T: type) error{Malformed}!T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }

    /// A count of records at least `least` bytes each, all in the file.
    fn count(r: *Reader, least: usize) error{Malformed}!u32 {
        const c = try r.int(u32);
        if (@as(u64, c) * least > r.bytes.len - r.at) return r.fail("a count past the end of the file");
        return c;
    }

    fn text(r: *Reader) error{Malformed}![]const u8 {
        return r.take(try r.int(u32));
    }
};

/// `bytes` read into `out` (fresh), allocating in `arena`.
pub fn readInto(arena: Allocator, bytes: []const u8, out: *Database, diag: *Diagnostic) Error!void {
    var r: Reader = .{ .bytes = bytes, .diag = diag };
    if (!std.mem.eql(u8, try r.take(4), "GPDB")) return r.fail("not a GPDB file: the magic is not `GPDB`");
    const version = try r.int(u32);
    if (version != 1 and version != 2) return r.fail("a GPDB version this reader does not know (it reads 1 and 2)");
    const nets = try r.count(4);
    for (0..nets) |_| try out.net_name.append(arena, try arena.dupe(u8, try r.text()));
    const networks = try r.count(1);
    for (0..networks) |_| {
        try out.name.append(arena, try arena.dupe(u8, try r.text()));
        const t: f64 = @bitCast(try r.int(u64));
        try out.temperature_k.append(arena, if (std.math.isNan(t)) null else t);
        const nodes = try r.int(u32);
        const elements = try r.int(u32);
        // Each node 6 bytes, each element 17: both must be in the file.
        if (@as(u64, nodes) * 6 + @as(u64, elements) * 17 > r.bytes.len - r.at) return r.fail("node and element counts past the end of the file");
        var n: ParasiticNetwork = .empty;
        try n.node_net.ensureTotalCapacity(arena, nodes);
        try n.node_layer.ensureTotalCapacity(arena, nodes);
        for (0..nodes) |_| {
            const net = try r.int(u32);
            if (net >= nets) return r.fail("a node on a net past the net count");
            n.node_net.appendAssumeCapacity(net);
        }
        for (0..nodes) |_| n.node_layer.appendAssumeCapacity(@fromBackingInt(try r.int(u16)));
        const ends = try arena.alloc(NodeId, 2 * @as(usize, elements));
        for (ends, 0..) |*e, i| {
            const v = try r.int(u32);
            // A far end may be ground; a near end never.
            if (v >= nodes and (v != @backingInt(NodeId.ground) or i < elements)) return r.fail("an element on a node past the node count");
            e.* = @fromBackingInt(v);
        }
        try n.kind.ensureTotalCapacity(arena, elements);
        for (0..elements) |_| {
            const k = (try r.take(1))[0];
            if (k >= @typeInfo(Kind).@"enum".field_names.len) return r.fail("an element kind past the known kinds");
            n.kind.appendAssumeCapacity(@fromBackingInt(@intCast(k)));
        }
        try n.value.ensureTotalCapacity(arena, elements);
        for (0..elements) |_| n.value.appendAssumeCapacity(@bitCast(try r.int(u64)));
        try n.from.appendSlice(arena, ends[0..elements]);
        try n.to.appendSlice(arena, ends[elements..]);
        try out.network.append(arena, n);
    }
    if (version == 2) {
        const notes = try r.count(4);
        for (0..notes) |_| try out.note.append(arena, try arena.dupe(u8, try r.text()));
    }
    if (r.at != bytes.len) return r.fail("bytes after the last network");
    assert(out.name.items.len == networks and out.network.items.len == networks);
}

// ---- tests ----

const testing = std.testing;

test "readInto reads the documented bytes of a one-element network and refuses their truncations" {
    // Oracle: the spec example in docs/src/reference/pex/database.md,
    // written out by hand: nets `a` and unnamed, network `nominal` at
    // 300 K, one node on net 0 of layer 5, one ground capacitance of 2 fF.
    // Every truncation of it is refused (never read past). Planted fault:
    // reading `to` before `from` puts the ground on the near end (red).
    const bytes = "GPDB" ++ "\x01\x00\x00\x00" ++ "\x02\x00\x00\x00" ++ "\x01\x00\x00\x00a" ++ "\x00\x00\x00\x00" ++
        "\x01\x00\x00\x00" ++ "\x07\x00\x00\x00nominal" ++ "\x00\x00\x00\x00\x00\xc0\x72\x40" ++ "\x01\x00\x00\x00" ++ "\x01\x00\x00\x00" ++
        "\x00\x00\x00\x00" ++ "\x05\x00" ++ "\x00\x00\x00\x00" ++ "\xff\xff\xff\xff" ++ "\x01" ++ "\x00\x00\x00\x00\x00\x00\x00\x40";
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var db: Database = .{};
    var diag: Diagnostic = .{};
    try readInto(arena.allocator(), bytes, &db, &diag);
    try testing.expectEqualStrings("a", db.net_name.items[0]);
    try testing.expectEqualStrings("", db.net_name.items[1]);
    try testing.expectEqualStrings("nominal", db.name.items[0]);
    try testing.expectEqual(@as(?f64, 300), db.temperature_k.items[0]);
    const n = db.network.items[0];
    try testing.expectEqualSlices(u32, &.{0}, n.node_net.items);
    try testing.expectEqual(@as(u16, 5), @backingInt(n.node_layer.items[0]));
    try testing.expectEqualSlices(NodeId, &.{.at(0)}, n.from.items);
    try testing.expectEqualSlices(NodeId, &.{.ground}, n.to.items);
    try testing.expectEqualSlices(Kind, &.{.ground_cap}, n.kind.items);
    try testing.expectEqualSlices(f64, &.{2}, n.value.items);
    for (0..bytes.len) |len| {
        var again: Database = .{};
        try testing.expectError(error.Malformed, readInto(arena.allocator(), bytes[0..len], &again, &diag));
    }
    // Version 2: the same, then one note; version 1 with it is refused.
    const tail = bytes[8..].* ++ "\x01\x00\x00\x00" ++ "\x03\x00\x00\x00x y";
    var noted: Database = .{};
    try readInto(arena.allocator(), "GPDB\x02\x00\x00\x00" ++ tail, &noted, &diag);
    try testing.expectEqual(1, noted.note.items.len);
    try testing.expectEqualStrings("x y", noted.note.items[0]);
    var again: Database = .{};
    try testing.expectError(error.Malformed, readInto(arena.allocator(), "GPDB\x01\x00\x00\x00" ++ tail, &again, &diag));
}
