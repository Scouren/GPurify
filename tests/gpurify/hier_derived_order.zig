//! The premise of a derived figure's flat id computed cell by cell: the
//! flat run stores a derived polygon layer's figures in ascending order of
//! each outer ring's least vertex, `x` first, then `y`, so a figure's id is
//! its layer's base plus the rings of the figures whose least vertex comes
//! before its own, a count the hierarchy can make without the flat store.
//! Checked for the operations shipped decks build the layers their local
//! rules read from, over drawn layers and over such derived layers in
//! turn, on random hierarchies, rectilinear and with 45-degree cuts.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const testgen = @import("testgen");
const gpurify = @import("gpurify");
const common = @import("hier_common.zig");
const gpa = testing.allocator;

/// Each derived layer one operation over the drawn `a`, `b` and `v`, then
/// operations over those, two and three deep.
const order_deck =
    \\grid 1nm
    \\layer a = gds(1, 0)
    \\layer b = gds(2, 0)
    \\layer v = gds(3, 0)
    \\layer and_ab = a and b
    \\layer not_ab = a not b
    \\layer or_ab = a or b
    \\layer interacting_ab = a.interacting(b)
    \\layer not_interacting_ab = a.not_interacting(b)
    \\layer outside_ab = a.outside(b)
    \\layer inside_ab = a.inside(b)
    \\layer overlapping_ab = a.overlapping(b)
    \\layer covering_bv = b.covering(v)
    \\layer not_covering_bv = b.not_covering(v)
    \\layer holes_or = or_ab.holes()
    \\layer area_a = a.with_area(>= 0.005um2)
    \\layer width_a = a.with_width(> 60nm)
    \\layer rect_a = a.rectangles()
    \\layer nonrect_a = a.non_rectangles()
    \\layer bbox_a = a.with_bbox_max(>= 200nm)
    \\layer few_or = or_ab.with_holes(< 2)
    \\layer extents_a = a.extents()
    \\layer sized_or = or_ab.sized(15nm)
    \\layer shrunk_a = a.sized(-6nm)
    \\layer gaps_a = a.gaps(< 60nm)
    \\layer gaps_ab = a.gaps(b, < 60nm)
    \\layer and_or = or_ab and v
    \\layer by_and = and_ab.interacting(v)
    \\layer out_or = or_ab.outside(v)
    \\layer not_chain = and_or not not_ab
    \\layer in_not = not_ab.inside(or_ab)
    \\
;

// ---- private ----

/// The least vertex of a ring, `x` first, then `y`.
fn least(xs: []const i64, ys: []const i64) [2]i64 {
    assert(xs.len == ys.len and xs.len >= 3);
    var best: [2]i64 = .{ xs[0], ys[0] };
    for (xs, ys) |x, y| {
        if (x < best[0] or (x == best[0] and y < best[1])) best = .{ x, y };
    }
    return best;
}

/// Counts, per derived layer of `loaded`, the outer rings stored after an
/// outer whose least vertex is not before theirs, into `out_of_order`, and
/// the outers into `outers`; asserts each hole follows an outer.
fn tally(loaded: *const gpurify.Loaded, out_of_order: []u64, outers: []u64) void {
    const layers = &loaded.deck.deck.layers;
    const store = &loaded.store;
    assert(out_of_order.len == layers.len() and outers.len == layers.len());
    for (0..layers.len()) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (!layers.isDerived(layer) or layers.isEdges(layer)) continue;
        const rows = store.polysOnLayer(layer);
        var last: ?[2]i64 = null;
        for (rows.start..rows.end) |row| {
            const ring = store.polyVerts(@fromBackingInt(@intCast(row)));
            if (geom.ops.area2(ring.xs, ring.ys) < 0) {
                assert(last != null);
                continue;
            }
            const key = least(ring.xs, ring.ys);
            if (last) |l| out_of_order[i] += @intFromBool(std.mem.order(i64, &l, &key) != .lt);
            outers[i] += 1;
            last = key;
        }
    }
}

// ---- tests ----

test "a derived layer's figures are stored in order of their least vertex" {
    // Oracle: the property itself, read off the flat run's store (the
    // order the boolean sweeps happen to trace, never recomputed by the
    // check), on 100 seeded hierarchies, half with 45-degree cuts. Every
    // operation in `order_deck` must hold it, over at least 40 outers.
    var names_arena: std.heap.ArenaAllocator = .init(gpa);
    defer names_arena.deinit();
    var out_of_order: [30]u64 = @splat(0);
    var outers: [30]u64 = @splat(0);
    var names: [30][]const u8 = @splat("");
    for (0..100) |seed| {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const a = arena_state.allocator();
        const spread: i32 = if (seed % 4 < 2) 4 else 20;
        const cells = try testgen.hier.generate(a, .{ .seed = seed, .cells = 7, .layers = &common.test_layers, .spread = spread, .slanted = seed % 2 == 1 });
        const loaded = try common.loadCells(a, cells, order_deck);
        const layers = &loaded.deck.deck.layers;
        try testing.expectEqual(@as(u32, out_of_order.len), layers.len());
        tally(&loaded, &out_of_order, &outers);
        if (seed == 0) for (&names, 0..) |*n, i| {
            n.* = try names_arena.allocator().dupe(u8, loaded.strings.resolve(layers.name(@fromBackingInt(@as(u16, @intCast(i))))));
        };
    }
    var failed = false;
    for (names[3..], out_of_order[3..], outers[3..]) |name, bad, n| {
        if (bad != 0 or n < 40) std.debug.print("{s}: {d} of {d} outers out of order\n", .{ name, bad, n });
        failed = failed or bad != 0 or n < 40;
    }
    try testing.expect(!failed);
}
