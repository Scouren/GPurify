//! The octilinear and the any-angle booleans against the sweeps they
//! replaced (`octilinear_reference.zig`, `anyangle_reference.zig`), ring for
//! ring: the same rings in the same order, each from the same first vertex.
//! In: random octilinear shapes and random triangles and quadrilaterals,
//! crossing, touching and nested. Also every allocation of one failing in turn.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const testgen = @import("testgen");
const prop = testgen.prop;
const Rng = testgen.Rng;
const fx = @import("fixture.zig");
const Shape = fx.Shape;
const octilinear = @import("octilinear_reference.zig");
const anyangle = @import("anyangle_reference.zig");
const Op = @import("slab_reference.zig").Op;
const Rings = geom.boolean.Rings;
const ValidatedLayer = geom.ValidatedLayer;

// ---- private ----

/// Two operands of up to 14 octilinear shapes in `[0, 16]²`, spread over a
/// field so that some lie apart.
fn octilinearShapes(arena: Allocator, rng: *Rng) ![]const Shape {
    var list: std.ArrayList(Shape) = .empty;
    const field = rng.range(1, 30);
    for (0..2) |layer| for (0..@intCast(rng.range(0, 15))) |_| {
        const at = [2]i64{ rng.range(0, field), rng.range(0, field) };
        const drawn = try fx.randomOctShape(arena, rng);
        const pts = try arena.alloc([2]i64, drawn.len);
        for (pts, drawn) |*p, d| p.* = .{ d[0] + at[0], d[1] + at[1] };
        try list.append(arena, .{ .layer = @intCast(layer), .pts = pts });
    };
    return list.items;
}

/// Two operands of up to 10 rectangles, triangles and convex quadrilaterals
/// at any angle in a field of 12 to 60 units.
fn skewShapes(arena: Allocator, rng: *Rng) ![]const Shape {
    var list: std.ArrayList(Shape) = .empty;
    const field = rng.range(12, 60);
    for (0..2) |layer| for (0..@intCast(rng.range(0, 11))) |_| {
        const x = rng.range(-field, field);
        const y = rng.range(-field, field);
        const w = rng.range(1, 24);
        const h = rng.range(1, 24);
        const pts = try arena.dupe([2]i64, switch (rng.range(0, 4)) {
            0 => &.{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } },
            1 => &.{ .{ x, y }, .{ x + w, y + rng.range(0, h) }, .{ x + rng.range(0, w), y + h } },
            // A rectangle turned: `(w, h)` and its quarter turn.
            2 => &.{ .{ x, y }, .{ x + w, y + h }, .{ x + w - h, y + h + w }, .{ x - h, y + w } },
            else => &.{ .{ x, y }, .{ x + w, y - rng.range(0, h) }, .{ x + 2 * w, y }, .{ x + w, y + h } },
        });
        try list.append(arena, .{ .layer = @intCast(layer), .pts = pts });
    };
    return list.items;
}

fn shrink(arena: Allocator, shapes: []const Shape) ![]const []const Shape {
    return fx.dropOne(Shape, arena, shapes, false);
}

/// What the engine did with the reference's sweeps (`boolean/root.zig`).
fn wanted(arena: Allocator, a: *const ValidatedLayer, b: *const ValidatedLayer, op: Op, out: *Rings) !void {
    var ra = try fx.ringsOf(arena, a);
    var rb = try fx.ringsOf(arena, b);
    if (!(a.isOctilinear() and b.isOctilinear())) return anyangle.combineInto(arena, &ra, &rb, op, out);
    ra.scale(2);
    rb.scale(2);
    try octilinear.combineInto(arena, &ra, &rb, op, out);
    if (octilinear.offGrid(out)) {
        var snapped: Rings = .{};
        try octilinear.snapInto(arena, out, &snapped);
        try octilinear.combineInto(arena, &snapped, &.{}, .unite, out);
    }
    for (out.xs.items) |*c| c.* = @divExact(c.*, 2);
    for (out.ys.items) |*c| c.* = @divExact(c.*, 2);
}

fn property(arena: Allocator, shapes: []const Shape, why: *prop.Why) anyerror!void {
    var lb: testgen.shapes.LayoutBuilder = .init(2);
    for (shapes) |s| {
        const xs = try arena.alloc(i64, s.pts.len);
        const ys = try arena.alloc(i64, s.pts.len);
        for (s.pts, xs, ys) |p, *x, *y| x.*, y.* = p;
        _ = try lb.push(arena, s.layer, xs, ys);
    }
    var store: geom.GeometryStore = .empty;
    var ids: testgen.shapes.Ids = .{};
    try lb.finish(arena, &store, &ids);
    // Each operand as drawn, then merged: figures with holes and pinches.
    var forms: [2][2]ValidatedLayer = @splat(@splat(.empty));
    for (&forms, 0..) |*f, layer| {
        try testing.expectEqual(null, try geom.view.validateLayer(arena, &store, @fromBackingInt(@as(u16, @intCast(layer))), .any, &f[0]));
        try geom.derive.mergeInto(arena, &f[0], &f[1]);
    }
    for (0..2) |form| for ([_]Op{ .unite, .intersect, .subtract }) |op| {
        const a = &forms[0][form];
        const b = &forms[1][form];
        // Two rectilinear operands take the other sweep.
        if (a.isRectilinear() and b.isRectilinear()) continue;
        var got: ValidatedLayer = .empty;
        switch (op) {
            .unite => try geom.boolean.unionInto(arena, a, b, &got),
            .intersect => try geom.boolean.intersectionInto(arena, a, b, &got),
            .subtract => try geom.boolean.subtractionInto(arena, a, b, &got),
        }
        var want: Rings = .{};
        try wanted(arena, a, b, op, &want);
        try fx.sameRings(why, @tagName(op), &got, &want);
    };
}

test "the arrangement gives the octilinear sweep's rings, ring for ring" {
    // Oracle: reference implementation, `octilinear_reference.zig`: the
    // former sweep, which sorts its whole cut at every vertex and crossing.
    try prop.check(fx.gpa, []const Shape, "boolean_octilinear_rings", 400, &.{}, octilinearShapes, shrink, property);
}

test "the arrangement gives the any-angle sweep's rings, ring for ring" {
    // Oracle: reference implementation, `anyangle_reference.zig`: the former
    // snap rounding over all pairs and the sweep that sorts its whole cut.
    try prop.check(fx.gpa, []const Shape, "boolean_anyangle_rings", 400, &.{}, skewShapes, shrink, property);
}

test "a skew boolean frees everything when any allocation fails" {
    // Oracle: std.testing.checkAllAllocationFailures, every allocation of
    // the run failing in turn: OutOfMemory each time and nothing leaked.
    // The first pair is octilinear with an off-grid crossing, the second not.
    const pairs = [2][2][]const [2]i64{
        .{ &.{ .{ 0, 0 }, .{ 9, 9 }, .{ 0, 9 } }, &.{ .{ 0, 8 }, .{ 7, 1 }, .{ 7, 8 } } },
        .{ &.{ .{ 0, 0 }, .{ 9, 4 }, .{ 0, 9 } }, &.{ .{ 2, 0 }, .{ 8, 1 }, .{ 3, 9 } } },
    };
    for (pairs) |pair| {
        var a = try fx.layerOf(&.{pair[0]}, .any, false);
        defer a.deinit(fx.gpa);
        var b = try fx.layerOf(&.{pair[1]}, .any, false);
        defer b.deinit(fx.gpa);
        try testing.checkAllAllocationFailures(fx.gpa, struct {
            fn intersect(gpa: Allocator, p: *const ValidatedLayer, q: *const ValidatedLayer) !void {
                var out: ValidatedLayer = .empty;
                defer out.deinit(gpa);
                try geom.boolean.intersectionInto(gpa, p, q, &out);
                try testing.expectEqual(@as(u32, 1), out.len());
            }
        }.intersect, .{ &a, &b });
    }
}
