//! The geometry half of the pattern lookup: every conductor rectangle on a
//! table layer → the pieces a pattern class prices. In: the region
//! rectangles (each tagged with its net and node), the tables' layers and
//! heights. Out: `Pieces`, SoA: area pieces (a rectangle's area split by
//! the nearest conductor below it, or the substrate), edge pieces (a
//! region's exposed edge split by its nearest lateral neighbour, the
//! nearest conductor below the strip just outside it, and the nearest one
//! above that covers it), crossing corners, and each rectangle's exposed
//! convex corners (a line's ends). New for P01.
//!
//! The nearest conductor below shields everything under it (an upper
//! plate over a lower wire couples to that wire, not the substrate), so an
//! area piece meets only its nearest layer. A same-net neighbour shields
//! like any other and couples to nothing (`self`). Rectangles of one region
//! that abut share no edge: only a region's outline has edges.
//!
//! Contents:
//! - `pub const self: u32`, `pub const ground: u32`, `pub const no_pair: u32`
//! - `pub const Area = struct { row, pair, area_um2, node, other }`
//! - `pub const Edge = struct { row, length_um, spacing_nm, lateral, below_pair, below, above_pair, above, node }`
//! - `pub const Corner = struct { pair, count, upper, lower }`
//! - `pub const End = struct { row, count, node }`
//! - `pub const Flag = struct { net, layer, reason }`, `pub const Reason = enum { layer, narrow, close, beside }`
//! - `pub const Pieces = struct { area, edge, corner, end, flag }`, `deinit`
//! - `pub const Rects = struct { store, net, node, own }`
//! - `pub fn collectInto(gpa: Allocator, rects: Rects, t: Table, stack: Stack, grid: Grid, out: *Pieces) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const index = geom.index;
const stack_mod = @import("../stack.zig");
const Stack = stack_mod.Stack;
const table_mod = @import("table.zig");
const Table = table_mod.Table;
const NodeId = @import("../network.zig").NodeId;
const Own = @import("../capacitors.zig").Own;
const trapezoid = @import("../trapezoid.zig");

/// A target on the owner's own net: it shields, and no element is made.
pub const self: u32 = std.math.maxInt(u32) - 1;
/// The substrate as a target (`NodeId.ground`'s value).
pub const ground: u32 = @backingInt(NodeId.ground);
/// No pair row: the piece meets no conductor on that side.
pub const no_pair: u32 = std.math.maxInt(u32);

/// Part of a rectangle's area over its nearest lower conductor `other`
/// (pair row `pair`), or over the substrate (`pair == no_pair`,
/// `other == ground`).
pub const Area = struct { row: u16, pair: u32, area_um2: f64, node: u32, other: u32 };

/// A run of one exposed edge with one environment: the lateral neighbour
/// `spacing_nm` away (infinite and `lateral == ground` for none), the
/// conductor under the strip outside it, the one over it.
pub const Edge = struct {
    row: u16,
    length_um: f64,
    spacing_nm: f64,
    lateral: u32,
    below_pair: u32,
    below: u32,
    above_pair: u32,
    above: u32,
    node: u32,
};

/// `count` corners where an edge of `upper` crosses an edge of `lower`
/// (pair row `pair`).
pub const Corner = struct { pair: u32, count: u8, upper: u32, lower: u32 };

/// `count` convex corners of a rectangle on row `row` where both its sides
/// are exposed: a line's ends, past their edges' fringe, to the substrate.
pub const End = struct { row: u16, count: u8, node: u32 };

/// Why the tables do not cover a net: a shape on a layer above the
/// substrate with no row; a rectangle narrower than its row's width; a
/// neighbour nearer than its row's first spacing; a conductor on another
/// table layer beside an edge within its reach, neither under the strip
/// outside it nor over it, which no pattern prices.
pub const Reason = enum(u8) { layer, narrow, close, beside };

/// One net the tables do not cover, the layer and the reason.
pub const Flag = struct { net: u32, layer: LayerId, reason: Reason };

/// Every piece, SoA, in rectangle order (layer rows ascending).
pub const Pieces = struct {
    area: std.MultiArrayList(Area) = .empty,
    edge: std.MultiArrayList(Edge) = .empty,
    corner: std.MultiArrayList(Corner) = .empty,
    end: std.MultiArrayList(End) = .empty,
    flag: std.ArrayList(Flag) = .empty,

    pub fn deinit(p: *Pieces, gpa: Allocator) void {
        p.area.deinit(gpa);
        p.edge.deinit(gpa);
        p.corner.deinit(gpa);
        p.end.deinit(gpa);
        p.flag.deinit(gpa);
    }
};

/// The region rectangles, as `joins.RectStore` holds them: a store whose
/// rows are rectangles grouped by layer, each row's net (`stack.none` on
/// a cut) and node.
pub const Rects = struct {
    store: *const GeometryStore,
    net: []const u32,
    node: []const NodeId,
    /// Where a recognised capacitor's plates do not couple; null: nowhere.
    own: ?*const Own = null,
};

/// What every piece reads: the rectangles, the tables, each row's level.
const Ctx = struct {
    rects: Rects,
    t: Table,
    grid: Grid,
    /// Per table row: its bottom and top, nm.
    levels: []const [2]f64,
    near: *const Near,

    fn box(c: Ctx, r: u32) Bbox {
        return c.rects.store.polyBbox(@fromBackingInt(r));
    }

    fn rowOfRect(c: Ctx, r: u32) u16 {
        return table_mod.rowOf(c.t, c.rects.store.polyLayer(@fromBackingInt(r)));
    }

    /// `other`'s node as `owner`'s target: `self` on the same net.
    fn target(c: Ctx, owner: u32, other: u32) u32 {
        return if (c.rects.net[other] == c.rects.net[owner]) self else @backingInt(c.rects.node[other]);
    }

    /// The area of `at` inside a recognised capacitor whose plates are `a`
    /// and `b`, database units squared; `pieces` is scratch.
    fn ownArea(c: Ctx, gpa: Allocator, at: Bbox, a: u32, b: u32, pieces: *std.ArrayList(u32)) Allocator.Error!f64 {
        const own = c.rects.own orelse return 0.0;
        pieces.clearRetainingCapacity();
        try own.rowsInAppend(gpa, at, pieces);
        const layers = [2]LayerId{ c.rects.store.polyLayer(@fromBackingInt(a)), c.rects.store.polyLayer(@fromBackingInt(b)) };
        var area: f64 = 0.0;
        for (pieces.items) |piece| {
            if (own.holds(piece, layers, .{ c.rects.net[a], c.rects.net[b] })) area += trapezoid.overlapArea(own.trapOf(piece), .of(at, .flat));
        }
        return area;
    }
};

/// Each rectangle's neighbours, CSR by store row: on its own layer and on
/// every other table layer within its row's reach (touching included).
const Near = struct {
    start: std.ArrayList(u32) = .empty,
    other: std.ArrayList(u32) = .empty,

    fn deinit(n: *Near, gpa: Allocator) void {
        n.start.deinit(gpa);
        n.other.deinit(gpa);
    }

    fn of(n: *const Near, r: u32) []const u32 {
        return n.other.items[n.start.items[r]..n.start.items[r + 1]];
    }

    fn build(n: *Near, gpa: Allocator, rects: Rects, t: Table, grid: Grid) Allocator.Error!void {
        const store = rects.store;
        var pairs: std.ArrayList([2]u32) = .empty;
        defer pairs.deinit(gpa);
        var found: std.ArrayList(index.Pair) = .empty;
        defer found.deinit(gpa);
        var ix: index.SpatialIndex = .empty;
        defer ix.deinit(gpa);
        for (t.layer, 0..) |layer, row| {
            const reach: Dbu = @intFromFloat(@ceil(table_mod.reachNm(t, @intCast(row)) / nmPerDbu(grid)));
            try ix.build(gpa, store, layer);
            try index.candidatePairsInto(gpa, store, &ix, @max(reach, 1), &found);
            for (found.items) |p| try pairs.append(gpa, .{ @backingInt(p.a), @backingInt(p.b) });
            for (t.layer[row + 1 ..]) |other| {
                try index.crossLayerPairsInto(gpa, store, other, &ix, @max(reach, 1), &found);
                for (found.items) |p| try pairs.append(gpa, .{ @backingInt(p.a), @backingInt(p.b) });
            }
        }
        // Both directions, CSR by row; each row's list keeps pair order.
        const rows = store.polyCount();
        try n.start.resize(gpa, rows + 1);
        @memset(n.start.items, 0);
        for (pairs.items) |p| {
            n.start.items[p[0] + 1] += 1;
            n.start.items[p[1] + 1] += 1;
        }
        for (1..n.start.items.len) |i| n.start.items[i] += n.start.items[i - 1];
        try n.other.resize(gpa, pairs.items.len * 2);
        const fill = try gpa.dupe(u32, n.start.items[0..rows]);
        defer gpa.free(fill);
        for (pairs.items) |p| {
            n.other.items[fill[p[0]]] = p[1];
            fill[p[0]] += 1;
            n.other.items[fill[p[1]]] = p[0];
            fill[p[1]] += 1;
        }
    }
};

/// Reused per rectangle; its contents mean nothing between calls.
const Scratch = struct {
    frags: std.ArrayList(Bbox) = .empty,
    next: std.ArrayList(Bbox) = .empty,
    order: std.ArrayList(u32) = .empty,
    cuts: std.ArrayList(Dbu) = .empty,
    open: std.ArrayList([2]Dbu) = .empty,
    own: std.ArrayList(u32) = .empty,

    fn deinit(s: *Scratch, gpa: Allocator) void {
        s.frags.deinit(gpa);
        s.next.deinit(gpa);
        s.order.deinit(gpa);
        s.cuts.deinit(gpa);
        s.open.deinit(gpa);
        s.own.deinit(gpa);
    }
};

/// One side of a rectangle, in its own frame: the edge lies at `at` on
/// the normal axis, runs from `lo` to `hi` along the other, and faces
/// `sign` (+1: towards larger coordinates).
const Side = struct {
    along_x: bool,
    at: Dbu,
    lo: Dbu,
    hi: Dbu,
    sign: i2,

    fn of(b: Bbox, k: u2) Side {
        return switch (k) {
            0 => .{ .along_x = false, .at = b.xlo, .lo = b.ylo, .hi = b.yhi, .sign = -1 },
            1 => .{ .along_x = false, .at = b.xhi, .lo = b.ylo, .hi = b.yhi, .sign = 1 },
            2 => .{ .along_x = true, .at = b.ylo, .lo = b.xlo, .hi = b.xhi, .sign = -1 },
            3 => .{ .along_x = true, .at = b.yhi, .lo = b.xlo, .hi = b.xhi, .sign = 1 },
        };
    }

    /// `b`'s extent along the side and its near and far faces across it,
    /// signed so that outward is positive.
    fn frame(s: Side, b: Bbox) struct { lo: Dbu, hi: Dbu, near: Dbu, far: Dbu } {
        const lo = if (s.along_x) b.xlo else b.ylo;
        const hi = if (s.along_x) b.xhi else b.yhi;
        const a = if (s.along_x) b.ylo else b.xlo;
        const z = if (s.along_x) b.yhi else b.xhi;
        return if (s.sign > 0) .{ .lo = lo, .hi = hi, .near = a - s.at, .far = z - s.at } else .{ .lo = lo, .hi = hi, .near = s.at - z, .far = s.at - a };
    }
};

/// Every piece of every rectangle on a table layer into `out` (cleared),
/// and a `Flag` for each rectangle on a layer above the substrate the
/// tables leave out, narrower than its row's width, or with a neighbour
/// nearer than its row's first spacing. Lengths are read on `grid`.
pub fn collectInto(gpa: Allocator, rects: Rects, t: Table, stack: Stack, grid: Grid, out: *Pieces) Allocator.Error!void {
    const store = rects.store;
    assert(rects.net.len == store.polyCount() and rects.node.len == store.polyCount());
    out.area.clearRetainingCapacity();
    out.edge.clearRetainingCapacity();
    out.corner.clearRetainingCapacity();
    out.end.clearRetainingCapacity();
    out.flag.clearRetainingCapacity();
    const levels = try levelsOf(gpa, t, stack);
    defer gpa.free(levels);
    var near: Near = .{};
    defer near.deinit(gpa);
    try near.build(gpa, rects, t, grid);
    var scratch: Scratch = .{};
    defer scratch.deinit(gpa);
    const c: Ctx = .{ .rects = rects, .t = t, .grid = grid, .levels = levels, .near = &near };
    for (0..store.layerCount()) |l| {
        const layer: LayerId = @fromBackingInt(@intCast(l));
        // One no reader names is no conductor, so none of it is on a net.
        if (store.isSkipped(layer)) continue;
        const row = table_mod.rowOf(t, layer);
        const span = store.polysOnLayer(layer);
        for (span.start..span.end) |r| {
            if (rects.net[r] == stack_mod.none) continue;
            if (row == table_mod.none) {
                if (stack_mod.value(stack.height_nm, l) > 0.0) try out.flag.append(gpa, .{ .net = rects.net[r], .layer = layer, .reason = .layer });
                continue;
            }
            const box = store.polyBbox(@fromBackingInt(@intCast(r)));
            const narrowest = @as(f64, @floatFromInt(@min(box.width(), box.height()))) * nmPerDbu(grid);
            if (narrowest < t.width_nm[row] * (1.0 - 1e-9)) try out.flag.append(gpa, .{ .net = rects.net[r], .layer = layer, .reason = .narrow });
            try areaInto(gpa, c, @intCast(r), row, &scratch, out);
            try edgesInto(gpa, c, @intCast(r), row, &scratch, out);
            try cornersInto(gpa, c, @intCast(r), row, out);
            try endsInto(gpa, c, @intCast(r), row, out);
        }
    }
}

// ---- private ----

fn nmPerDbu(grid: Grid) f64 {
    return 1000.0 / @as(f64, @floatFromInt(grid.dbu_per_um));
}

fn umPerDbu(grid: Grid) f64 {
    return 1.0 / @as(f64, @floatFromInt(grid.dbu_per_um));
}

/// Each row's bottom and top in the stack, nm.
fn levelsOf(gpa: Allocator, t: Table, stack: Stack) Allocator.Error![]const [2]f64 {
    const out = try gpa.alloc([2]f64, t.layer.len);
    for (t.layer, out) |layer, *o| {
        const l = @backingInt(layer);
        const h = stack_mod.value(stack.height_nm, l);
        o.* = .{ h, h + stack_mod.value(stack.thickness_nm, l) };
    }
    return out;
}

/// `r`'s area cut by its lower neighbours, nearest layer first: each
/// fragment over a lower rectangle is an area piece on it (none on its own
/// net: shielded), the rest over the substrate one piece.
fn areaInto(gpa: Allocator, c: Ctx, r: u32, row: u16, s: *Scratch, out: *Pieces) Allocator.Error!void {
    s.frags.clearRetainingCapacity();
    try s.frags.append(gpa, c.box(r));
    s.order.clearRetainingCapacity();
    for (c.near.of(r)) |q| {
        const q_row = c.rowOfRect(q);
        if (q_row == table_mod.none or !(c.levels[q_row][1] <= c.levels[row][0])) continue;
        if (c.box(q).intersection(c.box(r))) |o| if (o.width() > 0 and o.height() > 0) try s.order.append(gpa, q);
    }
    // Nearest layer first; one layer's rectangles are disjoint, so their
    // order among themselves changes nothing.
    std.mem.sort(u32, s.order.items, c, higherFirst);
    const um2 = umPerDbu(c.grid) * umPerDbu(c.grid);
    for (s.order.items) |q| {
        const qb = c.box(q);
        const pair = table_mod.pairOf(c.t, row, c.rowOfRect(q)) orelse no_pair;
        s.next.clearRetainingCapacity();
        var covered: f64 = 0.0; // exact: every area is a multiple of 1/8
        for (s.frags.items) |f| {
            const o = f.intersection(qb) orelse {
                try s.next.append(gpa, f);
                continue;
            };
            if (o.width() <= 0 or o.height() <= 0) {
                try s.next.append(gpa, f);
                continue;
            }
            covered += @as(f64, @floatFromInt(o.area())) - try c.ownArea(gpa, o, r, q, &s.own);
            try subtractInto(gpa, f, o, &s.next);
        }
        std.mem.swap(std.ArrayList(Bbox), &s.frags, &s.next);
        const other = c.target(r, q);
        if (covered > 0.0 and other != self and pair != no_pair) try out.area.append(gpa, .{ .row = row, .pair = pair, .area_um2 = covered * um2, .node = @backingInt(c.rects.node[r]), .other = other });
    }
    var bare: i128 = 0;
    for (s.frags.items) |f| bare += f.area();
    if (bare > 0) try out.area.append(gpa, .{ .row = row, .pair = no_pair, .area_um2 = @as(f64, @floatFromInt(bare)) * um2, .node = @backingInt(c.rects.node[r]), .other = ground });
}

/// Lower rows' rectangles before those of rows beneath them.
fn higherFirst(c: Ctx, a: u32, b: u32) bool {
    return c.levels[c.rowOfRect(a)][1] > c.levels[c.rowOfRect(b)][1];
}

/// `f` less `o` (inside it) as up to four disjoint rectangles: the full
/// width below and above `o`, then its left and right in `o`'s band.
fn subtractInto(gpa: Allocator, f: Bbox, o: Bbox, out: *std.ArrayList(Bbox)) Allocator.Error!void {
    assert(f.contains(o));
    if (o.ylo > f.ylo) try out.append(gpa, .{ .xlo = f.xlo, .ylo = f.ylo, .xhi = f.xhi, .yhi = o.ylo });
    if (o.yhi < f.yhi) try out.append(gpa, .{ .xlo = f.xlo, .ylo = o.yhi, .xhi = f.xhi, .yhi = f.yhi });
    if (o.xlo > f.xlo) try out.append(gpa, .{ .xlo = f.xlo, .ylo = o.ylo, .xhi = o.xlo, .yhi = o.yhi });
    if (o.xhi < f.xhi) try out.append(gpa, .{ .xlo = o.xhi, .ylo = o.ylo, .xhi = f.xhi, .yhi = o.yhi });
}

/// `r`'s exposed edges, each side less the runs a rectangle of its own
/// region abuts, cut at every change of neighbour into edge pieces.
///
/// ponytail: each run scans every neighbour per cut, quadratic in the
/// neighbours of one rectangle; a sweep when a design has thousands.
fn edgesInto(gpa: Allocator, c: Ctx, r: u32, row: u16, s: *Scratch, out: *Pieces) Allocator.Error!void {
    const b = c.box(r);
    const reach_nm = table_mod.reachNm(c.t, row);
    const first_nm = if (c.t.spacing_start[row + 1] > c.t.spacing_start[row]) c.t.spacing_nm[c.t.spacing_start[row]] else 0.0;
    const neighbours = c.near.of(r);
    for (0..4) |k| {
        const side: Side = .of(b, @intCast(k));
        try exposedInto(gpa, c, r, side, &s.open);
        for (s.open.items) |run| {
            // Every neighbour's ends inside the run are cuts.
            s.cuts.clearRetainingCapacity();
            try s.cuts.appendSlice(gpa, &.{ run[0], run[1] });
            for (neighbours) |q| {
                const f = side.frame(c.box(q));
                for ([_]Dbu{ f.lo, f.hi }) |x| if (x > run[0] and x < run[1]) try s.cuts.append(gpa, x);
            }
            std.mem.sort(Dbu, s.cuts.items, {}, std.sort.asc(Dbu));
            var last: ?Edge = null;
            for (s.cuts.items[0 .. s.cuts.items.len - 1], s.cuts.items[1..]) |lo, hi| {
                if (hi <= lo) continue;
                const piece = pieceOf(c, r, row, side, lo, hi, reach_nm);
                if (piece.spacing_nm < first_nm * (1.0 - 1e-9)) try out.flag.append(gpa, .{ .net = c.rects.net[r], .layer = c.t.layer[row], .reason = .close });
                if (isBeside(c, r, row, side, lo + hi, reach_nm)) try out.flag.append(gpa, .{ .net = c.rects.net[r], .layer = c.t.layer[row], .reason = .beside });
                if (last) |*l| {
                    if (l.lateral == piece.lateral and l.spacing_nm == piece.spacing_nm and l.below == piece.below and l.below_pair == piece.below_pair and l.above == piece.above and l.above_pair == piece.above_pair) {
                        l.length_um += piece.length_um;
                        continue;
                    }
                    try out.edge.append(gpa, l.*);
                }
                last = piece;
            }
            if (last) |l| try out.edge.append(gpa, l);
        }
    }
}

/// `side`'s runs no rectangle of `r`'s own region abuts, into `open`.
fn exposedInto(gpa: Allocator, c: Ctx, r: u32, side: Side, open: *std.ArrayList([2]Dbu)) Allocator.Error!void {
    open.clearRetainingCapacity();
    try open.append(gpa, .{ side.lo, side.hi });
    for (c.near.of(r)) |q| {
        if (c.rects.node[q] != c.rects.node[r] or c.rects.store.polyLayer(@fromBackingInt(q)) != c.rects.store.polyLayer(@fromBackingInt(r))) continue;
        const f = side.frame(c.box(q));
        if (f.near != 0) continue;
        // Cut [f.lo, f.hi] out of every open run.
        var i: usize = 0;
        while (i < open.items.len) {
            const run = open.items[i];
            const lo = @max(run[0], f.lo);
            const hi = @min(run[1], f.hi);
            if (hi <= lo) {
                i += 1;
                continue;
            }
            _ = open.orderedRemove(i);
            if (run[0] < lo) {
                try open.insert(gpa, i, .{ run[0], lo });
                i += 1;
            }
            if (hi < run[1]) {
                try open.insert(gpa, i, .{ hi, run[1] });
                i += 1;
            }
        }
    }
}

/// The environment of `side` over `[lo, hi]`, read at its midpoint: the
/// nearest facing rectangle on the layer within `reach_nm`, the nearest
/// lower one under the strip just outside, the nearest upper one across
/// the edge.
fn pieceOf(c: Ctx, r: u32, row: u16, side: Side, lo: Dbu, hi: Dbu, reach_nm: f64) Edge {
    const mid2 = lo + hi; // twice the midpoint, so it stays exact
    var gap: Dbu = std.math.maxInt(Dbu);
    var lateral: u32 = ground;
    var below: ?u32 = null;
    var above: ?u32 = null;
    const layer = c.rects.store.polyLayer(@fromBackingInt(r));
    for (c.near.of(r)) |q| {
        const f = side.frame(c.box(q));
        if (!(2 * f.lo < mid2 and mid2 < 2 * f.hi)) continue;
        const q_layer = c.rects.store.polyLayer(@fromBackingInt(q));
        if (q_layer == layer) {
            if (f.near > 0 and f.near < gap) {
                gap = f.near;
                lateral = q;
            }
            continue;
        }
        const q_row = table_mod.rowOf(c.t, q_layer);
        if (q_row == table_mod.none) continue;
        if (c.levels[q_row][1] <= c.levels[row][0]) {
            // Under the strip just outside the edge: it reaches past it.
            if (f.near <= 0 and f.far > 0 and (below == null or c.levels[q_row][1] > c.levels[c.rowOfRect(below.?)][1])) below = q;
        } else if (c.levels[q_row][0] >= c.levels[row][1]) {
            // Across the edge: it reaches both sides of it.
            if (f.near < 0 and f.far > 0 and (above == null or c.levels[q_row][0] < c.levels[c.rowOfRect(above.?)][0])) above = q;
        }
    }
    const spacing_nm = @as(f64, @floatFromInt(gap)) * nmPerDbu(c.grid);
    const has_lateral = lateral != ground and spacing_nm <= reach_nm;
    const below_pair = if (below) |q| table_mod.pairOf(c.t, row, c.rowOfRect(q)) orelse no_pair else no_pair;
    const above_pair = if (above) |q| table_mod.pairOf(c.t, c.rowOfRect(q), row) orelse no_pair else no_pair;
    return .{
        .row = row,
        .length_um = @as(f64, @floatFromInt(hi - lo)) * umPerDbu(c.grid),
        .spacing_nm = if (has_lateral) spacing_nm else std.math.inf(f64),
        .lateral = if (has_lateral) c.target(r, lateral) else ground,
        .below_pair = below_pair,
        .below = if (below_pair != no_pair) c.target(r, below.?) else ground,
        .above_pair = above_pair,
        .above = if (above_pair != no_pair) c.target(r, above.?) else ground,
        .node = @backingInt(c.rects.node[r]),
    };
}

/// Whether a rectangle of another net on another table layer lies beside
/// `side` at twice-midpoint `mid2`, outside it within `reach_nm`, and no
/// rectangle on that layer covers the strip just outside the edge (a lower
/// one) or reaches across it (an upper one).
fn isBeside(c: Ctx, r: u32, row: u16, side: Side, mid2: Dbu, reach_nm: f64) bool {
    const layer = c.rects.store.polyLayer(@fromBackingInt(r));
    const reach: Dbu = @intFromFloat(@ceil(reach_nm / nmPerDbu(c.grid)));
    var beside = false;
    for (c.near.of(r)) |q| {
        const q_layer = c.rects.store.polyLayer(@fromBackingInt(q));
        if (q_layer == layer or c.rects.net[q] == c.rects.net[r]) continue;
        const q_row = table_mod.rowOf(c.t, q_layer);
        if (q_row == table_mod.none or q_row == row) continue;
        const f = side.frame(c.box(q));
        if (!(2 * f.lo < mid2 and mid2 < 2 * f.hi)) continue;
        if (f.near <= 0 and f.far > 0) return false;
        if (f.near > 0 and f.near <= reach) beside = true;
    }
    return beside;
}

/// The corners where an edge of an upper rectangle crosses an exposed
/// edge of `r`, `r` the lower: per upper rectangle of another net that
/// overlaps it, each overlap corner bounded by one edge of each.
fn cornersInto(gpa: Allocator, c: Ctx, r: u32, row: u16, out: *Pieces) Allocator.Error!void {
    const b = c.box(r);
    for (c.near.of(r)) |q| {
        const q_row = c.rowOfRect(q);
        if (q_row == table_mod.none or !(c.levels[q_row][0] >= c.levels[row][1])) continue;
        const pair = table_mod.pairOf(c.t, q_row, row) orelse continue;
        const target = c.target(r, q);
        if (target == self) continue;
        const k = c.box(q);
        const o = b.intersection(k) orelse continue;
        if (o.width() <= 0 or o.height() <= 0) continue;
        var count: u8 = 0;
        for ([_]u2{ 0, 1 }) |xs| for ([_]u2{ 2, 3 }) |ys| {
            // Which rectangle bounds the overlap on each side: `r`, `q`, or both (aligned).
            const x_r = Side.of(o, xs).at == Side.of(b, xs).at;
            const x_q = Side.of(o, xs).at == Side.of(k, xs).at;
            const y_r = Side.of(o, ys).at == Side.of(b, ys).at;
            const y_q = Side.of(o, ys).at == Side.of(k, ys).at;
            // `r`'s side and `q`'s at a crossing corner, each read at the
            // other's coordinate: none where one rectangle bounds both.
            const sides: [2]u2 = if (x_r and !x_q and y_q and !y_r) .{ xs, ys } else if (y_r and !y_q and x_q and !x_r) .{ ys, xs } else continue;
            if (isExposed(c, r, sides[0], Side.of(o, sides[1]).at, o) and isExposed(c, q, sides[1], Side.of(o, sides[0]).at, o)) count += 1;
        };
        if (count > 0) try out.corner.append(gpa, .{ .pair = pair, .count = count, .upper = @backingInt(c.rects.node[q]), .lower = @backingInt(c.rects.node[r]) });
    }
}

/// `r`'s convex corners whose two sides are both exposed there.
fn endsInto(gpa: Allocator, c: Ctx, r: u32, row: u16, out: *Pieces) Allocator.Error!void {
    const b = c.box(r);
    assert(b.width() > 0 and b.height() > 0);
    var count: u8 = 0;
    for ([_]u2{ 0, 1 }) |xs| for ([_]u2{ 2, 3 }) |ys| {
        if (isExposed(c, r, xs, Side.of(b, ys).at, b) and isExposed(c, r, ys, Side.of(b, xs).at, b)) count += 1;
    };
    assert(count <= 4);
    if (count > 0) try out.end.append(gpa, .{ .row = row, .count = count, .node = @backingInt(c.rects.node[r]) });
}

/// Whether side `k` of rectangle `r` is exposed just inside `o` at `at`
/// along it: no rectangle of `r`'s region abuts it there.
fn isExposed(c: Ctx, r: u32, k: u2, at: Dbu, o: Bbox) bool {
    const side: Side = .of(c.box(r), k);
    const inner = Side.of(o, k);
    // A step inward from the corner, along the side.
    const probe2: Dbu = if (at == inner.lo) 2 * at + 1 else 2 * at - 1;
    for (c.near.of(r)) |q| {
        if (c.rects.node[q] != c.rects.node[r] or c.rects.store.polyLayer(@fromBackingInt(q)) != c.rects.store.polyLayer(@fromBackingInt(r))) continue;
        const f = side.frame(c.box(q));
        if (f.near == 0 and 2 * f.lo < probe2 and probe2 < 2 * f.hi) return false;
    }
    return true;
}
