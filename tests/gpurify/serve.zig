//! The resident layout's edit (catalog FLOW-005), library level: shapes
//! added to and removed from a cell's GDSII bytes. The command-level
//! oracles (every answer equals a cold run) live in src/cli/tests/serve.zig.

const std = @import("std");
const testing = std.testing;
const geom = @import("geom");
const ingest = @import("ingest");
const testgen = @import("testgen");
const serve = @import("gpurify").serve;
const gpa = testing.allocator;
const Library = ingest.gds.Library;
const Shape = serve.Shape;

// An L-shaped ring, counter-clockwise from (0, 0), and the same ring
// clockwise from another vertex.
const l_xs = [_]i32{ 0, 400, 400, 200, 200, 0 };
const l_ys = [_]i32{ 0, 0, 100, 100, 300, 300 };
const l_xs_cw = [_]i32{ 200, 400, 400, 0, 0, 200 };
const l_ys_cw = [_]i32{ 100, 100, 0, 0, 300, 300 };

/// What the GDS parser reads: elements per cell, A's squares on 19/0, and
/// whether A holds the L ring (its vertex set, in any order).
const Census = struct { a: u32, b: u32, squares_a: u32, l_shape: bool };

// ---- private ----

/// Cell A: two equal squares and a bar on 19/0; cell B: a small square.
fn twoCells() ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    try testgen.gds.writeLibrary(gpa, &.{
        .{ .name = "A", .rects = &.{ .{ 19, 0, .{ 0, 0, 100, 100 } }, .{ 19, 0, .{ 0, 0, 100, 100 } }, .{ 19, 0, .{ 200, 0, 300, 50 } } } },
        .{ .name = "B", .rects = &.{.{ 19, 0, .{ 0, 0, 10, 10 } }} },
    }, &bytes);
    return bytes.toOwnedSlice(gpa);
}

fn census(bytes: []const u8) !Census {
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var diag: ingest.gds.Diagnostic = .{};
    var lib = try Library.parse(gpa, bytes, &strings, &diag);
    defer lib.deinit(gpa);
    var out: Census = .{ .a = 0, .b = 0, .squares_a = 0, .l_shape = false };
    for (0..lib.cells.len) |row| {
        const c = lib.cells.get(row);
        const is_a = std.mem.eql(u8, strings.resolve(c.name), "A");
        if (is_a) out.a = c.elem_end - c.elem_start else out.b = c.elem_end - c.elem_start;
        if (!is_a) continue;
        for (c.elem_start..c.elem_end) |e| {
            const el = lib.elems.get(e);
            const xs = lib.xs.items[el.vert_start..][0..el.vert_len];
            const ys = lib.ys.items[el.vert_start..][0..el.vert_len];
            if (el.vert_len == 4 and std.mem.max(i64, xs) == 100 and std.mem.max(i64, ys) == 100) out.squares_a += 1;
            out.l_shape = out.l_shape or (el.layer == 19 and el.datatype == 0 and sameSet(xs, ys, &l_xs, &l_ys));
        }
    }
    return out;
}

/// Whether the ring `xs, ys` has exactly the vertices of `want_x, want_y`.
fn sameSet(xs: []const i64, ys: []const i64, want_x: []const i32, want_y: []const i32) bool {
    if (xs.len != want_x.len) return false;
    for (want_x, want_y) |wx, wy| {
        var found = false;
        for (xs, ys) |x, y| found = found or (x == wx and y == wy);
        if (!found) return false;
    }
    return true;
}

/// `bytes` with one `BOX` element (layer, boxtype, [xlo, ylo, xhi, yhi])
/// written before the first `ENDSTR`, by hand from the record format.
fn withBox(bytes: []const u8, stream: [2]u16, b: [4]i32) ![]u8 {
    var at: usize = 0;
    // One record a pass; the bytes bound the loop.
    while (at + 4 <= bytes.len) {
        if (std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big) == 0x0700) break;
        at += std.mem.readInt(u16, bytes[at..][0..2], .big);
    } else return error.NoEndstr;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, bytes[0..at]);
    try out.appendSlice(gpa, &.{ 0, 4, 0x2D, 0x00 });
    try out.appendSlice(gpa, &.{ 0, 6, 0x0D, 0x02, @intCast(stream[0] >> 8), @truncate(stream[0]) });
    try out.appendSlice(gpa, &.{ 0, 6, 0x2E, 0x02, @intCast(stream[1] >> 8), @truncate(stream[1]) });
    try out.appendSlice(gpa, &.{ 0, 44, 0x10, 0x03 });
    const ring = [5][2]i32{ .{ b[0], b[1] }, .{ b[2], b[1] }, .{ b[2], b[3] }, .{ b[0], b[3] }, .{ b[0], b[1] } };
    for (ring) |p| for (p) |v| {
        var w: [4]u8 = undefined;
        std.mem.writeInt(i32, &w, v, .big);
        try out.appendSlice(gpa, &w);
    };
    try out.appendSlice(gpa, &.{ 0, 4, 0x11, 0x00 });
    try out.appendSlice(gpa, bytes[at..]);
    return out.toOwnedSlice(gpa);
}

test "an added ring, removed as written another way, gives the bytes back" {
    // Oracle: a round trip (the edit's own inverse gives the original bytes
    // byte for byte) and an independent reader: the GDS parser sees one
    // more element in cell A, on 19/0, with the added vertices.
    const original = try twoCells();
    defer gpa.free(original);
    var added: std.ArrayList(u8) = .empty;
    defer added.deinit(gpa);
    var diag: serve.EditDiagnostic = .{};
    try serve.edit.apply(gpa, original, "A", &.{.{ .stream = .{ 19, 0 }, .xs = &l_xs, .ys = &l_ys }}, &.{}, &added, &diag);

    const before = try census(original);
    const after = try census(added.items);
    try testing.expectEqual(before.a + 1, after.a);
    try testing.expectEqual(before.b, after.b);
    try testing.expect(after.l_shape);
    try testing.expect(!before.l_shape);

    var back: std.ArrayList(u8) = .empty;
    defer back.deinit(gpa);
    try serve.edit.apply(gpa, added.items, "A", &.{}, &.{.{ .stream = .{ 19, 0 }, .xs = &l_xs_cw, .ys = &l_ys_cw }}, &back, &diag);
    try testing.expectEqualSlices(u8, original, back.items);
}

test "a removal takes one matching element, the first in file order, in the named cell only" {
    // Oracle: the GDS parser's counts per cell, worked by hand: A holds two
    // equal squares and a bar, B one small square.
    const original = try twoCells();
    defer gpa.free(original);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var diag: serve.EditDiagnostic = .{};
    // The square, clockwise from its top-right corner.
    const sq: Shape = .{ .stream = .{ 19, 0 }, .xs = &.{ 100, 100, 0, 0 }, .ys = &.{ 100, 0, 0, 100 } };
    try serve.edit.apply(gpa, original, "A", &.{}, &.{sq}, &out, &diag);
    const one = try census(out.items);
    try testing.expectEqual(@as(u32, 2), one.a);
    try testing.expectEqual(@as(u32, 1), one.b);
    try testing.expectEqual(@as(u32, 1), one.squares_a);

    out.clearRetainingCapacity();
    try serve.edit.apply(gpa, original, "A", &.{}, &.{ sq, sq }, &out, &diag);
    const none = try census(out.items);
    try testing.expectEqual(@as(u32, 1), none.a);
    try testing.expectEqual(@as(u32, 0), none.squares_a);

    // A third equal square is not there; B's small square is not in A.
    out.clearRetainingCapacity();
    try testing.expectError(error.NoMatch, serve.edit.apply(gpa, original, "A", &.{}, &.{ sq, sq, sq }, &out, &diag));
    try testing.expectEqual(@as(u32, 2), diag.remove);
    try testing.expectEqual(@as(usize, 0), out.items.len);
    const small: Shape = .{ .stream = .{ 19, 0 }, .xs = &.{ 0, 10, 10, 0 }, .ys = &.{ 0, 0, 10, 10 } };
    try testing.expectError(error.NoMatch, serve.edit.apply(gpa, original, "A", &.{}, &.{small}, &out, &diag));
    try testing.expectEqual(@as(u32, 0), diag.remove);
}

test "a removal matches layer and datatype, and a box by its boxtype" {
    // Oracle: a round trip through bytes spliced by hand: a BOX element put
    // before A's ENDSTR, removed again, gives the bytes before the splice.
    const original = try twoCells();
    defer gpa.free(original);
    const boxed = try withBox(original, .{ 19, 7 }, .{ 500, 500, 600, 650 });
    defer gpa.free(boxed);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var diag: serve.EditDiagnostic = .{};
    const box: Shape = .{ .stream = .{ 19, 7 }, .xs = &.{ 600, 600, 500, 500 }, .ys = &.{ 500, 650, 650, 500 } };
    var wrong = box;
    wrong.stream = .{ 19, 0 };
    try testing.expectError(error.NoMatch, serve.edit.apply(gpa, boxed, "A", &.{}, &.{wrong}, &out, &diag));
    try testing.expectError(error.NoCell, serve.edit.apply(gpa, boxed, "C", &.{}, &.{box}, &out, &diag));
    try testing.expectEqual(@as(usize, 0), out.items.len);
    try serve.edit.apply(gpa, boxed, "A", &.{}, &.{box}, &out, &diag);
    try testing.expectEqualSlices(u8, original, out.items);
}
