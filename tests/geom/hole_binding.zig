//! Which outer each hole of a layer is bound to, for whole layers of nested,
//! overlapping and touching rings: `validateLayer` against the plain rule,
//! ring by ring.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const testgen = @import("testgen");
const GeometryStore = geom.GeometryStore;
const PolyId = geom.PolyId;
const Rng = testgen.Rng;
const gpa = testing.allocator;

const layer: geom.LayerId = @fromBackingInt(0);
const none = std.math.maxInt(u32);

// ---- private ----

fn pid(row: usize) PolyId {
    return @fromBackingInt(@intCast(row));
}

fn isHole(store: *const GeometryStore, row: usize) bool {
    const r = store.polyVerts(pid(row));
    return geom.ops.windingOf(r.xs, r.ys).? == .cw;
}

/// The rule as it stands without an index or a sweep: the row of `hole`'s
/// outer, or `none`.
fn ownerOf(store: *const GeometryStore, hole: usize) u32 {
    var row = hole;
    while (row > 0) {
        row -= 1;
        if (isHole(store, row)) continue;
        if (contains(store, row, hole)) return @intCast(row);
        break;
    }
    var best: u32 = none;
    for (0..store.polyCount()) |outer| {
        if (isHole(store, outer) or !contains(store, outer, hole)) continue;
        if (best == none or store.polyBbox(pid(outer)).area() < store.polyBbox(pid(best)).area()) best = @intCast(outer);
    }
    return best;
}

/// Whether `outer`'s box holds `hole`'s and its ring the hole's first vertex,
/// by a scan of the ring.
fn contains(store: *const GeometryStore, outer: usize, hole: usize) bool {
    if (!store.polyBbox(pid(outer)).contains(store.polyBbox(pid(hole)))) return false;
    return store.polyContainsPoint(pid(outer), store.firstVertex(pid(hole)));
}

/// A counter-clockwise block at `(x, y)` with `teeth` teeth down its left side
/// and up its right one, each square, slanted at 45 degrees or skew.
fn comb(rng: *Rng, x: i64, y: i64, width: i64, teeth: usize, xs: *std.ArrayList(i64), ys: *std.ArrayList(i64)) !void {
    xs.clearRetainingCapacity();
    ys.clearRetainingCapacity();
    const height: i64 = @intCast(20 * teeth);
    for ([_]bool{ true, false }) |up| for (0..teeth) |k| {
        const from: i64 = @intCast(20 * k);
        const side = if (up) x + width else x;
        const out: i64 = if (up) 10 else -10;
        const base = if (up) y + from else y + height - from;
        const step: i64 = if (up) 10 else -10;
        try xs.append(gpa, side);
        try ys.append(gpa, base);
        switch (rng.below(3)) {
            0 => {
                try xs.appendSlice(gpa, &.{ side + out, side + out, side });
                try ys.appendSlice(gpa, &.{ base, base + step, base + step });
            },
            1 => {
                try xs.appendSlice(gpa, &.{side + out});
                try ys.appendSlice(gpa, &.{base + step});
            },
            else => {
                try xs.appendSlice(gpa, &.{side + @divTrunc(out, 2)});
                try ys.appendSlice(gpa, &.{base + step});
            },
        }
    };
    try xs.append(gpa, x);
    try ys.append(gpa, y);
}

/// A box from any of its corners, or a diamond, one way round or the other.
fn small(rng: *Rng, x: i64, y: i64, w: i64, h: i64, hole: bool, xs: *[4]i64, ys: *[4]i64) void {
    const boxed = rng.below(4) != 0;
    const cx: [4]i64 = if (boxed) .{ x, x + w, x + w, x } else .{ x, x + w, x + 2 * w, x + w };
    const cy: [4]i64 = if (boxed) .{ y, y, y + h, y + h } else .{ y, y - w, y, y + w };
    const turn: usize = @intCast(rng.below(4));
    for (0..4) |i| {
        const at = (turn + if (hole) 4 - i else i) % 4;
        xs[i] = cx[at];
        ys[i] = cy[at];
    }
}

test "every hole is bound to the outer a scan of the rings gives it" {
    // Oracle: reference implementation, the rule by a scan of each ring
    // (`ownerOf`), on layers of random rings in random order over a grid of
    // 10 nm: large combs whose teeth end at the holes' heights, boxes and
    // diamonds inside and outside holes, and touching them. The first hole
    // without an outer is the defect, by row.
    var bound: usize = 0;
    var orphans: usize = 0;
    var nested: usize = 0;
    var xs: std.ArrayList(i64) = .empty;
    defer xs.deinit(gpa);
    var ys: std.ArrayList(i64) = .empty;
    defer ys.deinit(gpa);
    for (0..120) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var rng: Rng = .init(seed);
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        // Half the layers hold one comb and its holes after it, as a union
        // leaves them, and half are shuffled, some without the first comb's
        // room for every hole.
        const united = seed % 2 == 0;
        const holes: usize = 150;
        for (0..if (united) 1 else 3) |k| {
            const at: i64 = @intCast(100 * k);
            try comb(&rng, at, at, 1200, 60, &xs, &ys);
            _ = try builder.push(gpa, layer, xs.items, ys.items);
        }
        const stray: u64 = if (seed % 8 == 1) 160 else 118;
        for (0..holes * 2) |k| {
            const hole = if (united) k < holes or rng.below(2) == 0 else rng.below(2) == 0;
            const x: i64 = @intCast(10 * rng.below(stray));
            const y: i64 = @intCast(10 * (1 + rng.below(115)));
            var bx: [4]i64 = undefined;
            var by: [4]i64 = undefined;
            const width: i64 = if (hole) 10 else 30;
            small(&rng, x, y, width, 10 * @as(i64, @intCast(1 + rng.below(4))), hole, &bx, &by);
            _ = try builder.push(gpa, layer, &bx, &by);
        }
        if (!united) {
            // Another comb last, so a hole's own outer is not always a comb.
            try comb(&rng, 0, 0, 1300, 60, &xs, &ys);
            _ = try builder.push(gpa, layer, xs.items, ys.items);
        }
        var store: GeometryStore = .empty;
        defer store.deinit(gpa);
        var order: std.ArrayList(u32) = .empty;
        defer order.deinit(gpa);
        try builder.finish(gpa, 1, &store, &order);
        var out: geom.ValidatedLayer = .empty;
        defer out.deinit(gpa);
        const defect = try geom.view.validateLayer(gpa, &store, layer, .any, &out);

        const lost: ?usize = for (0..store.polyCount()) |row| {
            if (isHole(&store, row) and ownerOf(&store, row) == none) break row;
        } else null;
        if (lost) |row| {
            orphans += 1;
            try testing.expectEqual(geom.view.Defect{ .orphan_hole = pid(row) }, defect.?);
            continue;
        }
        try testing.expectEqual(null, defect);
        for (0..out.len()) |i| {
            const poly = out.get(@intCast(i));
            for (1..poly.ringCount()) |k| {
                const hole = @backingInt(poly.row(@intCast(k)));
                errdefer std.debug.print("hole on row {d}\n", .{hole});
                try testing.expectEqual(ownerOf(&store, hole), @backingInt(poly.provenance()));
                bound += 1;
                nested += @intFromBool(poly.outer().xs.len == 4);
            }
        }
    }
    errdefer std.debug.print("{d} bound, {d} of them in a small ring, {d} layers with an orphan\n", .{ bound, nested, orphans });
    try testing.expect(bound > 10_000 and nested > 500 and orphans > 5);
}
