//! A run that reads a derived layer its load left out stops, in every build
//! mode: `left_out kept` computes three layers and exits 0; `left_out
//! dropped` plants a missing reader (the layer the third is made from is
//! said to be read by nothing) and must stop with the layer's number;
//! `left_out freed` says only the third layer reads it, so the derivation
//! succeeds and frees it, and a read of it after must stop the same way, not
//! find an empty layer. A program and not a test, since the stop ends the
//! process; build.zig runs all three in the build's mode and in ReleaseFast
//! (`test-ingest`).
//!
//! Contents: `main`

const std = @import("std");
const geom = @import("geom");
const ingest = @import("ingest");
const LayerId = geom.LayerId;

/// `mid` is layer 2, `top` 3.
const text = "grid 1nm\nlayer a = gds(1, 0)\nlayer b = gds(2, 0)\nlayer mid = a and b\nlayer top = mid or b\n";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const arena = init.arena.allocator();
    if (args.len != 2) return error.Usage;
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    var deck = try ingest.deck.parseDeck(arena, arena, text, try .init(1000), &strings, &diag);
    const freed = std.mem.eql(u8, args[1], "freed");
    if (std.mem.eql(u8, args[1], "dropped")) deck.layers.uses = &.{ .check, .check, .none, .check };
    if (freed) deck.layers.uses = &.{ .check, .check, .operand, .check };
    var builder: geom.GeometryStoreBuilder = .empty;
    for ([_]i32{ 0, 50 }, 0..) |x, l| {
        _ = try builder.push(arena, @fromBackingInt(@as(u16, @intCast(l))), &.{ x, x + 100, x + 100, x }, &.{ 0, 0, 100, 100 });
    }
    var store: geom.GeometryStore = .empty;
    var order: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(deck.layers.len()), &store, &order);
    try ingest.layout.deriveLayersInto(arena, &store, &deck.layers, &.{}, &strings, &.{});
    if (store.polysOnLayer(@as(LayerId, @fromBackingInt(3))).len() != 1) return error.WrongLayer;
    // What a missing reader would see; it must not return.
    if (freed) std.debug.print("a freed layer read as {d} shapes\n", .{store.polysOnLayer(@as(LayerId, @fromBackingInt(2))).len()});
}
