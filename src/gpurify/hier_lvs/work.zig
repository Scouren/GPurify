//! The working hierarchy hierarchical LVS extracts: each layout cell's own
//! shapes and placements, where a placement the interaction pass cannot
//! keep is expanded one level into its parent. In: a finished `HierStore`.
//! Out: per cell, its own shapes as `(ring, place)` rows (a ring of any
//! descendant, placed in the cell's frame) and its placements as lattice
//! rows in the cell's frame.
//!
//! Six questions:
//! 1. In/out: the store's cells → per cell an own-shape table and a
//!    placement table, rewritten only by `expand`.
//! 2. How many: own rows as many as the cell draws plus what expansion
//!    brings in; placements up to the store's rows plus expansion's.
//! 3. How wide: a ring `u32` (the store's), a `Place` (i64 fields, as the
//!    store's), array counts `u32`, steps `i64`.
//! 4. Access: one cell's rows at a time, in row order.
//! 5. Lifetime: one LVS stage, in its arena.
//! 6. Parallel: none; a cell is rewritten only while it is processed.
//!
//! Contents:
//! - `pub const Ref = struct`, `Ref.element(r: Ref, elem: u32) Place`, `Ref.count(r: Ref) u32`
//! - `pub const Cell = struct`
//! - `pub const Work = struct`, `Work.init(arena: Allocator, hs: *const HierStore) Allocator.Error!Work`,
//!   `Work.expand(w: *Work, arena: Allocator, cell: CellId, expanded: []const bool) Allocator.Error!bool`,
//!   `Work.ringBox(w: *const Work, ring: u32, p: Place) ?Bbox`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Place = hier.Place;

/// One placement row in its parent's frame: element `(row, col)` is
/// `place` moved by `col * col_step + row * row_step`.
pub const Ref = struct {
    child: CellId,
    place: Place,
    cols: u32,
    rows: u32,
    col_step: [2]i64,
    row_step: [2]i64,

    /// Element `elem` (`row * cols + col`). Asserts it exists.
    pub fn element(r: Ref, elem: u32) Place {
        assert(r.cols >= 1 and r.rows >= 1);
        assert(elem < r.count());
        const row: i64 = elem / r.cols;
        const col: i64 = elem % r.cols;
        var p = r.place;
        p.dx += col * r.col_step[0] + row * r.row_step[0];
        p.dy += col * r.col_step[1] + row * r.row_step[1];
        return p;
    }

    /// How many elements the row places.
    pub fn count(r: Ref) u32 {
        return r.cols * r.rows;
    }
};

/// One cell's working content; `own_ring` and `own_place` parallel.
pub const Cell = struct {
    own_ring: std.ArrayList(u32) = .empty,
    own_place: std.ArrayList(Place) = .empty,
    refs: std.ArrayList(Ref) = .empty,
};

/// Every cell of a store, working copies (module doc).
pub const Work = struct {
    hs: *const HierStore,
    /// One row per store cell.
    cells: []Cell,

    /// Each cell as the store draws it: its rings unplaced, its placements.
    pub fn init(arena: Allocator, hs: *const HierStore) Allocator.Error!Work {
        const cells = try arena.alloc(Cell, hs.cellCount());
        for (cells, 0..) |*c, row| {
            c.* = .{};
            const cell: CellId = @fromBackingInt(@as(u32, @intCast(row)));
            const rings = hs.rings(cell);
            try c.own_ring.ensureTotalCapacity(arena, rings.end - rings.start);
            for (rings.start..rings.end) |ring| {
                c.own_ring.appendAssumeCapacity(@intCast(ring));
                try c.own_place.append(arena, .identity);
            }
            const refs = hs.refs(cell);
            for (refs.start..refs.end) |r| try c.refs.append(arena, .{
                .child = hs.ref_child.items[r],
                .place = hs.refPlace(@intCast(r)),
                .cols = hs.ref_cols.items[r],
                .rows = hs.ref_rows.items[r],
                .col_step = hs.ref_col_step.items[r],
                .row_step = hs.ref_row_step.items[r],
            });
            assert(c.own_ring.items.len == c.own_place.items.len);
        }
        return .{ .hs = hs, .cells = cells };
    }

    /// Replaces each placement of `cell` flagged in `expanded` (one flag per
    /// row) by its child's working content, every element placed: the
    /// child's own rows become `cell`'s, its placements `cell`'s, lattices
    /// carried through the element's turn. Rows keep their order, the new
    /// ones after. False, changing nothing, when a transform leaves `i64`.
    pub fn expand(w: *Work, arena: Allocator, cell: CellId, expanded: []const bool) Allocator.Error!bool {
        const c = &w.cells[@backingInt(cell)];
        assert(expanded.len == c.refs.items.len);
        var own_ring: std.ArrayList(u32) = .empty;
        var own_place: std.ArrayList(Place) = .empty;
        var refs: std.ArrayList(Ref) = .empty;
        try own_ring.appendSlice(arena, c.own_ring.items);
        try own_place.appendSlice(arena, c.own_place.items);
        for (c.refs.items, expanded) |r, flag| if (!flag) try refs.append(arena, r);
        for (c.refs.items, expanded) |r, flag| {
            if (!flag) continue;
            assert(r.child != cell);
            const child = &w.cells[@backingInt(r.child)];
            for (0..r.count()) |e| {
                const at = r.element(@intCast(e));
                for (child.own_ring.items, child.own_place.items) |ring, p| {
                    try own_ring.append(arena, ring);
                    try own_place.append(arena, at.compose(p) orelse return false);
                }
                for (child.refs.items) |inner| try refs.append(arena, composed(at, inner) orelse return false);
            }
        }
        assert(own_ring.items.len == own_place.items.len);
        c.* = .{ .own_ring = own_ring, .own_place = own_place, .refs = refs };
        return true;
    }

    /// Ring `ring`'s box placed by `p`; null off the coordinate domain.
    pub fn ringBox(w: *const Work, ring: u32, p: Place) ?Bbox {
        return p.applyBox(w.hs.ring_bbox.items[ring]);
    }
};

// ---- private ----

/// `inner` (a placement row of a child) in the frame `at` places that child in.
fn composed(at: Place, inner: Ref) ?Ref {
    const l = at.linear();
    const step = struct {
        fn of(m: [4]i64, v: [2]i64) ?[2]i64 {
            const x = std.math.add(i64, std.math.mul(i64, m[0], v[0]) catch return null, std.math.mul(i64, m[1], v[1]) catch return null) catch return null;
            const y = std.math.add(i64, std.math.mul(i64, m[2], v[0]) catch return null, std.math.mul(i64, m[3], v[1]) catch return null) catch return null;
            return .{ x, y };
        }
    };
    return .{
        .child = inner.child,
        .place = at.compose(inner.place) orelse return null,
        .cols = inner.cols,
        .rows = inner.rows,
        .col_step = step.of(l, inner.col_step) orelse return null,
        .row_step = step.of(l, inner.row_step) orelse return null,
    };
}

// ---- tests ----

test "an expanded array places each element's content as the flat layout would" {
    // Oracle: hand-worked. A child with one ring placed as a 2 x 1 array
    // turned a quarter: its elements land at the origin and at the column
    // step, and the ring's box turns with them.
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hs: HierStore = .empty;
    hs.layer_count = 1;
    try hs.cell_ring_start.appendSlice(arena, &.{ 0, 1, 1 });
    try hs.cell_ref_start.appendSlice(arena, &.{ 0, 0, 1 });
    try hs.ring_bbox.append(arena, .{ .xlo = 0, .ylo = 0, .xhi = 10, .yhi = 2 });
    try hs.ring_layer.append(arena, @fromBackingInt(@as(u16, 0)));
    try hs.ref_child.append(arena, @fromBackingInt(@as(u32, 0)));
    try hs.ref_mag.append(arena, 1);
    try hs.ref_flip.append(arena, false);
    try hs.ref_quadrant.append(arena, 1);
    try hs.ref_origin.append(arena, .{ 100, 0 });
    try hs.ref_col_step.append(arena, .{ 50, 0 });
    try hs.ref_row_step.append(arena, .{ 0, 0 });
    try hs.ref_cols.append(arena, 2);
    try hs.ref_rows.append(arena, 1);
    var w: Work = try .init(arena, &hs);
    const top: CellId = @fromBackingInt(@as(u32, 1));
    try std.testing.expect(try w.expand(arena, top, &.{true}));
    const c = w.cells[1];
    try std.testing.expectEqual(0, c.refs.items.len);
    try std.testing.expectEqual(2, c.own_ring.items.len);
    try std.testing.expectEqual(Bbox{ .xlo = 98, .ylo = 0, .xhi = 100, .yhi = 10 }, w.ringBox(0, c.own_place.items[0]).?);
    try std.testing.expectEqual(Bbox{ .xlo = 148, .ylo = 0, .xhi = 150, .yhi = 10 }, w.ringBox(0, c.own_place.items[1]).?);
}
