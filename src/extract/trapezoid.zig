//! Octilinear conductors cut into trapezoids (report P15). In: one merged
//! polygon whose edges are horizontal, vertical or at 45 degrees. Out: its
//! vertical-slab trapezoids, labelled by the piece of it that shares an
//! edge of positive length (a corner carries no current: testing-plan F76),
//! each piece's boundary edges and exact measures; and the predicates the
//! closed forms, the joins and the resistance mesh ask of a trapezoid
//! against a box, a point or another trapezoid, and of two edges.
//!
//! The polygon is cut at every vertex abscissa, so inside a slab no edge
//! ends and a 45-degree edge rises or falls by the slab's width: every
//! ordinate formed is an integer. A trapezoid is so its box and the slopes
//! (-1, 0 or +1) of its bottom and top sides, and a rectangle is one with
//! flat sides. Twice a piece's area is an integer, and its perimeter is
//! `axis + √2 · diagonal`, `diagonal` its 45-degree edges' run along x:
//! the measures are exact. No citation: plane geometry.
//!
//! Contents:
//! - `pub const Slopes = packed struct(u8) { bottom: i2, top: i2 }`, `Slopes.flat`, `isFlat(s) bool`
//! - `pub const Trap = struct { xlo, xhi, bl, br, tl, tr }`, `of(box: Bbox, s: Slopes) Trap`, `box(t) Bbox`, `slopes(t) Slopes`,
//!   `ringOf(t: Trap, xs: *[4]Dbu, ys: *[4]Dbu) usize`
//! - `pub const Edge = struct { x0, y0, x1, y1 }`, `pub const Perimeter = struct { axis, diagonal }`
//! - `pub const Scratch = struct`, `deinit`
//! - `pub fn decomposeInto(gpa: Allocator, poly: Polygon, s: *Scratch, out: *std.ArrayList(Trap)) Allocator.Error!void`
//! - `pub fn piecesInto(gpa: Allocator, traps: []const Trap, s: *Scratch, label: *std.ArrayList(u32)) Allocator.Error!u32`
//! - `pub fn boundaryInto(gpa: Allocator, traps: []const Trap, out: *std.ArrayList(Edge)) Allocator.Error!void`
//! - `pub fn area2(traps: []const Trap) DbuArea`, `pub fn perimeterOf(edges: []const Edge) Perimeter`
//! - `pub fn overlapArea(a: Trap, b: Trap) f64`, `pub fn touches(t: Trap, box: Bbox) bool`,
//!   `pub fn contact(t: Trap, box: Bbox) Dbu`, `pub fn holds(t: Trap, x: Dbu, y: Dbu) bool`
//! - `pub const Facing = struct { run, gap, norm }`, `pub fn facing(a: Edge, b: Edge) ?Facing`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Polygon = geom.view.Polygon;

/// The slopes of a trapezoid's bottom and top sides: -1, 0 or +1.
pub const Slopes = packed struct(u8) {
    bottom: i2 = 0,
    top: i2 = 0,
    _pad: u4 = 0,

    pub const flat: Slopes = .{};

    pub fn isFlat(s: Slopes) bool {
        return s.bottom == 0 and s.top == 0;
    }
};

/// A vertical-slab trapezoid: `xlo < xhi`, its bottom side from
/// `(xlo, bl)` to `(xhi, br)` and its top from `(xlo, tl)` to `(xhi, tr)`,
/// each flat or at 45 degrees, the top never below the bottom.
pub const Trap = struct {
    xlo: Dbu,
    xhi: Dbu,
    bl: Dbu,
    br: Dbu,
    tl: Dbu,
    tr: Dbu,

    /// The trapezoid of `box` whose sides have slopes `s`: a sloped side
    /// spans the box's whole width and height between its ends.
    pub fn of(b: Bbox, s: Slopes) Trap {
        const w = b.xhi - b.xlo;
        assert(w > 0);
        const t: Trap = .{
            .xlo = b.xlo,
            .xhi = b.xhi,
            .bl = b.ylo + if (s.bottom < 0) w else 0,
            .br = b.ylo + if (s.bottom > 0) w else 0,
            .tl = b.yhi - if (s.top > 0) w else 0,
            .tr = b.yhi - if (s.top < 0) w else 0,
        };
        assert(t.tl >= t.bl and t.tr >= t.br);
        return t;
    }

    pub fn box(t: Trap) Bbox {
        return .{ .xlo = t.xlo, .xhi = t.xhi, .ylo = @min(t.bl, t.br), .yhi = @max(t.tl, t.tr) };
    }

    pub fn slopes(t: Trap) Slopes {
        return .{ .bottom = @intCast(std.math.sign(t.br - t.bl)), .top = @intCast(std.math.sign(t.tr - t.tl)) };
    }

    /// The trapezoid's ring, counter-clockwise from its bottom-left corner,
    /// a corner where the sides meet written once; returns the count, 3 or 4.
    pub fn ringOf(t: Trap, xs: *[4]Dbu, ys: *[4]Dbu) usize {
        var n: usize = 0;
        for ([4][2]Dbu{ .{ t.xlo, t.bl }, .{ t.xhi, t.br }, .{ t.xhi, t.tr }, .{ t.xlo, t.tl } }) |p| {
            if (n > 0 and xs[n - 1] == p[0] and ys[n - 1] == p[1]) continue;
            xs[n] = p[0];
            ys[n] = p[1];
            n += 1;
        }
        if (xs[n - 1] == xs[0] and ys[n - 1] == ys[0]) n -= 1;
        assert(n >= 3);
        return n;
    }

    fn bottomAt(t: Trap, x: Dbu) Dbu {
        return t.bl + std.math.sign(t.br - t.bl) * (x - t.xlo);
    }

    fn topAt(t: Trap, x: Dbu) Dbu {
        return t.tl + std.math.sign(t.tr - t.tl) * (x - t.xlo);
    }
};

/// A boundary edge from `(x0, y0)` to `(x1, y1)`, the conductor on its left.
pub const Edge = struct { x0: Dbu, y0: Dbu, x1: Dbu, y1: Dbu };

/// A perimeter `axis + √2 · diagonal`: the horizontal and vertical edges'
/// length and the 45-degree edges' run along x.
pub const Perimeter = struct { axis: Dbu, diagonal: Dbu };

/// Lists reused by `decomposeInto` and `piecesInto`; their contents mean
/// nothing between calls.
pub const Scratch = struct {
    edges: std.ArrayList(Edge) = .empty,
    xs: std.ArrayList(Dbu) = .empty,
    active: std.ArrayList([2]Dbu) = .empty,
    parent: std.ArrayList(u32) = .empty,
    piece_of_root: std.ArrayList(u32) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        inline for (@typeInfo(Scratch).@"struct".field_names) |f| @field(s, f).deinit(gpa);
    }
};

/// Two edges' facing run and gap, in the lattice units of their direction
/// (`norm` long: 1 along an axis, √2 at 45 degrees): their ratio is the
/// true run over the true gap, and the true gap is `gap / norm`.
pub const Facing = struct { run: Dbu, gap: Dbu, norm: f64 };

/// A side as a line through `(x, y0)` with `slope`, in floating point.
const Line = struct {
    x: f64,
    y0: f64,
    slope: f64,

    fn of(t: Trap, side: enum { bottom, top }) Line {
        const lo = if (side == .bottom) t.bl else t.tl;
        const hi = if (side == .bottom) t.br else t.tr;
        return .{ .x = @floatFromInt(t.xlo), .y0 = @floatFromInt(lo), .slope = @floatFromInt(std.math.sign(hi - lo)) };
    }

    fn at(l: Line, x: f64) f64 {
        return l.y0 + l.slope * (x - l.x);
    }
};

/// A trapezoid's vertical side.
const Side = enum { left, right };

/// Appends the trapezoids of `poly` (octilinear, its rings simple but at
/// pinches) to `out`: slabs ascending in x, each slab's trapezoids
/// ascending in y.
///
/// ponytail: each slab scans every non-vertical edge, O(slabs · edges); an
/// active-edge sweep when a conductor carries thousands of vertices.
pub fn decomposeInto(gpa: Allocator, poly: Polygon, s: *Scratch, out: *std.ArrayList(Trap)) Allocator.Error!void {
    s.edges.clearRetainingCapacity();
    s.xs.clearRetainingCapacity();
    for (0..poly.ringCount()) |k| {
        const ring = poly.ring(@intCast(k));
        for (ring.xs, ring.ys, 0..) |x0, y0, i| {
            const j = (i + 1) % ring.xs.len;
            const x1 = ring.xs[j];
            const y1 = ring.ys[j];
            try s.xs.append(gpa, x0);
            if (x0 == x1) continue;
            assert(y0 == y1 or @abs(y1 - y0) == @abs(x1 - x0));
            try s.edges.append(gpa, if (x0 < x1) .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 } else .{ .x0 = x1, .y0 = y1, .x1 = x0, .y1 = y0 });
        }
    }
    std.mem.sortUnstable(Dbu, s.xs.items, {}, std.sort.asc(Dbu));
    const xs = dedup(s.xs.items);
    const before = out.items.len;
    for (xs[0 .. xs.len - 1], xs[1..]) |a, b| {
        s.active.clearRetainingCapacity();
        for (s.edges.items) |e| {
            if (e.x0 > a or e.x1 < b) continue;
            const rise = std.math.sign(e.y1 - e.y0);
            try s.active.append(gpa, .{ e.y0 + rise * (a - e.x0), e.y0 + rise * (b - e.x0) });
        }
        // Edges cross no slab, so their order is their midpoints'.
        std.mem.sortUnstable([2]Dbu, s.active.items, {}, midLess);
        assert(s.active.items.len % 2 == 0);
        var k: usize = 0;
        while (k < s.active.items.len) : (k += 2) {
            const lo = s.active.items[k];
            const hi = s.active.items[k + 1];
            assert(hi[0] >= lo[0] and hi[1] >= lo[1]);
            try out.append(gpa, .{ .xlo = a, .xhi = b, .bl = lo[0], .br = lo[1], .tl = hi[0], .tr = hi[1] });
        }
    }
    assert(out.items.len > before);
}

/// Labels each of `traps` (`decomposeInto`'s order) with its piece: the
/// trapezoids joined by vertical sides shared over a positive length,
/// numbered by first trapezoid, into `label` (cleared). Returns the count.
pub fn piecesInto(gpa: Allocator, traps: []const Trap, s: *Scratch, label: *std.ArrayList(u32)) Allocator.Error!u32 {
    assert(traps.len > 0 and traps.len < std.math.maxInt(u32));
    try s.parent.resize(gpa, traps.len);
    for (s.parent.items, 0..) |*p, k| p.* = @intCast(k);
    var slab: usize = 0;
    while (slab < traps.len) {
        const end = slabEnd(traps, slab);
        const next = slabEnd(traps, end);
        if (end < traps.len and traps[end].xlo == traps[slab].xhi) {
            // Walk the slab's right sides and the next one's left sides up.
            var i = slab;
            var j = end;
            while (i < end and j < next) {
                if (@min(traps[i].tr, traps[j].tl) > @max(traps[i].br, traps[j].bl)) join(s.parent.items, i, j);
                if (traps[i].tr <= traps[j].tl) i += 1 else j += 1;
            }
        }
        slab = end;
    }
    label.clearRetainingCapacity();
    try s.piece_of_root.resize(gpa, traps.len);
    @memset(s.piece_of_root.items, std.math.maxInt(u32));
    var pieces: u32 = 0;
    for (0..traps.len) |k| {
        const top = root(s.parent.items, k);
        if (s.piece_of_root.items[top] == std.math.maxInt(u32)) {
            s.piece_of_root.items[top] = pieces;
            pieces += 1;
        }
        try label.append(gpa, s.piece_of_root.items[top]);
    }
    assert(pieces >= 1 and pieces <= traps.len);
    return pieces;
}

/// Appends the boundary of one piece's `traps` (`decomposeInto`'s order)
/// to `out`, the conductor on each edge's left: every trapezoid's bottom
/// and top sides, and each vertical side less what the neighbouring slab's
/// trapezoids share of it.
pub fn boundaryInto(gpa: Allocator, traps: []const Trap, out: *std.ArrayList(Edge)) Allocator.Error!void {
    assert(traps.len > 0);
    const before = out.items.len;
    for (traps) |t| {
        try out.append(gpa, .{ .x0 = t.xlo, .y0 = t.bl, .x1 = t.xhi, .y1 = t.br });
        try out.append(gpa, .{ .x0 = t.xhi, .y0 = t.tr, .x1 = t.xlo, .y1 = t.tl });
    }
    var slab: usize = 0;
    var previous: []const Trap = &.{};
    while (slab <= traps.len) {
        const end = slabEnd(traps, slab);
        const here = traps[slab..end];
        // The left sides of `here` against the right sides of `previous`.
        const x = if (here.len > 0) here[0].xlo else previous[0].xhi;
        const left = if (previous.len > 0 and previous[0].xhi == x) previous else &.{};
        const right = if (here.len > 0 and here[0].xlo == x) here else &.{};
        try differenceInto(gpa, left, .right, right, .left, x, .up, out);
        try differenceInto(gpa, right, .left, left, .right, x, .down, out);
        if (left.len == 0 and previous.len > 0) try differenceInto(gpa, previous, .right, &.{}, .left, previous[0].xhi, .up, out);
        if (here.len == 0) break;
        previous = here;
        slab = end;
    }
    assert(out.items.len >= before + 2 * traps.len);
}

/// Twice the trapezoids' total area.
pub fn area2(traps: []const Trap) DbuArea {
    var sum: DbuArea = 0;
    for (traps) |t| sum += @as(DbuArea, t.xhi - t.xlo) * ((t.tl - t.bl) + (t.tr - t.br));
    assert(sum >= 0);
    return sum;
}

pub fn perimeterOf(edges: []const Edge) Perimeter {
    var p: Perimeter = .{ .axis = 0, .diagonal = 0 };
    for (edges) |e| {
        const dx = @abs(e.x1 - e.x0);
        const dy = @abs(e.y1 - e.y0);
        assert(dx == 0 or dy == 0 or dx == dy);
        if (dx != 0 and dy != 0) p.diagonal += @intCast(dx) else p.axis += @intCast(dx + dy);
    }
    return p;
}

/// The area two trapezoids share, in square database units: the integral
/// over their common slab of the gap between the lower top and the higher
/// bottom, linear between the abscissae where two of the four sides cross.
pub fn overlapArea(a: Trap, b: Trap) f64 {
    const x0 = @max(a.xlo, b.xlo);
    const x1 = @min(a.xhi, b.xhi);
    if (x1 <= x0) return 0.0;
    const lines = [4]Line{ .of(a, .bottom), .of(b, .bottom), .of(a, .top), .of(b, .top) };
    var at: [8]f64 = undefined;
    at[0] = @floatFromInt(x0);
    at[1] = @floatFromInt(x1);
    var n: usize = 2;
    for (lines, 0..) |p, i| for (lines[i + 1 ..]) |q| {
        if (p.slope == q.slope) continue;
        // `p.y0 + p.slope (x - p.x) = q.y0 + q.slope (x - q.x)`.
        const x = (q.y0 - p.y0 + p.slope * p.x - q.slope * q.x) / (p.slope - q.slope);
        if (x > at[0] and x < at[1]) {
            at[n] = x;
            n += 1;
        }
    };
    assert(n <= at.len);
    std.mem.sortUnstable(f64, at[0..n], {}, std.sort.asc(f64));
    var sum: f64 = 0.0;
    for (at[0 .. n - 1], at[1..n]) |p, q| {
        const h0 = @max(height(lines, p), 0.0);
        const h1 = @max(height(lines, q), 0.0);
        sum += (h0 + h1) / 2.0 * (q - p);
    }
    assert(sum >= 0.0);
    return sum;
}

/// Whether `t` and `box` share a point, boundaries included.
pub fn touches(t: Trap, box: Bbox) bool {
    return meet(t, box) != null;
}

/// How much `t` and `box` meet, as `Bbox.contact` measures two boxes: the
/// width plus the height of the box of what they share; 0 for a single
/// point or nothing.
pub fn contact(t: Trap, box: Bbox) Dbu {
    const x = meet(t, box) orelse return 0;
    const lower = @max(box.ylo, @min(t.bottomAt(x[0]), t.bottomAt(x[1])));
    const upper = @min(box.yhi, @max(t.topAt(x[0]), t.topAt(x[1])));
    assert(upper >= lower);
    const width = x[1] - x[0];
    const tall = upper - lower;
    return if (width == 0 and tall == 0) 0 else width + tall;
}

/// Whether `(x, y)` lies in `t`, boundary included.
pub fn holds(t: Trap, x: Dbu, y: Dbu) bool {
    if (x < t.xlo or x > t.xhi) return false;
    return y >= t.bottomAt(x) and y <= t.topAt(x);
}

/// The run and gap of `a` and `b` when they face each other across a gap
/// of empty space: parallel, opposite, each on the other's outer side,
/// their projections on their direction overlapping over a positive
/// length. Null otherwise: two edges at different angles never face, as
/// two boxes meeting at a corner do not.
pub fn facing(a: Edge, b: Edge) ?Facing {
    const d = [2]Dbu{ std.math.sign(a.x1 - a.x0), std.math.sign(a.y1 - a.y0) };
    assert(d[0] != 0 or d[1] != 0);
    if (std.math.sign(b.x1 - b.x0) != -d[0] or std.math.sign(b.y1 - b.y0) != -d[1]) return null;
    // The outer normal, to the right of `a`'s direction.
    const n = [2]Dbu{ d[1], -d[0] };
    const gap = (n[0] * b.x0 + n[1] * b.y0) - (n[0] * a.x0 + n[1] * a.y0);
    if (gap <= 0) return null;
    const a0 = d[0] * a.x0 + d[1] * a.y0;
    const a1 = d[0] * a.x1 + d[1] * a.y1;
    const b0 = d[0] * b.x1 + d[1] * b.y1;
    const b1 = d[0] * b.x0 + d[1] * b.y0;
    assert(a1 > a0 and b1 > b0);
    const run = @min(a1, b1) - @max(a0, b0);
    if (run <= 0) return null;
    return .{ .run = run, .gap = gap, .norm = if (d[0] != 0 and d[1] != 0) std.math.sqrt2 else 1.0 };
}

// ---- private ----

/// The lower top less the higher bottom at `x`.
fn height(lines: [4]Line, x: f64) f64 {
    return @min(lines[2].at(x), lines[3].at(x)) - @max(lines[0].at(x), lines[1].at(x));
}

/// The abscissae `[from, to]` where `t` and `box` share a point; null for
/// none. Each condition is linear in x with slope -1, 0 or +1, so its ends
/// are integers.
fn meet(t: Trap, box: Bbox) ?[2]Dbu {
    var lo = @max(t.xlo, box.xlo);
    var hi = @min(t.xhi, box.xhi);
    if (lo > hi) return null;
    // The bottom at or below the box's top, the top at or above its bottom.
    for ([2]struct { y: Dbu, s: Dbu, c: Dbu, below: bool }{
        .{ .y = t.bl, .s = std.math.sign(t.br - t.bl), .c = box.yhi, .below = true },
        .{ .y = t.tl, .s = std.math.sign(t.tr - t.tl), .c = box.ylo, .below = false },
    }) |f| {
        const at_lo = f.y + f.s * (lo - t.xlo);
        const at_hi = f.y + f.s * (hi - t.xlo);
        const ok_lo = if (f.below) at_lo <= f.c else at_lo >= f.c;
        const ok_hi = if (f.below) at_hi <= f.c else at_hi >= f.c;
        if (!ok_lo and !ok_hi) return null;
        // Linear: one end fails, so the level lies between them.
        if (!ok_lo) lo += @as(Dbu, @intCast(@abs(at_lo - f.c)));
        if (!ok_hi) hi -= @as(Dbu, @intCast(@abs(at_hi - f.c)));
    }
    assert(lo <= hi);
    return .{ lo, hi };
}

/// Appends the vertical edges at `x` where the `from` trapezoids' `side`
/// sides are not covered by the `less` trapezoids' `other` sides, running
/// `dir`.
fn differenceInto(gpa: Allocator, from: []const Trap, side: Side, less: []const Trap, other: Side, x: Dbu, dir: enum { up, down }, out: *std.ArrayList(Edge)) Allocator.Error!void {
    var j: usize = 0;
    for (from) |t| {
        var lo = spanOf(t, side)[0];
        const hi = spanOf(t, side)[1];
        // Both lists ascend in y and are disjoint within themselves.
        while (j < less.len and spanOf(less[j], other)[1] <= lo) j += 1;
        var k = j;
        while (lo < hi) {
            const cut = if (k < less.len) spanOf(less[k], other) else [2]Dbu{ hi, hi };
            const stop = @min(@max(cut[0], lo), hi);
            if (stop > lo) try out.append(gpa, if (dir == .up) .{ .x0 = x, .y0 = lo, .x1 = x, .y1 = stop } else .{ .x0 = x, .y0 = stop, .x1 = x, .y1 = lo });
            if (k >= less.len) break;
            lo = @max(lo, cut[1]);
            k += 1;
        }
    }
}

fn spanOf(t: Trap, side: Side) [2]Dbu {
    return if (side == .left) .{ t.bl, t.tl } else .{ t.br, t.tr };
}

fn midLess(_: void, a: [2]Dbu, b: [2]Dbu) bool {
    const ma = a[0] + a[1];
    const mb = b[0] + b[1];
    return ma < mb or (ma == mb and a[0] < b[0]);
}

fn dedup(sorted: []Dbu) []Dbu {
    var n: usize = 0;
    for (sorted) |v| if (n == 0 or sorted[n - 1] != v) {
        sorted[n] = v;
        n += 1;
    };
    return sorted[0..n];
}

/// The end of the slab (same `xlo`) starting at `from`.
fn slabEnd(traps: []const Trap, from: usize) usize {
    var end = from;
    while (end < traps.len and traps[end].xlo == traps[from].xlo) end += 1;
    return end;
}

fn root(parent: []u32, start: usize) u32 {
    var k = start;
    while (parent[k] != k) {
        const up = parent[k];
        parent[k] = parent[up];
        k = up;
    }
    return @intCast(k);
}

fn join(parent: []u32, a: usize, b: usize) void {
    const ra = root(parent, a);
    const rb = root(parent, b);
    parent[@max(ra, rb)] = @min(ra, rb);
}

// ---- tests ----

fn layerOf(gpa: Allocator, rings: []const []const [2]Dbu, out: *geom.ValidatedLayer, merged: *geom.ValidatedLayer) !void {
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (rings) |ring| {
        var xs: [16]Dbu = undefined;
        var ys: [16]Dbu = undefined;
        for (ring, 0..) |p, i| {
            xs[i] = p[0];
            ys[i] = p[1];
        }
        _ = try b.push(gpa, @fromBackingInt(0), xs[0..ring.len], ys[0..ring.len]);
    }
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, 1, &store, &perm);
    try std.testing.expectEqual(null, try geom.view.validateLayer(gpa, &store, @fromBackingInt(0), .octilinear, out));
    try geom.derive.mergeInto(gpa, out, merged);
}

test "a 45-degree bar is three trapezoids with the bar's exact measures" {
    // Oracle: plane geometry. The bar of width 2√2 and length 10√2 between
    // (0, 0), (10, 10), (8, 12), (-2, 2) has area `2√2 · 10√2 = 40` and
    // perimeter `2 (2√2 + 10√2) = 24√2`: twice the area 80, the perimeter
    // all diagonal, its run along x 24. Cut at x -2, 0, 8 and 10: a
    // triangle, a parallelogram, a triangle.
    const gpa = std.testing.allocator;
    var drawn: geom.ValidatedLayer = .empty;
    defer drawn.deinit(gpa);
    var merged: geom.ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try layerOf(gpa, &.{&.{ .{ 0, 0 }, .{ 10, 10 }, .{ 8, 12 }, .{ -2, 2 } }}, &drawn, &merged);
    var s: Scratch = .{};
    defer s.deinit(gpa);
    var traps: std.ArrayList(Trap) = .empty;
    defer traps.deinit(gpa);
    try decomposeInto(gpa, merged.get(0), &s, &traps);
    try std.testing.expectEqualSlices(Trap, &.{
        .{ .xlo = -2, .xhi = 0, .bl = 2, .br = 0, .tl = 2, .tr = 4 },
        .{ .xlo = 0, .xhi = 8, .bl = 0, .br = 8, .tl = 4, .tr = 12 },
        .{ .xlo = 8, .xhi = 10, .bl = 8, .br = 10, .tl = 12, .tr = 10 },
    }, traps.items);
    try std.testing.expectEqual(80, area2(traps.items));
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(gpa);
    try boundaryInto(gpa, traps.items, &edges);
    try std.testing.expectEqual(Perimeter{ .axis = 0, .diagonal = 24 }, perimeterOf(edges.items));
    var label: std.ArrayList(u32) = .empty;
    defer label.deinit(gpa);
    try std.testing.expectEqual(1, try piecesInto(gpa, traps.items, &s, &label));
}

test "a chamfered box keeps its vertical edges, and a corner touch is two pieces" {
    // Oracle: plane geometry. The 4 x 4 box with its top-right corner cut
    // at 45 degrees from (4, 2) to (2, 4) has area `16 - 2 = 14` and
    // perimeter `4 + 2 + 2 + 4` along the axes plus `2√2`. The triangles
    // (0,0)-(4,0)-(4,4) and (4,4)-(8,4)-(8,8) touch only at (4, 4): the
    // merge makes them one polygon, but their trapezoids are two pieces.
    const gpa = std.testing.allocator;
    var drawn: geom.ValidatedLayer = .empty;
    defer drawn.deinit(gpa);
    var merged: geom.ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try layerOf(gpa, &.{&.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 2, 4 }, .{ 0, 4 } }}, &drawn, &merged);
    var s: Scratch = .{};
    defer s.deinit(gpa);
    var traps: std.ArrayList(Trap) = .empty;
    defer traps.deinit(gpa);
    try decomposeInto(gpa, merged.get(0), &s, &traps);
    try std.testing.expectEqual(28, area2(traps.items));
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(gpa);
    try boundaryInto(gpa, traps.items, &edges);
    try std.testing.expectEqual(Perimeter{ .axis = 12, .diagonal = 2 }, perimeterOf(edges.items));

    try layerOf(gpa, &.{ &.{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 } }, &.{ .{ 4, 4 }, .{ 8, 4 }, .{ 8, 8 } } }, &drawn, &merged);
    traps.clearRetainingCapacity();
    for (0..merged.len()) |p| try decomposeInto(gpa, merged.get(@intCast(p)), &s, &traps);
    var label: std.ArrayList(u32) = .empty;
    defer label.deinit(gpa);
    try std.testing.expectEqual(2, try piecesInto(gpa, traps.items, &s, &label));
}

test "two trapezoids' shared area, touch and contact" {
    // Oracle: hand-worked areas. The parallelogram (0,0)-(8,8)-(8,12)-(0,4)
    // over the box [2, 6] x [0, 20] shares the strip between y = x and
    // y = x + 4 over x 2..6: 4 · 4 = 16. Against the box [0, 4] x [6, 9]
    // it shares the part of that box below y = x + 4: x from 2 to 4,
    // heights 0..2 over y 6..8, so 2; the box [7, 9] x [0, 2] meets it
    // nowhere (at x 7 the bottom is 7), and the box [6, 9] x [0, 6]
    // touches it at the single point (6, 6), contact 0.
    const p: Trap = .{ .xlo = 0, .xhi = 8, .bl = 0, .br = 8, .tl = 4, .tr = 12 };
    const strip: Trap = .of(.{ .xlo = 2, .ylo = 0, .xhi = 6, .yhi = 20 }, .flat);
    try std.testing.expectEqual(16.0, overlapArea(p, strip));
    try std.testing.expectEqual(16.0, overlapArea(strip, p));
    try std.testing.expectEqual(2.0, overlapArea(p, .of(.{ .xlo = 0, .ylo = 6, .xhi = 4, .yhi = 9 }, .flat)));
    try std.testing.expect(!touches(p, .{ .xlo = 7, .ylo = 0, .xhi = 9, .yhi = 2 }));
    try std.testing.expect(touches(p, .{ .xlo = 6, .ylo = 0, .xhi = 9, .yhi = 6 }));
    try std.testing.expectEqual(0, contact(p, .{ .xlo = 6, .ylo = 0, .xhi = 9, .yhi = 6 }));
    try std.testing.expect(holds(p, 4, 6));
    try std.testing.expect(!holds(p, 4, 9));
    try std.testing.expectEqual(p, Trap.of(p.box(), p.slopes()));
}

test "parallel edges face at their perpendicular gap, others never" {
    // Oracle: plane geometry. The top of the bar under y = x (running
    // down-left, x 0..6) and the bottom of the bar over y = x + 4 (running
    // up-right, x 2..8) are `4/√2` apart; projected on (1, 1)/√2 they span
    // `[0, 12]/√2` and `[8, 20]/√2`, so they share `4/√2`. In the lattice
    // units of x + y: run 4 over gap 4, norm √2. A vertical edge is at
    // another angle: no facing.
    const top: Edge = .{ .x0 = 6, .y0 = 6, .x1 = 0, .y1 = 0 };
    const bottom: Edge = .{ .x0 = 2, .y0 = 6, .x1 = 8, .y1 = 12 };
    const f = facing(top, bottom).?;
    try std.testing.expectEqual(4, f.run);
    try std.testing.expectEqual(4, f.gap);
    try std.testing.expectEqual(std.math.sqrt2, f.norm);
    try std.testing.expect(facing(bottom, top) != null);
    try std.testing.expectEqual(null, facing(top, .{ .x0 = 8, .y0 = 0, .x1 = 8, .y1 = 10 }));
    // Two boxes' sides, as `Bbox`'s facing reads them: run 3, gap 2.
    const g = facing(.{ .x0 = 5, .y0 = 0, .x1 = 5, .y1 = 3 }, .{ .x0 = 7, .y0 = 4, .x1 = 7, .y1 = 0 }).?;
    try std.testing.expectEqual(Facing{ .run = 3, .gap = 2, .norm = 1.0 }, g);
}
