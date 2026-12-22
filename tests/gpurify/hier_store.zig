//! The hierarchical store against the flattener: on every corpus layout,
//! the shipped-deck fixtures, the synthetic benchmark layouts and random
//! hierarchies, the store expanded by a walk of its own equals the flat
//! store ring for ring, its instance counts equal a count by expansion,
//! and each layer's own rings times their instances sum to the flat count.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const paths = @import("paths");
const geom = @import("geom");
const LayerId = geom.LayerId;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Place = hier.Place;
const ingest = @import("ingest");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const fixtures = @import("fixtures.zig");
const common = @import("hier_common.zig");
const gpa = testing.allocator;
const io = testing.io;

/// Walks the store from its roots, placing every ring, and counts each
/// cell's visits: the flattener's walk redone over the store's tables.
const Expand = struct {
    hs: *const HierStore,
    builder: geom.GeometryStoreBuilder = .empty,
    scratch: hier.Scratch = .{},
    visits: []u64,

    fn visit(e: *Expand, arena: Allocator, cell: CellId, at: Place, depth: u32) !void {
        try testing.expect(depth < 64);
        e.visits[@backingInt(cell)] += 1;
        const rings = e.hs.rings(cell);
        for (rings.start..rings.end) |ring| try testing.expect(try e.hs.pushPlaced(arena, @intCast(ring), at, &e.scratch, &e.builder));
        const refs = e.hs.refs(cell);
        for (refs.start..refs.end) |ref| {
            for (0..e.hs.ref_rows.items[ref]) |row| for (0..e.hs.ref_cols.items[ref]) |col| {
                const child = at.compose(e.hs.elementPlace(@intCast(ref), @intCast(row), @intCast(col))).?;
                try e.visit(arena, e.hs.ref_child.items[ref], child, depth + 1);
            };
        }
    }
};

// ---- private ----

/// The store of `loaded`'s library, as the hierarchical DRC builds it.
fn storeOf(arena: Allocator, loaded: *const gpurify.Loaded) !HierStore {
    var hs: HierStore = .empty;
    var diag: ingest.gds.Diagnostic = .{};
    try ingest.layout.hierarchyInto(arena, &loaded.library.?, &loaded.deck.deck.layers, .reject, &hs, &diag);
    return hs;
}

/// The three oracles of the module doc on one loaded layout.
fn expectConserved(arena: Allocator, loaded: *const gpurify.Loaded) !void {
    const hs = try storeOf(arena, loaded);
    const store = &loaded.store;
    const drawn: u16 = @intCast(if (loaded.deck.drc.first_derived) |l| @backingInt(l) else store.layerCount());
    var e: Expand = .{ .hs = &hs, .visits = try arena.alloc(u64, hs.cellCount()) };
    @memset(e.visits, 0);
    for (hs.roots.items) |root| try e.visit(arena, root, .identity, 0);
    var expanded: geom.GeometryStore = .empty;
    var perm: std.ArrayList(u32) = .empty;
    try e.builder.finish(arena, hs.layer_count, &expanded, &perm);
    for (0..drawn) |l| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(l)));
        const want = store.polysOnLayer(layer);
        const got = expanded.polysOnLayer(layer);
        try testing.expectEqual(want.len(), got.len());
        for (want.start..want.end, got.start..got.end) |w, g| {
            const a = store.polyVerts(@fromBackingInt(@intCast(w)));
            const b = expanded.polyVerts(@fromBackingInt(@intCast(g)));
            try testing.expectEqualSlices(i64, a.xs, b.xs);
            try testing.expectEqualSlices(i64, a.ys, b.ys);
        }
        // Conservation: own rings times instances, and the roots' counts.
        var total: u64 = 0;
        var from_roots: u64 = 0;
        for (0..hs.cellCount()) |c| {
            const cell: CellId = @fromBackingInt(@intCast(c));
            const own = if (hs.layerRow(cell, layer)) |r| hs.layer_own.items[r] else hier.Rows{ .start = 0, .end = 0 };
            total += hs.instances.items[c] * (own.end - own.start);
        }
        for (hs.roots.items) |root| from_roots += if (hs.layerRow(root, layer)) |r| hs.layer_flat.items[r] else 0;
        try testing.expectEqual(@as(u64, want.len()), total);
        try testing.expectEqual(@as(u64, want.len()), from_roots);
    }
    try testing.expectEqualSlices(u64, e.visits, hs.instances.items);
}

// ---- tests ----

test "the hierarchical store expands to the flat store on every corpus layout" {
    // Oracle: round trip and model. The flattener's store (an independent
    // walk over the parsed library) equals this file's walk over the
    // hierarchical store, vertex for vertex; instance counts equal visits
    // counted by expansion; own rings times instances equal the flat count.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    _ = try fixtures.ensure(gpa, root);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const cases = try fixtures.cases(arena_state.allocator(), root, "expectations.json");
    try testing.expect(cases.len > 100);
    for (cases) |case| {
        var case_arena: std.heap.ArenaAllocator = .init(gpa);
        defer case_arena.deinit();
        const a = case_arena.allocator();
        const layout = try std.fmt.allocPrint(a, "tests/fixtures/{s}/{s}.gds", .{ case.domain, case.id });
        var diag: gpurify.LoadDiagnostic = .{};
        const loaded = try gpurify.load(gpa, a, io, root, .{ .layout = layout, .deck = "tests/fixtures/params.deck" }, &.{}, &diag);
        expectConserved(a, &loaded) catch |err| {
            std.debug.print("case {s}\n", .{case.id});
            return err;
        };
    }
}

test "the hierarchical store expands to the flat store on the shipped-deck fixtures" {
    // Oracle: as above, on the ASAP7 cells under the shipped ASAP7 deck.
    var root = try std.Io.Dir.cwd().openDir(io, paths.root, .{});
    defer root.close(io);
    var dir = try root.openDir(io, "tests/fixtures/asap7", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var seen: u32 = 0;
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".gds")) continue;
        var case_arena: std.heap.ArenaAllocator = .init(gpa);
        defer case_arena.deinit();
        var diag: gpurify.LoadDiagnostic = .{};
        const loaded = try gpurify.load(gpa, case_arena.allocator(), io, dir, .{ .layout = entry.name, .deck = "asap7" }, &gpurify.pdks.decks, &diag);
        try expectConserved(case_arena.allocator(), &loaded);
        seen += 1;
    }
    try testing.expect(seen >= 8);
}

test "the hierarchical store expands to the flat store on random and synthetic hierarchies" {
    // Oracle: as above, on 60 random hierarchies (200 under -Dslow-tests:
    // every orientation, magnification, overlapping and skewed arrays) and
    // three synthetic benchmark layouts (arrays of arrays, three levels).
    for (0..if (paths.slow_tests) 200 else 60) |seed| {
        var case_arena: std.heap.ArenaAllocator = .init(gpa);
        defer case_arena.deinit();
        const a = case_arena.allocator();
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers });
        const loaded = try common.loadCells(a, cells, common.test_deck);
        expectConserved(a, &loaded) catch |err| {
            std.debug.print("seed {d}\n", .{seed});
            return err;
        };
    }
    for ([_]u64{ 1, 2, 3 }) |seed| {
        var case_arena: std.heap.ArenaAllocator = .init(gpa);
        defer case_arena.deinit();
        const a = case_arena.allocator();
        const s = try testgen.synth.generate(a, .{ .seed = seed, .shapes = 5_000 });
        var deck: std.Io.Writer.Allocating = .init(a);
        try testgen.synth.scripts.deckText(&deck.writer, s.window);
        const loaded = try common.loadCells(a, s.cells, deck.written());
        try expectConserved(a, &loaded);
    }
}
