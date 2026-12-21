//! What-if removal (report E42): rectangles cut out of the shapes a GDSII
//! layout's top cell draws. In: the layout's bytes and boxes on stream
//! pairs. Out: the same stream with every `BOUNDARY` of the first root
//! structure on a box's pair that the box overlaps replaced by the
//! rectangles of what is left, one `BOUNDARY` each, its other records
//! (`ELFLAGS`, `PLEX`, properties) kept; every other record byte for byte.
//! A shape the box does not overlap with area is left as drawn.
//!
//! What is left of a shape is cut by vertical slabs at its vertex x
//! coordinates (each slab's spans by even-odd), then each rectangle less
//! each box: at most four pieces, left, right, below and above. A shape
//! the box overlaps must be rectilinear. A shape the top cell does not
//! draw as a boundary (a placed cell's, a path) is not cut: `coveredUnder`
//! finds one left under a box after the edited layout is read, for the
//! caller to refuse.
//!
//! Contents:
//! - `pub const Error`
//! - `pub fn withoutBoxes(gpa: Allocator, bytes: []const u8, cuts: []const StreamBox, diag: *Diagnostic) Error![]u8`
//! - `pub const Left = enum { none, shape, not_rectilinear }`
//! - `pub fn coveredUnder(gpa: Allocator, store: *const GeometryStore, layer: LayerId, box: Bbox) Allocator.Error!Left`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const ingest = @import("ingest");
const gds = ingest.gds;
const rec = gds.records;
const Diagnostic = gds.Diagnostic;
const StreamBox = gds.edit.StreamBox;

/// The stream's own errors, and `NotRectilinear`: a box overlaps a
/// boundary with a diagonal edge, which has no rectangles to cut.
pub const Error = gds.Error || error{NotRectilinear};

/// What `coveredUnder` found under a box.
pub const Left = enum { none, shape, not_rectilinear };

/// The most vertices a GDSII `XY` record holds (8191 points).
const max_points = 8191;

/// `bytes` with each of `cuts` cut out of the first root structure's
/// boundaries on its pair; the caller owns the result. OASIS bytes are
/// `UnknownFormat`: removal edits GDSII.
pub fn withoutBoxes(gpa: Allocator, bytes: []const u8, cuts: []const StreamBox, diag: *Diagnostic) Error![]u8 {
    if (ingest.oasis.isOasis(bytes)) return error.UnknownFormat;
    const root = try rootSpan(gpa, bytes, diag);
    assert(root[0] < root[1] and root[1] < bytes.len);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, bytes[0..root[0]]);
    var pieces: std.ArrayList(Bbox) = .empty;
    defer pieces.deinit(gpa);
    var at = root[0];
    while (at < root[1]) {
        const r = try rec.record(bytes, at, diag);
        if (r.tag != .boundary) {
            try out.appendSlice(gpa, bytes[at..r.next]);
            at = r.next;
            continue;
        }
        const end = try rec.skipElement(bytes, at, diag);
        try cutElement(gpa, bytes[at..end], at, cuts, &pieces, &out, diag);
        at = end;
    }
    assert(at == root[1]);
    try out.appendSlice(gpa, bytes[root[1]..]);
    return out.toOwnedSlice(gpa);
}

/// Whether a shape of `layer` still overlaps `box` with area: `shape`
/// when a rectilinear one does, `not_rectilinear` when one with a
/// diagonal edge comes within its bounding box, else `none`.
pub fn coveredUnder(gpa: Allocator, store: *const GeometryStore, layer: LayerId, box: Bbox) Allocator.Error!Left {
    var rects: std.ArrayList(Bbox) = .empty;
    defer rects.deinit(gpa);
    const rows = store.polysOnLayer(layer);
    for (rows.start..rows.end) |i| {
        const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(i)));
        if (!cutsInto(store.polyBbox(poly), box)) continue;
        const ring = store.polyVerts(poly);
        if (!rectilinear(ring.xs, ring.ys)) return .not_rectilinear;
        try slabsInto(gpa, ring.xs, ring.ys, &rects);
        for (rects.items) |r| if (cutsInto(r, box)) return .shape;
    }
    return .none;
}

// ---- private ----

/// The byte span of the first root structure's elements: from its
/// `BGNSTR` to its `ENDSTR`. `Truncated` when it has none.
fn rootSpan(gpa: Allocator, bytes: []const u8, diag: *Diagnostic) Error![2]usize {
    var spans: std.ArrayList(struct { name: []const u8, span: [2]usize }) = .empty;
    defer spans.deinit(gpa);
    var placed: std.ArrayList([]const u8) = .empty;
    defer placed.deinit(gpa);
    var name: []const u8 = "";
    var begin: usize = 0;
    var at: usize = 0;
    while (true) {
        const r = try rec.record(bytes, at, diag);
        switch (r.tag) {
            .bgnstr => begin = at,
            .strname => name = rec.ascii(r.payload),
            .sname => try placed.append(gpa, rec.ascii(r.payload)),
            .endstr => try spans.append(gpa, .{ .name = name, .span = .{ begin, at } }),
            .endlib => break,
            // else: only the names, the starts and the ends matter here
            else => {},
        }
        at = r.next;
    }
    for (spans.items) |s| {
        const is_placed = for (placed.items) |p| {
            if (std.mem.eql(u8, p, s.name)) break true;
        } else false;
        if (!is_placed) return s.span;
    }
    return rec.truncated(diag, at);
}

/// Appends `element` (a `BOUNDARY` through its `ENDEL`, at `offset` in the
/// stream) as drawn, or as the rectangles left after the cuts on its pair.
fn cutElement(gpa: Allocator, element: []const u8, offset: usize, cuts: []const StreamBox, pieces: *std.ArrayList(Bbox), out: *std.ArrayList(u8), diag: *Diagnostic) Error!void {
    var stream: [2]u16 = .{ 0, 0 };
    var xy: ?[2]usize = null;
    var at: usize = 0;
    while (at < element.len) {
        const r = try rec.record(element, at, diag);
        switch (r.tag) {
            .layer => stream[0] = try rec.word(r.payload, offset + at, diag),
            .datatype => stream[1] = try rec.word(r.payload, offset + at, diag),
            .xy => xy = .{ at, r.next },
            // else: kept as drawn on every piece
            else => {},
        }
        at = r.next;
    }
    const span = xy orelse return rec.unsupported(diag, .boundary, offset);
    const payload = element[span[0] + 4 .. span[1]];
    const n = payload.len / 8;
    if (n < 4 or n > max_points) return rec.unsupported(diag, .xy, offset + span[0]);
    const ring_x = try gpa.alloc(Dbu, n - 1);
    defer gpa.free(ring_x);
    const ring_y = try gpa.alloc(Dbu, n - 1);
    defer gpa.free(ring_y);
    for (ring_x, ring_y, 0..) |*x, *y, k| {
        const p = rec.xy(payload[k * 8 ..][0..8]);
        x.* = p[0];
        y.* = p[1];
    }
    var bounds: Bbox = .{ .xlo = ring_x[0], .ylo = ring_y[0], .xhi = ring_x[0], .yhi = ring_y[0] };
    for (ring_x, ring_y) |x, y| bounds = bounds.merge(.{ .xlo = x, .ylo = y, .xhi = x, .yhi = y });
    const hit = for (cuts) |c| {
        if (std.meta.eql(c.stream, stream) and cutsInto(bounds, c.box)) break true;
    } else false;
    if (!hit) return out.appendSlice(gpa, element);
    if (!rectilinear(ring_x, ring_y)) return error.NotRectilinear;
    try slabsInto(gpa, ring_x, ring_y, pieces);
    // A box in a notch of the bounds cuts nothing: the shape stays as drawn.
    const cut = reach: for (pieces.items) |p| {
        for (cuts) |c| if (std.meta.eql(c.stream, stream) and cutsInto(p, c.box)) break :reach true;
    } else false;
    if (!cut) return out.appendSlice(gpa, element);
    for (cuts) |c| if (std.meta.eql(c.stream, stream)) try subtractInto(gpa, pieces, c.box);
    for (pieces.items) |p| {
        assert(p.xlo < p.xhi and p.ylo < p.yhi);
        var ring: [40]u8 = undefined;
        const corners = [5][2]Dbu{ .{ p.xlo, p.ylo }, .{ p.xhi, p.ylo }, .{ p.xhi, p.yhi }, .{ p.xlo, p.yhi }, .{ p.xlo, p.ylo } };
        for (corners, 0..) |q, k| for (q, 0..) |v, axis| {
            // Every corner is one of the drawn ring's or a cut's, and both
            // fit 32 bits: the cuts are checked when parsed.
            std.mem.writeInt(i32, ring[k * 8 + axis * 4 ..][0..4], @intCast(v), .big);
        };
        try out.appendSlice(gpa, element[0..span[0]]);
        try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToBig(u16, ring.len + 4)));
        try out.appendSlice(gpa, &std.mem.toBytes(std.mem.nativeToBig(u16, @backingInt(rec.Tag.xy))));
        try out.appendSlice(gpa, &ring);
        try out.appendSlice(gpa, element[span[1]..]);
    }
}

/// `a` and `b` share area: more than an edge or a corner.
fn cutsInto(a: Bbox, b: Bbox) bool {
    const meet = a.intersection(b) orelse return false;
    return meet.xlo < meet.xhi and meet.ylo < meet.yhi;
}

/// Every edge of the open ring is horizontal or vertical.
fn rectilinear(xs: []const Dbu, ys: []const Dbu) bool {
    assert(xs.len == ys.len and xs.len >= 3);
    for (xs, ys, 0..) |x, y, k| {
        const j = (k + 1) % xs.len;
        if (x != xs[j] and y != ys[j]) return false;
    }
    return true;
}

/// The open rectilinear ring cut into disjoint rectangles: one vertical
/// slab between each two vertex x coordinates, its spans by even-odd over
/// the horizontal edges crossing it, ascending in x then y. `out` is
/// cleared and refilled; asserts their areas sum to the ring's.
fn slabsInto(gpa: Allocator, xs: []const Dbu, ys: []const Dbu, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var cuts: std.ArrayList(Dbu) = .empty;
    defer cuts.deinit(gpa);
    try cuts.appendSlice(gpa, xs);
    std.mem.sortUnstable(Dbu, cuts.items, {}, std.sort.asc(Dbu));
    var levels: std.ArrayList(Dbu) = .empty;
    defer levels.deinit(gpa);
    var area: i128 = 0;
    for (cuts.items[0 .. cuts.items.len - 1], cuts.items[1..]) |lo, hi| {
        if (lo == hi) continue;
        levels.clearRetainingCapacity();
        for (xs, ys, 0..) |x, y, k| {
            const j = (k + 1) % xs.len;
            if (y == ys[j] and @min(x, xs[j]) <= lo and @max(x, xs[j]) >= hi) try levels.append(gpa, y);
        }
        assert(levels.items.len % 2 == 0);
        std.mem.sortUnstable(Dbu, levels.items, {}, std.sort.asc(Dbu));
        var k: usize = 0;
        while (k < levels.items.len) : (k += 2) {
            const r: Bbox = .{ .xlo = lo, .ylo = levels.items[k], .xhi = hi, .yhi = levels.items[k + 1] };
            if (r.ylo == r.yhi) continue;
            try out.append(gpa, r);
            area += @as(i128, r.xhi - r.xlo) * (r.yhi - r.ylo);
        }
    }
    var twice: i128 = 0;
    for (xs, ys, 0..) |x, y, k| {
        const j = (k + 1) % xs.len;
        twice += @as(i128, x) * ys[j] - @as(i128, xs[j]) * y;
    }
    assert(2 * area == @as(i128, @intCast(@abs(twice))));
}

/// Each rectangle of `rects` less `box`: left, right, below, above.
fn subtractInto(gpa: Allocator, rects: *std.ArrayList(Bbox), box: Bbox) Allocator.Error!void {
    var kept: std.ArrayList(Bbox) = .empty;
    defer kept.deinit(gpa);
    for (rects.items) |r| {
        if (!cutsInto(r, box)) {
            try kept.append(gpa, r);
            continue;
        }
        const xlo = @max(r.xlo, box.xlo);
        const xhi = @min(r.xhi, box.xhi);
        const sides = [4]Bbox{
            .{ .xlo = r.xlo, .ylo = r.ylo, .xhi = xlo, .yhi = r.yhi },
            .{ .xlo = xhi, .ylo = r.ylo, .xhi = r.xhi, .yhi = r.yhi },
            .{ .xlo = xlo, .ylo = r.ylo, .xhi = xhi, .yhi = box.ylo },
            .{ .xlo = xlo, .ylo = box.yhi, .xhi = xhi, .yhi = r.yhi },
        };
        for (sides) |s| if (s.xlo < s.xhi and s.ylo < s.yhi) try kept.append(gpa, s);
    }
    rects.clearRetainingCapacity();
    try rects.appendSlice(gpa, kept.items);
}

// ---- tests ----

test "a T cut into slabs, and less a box, covers what is left" {
    // Oracle: point membership: every half-integer point of the T's grid
    // lies in exactly one piece when it lies in the T and outside the box,
    // and in none otherwise (counted by hand from the drawing, not the
    // slab sweep).
    const gpa = std.testing.allocator;
    const xs = [_]Dbu{ 0, 20, 20, 14, 14, 6, 6, 0 };
    const ys = [_]Dbu{ 0, 0, 2, 2, 4, 4, 2, 2 };
    var pieces: std.ArrayList(Bbox) = .empty;
    defer pieces.deinit(gpa);
    try slabsInto(gpa, &xs, &ys, &pieces);
    const box: Bbox = .{ .xlo = 8, .ylo = 1, .xhi = 12, .yhi = 3 };
    try subtractInto(gpa, &pieces, box);
    var x: Dbu = 0;
    while (x < 20) : (x += 1) {
        var y: Dbu = 0;
        while (y < 4) : (y += 1) {
            const in_t = y < 2 or (x >= 6 and x < 14);
            const in_box = x >= 8 and x < 12 and y >= 1 and y < 3;
            var hits: u32 = 0;
            for (pieces.items) |p| hits += @intFromBool(p.xlo <= x and x < p.xhi and p.ylo <= y and y < p.yhi);
            try std.testing.expectEqual(@intFromBool(in_t and !in_box), hits);
        }
    }
}

test "a box cuts the top cell's boundary on its pair, and nothing else" {
    // Oracle: construct-from-answer: a 0..20 × 0..10 square on (1, 0) less
    // 8..12 × 5..10 reads back as three boundaries, left, right and below
    // the notch; the same square on (2, 0), the placed cell's square, a
    // diagonal shape the box misses and an L whose notch a second box
    // fills (its bounds overlap, its shape does not) read back as drawn.
    const fixture = gds.fixture;
    const testing = std.testing;
    const gpa = testing.allocator;
    const sq = [_]i32{ 0, 20, 20, 0 };
    const up = [_]i32{ 0, 0, 10, 10 };
    const top = [_]fixture.Boundary{
        .{ .layer = 1, .datatype = 0, .xs = &sq, .ys = &up },
        .{ .layer = 2, .datatype = 0, .xs = &sq, .ys = &up },
        .{ .layer = 1, .datatype = 0, .xs = &.{ 30, 40, 40 }, .ys = &.{ 0, 0, 10 } },
        .{ .layer = 1, .datatype = 0, .xs = &.{ 50, 60, 60, 52, 52, 50 }, .ys = &.{ 0, 0, 2, 2, 10, 10 } },
    };
    const bytes = try fixture.library(gpa, &.{ .{ .name = "LEAF", .boundaries = &.{top[0]} }, .{ .name = "TOP", .boundaries = &top, .refs = &.{.{ .cell = "LEAF" }} } }, 1e-9);
    defer gpa.free(bytes);
    var diag: Diagnostic = .{};
    const cut: StreamBox = .{ .stream = .{ 1, 0 }, .box = .{ .xlo = 8, .ylo = 5, .xhi = 12, .yhi = 10 } };
    const notch: StreamBox = .{ .stream = .{ 1, 0 }, .box = .{ .xlo = 55, .ylo = 5, .xhi = 59, .yhi = 9 } };
    const edited = try withoutBoxes(gpa, bytes, &.{ cut, notch }, &diag);
    defer gpa.free(edited);
    var strings: geom.StrTable = .empty;
    defer strings.deinit(gpa);
    var lib = try gds.Library.parse(gpa, edited, &strings, &diag);
    defer lib.deinit(gpa);
    const leaf = lib.cells.get(0);
    try testing.expectEqual(1, leaf.elem_end - leaf.elem_start);
    const cell = lib.cells.get(1);
    const want = [_]struct { [2]u16, [4]i64 }{
        .{ .{ 1, 0 }, .{ 0, 0, 8, 10 } },
        .{ .{ 1, 0 }, .{ 12, 0, 20, 10 } },
        .{ .{ 1, 0 }, .{ 8, 0, 12, 5 } },
        .{ .{ 2, 0 }, .{ 0, 0, 20, 10 } },
        .{ .{ 1, 0 }, .{ 30, 0, 40, 10 } },
        .{ .{ 1, 0 }, .{ 50, 0, 60, 2 } },
    };
    try testing.expectEqual(want.len, cell.elem_end - cell.elem_start);
    for (want, cell.elem_start..) |w, i| {
        const e = lib.elems.get(i);
        try testing.expectEqual(w[0], [2]u16{ e.layer, e.datatype });
        const vx = lib.xs.items[e.vert_start..][0..3];
        const vy = lib.ys.items[e.vert_start..][0..3];
        try testing.expectEqual(w[1], [4]i64{ @min(vx[0], vx[2]), @min(vy[0], vy[2]), @max(vx[0], vx[2]), @max(vy[0], vy[2]) });
    }
    try testing.expect(lib.elems.get(cell.elem_end - 1).vert_len >= 6);
    const slanted: StreamBox = .{ .stream = .{ 1, 0 }, .box = .{ .xlo = 35, .ylo = 0, .xhi = 40, .yhi = 2 } };
    try testing.expectError(error.NotRectilinear, withoutBoxes(gpa, bytes, &.{slanted}, &diag));
}

test "a shape left under a removed rectangle is found, and one beside it is not" {
    // Oracle: construct-from-answer: an L on layer 0 covers 0..10 × 0..2
    // and 0..2 × 0..10; a box in its notch (5..9 × 5..9) is clear of it,
    // a box on its foot is not, and a triangle on layer 1 is named as not
    // rectilinear when a box comes within its bounds.
    const gpa = std.testing.allocator;
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    _ = try b.push(gpa, @fromBackingInt(0), &.{ 0, 10, 10, 2, 2, 0 }, &.{ 0, 0, 2, 2, 10, 10 });
    _ = try b.push(gpa, @fromBackingInt(1), &.{ 0, 10, 10 }, &.{ 0, 0, 10 });
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try b.finish(gpa, 2, &store, &permutation);
    const notch: Bbox = .{ .xlo = 5, .ylo = 5, .xhi = 9, .yhi = 9 };
    const foot: Bbox = .{ .xlo = 5, .ylo = 1, .xhi = 9, .yhi = 3 };
    try std.testing.expectEqual(Left.none, try coveredUnder(gpa, &store, @fromBackingInt(0), notch));
    try std.testing.expectEqual(Left.shape, try coveredUnder(gpa, &store, @fromBackingInt(0), foot));
    try std.testing.expectEqual(Left.not_rectilinear, try coveredUnder(gpa, &store, @fromBackingInt(1), notch));
}
