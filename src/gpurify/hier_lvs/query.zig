//! The shapes under one placement element that reach a region: a walk down
//! the working hierarchy, pruned by each cell's per-layer boxes, never
//! expanding what does not reach. In: the working hierarchy, a parent, one
//! of its elements, a region in the parent's frame and a layer mask. Out:
//! `Hits`, each a descendant's own row placed in the parent's frame with
//! the path of placements leading to it.
//!
//! Contents:
//! - `pub const Step = struct { ref, elem }`, `pub const Hit = struct`, `pub const Hits = struct`,
//!   `Hits.path(h: *const Hits, hit: Hit) []const Step`, `Hits.clear(h: *Hits) void`
//! - `pub const Error = error{Overflow} || Allocator.Error`
//! - `pub fn collect(arena: Allocator, w: *const Work, parent: CellId, ref: u32, elem: u32, region: Bbox, mask: []const bool, out: *Hits) Error!void`
//! - `pub fn elementRange(r: Ref, frame: Place, child_box: Bbox, region: Bbox) ?[2][2]u32`
//! - `pub fn subtreeBox(w: *const Work, cell: CellId, mask: []const bool) ?Bbox`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const hier = geom.hier;
const CellId = hier.CellId;
const Place = hier.Place;
const work = @import("work.zig");
const Work = work.Work;
const Ref = work.Ref;

/// One placement on a path: a row of a cell's working placements and one
/// of its elements.
pub const Step = struct { ref: u32, elem: u32 };

/// A descendant's own row reaching the region: the cell and row, its layer,
/// its placement and box in the querying parent's frame, and its path
/// (`Hits.path`), the parent's step first.
pub const Hit = struct {
    cell: CellId,
    own: u32,
    layer: LayerId,
    place: Place,
    box: Bbox,
    path_start: u32,
    path_len: u16,
};

/// `collect`'s output; paths are runs of `step`.
pub const Hits = struct {
    hit: std.ArrayList(Hit) = .empty,
    step: std.ArrayList(Step) = .empty,
    stack: std.ArrayList(Step) = .empty,

    /// `hit`'s placements from the querying parent down, outermost first.
    pub fn path(h: *const Hits, hit: Hit) []const Step {
        return h.step.items[hit.path_start..][0..hit.path_len];
    }

    /// Empties `h`, keeping its capacity.
    pub fn clear(h: *Hits) void {
        h.hit.clearRetainingCapacity();
        h.step.clearRetainingCapacity();
        h.stack.clearRetainingCapacity();
    }
};

/// `Overflow`: a placed coordinate leaves the domain; the caller compares flat.
pub const Error = error{Overflow} || Allocator.Error;

/// Appends to `out` every own row, at any depth under element `elem` of
/// `parent`'s placement `ref`, on a layer `mask` holds, whose placed box
/// meets `region` (touching counts).
pub fn collect(arena: Allocator, w: *const Work, parent: CellId, ref: u32, elem: u32, region: Bbox, mask: []const bool, out: *Hits) Error!void {
    const r = w.cells[@backingInt(parent)].refs.items[ref];
    assert(elem < r.count());
    assert(out.stack.items.len == 0);
    try out.stack.append(arena, .{ .ref = ref, .elem = elem });
    defer out.stack.clearRetainingCapacity();
    try descend(arena, w, r.child, r.element(elem), region, mask, out);
}

/// The element rows and columns `[lo, hi)` of `r`, placed by `frame`,
/// whose child box (`child_box`, the child's frame) may meet `region`; a
/// lattice that is not along the axes gives every element. Null when none can.
pub fn elementRange(r: Ref, frame: Place, child_box: Bbox, region: Bbox) ?[2][2]u32 {
    const first = (frame.compose(r.place) orelse return null).applyBox(child_box) orelse return null;
    const l = frame.linear();
    const cs: [2]i64 = if (r.cols > 1) .{ l[0] * r.col_step[0] + l[1] * r.col_step[1], l[2] * r.col_step[0] + l[3] * r.col_step[1] } else .{ 0, 0 };
    const rs: [2]i64 = if (r.rows > 1) .{ l[0] * r.row_step[0] + l[1] * r.row_step[1], l[2] * r.row_step[0] + l[3] * r.row_step[1] } else .{ 0, 0 };
    const all: [2][2]u32 = .{ .{ 0, r.rows }, .{ 0, r.cols } };
    // Columns along one axis, rows along the other (or a count of one).
    const cols_on_x = cs[1] == 0 and rs[0] == 0;
    const cols_on_y = cs[0] == 0 and rs[1] == 0;
    if (!cols_on_x and !cols_on_y) return all;
    const xs: [2]i64 = .{ first.xlo, first.xhi };
    const ys: [2]i64 = .{ first.ylo, first.yhi };
    const col = if (cols_on_x) axis(xs, cs[0], r.cols, region.xlo, region.xhi) else axis(ys, cs[1], r.cols, region.ylo, region.yhi);
    const row = if (cols_on_x) axis(ys, rs[1], r.rows, region.ylo, region.yhi) else axis(xs, rs[0], r.rows, region.xlo, region.xhi);
    if (col[0] >= col[1] or row[0] >= row[1]) return null;
    return .{ row, col };
}

/// The box of `cell`'s subtree on the layers `mask` holds, in its frame;
/// null when it holds none.
pub fn subtreeBox(w: *const Work, cell: CellId, mask: []const bool) ?Bbox {
    const hs = w.hs;
    const rows = hs.layerRows(cell);
    var box: ?Bbox = null;
    for (rows.start..rows.end) |row| {
        if (!mask[@backingInt(hs.layer_id.items[row])]) continue;
        const b = hs.layer_box.items[row];
        box = if (box) |a| a.merge(b) else b;
    }
    return box;
}

// ---- private ----

fn descend(arena: Allocator, w: *const Work, cell: CellId, frame: Place, region: Bbox, mask: []const bool, out: *Hits) Error!void {
    assert(out.stack.items.len <= std.math.maxInt(u16));
    const box = subtreeBox(w, cell, mask) orelse return;
    const placed = frame.applyBox(box) orelse return error.Overflow;
    if (!placed.overlaps(region)) return;
    const hs = w.hs;
    const c = &w.cells[@backingInt(cell)];
    for (c.own_ring.items, c.own_place.items, 0..) |ring, p, row| {
        const layer = hs.ring_layer.items[ring];
        if (!mask[@backingInt(layer)]) continue;
        const at = frame.compose(p) orelse return error.Overflow;
        const b = w.ringBox(ring, at) orelse return error.Overflow;
        if (!b.overlaps(region)) continue;
        try out.hit.append(arena, .{
            .cell = cell,
            .own = @intCast(row),
            .layer = layer,
            .place = at,
            .box = b,
            .path_start = @intCast(out.step.items.len),
            .path_len = @intCast(out.stack.items.len),
        });
        try out.step.appendSlice(arena, out.stack.items);
    }
    for (c.refs.items, 0..) |r, k| {
        const child_box = subtreeBox(w, r.child, mask) orelse continue;
        const range = elementRange(r, frame, child_box, region) orelse continue;
        for (range[0][0]..range[0][1]) |row| for (range[1][0]..range[1][1]) |col| {
            const elem: u32 = @intCast(row * r.cols + col);
            const at = frame.compose(r.element(elem)) orelse return error.Overflow;
            try out.stack.append(arena, .{ .ref = @intCast(k), .elem = elem });
            try descend(arena, w, r.child, at, region, mask, out);
            out.stack.items.len -= 1;
        };
    }
}

/// The indices `i < n` whose span `[lo + i·step, hi + i·step]` meets
/// `[rlo, rhi]`, as `[first, end)`.
fn axis(span: [2]i64, step: i64, n: u32, rlo: i64, rhi: i64) [2]u32 {
    assert(n >= 1 and span[0] <= span[1]);
    if (step == 0) return if (span[1] >= rlo and span[0] <= rhi) .{ 0, n } else .{ 0, 0 };
    const lo_i = if (step > 0) std.math.divCeil(i64, rlo - span[1], step) catch unreachable else std.math.divCeil(i64, span[0] - rhi, -step) catch unreachable;
    const hi_i = if (step > 0) std.math.divFloor(i64, rhi - span[0], step) catch unreachable else std.math.divFloor(i64, span[1] - rlo, -step) catch unreachable;
    const first = @max(lo_i, 0);
    const last = @min(hi_i, @as(i64, n) - 1);
    if (first > last) return .{ 0, 0 };
    return .{ @intCast(first), @intCast(last + 1) };
}

// ---- tests ----

test "the element range is the elements a brute-force scan finds" {
    // Oracle: brute force. Every element of a few lattices, turned and
    // reflected, is placed and tested against the region one by one; the
    // range must hold exactly the elements that meet it (each lattice is
    // along the axes, so meeting is a column test and a row test).
    const child: Bbox = .{ .xlo = 0, .ylo = 0, .xhi = 7, .yhi = 3 };
    const region: Bbox = .{ .xlo = 20, .ylo = -15, .xhi = 41, .yhi = 9 };
    for (0..2) |flip| for (0..4) |q| for ([_][2]i64{ .{ 10, 0 }, .{ -9, 0 }, .{ 0, 6 } }) |cs| {
        const frame: Place = .{ .mag = 1, .flip = flip == 1, .quadrant = @intCast(q), .dx = 3, .dy = -2 };
        const rs: [2]i64 = if (cs[0] != 0) .{ 0, -5 } else .{ 8, 0 };
        const r: Ref = .{ .child = @fromBackingInt(@as(u32, 0)), .place = .identity, .cols = 6, .rows = 4, .col_step = cs, .row_step = rs };
        const range = elementRange(r, frame, child, region) orelse .{ .{ 0, 0 }, .{ 0, 0 } };
        for (0..r.rows) |row| for (0..r.cols) |col| {
            const at = frame.compose(r.element(@intCast(row * r.cols + col))).?;
            const meets = at.applyBox(child).?.overlaps(region);
            const inside = row >= range[0][0] and row < range[0][1] and col >= range[1][0] and col < range[1][1];
            try std.testing.expectEqual(meets, inside);
        };
    };
}
