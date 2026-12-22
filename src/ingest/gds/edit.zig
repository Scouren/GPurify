//! GDS edit: a GDSII stream and boxes on stream pairs → the same stream with
//! one `BOUNDARY` per box added to its first root structure, every other
//! record left byte for byte: a layout edit (density fill, a redundant cut)
//! in the coordinates `flatten` reads. Flattening places every root at the
//! origin, so any root would do. Ported from crates/ingest/src/layout.rs
//! (`gds::with_boxes`). An OASIS file is edited by `oasis/edit.zig`.
//!
//! Contents:
//! - `pub const StreamBox = struct { stream: [2]u16, box: Bbox }`
//! - `pub fn withBoxes(gpa: Allocator, bytes: []const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8`
//! - `pub fn withBoxesIn(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8`
//! - `pub const Placed = struct { drawn, span }`
//! - `pub fn boxesOnInto(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, streams: []const [2]u16, out: *std.ArrayList(Placed), diag: *Diagnostic) Error!void`
//! - `pub fn withoutSpans(gpa: Allocator, bytes: []const u8, spans: []const [2]usize) Allocator.Error![]u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const gds = @import("root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const rec = @import("records.zig");
const oasis = @import("../oasis/root.zig");

/// One box to add, on its GDS layer/datatype pair.
pub const StreamBox = struct { stream: [2]u16, box: Bbox };

/// A box a root structure draws, and the bytes of its element.
pub const Placed = struct { drawn: StreamBox, span: [2]usize };

/// `bytes` with `boxes` added to the first structure (in file order) that no
/// reference places; the caller owns the result. `Truncated` for a stream
/// that does not read to `ENDLIB` or has no root structure;
/// `CoordinateOutOfRange` for a box past GDSII's 32-bit coordinates. OASIS
/// bytes, told by their magic, are edited as `oasis.withBoxes` says.
pub fn withBoxes(gpa: Allocator, bytes: []const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8 {
    return withBoxesIn(gpa, bytes, null, boxes, diag);
}

/// `withBoxes` into the root structure named `root` (null: the first), for
/// a layout of several roots checked as one of them (`--top`). `Truncated`
/// also when no root has that name.
pub fn withBoxesIn(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, boxes: []const StreamBox, diag: *Diagnostic) Error![]u8 {
    if (oasis.isOasis(bytes)) return oasis.withBoxesIn(gpa, bytes, root_name, boxes, diag);
    const root = (try rootOf(gpa, bytes, root_name, diag))[1];

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, bytes.len + boxes.len * 64);
    out.appendSliceAssumeCapacity(bytes[0..root]);
    for (boxes) |sb| {
        const b = sb.box;
        var xy: [40]u8 = undefined;
        const ring = [5][2]i64{ .{ b.xlo, b.ylo }, .{ b.xhi, b.ylo }, .{ b.xhi, b.yhi }, .{ b.xlo, b.yhi }, .{ b.xlo, b.ylo } };
        for (ring, 0..) |p, k| for (p, 0..) |v, axis| {
            const word = std.math.cast(i32, v) orelse {
                diag.coordinate = v;
                return error.CoordinateOutOfRange;
            };
            std.mem.writeInt(i32, xy[k * 8 + axis * 4 ..][0..4], word, .big);
        };
        try put(gpa, &out, .boundary, &.{});
        try put(gpa, &out, .layer, &std.mem.toBytes(std.mem.nativeToBig(u16, sb.stream[0])));
        try put(gpa, &out, .datatype, &std.mem.toBytes(std.mem.nativeToBig(u16, sb.stream[1])));
        try put(gpa, &out, .xy, &xy);
        try put(gpa, &out, .endel, &.{});
    }
    try out.appendSlice(gpa, bytes[root..]);
    return out.toOwnedSlice(gpa);
}

/// Every `BOUNDARY` of GDSII `bytes` that is a rectangle on one of
/// `streams` and drawn in the root `withBoxesIn` would edit, in file order:
/// what an earlier edit added, to be left out by `withoutSpans`.
pub fn boxesOnInto(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, streams: []const [2]u16, out: *std.ArrayList(Placed), diag: *Diagnostic) Error!void {
    assert(!oasis.isOasis(bytes)); // its records lean on the ones before them
    const begin, const end = try rootOf(gpa, bytes, root_name, diag);
    var at = begin;
    while (at < end) {
        const first = try rec.record(bytes, at, diag);
        if (first.tag != .boundary) {
            at = first.next;
            continue;
        }
        const start = at;
        var stream: [2]u16 = @splat(0);
        var box: ?Bbox = null;
        at = first.next;
        while (true) {
            const r = try rec.record(bytes, at, diag);
            switch (r.tag) {
                .layer => stream[0] = try rec.word(r.payload, at, diag),
                .datatype => stream[1] = try rec.word(r.payload, at, diag),
                .xy => box = rectangleOf(r.payload),
                // else: a plex, a property: part of the element, not of its box
                else => {},
            }
            at = r.next;
            if (r.tag == .endel) break;
        }
        const wanted = for (streams) |s| (if (std.meta.eql(s, stream)) break true) else false;
        if (!wanted) continue;
        try out.append(gpa, .{ .drawn = .{ .stream = stream, .box = box orelse continue }, .span = .{ start, at } });
    }
}

/// `bytes` without `spans` (ascending, disjoint); the caller owns the result.
pub fn withoutSpans(gpa: Allocator, bytes: []const u8, spans: []const [2]usize) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, bytes.len);
    var at: usize = 0;
    for (spans) |s| {
        assert(at <= s[0] and s[0] < s[1]);
        out.appendSliceAssumeCapacity(bytes[at..s[0]]);
        at = s[1];
    }
    assert(at <= bytes.len);
    out.appendSliceAssumeCapacity(bytes[at..]);
    return out.toOwnedSlice(gpa);
}

// ---- private ----

/// Where the structure `withBoxesIn` edits has its elements: from after its
/// name to its `ENDSTR`.
fn rootOf(gpa: Allocator, bytes: []const u8, root_name: ?[]const u8, diag: *Diagnostic) Error![2]usize {
    var ends: std.ArrayList(struct { name: []const u8, span: [2]usize }) = .empty;
    defer ends.deinit(gpa);
    var placed: std.ArrayList([]const u8) = .empty;
    defer placed.deinit(gpa);
    var name: []const u8 = "";
    var begin: usize = 0;
    var at: usize = 0;
    while (true) {
        const r = try rec.record(bytes, at, diag);
        switch (r.tag) {
            .strname => {
                name = rec.ascii(r.payload);
                begin = r.next;
            },
            .sname => try placed.append(gpa, rec.ascii(r.payload)),
            .endstr => {
                try ends.append(gpa, .{ .name = name, .span = .{ begin, at } });
                name = "";
            },
            .endlib => break,
            // else: the tag set is open; only the names and ends matter here
            else => {},
        }
        at = r.next;
    }
    return for (ends.items) |e| {
        const is_placed = for (placed.items) |p| {
            if (std.mem.eql(u8, p, e.name)) break true;
        } else false;
        const named = if (root_name) |want| std.mem.eql(u8, want, e.name) else true;
        if (!is_placed and named) break e.span;
    } else rec.truncated(diag, at);
}

/// The rectangle an `XY` payload draws, null when it draws none: four
/// corners and the first again, each step along one axis.
fn rectangleOf(payload: []const u8) ?Bbox {
    if (payload.len != 40) return null;
    var p: [5][2]i64 = undefined;
    for (&p, 0..) |*q, i| q.* = rec.xy(payload[i * 8 ..][0..8]);
    if (!std.meta.eql(p[0], p[4])) return null;
    const flat_first = p[0][1] == p[1][1];
    for (0..4) |i| {
        // The steps alternate between the axes, each of some length.
        const along: usize = if ((i % 2 == 0) == flat_first) 0 else 1;
        if (p[i][1 - along] != p[i + 1][1 - along] or p[i][along] == p[i + 1][along]) return null;
    }
    return .{ .xlo = @min(p[0][0], p[2][0]), .ylo = @min(p[0][1], p[2][1]), .xhi = @max(p[0][0], p[2][0]), .yhi = @max(p[0][1], p[2][1]) };
}

fn put(gpa: Allocator, out: *std.ArrayList(u8), tag: rec.Tag, payload: []const u8) Allocator.Error!void {
    const head = [2]u16{ @intCast(payload.len + 4), @backingInt(tag) };
    for (head) |h| try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToBig(u16, h)));
    try out.appendSlice(gpa, payload);
}

// ---- tests ----

test "boxes land in the first root and read back where they were placed" {
    // Oracle: construct-from-answer. `TOP` places `LEAF`, so `TOP` is the
    // first root; the edited stream parses with one more element there, a
    // box at the coordinates given, and `LEAF` untouched. A box past i32 is
    // refused by value.
    const fixture = @import("fixture.zig");
    const testing = std.testing;
    const tgpa = testing.allocator;
    const sq: fixture.Boundary = .{ .layer = 68, .datatype = 20, .xs = &.{ 0, 400, 400, 0 }, .ys = &.{ 0, 0, 400, 400 } };
    const bytes = try fixture.library(tgpa, &.{ .{ .name = "LEAF", .boundaries = &.{sq} }, .{ .name = "TOP", .refs = &.{.{ .cell = "LEAF" }} } }, 1e-9);
    defer tgpa.free(bytes);
    var diag: Diagnostic = .{};
    const edited = try withBoxes(tgpa, bytes, &.{.{ .stream = .{ 1, 2 }, .box = .{ .xlo = -5, .ylo = 10, .xhi = 20, .yhi = 30 } }}, &diag);
    defer tgpa.free(edited);
    var strings: geom.StrTable = .empty;
    defer strings.deinit(tgpa);
    var lib = try gds.Library.parse(tgpa, edited, &strings, &diag);
    defer lib.deinit(tgpa);
    const top = lib.cells.get(1);
    try testing.expectEqual(1, top.elem_end - top.elem_start);
    const e = lib.elems.get(top.elem_start);
    try testing.expectEqual([2]u16{ 1, 2 }, [2]u16{ e.layer, e.datatype });
    try testing.expectEqualSlices(i64, &.{ -5, 20, 20, -5 }, lib.xs.items[e.vert_start..][0..4]);
    try testing.expectEqualSlices(i64, &.{ 10, 10, 30, 30 }, lib.ys.items[e.vert_start..][0..4]);
    const leaf = lib.cells.get(0);
    try testing.expectEqual(1, leaf.elem_end - leaf.elem_start);
    try testing.expectError(error.CoordinateOutOfRange, withBoxes(tgpa, bytes, &.{.{ .stream = .{ 1, 2 }, .box = .{ .xlo = 0, .ylo = 0, .xhi = 1 << 31, .yhi = 1 } }}, &diag));
    try testing.expectEqual(1 << 31, diag.coordinate);
}

test "boxes land in the named root, and a name no root has is refused" {
    // Oracle: construct-from-answer. `A` and `B` are both roots; boxes for
    // `B` add one element to `B` and none to `A`; `LEAF`, placed by `B`,
    // is no root to name.
    const fixture = @import("fixture.zig");
    const testing = std.testing;
    const tgpa = testing.allocator;
    const sq: fixture.Boundary = .{ .layer = 68, .datatype = 20, .xs = &.{ 0, 400, 400, 0 }, .ys = &.{ 0, 0, 400, 400 } };
    const bytes = try fixture.library(tgpa, &.{ .{ .name = "A", .boundaries = &.{sq} }, .{ .name = "LEAF", .boundaries = &.{sq} }, .{ .name = "B", .refs = &.{.{ .cell = "LEAF" }} } }, 1e-9);
    defer tgpa.free(bytes);
    var diag: Diagnostic = .{};
    const box: StreamBox = .{ .stream = .{ 1, 2 }, .box = .{ .xlo = 0, .ylo = 0, .xhi = 10, .yhi = 10 } };
    const edited = try withBoxesIn(tgpa, bytes, "B", &.{box}, &diag);
    defer tgpa.free(edited);
    var strings: geom.StrTable = .empty;
    defer strings.deinit(tgpa);
    var lib = try gds.Library.parse(tgpa, edited, &strings, &diag);
    defer lib.deinit(tgpa);
    for ([_]u32{ 1, 1, 1 }, 0..) |want, c| {
        const cell = lib.cells.get(c);
        try testing.expectEqual(want, cell.elem_end - cell.elem_start);
    }
    try testing.expectError(error.Truncated, withBoxesIn(tgpa, bytes, "LEAF", &.{box}, &diag));
}

test "boxes added are found again, and left out give the bytes before" {
    // Oracle: round trip. Adding boxes, finding them by stream pair and
    // leaving their spans out restores every byte; a triangle and a box on
    // another pair are not found.
    const fixture = @import("fixture.zig");
    const testing = std.testing;
    const tgpa = testing.allocator;
    const tri: fixture.Boundary = .{ .layer = 1, .datatype = 2, .xs = &.{ 0, 400, 400 }, .ys = &.{ 0, 0, 400 } };
    const sq: fixture.Boundary = .{ .layer = 1, .datatype = 3, .xs = &.{ 0, 400, 400, 0 }, .ys = &.{ 0, 0, 400, 400 } };
    const bytes = try fixture.library(tgpa, &.{ .{ .name = "A", .boundaries = &.{ tri, sq } }, .{ .name = "B", .boundaries = &.{ sq, tri } } }, 1e-9);
    defer tgpa.free(bytes);
    var diag: Diagnostic = .{};
    const boxes = [_]StreamBox{ .{ .stream = .{ 1, 2 }, .box = .{ .xlo = -5, .ylo = 0, .xhi = 10, .yhi = 20 } }, .{ .stream = .{ 1, 2 }, .box = .{ .xlo = 30, .ylo = 0, .xhi = 40, .yhi = 10 } } };
    const edited = try withBoxesIn(tgpa, bytes, "B", &boxes, &diag);
    defer tgpa.free(edited);
    var found: std.ArrayList(Placed) = .empty;
    defer found.deinit(tgpa);
    try boxesOnInto(tgpa, edited, "A", &.{.{ 1, 2 }}, &found, &diag);
    try testing.expectEqual(0, found.items.len);
    try boxesOnInto(tgpa, edited, "B", &.{.{ 1, 2 }}, &found, &diag);
    try testing.expectEqual(2, found.items.len);
    for (found.items, boxes) |f, b| try testing.expectEqual(b, f.drawn);
    const back = try withoutSpans(tgpa, edited, &.{ found.items[0].span, found.items[1].span });
    defer tgpa.free(back);
    try testing.expectEqualSlices(u8, bytes, back);
}
