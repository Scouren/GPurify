//! The layer operation `.corners(len)` through a deck and a GDS file: which
//! turns of a boundary it marks, by hand and beside KLayout's `corners`.
//! Drawings in boxes have to be merged first, or a seam between two of them
//! would show as corners.
//!
//! Contents: tests only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geom = @import("geom");
const gpurify = @import("gpurify");
const testgen = @import("testgen");
const paths = @import("paths");
const Structure = testgen.gds.Structure;
const gpa = testing.allocator;
const io = testing.io;

const Point = [2]i64;

/// The squares reach 1 nm, so each one's middle is the corner.
const deck =
    \\grid 1nm
    \\layer m = gds(1, 0)
    \\layer turn = m.corners(1nm)
    \\
;

/// The two calls gf180mcu's PL.6 is written with, a marker's middle a line.
const script =
    \\source($input)
    \\m = input(1, 0)
    \\[90.0, -90.0].each { |angle| m.corners(angle).data.each { |c| puts "CORNER #{c.bbox.center.x} #{c.bbox.center.y}" } }
    \\
;

/// A drawing and its right angles, counted by hand.
const Drawing = struct { shapes: Structure, corners: []const Point };

const drawings = [_]Drawing{
    // Two boxes that abut are one straight wire: four corners, none at the seam.
    .{
        .shapes = .{ .name = "wire", .rects = &.{ .{ 1, 0, .{ 0, 0, 100, 300 } }, .{ 1, 0, .{ 0, 300, 100, 600 } } } },
        .corners = &.{ .{ 0, 0 }, .{ 0, 600 }, .{ 100, 0 }, .{ 100, 600 } },
    },
    // An L of two boxes: five corners outward and one inward.
    .{
        .shapes = .{ .name = "ell", .rects = &.{ .{ 1, 0, .{ 0, 0, 1000, 200 } }, .{ 1, 0, .{ 0, 200, 200, 1000 } } } },
        .corners = &.{ .{ 0, 0 }, .{ 0, 1000 }, .{ 200, 200 }, .{ 200, 1000 }, .{ 1000, 0 }, .{ 1000, 200 } },
    },
    // The same L turned by 45 degrees, each (x, y) at (x - y, x + y).
    .{
        .shapes = .{ .name = "turned", .polys = &.{.{ 1, 0, &.{ .{ 0, 0 }, .{ 1000, 1000 }, .{ 800, 1200 }, .{ 0, 400 }, .{ -800, 1200 }, .{ -1000, 1000 } } }} },
        .corners = &.{ .{ -1000, 1000 }, .{ -800, 1200 }, .{ 0, 0 }, .{ 0, 400 }, .{ 800, 1200 }, .{ 1000, 1000 } },
    },
    // A ring of four boxes: its hole has four corners too.
    .{
        .shapes = .{ .name = "ring", .rects = &.{ .{ 1, 0, .{ 0, 0, 900, 100 } }, .{ 1, 0, .{ 0, 800, 900, 900 } }, .{ 1, 0, .{ 0, 100, 100, 800 } }, .{ 1, 0, .{ 800, 100, 900, 800 } } } },
        .corners = &.{ .{ 0, 0 }, .{ 0, 900 }, .{ 100, 100 }, .{ 100, 800 }, .{ 800, 100 }, .{ 800, 800 }, .{ 900, 0 }, .{ 900, 900 } },
    },
    // The same ring turned by 45 degrees: every corner, outward and inward, at
    // each of its four turned places.
    .{
        .shapes = .{ .name = "turned_ring", .polys = &.{
            .{ 1, 0, &.{ .{ 0, 0 }, .{ 900, 900 }, .{ 800, 1000 }, .{ -100, 100 } } },
            .{ 1, 0, &.{ .{ -800, 800 }, .{ 100, 1700 }, .{ 0, 1800 }, .{ -900, 900 } } },
            .{ 1, 0, &.{ .{ -100, 100 }, .{ 0, 200 }, .{ -700, 900 }, .{ -800, 800 } } },
            .{ 1, 0, &.{ .{ 700, 900 }, .{ 800, 1000 }, .{ 100, 1700 }, .{ 0, 1600 } } },
        } },
        .corners = &.{ .{ -900, 900 }, .{ -700, 900 }, .{ 0, 0 }, .{ 0, 200 }, .{ 0, 1600 }, .{ 0, 1800 }, .{ 700, 900 }, .{ 900, 900 } },
    },
    // A corner cut at 45 degrees, by 7 nm, is two turns of 45.
    .{
        .shapes = .{ .name = "cut", .polys = &.{.{ 1, 0, &.{ .{ 0, 0 }, .{ 500, 0 }, .{ 500, 493 }, .{ 493, 500 }, .{ 0, 500 } } }} },
        .corners = &.{ .{ 0, 0 }, .{ 0, 500 }, .{ 500, 0 } },
    },
    // A square with sides along (401, 299) and (-299, 401), and the same one
    // with its last vertex 1 nm off, as rounding leaves it: only the corner
    // between two whole sides, at (401, 299), is still a right angle.
    .{
        .shapes = .{ .name = "skew", .polys = &.{.{ 1, 0, &.{ .{ 0, 0 }, .{ 401, 299 }, .{ 102, 700 }, .{ -299, 401 } } }} },
        .corners = &.{ .{ -299, 401 }, .{ 0, 0 }, .{ 102, 700 }, .{ 401, 299 } },
    },
    .{
        .shapes = .{ .name = "rounded", .polys = &.{.{ 1, 0, &.{ .{ 0, 0 }, .{ 401, 299 }, .{ 102, 700 }, .{ -298, 401 } } }} },
        .corners = &.{.{ 401, 299 }},
    },
};

/// The comparison with KLayout, in the comparison build alone.
const beside_klayout = if (paths.comparison_tests) struct {
    test "corners marks the turns KLayout's corners(90) and corners(-90) mark" {
        // Oracle: KLayout on the same files; it fails, never skips, when
        // `klayout` is not on `PATH`.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "corners.drc", .data = script });
        for (drawings) |d| {
            try draw(a, tmp.dir, d);
            var diag: testgen.oracle.Diagnostic = .{};
            const text = try testgen.oracle.run(a, io, tmp.dir, &.{ "klayout", "-b", "-r", "corners.drc", "-rd", "input=m.gds" }, 120, &diag);
            var theirs: std.ArrayList(Point) = .empty;
            var lines = std.mem.splitScalar(u8, text, '\n');
            while (lines.next()) |line| {
                if (!std.mem.startsWith(u8, line, "CORNER ")) continue;
                var f = std.mem.tokenizeScalar(u8, line["CORNER ".len..], ' ');
                try theirs.append(a, .{ try std.fmt.parseInt(i64, f.next().?, 10), try std.fmt.parseInt(i64, f.next().?, 10) });
            }
            try expectPoints(d.shapes.name, theirs.items, try ours(a, tmp.dir));
        }
    }
} else struct {};

// ---- private ----

/// Writes `d` as `m.gds` in `dir`.
fn draw(a: Allocator, dir: std.Io.Dir, d: Drawing) !void {
    var bytes: std.ArrayList(u8) = .empty;
    try testgen.gds.writeLibrary(a, &.{d.shapes}, &bytes);
    try dir.writeFile(io, .{ .sub_path = "m.gds", .data = bytes.items });
}

/// The corners `deck` marks in `m.gds`.
fn ours(a: Allocator, dir: std.Io.Dir) ![]Point {
    try dir.writeFile(io, .{ .sub_path = "m.deck", .data = deck });
    var strings: geom.StrTable = .empty;
    var diag: gpurify.LoadDiagnostic = .{};
    const die = try gpurify.loadDie(gpa, a, io, dir, "m.gds", "m.deck", &strings, &diag);
    var out: std.ArrayList(Point) = .empty;
    for (die.store.layerBboxes(@fromBackingInt(1))) |b| {
        try testing.expectEqual([2]i64{ 2, 2 }, [2]i64{ b.xhi - b.xlo, b.yhi - b.ylo });
        try out.append(a, .{ b.xlo + 1, b.ylo + 1 });
    }
    return out.items;
}

/// Fails, naming the drawing, unless `got` holds the points of `want`.
fn expectPoints(name: []const u8, want: []Point, got: []Point) !void {
    for ([_][]Point{ want, got }) |points| std.mem.sort(Point, points, {}, before);
    errdefer std.debug.print("drawing {s}: want {any}, got {any}\n", .{ name, want, got });
    try testing.expectEqualSlices(Point, want, got);
}

fn before(_: void, p: Point, q: Point) bool {
    return if (p[0] != q[0]) p[0] < q[0] else p[1] < q[1];
}

// ---- tests ----

test {
    _ = beside_klayout;
}

test "corners marks a drawing's right angles, and none at a seam" {
    // Oracle: the corners of each drawing counted by hand, `drawings`.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (drawings) |d| {
        try draw(a, tmp.dir, d);
        try expectPoints(d.shapes.name, try a.dupe(Point, d.corners), try ours(a, tmp.dir));
    }
}

test "the squares of two near corners are one shape to the operation that reads them" {
    // Oracle: areas by hand. The wire is 100 wide and 600 long: the 200 by 200
    // squares at the two corners of an end overlap by 100, together 300 by 200;
    // those of its other end lie 400 off. A square alone is not over 40000 nm2,
    // so a layer read as already merged would select none.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try draw(a, tmp.dir, drawings[0]);
    try tmp.dir.writeFile(io, .{ .sub_path = "m.deck", .data =
        \\grid 1nm
        \\layer m = gds(1, 0)
        \\layer near = m.corners(100nm)
        \\layer over = near.with_area(> 40000nm2)
        \\
    });
    var strings: geom.StrTable = .empty;
    var diag: gpurify.LoadDiagnostic = .{};
    const die = try gpurify.loadDie(gpa, a, io, tmp.dir, "m.gds", "m.deck", &strings, &diag);
    const over = die.store.layerBboxes(@fromBackingInt(2));
    try testing.expectEqual(2, over.len);
    for (over) |b| try testing.expectEqual([2]i64{ 300, 200 }, [2]i64{ b.xhi - b.xlo, b.yhi - b.ylo });
}
