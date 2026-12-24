//! A run that reads a derived layer its load left out stops, in every build
//! mode: `left_out kept` computes four layers and exits 0; `left_out
//! dropped` plants a missing reader (`mid`, which `top` is made from, is
//! said to be read by nothing) and must stop with the layer's name;
//! `left_out freed` says only `top` reads it, so the derivation succeeds and
//! frees it, and a read of it after must stop the same way, not find an
//! empty layer. `dropped_edges` and `freed_edges` do the same to `rim`, an
//! edge layer `band` is made from. A program and not a test, since the stop
//! ends the process; build.zig runs all five in the build's mode and in
//! ReleaseFast (`test-ingest`).
//!
//! Contents: `main`

const std = @import("std");
const geom = @import("geom");
const ingest = @import("ingest");
const LayerId = geom.LayerId;

const text = "grid 1nm\nlayer a = gds(1, 0)\nlayer b = gds(2, 0)\nlayer mid = a and b\nlayer top = mid or b\nlayer rim = a.edges()\nlayer band = rim.extended(begin: 0nm, end: 0nm, out: 0nm, in: 5nm)\n";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const arena = init.arena.allocator();
    if (args.len != 2) return error.Usage;
    var strings: geom.StrTable = .empty;
    var diag: ingest.deck.Diag = .{};
    var deck = try ingest.deck.parseDeck(arena, arena, text, try .init(1000), &strings, &diag);
    const freed = std.mem.startsWith(u8, args[1], "freed");
    const edges = std.mem.endsWith(u8, args[1], "_edges");
    const left: LayerId = deck.layers.id(&strings, if (edges) "rim" else "mid").?;
    if (!std.mem.eql(u8, args[1], "kept")) {
        const uses = try arena.alloc(ingest.deck.LayerTable.Use, deck.layers.len());
        @memset(uses, .check);
        uses[@backingInt(left)] = if (freed) .operand else .none;
        deck.layers.uses = uses;
    }
    var builder: geom.GeometryStoreBuilder = .empty;
    for ([_]i32{ 0, 50 }, 0..) |x, l| {
        _ = try builder.push(arena, @fromBackingInt(@as(u16, @intCast(l))), &.{ x, x + 100, x + 100, x }, &.{ 0, 0, 100, 100 });
    }
    var store: geom.GeometryStore = .empty;
    var order: std.ArrayList(u32) = .empty;
    try builder.finish(arena, @intCast(deck.layers.len()), &store, &order);
    try ingest.layout.deriveLayersInto(arena, &store, &deck.layers, &.{}, &strings, &.{});
    if (store.polysOnLayer(deck.layers.id(&strings, "top").?).len() != 1) return error.WrongLayer;
    if (store.polysOnLayer(deck.layers.id(&strings, "band").?).len() != 4) return error.WrongLayer;
    // What a missing reader would see; it must not return.
    if (freed) std.debug.print("a freed layer read as {d} shapes\n", .{if (edges) store.edgesOnLayer(left).len else store.polysOnLayer(left).len()});
}
