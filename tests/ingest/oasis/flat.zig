//! What a layout draws, as sorted text lines a test compares across readers
//! and against KLayout's own reading (`tests/fixtures/oasis/dump.rb`): every
//! shape of every root, placed, as `L/D poly x,y ...` (`hole` for a ring a
//! keyhole split off), every text as `L/T text S x,y`. A ring is written
//! canonically, so two readings of one region compare equal whatever vertex
//! a writer started at, its winding, and its repeated or collinear vertices.
//! The placing here is this file's own walk, not `flatten`'s.
//!
//! Contents:
//! - `pub fn linesOf(arena: Allocator, lib: *const gds.Library, strings: *const geom.StrTable) ![][]const u8`
//! - `pub fn canonicalLine(arena: Allocator, line: []const u8) ![]const u8`
//! - `pub fn expectSameLines(name: []const u8, want: []const []const u8, got: []const []const u8) !void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const ingest = @import("ingest");
const geom = @import("geom");
const gds = ingest.gds;

const Walk = struct {
    arena: Allocator,
    lib: *const gds.Library,
    strings: *const geom.StrTable,
    lines: std.ArrayList([]const u8) = .empty,
    pts: std.ArrayList([2]i64) = .empty,

    fn visit(w: *Walk, cell: u32, x: gds.Xform, depth: u32) !void {
        assert(depth < 64);
        const lib = w.lib;
        const c = lib.cells.get(cell);
        for (c.elem_start..c.elem_end) |e| {
            const elem = lib.elems.get(e);
            w.pts.clearRetainingCapacity();
            for (0..elem.vert_len) |k| {
                const v = elem.vert_start + k;
                try w.pts.append(w.arena, .{ lib.xs.items[v], lib.ys.items[v] });
            }
            // A hole is told by its winding where it is drawn: a mirror turns it.
            const hole = area2(w.pts.items) < 0;
            for (w.pts.items) |*p| p.* = x.apply(p[0], p[1]).?;
            const pair = try std.fmt.allocPrint(w.arena, "{d}/{d}", .{ elem.layer, elem.datatype });
            try w.lines.append(w.arena, try ringLine(w.arena, pair, w.pts.items, hole));
        }
        for (c.text_start..c.text_end) |t| {
            const text = lib.texts.get(t);
            const p = x.apply(text.x, text.y).?;
            try w.lines.append(w.arena, try std.fmt.allocPrint(w.arena, "{d}/{d} text {s} {d},{d}", .{ text.layer, text.texttype, w.strings.resolve(text.string), p[0], p[1] }));
        }
        for (c.ref_start..c.ref_end) |r| {
            const ref = lib.refs.get(r);
            for (0..ref.rows) |row| for (0..ref.cols) |col| {
                try w.visit(ref.child, x.compose(ref.element(@intCast(row), @intCast(col))).?, depth + 1);
            };
        }
    }
};

/// Every shape and text of every root of `lib`, placed, sorted.
pub fn linesOf(arena: Allocator, lib: *const gds.Library, strings: *const geom.StrTable) ![][]const u8 {
    var w: Walk = .{ .arena = arena, .lib = lib, .strings = strings };
    const placed = try arena.alloc(bool, lib.cells.len);
    @memset(placed, false);
    for (lib.refs.items(.child)) |child| placed[child] = true;
    for (placed, 0..) |p, cell| if (!p) try w.visit(@intCast(cell), gds.Xform.identity, 0);
    std.mem.sort([]const u8, w.lines.items, {}, less);
    return w.lines.items;
}

/// A line of KLayout's dump, its ring made canonical. KLayout's hulls run
/// clockwise: the winding is dropped, never read as a hole.
pub fn canonicalLine(arena: Allocator, line: []const u8) ![]const u8 {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const pair = words.next().?;
    const kind = words.next().?;
    if (!std.mem.eql(u8, kind, "poly")) return line;
    var pts: std.ArrayList([2]i64) = .empty;
    while (words.next()) |word| {
        const comma = std.mem.indexOfScalar(u8, word, ',').?;
        try pts.append(arena, .{ try std.fmt.parseInt(i64, word[0..comma], 10), try std.fmt.parseInt(i64, word[comma + 1 ..], 10) });
    }
    return ringLine(arena, pair, pts.items, false);
}

/// Fails, printing what differs, unless `got` is `want`.
pub fn expectSameLines(name: []const u8, want: []const []const u8, got: []const []const u8) !void {
    var same = want.len == got.len;
    if (same) for (want, got) |a, b| {
        same = same and std.mem.eql(u8, a, b);
    };
    if (same) return;
    std.debug.print("{s}: the lines differ\n", .{name});
    for (want) |l| if (!contains(got, l)) std.debug.print("  missing: {s}\n", .{l});
    for (got) |l| if (!contains(want, l)) std.debug.print("  extra:   {s}\n", .{l});
    std.debug.print("  ({d} wanted, {d} read)\n", .{ want.len, got.len });
    return error.TestExpectedEqual;
}

// ---- private ----

/// `pair poly` (or `hole`) and the ring's points: repeated and collinear
/// vertices dropped, counter-clockwise (of a ring of no area, whichever way
/// reads less), from its least (x, y).
fn ringLine(arena: Allocator, pair: []const u8, ring: []const [2]i64, hole: bool) ![]const u8 {
    var pts: std.ArrayList([2]i64) = .empty;
    try pts.appendSlice(arena, ring);
    // Each pass drops one vertex or ends: bounded by the vertex count.
    var dropped = true;
    while (dropped and pts.items.len >= 3) {
        dropped = false;
        const n = pts.items.len;
        for (0..n) |i| {
            const a = pts.items[(i + n - 1) % n];
            const b = pts.items[i];
            const c = pts.items[(i + 1) % n];
            const cross = @as(i128, b[0] - a[0]) * (c[1] - b[1]) - @as(i128, b[1] - a[1]) * (c[0] - b[0]);
            if (cross == 0) {
                _ = pts.orderedRemove(i);
                dropped = true;
                break;
            }
        }
    }
    const p = pts.items;
    const area = area2(p);
    if (area < 0) std.mem.reverse([2]i64, p);
    startAtLeast(p);
    if (area == 0) {
        const back = try arena.dupe([2]i64, p);
        std.mem.reverse([2]i64, back);
        startAtLeast(back);
        if (std.mem.lessThan(i64, @ptrCast(back), @ptrCast(p))) @memcpy(p, back);
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.print("{s} {s}", .{ pair, if (hole) "hole" else "poly" });
    for (p) |q| try out.writer.print(" {d},{d}", .{ q[0], q[1] });
    return out.written();
}

/// Twice the ring's signed area: positive counter-clockwise.
fn area2(p: []const [2]i64) i128 {
    var area: i128 = 0;
    for (p, 0..) |a, i| {
        const b = p[(i + 1) % p.len];
        area += @as(i128, a[0]) * b[1] - @as(i128, b[0]) * a[1];
    }
    return area;
}

/// Rotates `p` to start at its least (x, y).
fn startAtLeast(p: [][2]i64) void {
    var least: usize = 0;
    for (p, 0..) |q, i| if (q[0] < p[least][0] or (q[0] == p[least][0] and q[1] < p[least][1])) {
        least = i;
    };
    std.mem.rotate([2]i64, p, least);
}

fn less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn contains(lines: []const []const u8, line: []const u8) bool {
    for (lines) |l| if (std.mem.eql(u8, l, line)) return true;
    return false;
}
