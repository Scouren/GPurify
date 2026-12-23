//! GPDB, GPurify's multi-corner parasitic database (P40): every network a
//! run holds, the nominal and each process corner's, in one binary file
//! whose layout docs/src/reference/pex/database.md states byte by byte, so
//! a reader in any language needs nothing else. In: the nets' names and
//! the networks, each with its name and temperature. Out: the bytes. The
//! reader is extract/gpdb.zig. New.
//!
//! Little-endian, no padding: `GPDB`, version 1 or 2 (u32); the net count (u32)
//! and each net's name (u32 length, bytes; 0 for an unnamed net); the
//! network count (u32) and each network: its name (u32 length, bytes), its
//! temperature in K (f64, NaN when unstated), its node and element counts
//! (u32 each), then its columns whole: `node_net` (u32), `node_layer`
//! (u16), `from` and `to` (u32, `0xFFFFFFFF` for ground), `kind` (u8, the
//! order of `extract.network.Kind`) and `value` (f64: Ω, fF, pH). Version 2
//! ends in what the networks leave out: a note count (u32) and each note
//! (u32 length, bytes); a file with none is version 1.
//!
//! Contents:
//! - `pub const magic: [4]u8`, `pub const version: u32`, `pub const noted_version: u32`
//! - `pub const Entry = struct { name, temperature_k, network }`
//! - `pub fn write(w: *std.Io.Writer, net_name: []const ?[]const u8, entries: []const Entry, notes: []const []const u8) std.Io.Writer.Error!void`

const std = @import("std");
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const ParasiticNetwork = @import("extract").network.ParasiticNetwork;

/// The file's first four bytes.
pub const magic = [4]u8{ 'G', 'P', 'D', 'B' };
/// The layout of a file with no note.
pub const version: u32 = 1;
/// The layout of one with notes: a reader that knows only `version` refuses
/// it, rather than take its capacitances for complete.
pub const noted_version: u32 = 2;

/// One network as the file holds it.
pub const Entry = struct {
    /// `nominal`, or the corner's name.
    name: []const u8,
    /// The state's temperature; null writes NaN.
    temperature_k: ?f64,
    network: *const ParasiticNetwork,
};

/// The database of `entries` over nets named `net_name` (one per layout
/// net; null for an unnamed one) to `w` (module doc), `notes` what every
/// network leaves out (`Outputs.left_out`). Asserts every
/// network's nodes lie on those nets.
pub fn write(w: *Writer, net_name: []const ?[]const u8, entries: []const Entry, notes: []const []const u8) Writer.Error!void {
    try w.writeAll(&magic);
    try w.writeInt(u32, if (notes.len == 0) version else noted_version, .little);
    try w.writeInt(u32, @intCast(net_name.len), .little);
    for (net_name) |name| try text(w, name orelse "");
    try w.writeInt(u32, @intCast(entries.len), .little);
    for (entries) |e| {
        const n = e.network;
        for (n.node_net.items) |net| assert(net < net_name.len);
        try text(w, e.name);
        try w.writeInt(u64, @bitCast(e.temperature_k orelse std.math.nan(f64)), .little);
        try w.writeInt(u32, @intCast(n.nodeCount()), .little);
        try w.writeInt(u32, @intCast(n.elementCount()), .little);
        for (n.node_net.items) |v| try w.writeInt(u32, v, .little);
        for (n.node_layer.items) |v| try w.writeInt(u16, @backingInt(v), .little);
        for (n.from.items) |v| try w.writeInt(u32, @backingInt(v), .little);
        for (n.to.items) |v| try w.writeInt(u32, @backingInt(v), .little);
        for (n.kind.items) |v| try w.writeByte(@backingInt(v));
        for (n.value.items) |v| try w.writeInt(u64, @bitCast(v), .little);
    }
    if (notes.len == 0) return;
    try w.writeInt(u32, @intCast(notes.len), .little);
    for (notes) |note| try text(w, note);
}

// ---- private ----

/// A length-prefixed string.
fn text(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeInt(u32, @intCast(s.len), .little);
    try w.writeAll(s);
}

// ---- tests ----

const testing = std.testing;

test "write gives the documented bytes of a one-element network" {
    // Oracle: the spec example in docs/src/reference/pex/database.md, by
    // hand: nets `a` and unnamed, `nominal` at 300 K, one node of net 0 on
    // layer 5 with 2 fF to ground. Planted fault: writing `to` before
    // `from` (red at byte 59).
    var n: ParasiticNetwork = .empty;
    defer n.deinit(testing.allocator);
    try n.node_net.append(testing.allocator, 0);
    try n.node_layer.append(testing.allocator, @fromBackingInt(5));
    try n.push(testing.allocator, .at(0), .ground, .ground_cap, 2);
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try write(&out.writer, &.{ "a", null }, &.{.{ .name = "nominal", .temperature_k = 300, .network = &n }}, &.{});
    const want = "GPDB" ++ "\x01\x00\x00\x00" ++ "\x02\x00\x00\x00" ++ "\x01\x00\x00\x00a" ++ "\x00\x00\x00\x00" ++
        "\x01\x00\x00\x00" ++ "\x07\x00\x00\x00nominal" ++ "\x00\x00\x00\x00\x00\xc0\x72\x40" ++ "\x01\x00\x00\x00" ++ "\x01\x00\x00\x00" ++
        "\x00\x00\x00\x00" ++ "\x05\x00" ++ "\x00\x00\x00\x00" ++ "\xff\xff\xff\xff" ++ "\x01" ++ "\x00\x00\x00\x00\x00\x00\x00\x40";
    try testing.expectEqual(75, want.len);
    try testing.expectEqualSlices(u8, want, out.written());
    // With a note, version 2 and the note after the last network.
    out.clearRetainingCapacity();
    try write(&out.writer, &.{ "a", null }, &.{.{ .name = "nominal", .temperature_k = 300, .network = &n }}, &.{"x y"});
    try testing.expectEqualSlices(u8, "GPDB" ++ "\x02\x00\x00\x00" ++ want[8..] ++ "\x01\x00\x00\x00" ++ "\x03\x00\x00\x00x y", out.written());
}
