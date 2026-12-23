//! Multi-patterning masks as output (D43): the LELE masks, the SADP parts
//! and the track masks written into the layout by the derived-layer dump
//! and read back through the real reader.
//!
//! Contents: tests only.

const std = @import("std");
const gpurify = @import("gpurify");
const harness = @import("harness.zig");
const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const Allocator = std.mem.Allocator;
const Layout = harness.Layout;
const rdb = gpurify.@"export".rdb;

/// The split layers, dumped in this order from the first free layer.
const deck =
    \\grid 1nm
    \\layer m1 = gds(30, 0)
    \\layer c1 = m1.lele(mask: 1, space: 80nm)
    \\layer c2 = m1.lele(mask: 2, space: 80nm)
    \\layer s1 = m1.track_mask(horizontal, saqp, mask: 1, pitch: 100nm, offset: 50nm)
    \\layer s2 = m1.track_mask(horizontal, saqp, mask: 2, pitch: 100nm, offset: 50nm)
    \\layer s3 = m1.track_mask(horizontal, saqp, mask: 3, pitch: 100nm, offset: 50nm)
    \\
;

// ---- private ----

/// A path of five lines 60 apart (two masks split it), a triangle of
/// lines (no split: a pair shares a mask) and a line alone, all 40 wide on
/// tracks 100 apart.
fn layout(arena: Allocator) !Layout {
    var l: Layout = .{};
    for (0..5) |k| {
        const y: i64 = @intCast(30 + 100 * k);
        try l.rect(arena, "m1", 0, y, 1000, y + 40);
    }
    try l.rect(arena, "m1", 2000, 30, 2040, 600);
    try l.rect(arena, "m1", 2100, 30, 2140, 590);
    try l.rect(arena, "m1", 2000, 650, 2140, 690);
    try l.rect(arena, "m1", 4000, 30, 4100, 70);
    return l;
}

fn load(arena: Allocator, text: []const u8, gds: []const u8) !gpurify.Run {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "t.deck", .data = text });
    try tmp.dir.writeFile(io, .{ .sub_path = "t.gds", .data = gds });
    var diag: gpurify.RunDiagnostic = .{};
    return gpurify.run(gpa, arena, io, tmp.dir, .{ .layout = "t.gds", .deck = "t.deck" }, .{ .reads_layout = true }, &.{}, &diag);
}

/// The number of shapes on the layer named `name`.
fn count(r: *const gpurify.Run, name: []const u8) u32 {
    const layers = &r.loaded.deck.deck.layers;
    for (layers.names.items, 0..) |n, i| {
        if (std.mem.eql(u8, r.loaded.strings.resolve(n), name)) return r.loaded.store.polysOnLayer(@fromBackingInt(@as(u16, @intCast(i)))).len();
    }
    std.debug.panic("no layer {s}", .{name});
}

// ---- tests ----

test "the masks written to the layout read back as the layer, disjoint, and recolour the same" {
    // Oracle: a round trip through the real writer and reader: the dumped
    // masks, read back on the pairs the map names, together are the layer
    // (`lost` and `extra` empty), share nothing, and split again from
    // their union give each mask back (`moved` empty); the three SAQP
    // masks likewise tile the layer.
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const drawn = try layout(arena);
    const gds = try harness.written(arena, deck, &drawn);
    const ran = try load(arena, deck, gds);
    const layers = &ran.loaded.deck.deck.layers;
    var diag: rdb.dump.Diagnostic = .{};
    const first = try rdb.dump.firstFreeLayer(arena, gds, layers, &diag);
    const dumped = try rdb.dump.dumpLayers(arena, gds, &ran.loaded.store, layers, first, &diag);
    var map: std.Io.Writer.Allocating = .init(arena);
    try rdb.dump.writeLayerMap(&map.writer, layers, &ran.loaded.strings, first);
    const want_map = try std.fmt.allocPrint(arena, "{d}/0 : c1\n{d}/0 : c2\n{d}/0 : s1\n{d}/0 : s2\n{d}/0 : s3\n", .{ first, first + 1, first + 2, first + 3, first + 4 });
    try testing.expectEqualStrings(want_map, map.written());
    const back_deck = try std.fmt.allocPrint(arena,
        \\grid 1nm
        \\layer m1 = gds(30, 0)
        \\layer b1 = gds({d}, 0)
        \\layer b2 = gds({d}, 0)
        \\layer q1 = gds({d}, 0)
        \\layer q2 = gds({d}, 0)
        \\layer q3 = gds({d}, 0)
        \\layer both = b1 or b2
        \\layer lost = m1 not both
        \\layer extra = both not m1
        \\layer shared = b1 and b2
        \\layer r1 = both.lele(mask: 1, space: 80nm)
        \\layer moved = (r1 not b1) or (b1 not r1)
        \\layer tiles = q1 or q2 or q3
        \\layer untiled = (m1 not tiles) or (tiles not m1)
        \\layer qshared = (q1 and q2) or (q2 and q3) or (q1 and q3)
        \\
    , .{ first, first + 1, first + 2, first + 3, first + 4 });
    const back = try load(arena, back_deck, dumped);
    for ([_][]const u8{ "lost", "extra", "shared", "moved", "untiled", "qshared" }) |name| {
        testing.expectEqual(@as(u32, 0), count(&back, name)) catch |e| {
            std.debug.print("{s} is not empty\n", .{name});
            return e;
        };
    }
    try testing.expect(count(&back, "b1") > 0 and count(&back, "b2") > 0);
    try testing.expect(count(&back, "q1") > 0 and count(&back, "q2") > 0 and count(&back, "q3") > 0);
}
