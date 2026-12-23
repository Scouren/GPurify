//! The rectilinear sweep against the sweep it replaced
//! (`slab_reference.zig`), ring for ring: the same rings in the same order,
//! each from the same first vertex. In: random rectangles, the figures they
//! merge into (holes, pinches at corners, combs), and raw self-touching
//! rings. Also the area laws the operations obey between them, and every
//! allocation of a boolean failing in turn.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const prop = testgen.prop;
const Rng = testgen.Rng;
const LayerRect = prop.LayerRect;
const fx = @import("fixture.zig");
const reference = @import("slab_reference.zig");
const Rings = geom.boolean.Rings;
const ValidatedLayer = geom.ValidatedLayer;

// ---- private ----

/// Two operands of up to `most` rectangles in `[0, side)²`: the smaller the
/// grid, the more edges and corners they share. One draw in four is a comb
/// or a grid of bars instead, one in eight leaves an operand empty.
fn generate(arena: Allocator, rng: *Rng) Allocator.Error![]const LayerRect {
    var rects: std.ArrayList(LayerRect) = .empty;
    const side = rng.range(3, 24);
    const most = rng.range(2, 40);
    for (0..2) |layer| {
        const l: u16 = @intCast(layer);
        const kind = rng.range(0, 8);
        if (kind == 0) continue;
        if (kind <= 2) {
            // Teeth on a spine, or bars both ways: many holes.
            for (0..@intCast(@divTrunc(side, 2) + 1)) |i| {
                const at: i64 = @intCast(2 * i);
                try rects.append(arena, .{ .layer = l, .box = .{ at, 0, at + 1, side } });
                if (kind == 2) try rects.append(arena, .{ .layer = l, .box = .{ 0, at, side, at + 1 } });
            }
            try rects.append(arena, .{ .layer = l, .box = .{ 0, 0, side, 1 } });
            continue;
        }
        for (0..@intCast(rng.range(1, most))) |_| {
            const x = rng.range(0, side - 1);
            const y = rng.range(0, side - 1);
            const reach = rng.range(2, side + 1);
            const w = rng.range(1, @min(reach, side - x) + 1);
            const h = rng.range(1, @min(reach, side - y) + 1);
            try rects.append(arena, .{ .layer = l, .box = .{ x, y, x + w, y + h } });
        }
    }
    return rects.items;
}

fn property(arena: Allocator, rects: []const LayerRect, why: *prop.Why) anyerror!void {
    var lb: testgen.shapes.LayoutBuilder = .init(2);
    for (rects) |r| _ = try lb.rect(arena, r.layer, r.box[0], r.box[1], r.box[2], r.box[3]);
    var store: geom.GeometryStore = .empty;
    var ids: testgen.shapes.Ids = .{};
    try lb.finish(arena, &store, &ids);
    // Each operand as drawn, then merged.
    var forms: [2][2]ValidatedLayer = @splat(@splat(.empty));
    for (&forms, 0..) |*f, layer| {
        try testing.expectEqual(null, try geom.view.validateLayer(arena, &store, @fromBackingInt(@as(u16, @intCast(layer))), .rectilinear, &f[0]));
        try geom.derive.mergeInto(arena, &f[0], &f[1]);
    }
    for (0..2) |form| {
        const a = &forms[0][form];
        const b = &forms[1][form];
        const minus = try against(arena, a, b, .subtract, why);
        const both = try against(arena, a, b, .intersect, why);
        const either = try against(arena, a, b, .unite, why);
        const other = try against(arena, b, a, .subtract, why);
        if (minus + both + other != either) return why.fail("a - b, a and b, b - a cover {d}, a or b {d}", .{ minus + both + other, either });
        if (either + both != fx.totalArea(&forms[0][1]) + fx.totalArea(&forms[1][1])) return why.fail("inclusion and exclusion", .{});
    }
}

/// `op(a, b)` compared with the reference; returns its area.
fn against(arena: Allocator, a: *const ValidatedLayer, b: *const ValidatedLayer, op: reference.Op, why: *prop.Why) !i128 {
    var got: ValidatedLayer = .empty;
    switch (op) {
        .unite => try geom.boolean.unionInto(arena, a, b, &got),
        .intersect => try geom.boolean.intersectionInto(arena, a, b, &got),
        .subtract => try geom.boolean.subtractionInto(arena, a, b, &got),
    }
    const ra = try fx.ringsOf(arena, a);
    const rb = try fx.ringsOf(arena, b);
    var want: Rings = .{};
    try reference.combineInto(arena, &ra, &rb, op, &want);
    try fx.sameRings(why, @tagName(op), &got, &want);
    return fx.totalArea(&got);
}

test "the cut sweep gives the slab sweep's rings, ring for ring" {
    // Oracle: reference implementation, `slab_reference.zig`: the former
    // sweep, which keeps no state between steps but the winding map. The area
    // laws (a - b, a and b, b - a partition a or b; inclusion and exclusion)
    // are checked on the same results.
    try prop.check(fx.gpa, []const LayerRect, "boolean_rectilinear", 400, &.{}, generate, prop.shrinkRects, property);
}

test "a raw ring that crosses and retraces itself gives the slab sweep's rings" {
    // Oracle: reference implementation, as above, on one closed walk of
    // axis-parallel steps on a small grid: slits, repeated vertices, edges
    // walked twice and loops of either sense. The far corners of the domain
    // are reached by the scale of every fourth walk.
    var arena_state: std.heap.ArenaAllocator = .init(fx.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rng: Rng = .init(0x7AC3);
    for (0..600) |n| {
        _ = arena_state.reset(.retain_capacity);
        const unit: i64 = if (n % 4 == 0) geom.max_abs_dbu / 8 else 1;
        var walk: Rings = .{};
        try walk.reset(arena);
        const turns: usize = @intCast(rng.range(2, 14));
        const first = [2]i64{ unit * rng.range(-8, 9), unit * rng.range(-8, 9) };
        var x, var y = first;
        for (0..turns) |_| {
            try walk.push(arena, x, y);
            x = unit * rng.range(-8, 9);
            try walk.push(arena, x, y);
            y = unit * rng.range(-8, 9);
        }
        // Back to the first vertex along both axes.
        try walk.push(arena, x, y);
        try walk.push(arena, first[0], y);
        try walk.closeRing(arena);
        const nothing: Rings = .{};
        var got: Rings = .{};
        var want: Rings = .{};
        try geom.boolean.canonicalRingsInto(arena, walk.xs.items, walk.ys.items, &got);
        try reference.combineInto(arena, &walk, &nothing, .unite, &want);
        try testing.expectEqualSlices(u32, want.start.items, got.start.items);
        try testing.expectEqualSlices(i64, want.xs.items, got.xs.items);
        try testing.expectEqualSlices(i64, want.ys.items, got.ys.items);
    }
}

test "a boolean frees everything when any allocation fails" {
    // Oracle: std.testing.checkAllAllocationFailures, every allocation of
    // the run failing in turn: OutOfMemory each time and nothing leaked.
    var a = try fx.layerOf(&.{ &.{ .{ 0, 0 }, .{ 9, 0 }, .{ 9, 9 }, .{ 0, 9 } }, &.{ .{ 9, 9 }, .{ 14, 9 }, .{ 14, 14 }, .{ 9, 14 } } }, .rectilinear, false);
    defer a.deinit(fx.gpa);
    var b = try fx.layerOf(&.{&.{ .{ 3, 3 }, .{ 6, 3 }, .{ 6, 6 }, .{ 3, 6 } }}, .rectilinear, false);
    defer b.deinit(fx.gpa);
    try testing.checkAllAllocationFailures(fx.gpa, struct {
        fn subtract(gpa: Allocator, p: *const ValidatedLayer, q: *const ValidatedLayer) !void {
            var out: ValidatedLayer = .empty;
            defer out.deinit(gpa);
            try geom.boolean.subtractionInto(gpa, p, q, &out);
            try testing.expectEqual(@as(u32, 1), out.len());
        }
    }.subtract, .{ &a, &b });
}
