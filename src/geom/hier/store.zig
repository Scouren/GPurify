//! The hierarchical geometry store: a layout as cells, never flattened. In:
//! each cell's own rings on deck layers and its placements, pushed by a
//! reader (`ingest`'s hierarchy loader), then `finish`. Out: the tables a
//! per-cell check reads: per cell its rings grouped by layer, its placements
//! (an array is one row however many elements it has), per (cell, layer)
//! the flat ring count and box of everything the cell places, the
//! topological order, the roots and every cell's instance count.
//!
//! Six questions:
//! 1. In/out: library cells, rings and placements on deck layers → the
//!    tables above, read-only once `finish` returns.
//! 2. How many: cells up to the library's (10^5 in a large chip), rings and
//!    vertices as many as the file draws (not the flat count), placements
//!    up to 10^6 rows; layer rows only where a subtree holds a layer.
//! 3. How wide: `CellId` u32 (the reader numbers cells in u32), `LayerId`
//!    u16, ring and vertex offsets u32 (as `GeometryStore`), a flat count
//!    per (cell, layer) and a layer's first flat id u32 (the whole layout
//!    flattens to at most `max_ids` rings, so every flat id is a `PolyId`
//!    without a flat store), instance counts
//!    u64 saturating (an empty cell arrayed 32767² twice passes 2^32), a
//!    magnification u32 (the reader takes 1 to 10^6), array counts u32,
//!    steps and origins i64 as the reader states them.
//! 4. Access: per cell, its layer rows for a rule's few layers (a short
//!    sorted run), its placements in file order, the rings of one layer as
//!    one contiguous range; the transform columns of a placement are read
//!    together, one placement at a time.
//! 5. Lifetime: one DRC phase; every column in the caller's allocator.
//! 6. Parallel: cells are independent once their children are known; the
//!    store is read-only after `finish`.
//!
//! Contents:
//! - `pub const CellId = enum(u32)`, `CellId.none`
//! - `pub const Place = struct`, `Place.identity`, `Place.linear(p) [4]i64`,
//!   `Place.apply(p, x: i64, y: i64) ?[2]i64`, `Place.compose(parent, child) ?Place`,
//!   `Place.orientation(p) Place`, `Place.applyBox(p, b: Bbox) ?Bbox`
//! - `pub const Rows = struct { start: u32, end: u32 }`
//! - `pub const HierStore = struct`, `HierStore.empty`, `deinit`, `cellCount`, `rings(hs, cell) Rows`,
//!   `refs(hs, cell) Rows`, `layerRows(hs, cell) Rows`, `layerRow(hs, cell, layer) ?u32`,
//!   `refPlace(hs, ref: u32) Place`, `elementPlace(hs, ref: u32, row: u32, col: u32) Place`,
//!   `ringVerts(hs, ring: u32) [2][]const Dbu`, `isSlanted(hs, layer: LayerId) bool`,
//!   `firstId(hs, layer: LayerId) u32`, `idCount(hs) u32`,
//!   `pushPlaced(hs, gpa: Allocator, ring: u32, p: Place, scratch: *Scratch, builder: *GeometryStoreBuilder) Allocator.Error!bool`
//! - `pub const Scratch = struct { xs, ys }`, `Scratch.deinit`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const Dbu = @import("../dbu.zig").Dbu;
const max_abs_dbu = @import("../dbu.zig").max_abs_dbu;
const Bbox = @import("../bbox.zig").Bbox;
const LayerId = @import("../ids.zig").LayerId;
const GeometryStoreBuilder = @import("../store.zig").GeometryStoreBuilder;

/// A cell: a row of the store's cell columns, in the reader's order.
pub const CellId = enum(u32) {
    /// No cell.
    none = std.math.maxInt(u32),
    _,
};

/// An exact placement: whole magnification, optional reflection about x,
/// a quarter turn, then a translation; GDSII's order and the flattener's
/// arithmetic (`ingest.gds.Xform`), which tests hold this to.
/// Invariant: `mag >= 1`.
pub const Place = struct {
    mag: i64,
    flip: bool,
    quadrant: u2,
    dx: i64,
    dy: i64,

    pub const identity: Place = .{ .mag = 1, .flip = false, .quadrant = 0, .dx = 0, .dy = 0 };

    /// The linear part `(a, b, c, e)` of `x' = a·x + b·y`, `y' = c·x + e·y`.
    pub fn linear(p: Place) [4]i64 {
        assert(p.mag >= 1);
        const r: [4]i64 = switch (p.quadrant) {
            0 => .{ 1, 0, 0, 1 },
            1 => .{ 0, -1, 1, 0 },
            2 => .{ -1, 0, 0, -1 },
            3 => .{ 0, 1, -1, 0 },
        };
        // Reflection runs before rotation: the second column negated.
        const s: i64 = if (p.flip) -1 else 1;
        return .{ p.mag * r[0], p.mag * r[1] * s, p.mag * r[2], p.mag * r[3] * s };
    }

    /// `p` applied to a point; null when a result leaves `i64`.
    pub fn apply(p: Place, x: i64, y: i64) ?[2]i64 {
        const l = p.linear();
        const x2 = @as(i128, l[0]) * x + @as(i128, l[1]) * y + p.dx;
        const y2 = @as(i128, l[2]) * x + @as(i128, l[3]) * y + p.dy;
        return .{ std.math.cast(i64, x2) orelse return null, std.math.cast(i64, y2) orelse return null };
    }

    /// `parent` applied after `child`; null when a field leaves `i64`.
    pub fn compose(parent: Place, child: Place) ?Place {
        const d = parent.apply(child.dx, child.dy) orelse return null;
        return .{
            .mag = std.math.mul(i64, parent.mag, child.mag) catch return null,
            .flip = parent.flip != child.flip,
            // A reflecting parent reverses the child's turn as it commutes past it.
            .quadrant = if (parent.flip) parent.quadrant -% child.quadrant else parent.quadrant +% child.quadrant,
            .dx = d[0],
            .dy = d[1],
        };
    }

    /// The same placement without its translation.
    pub fn orientation(p: Place) Place {
        return .{ .mag = p.mag, .flip = p.flip, .quadrant = p.quadrant, .dx = 0, .dy = 0 };
    }

    /// The box of `b`'s corners placed: exact, since the linear part maps
    /// axes onto axes. Null when a corner leaves the coordinate domain.
    /// Asserts `b` is not empty.
    pub fn applyBox(p: Place, b: Bbox) ?Bbox {
        assert(!b.isEmpty());
        const lo = p.apply(b.xlo, b.ylo) orelse return null;
        const hi = p.apply(b.xhi, b.yhi) orelse return null;
        const out: Bbox = .{ .xlo = @min(lo[0], hi[0]), .ylo = @min(lo[1], hi[1]), .xhi = @max(lo[0], hi[0]), .yhi = @max(lo[1], hi[1]) };
        if (@max(@abs(out.xlo), @abs(out.ylo), @abs(out.xhi), @abs(out.yhi)) > max_abs_dbu) return null;
        assert(out.xlo <= out.xhi and out.ylo <= out.yhi);
        return out;
    }
};

/// Placed vertices on their way into a store; reused across rings.
pub const Scratch = struct {
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        s.xs.deinit(gpa);
        s.ys.deinit(gpa);
    }
};

/// A run of rows of one table, `start..end`.
pub const Rows = struct { start: u32, end: u32 };

/// A layout as cells (module doc). The reader fills the cell, ring and
/// placement columns; `finish` sorts each cell's rings by layer and fills
/// the rest. Invariants after `finish`: `cell_ring_start`, `cell_ref_start`
/// and `cell_layer_start` are CSR offsets, `cellCount() + 1` long; a cell's
/// rings ascend by layer, file order within a layer; its layer rows ascend
/// by layer, one per layer its subtree holds; `topo` lists every cell after
/// every cell it places.
pub const HierStore = struct {
    /// The deck's layer count; every `LayerId` here is below it.
    layer_count: u16 = 0,
    cell_ring_start: std.ArrayList(u32) = .empty,
    cell_ref_start: std.ArrayList(u32) = .empty,
    /// One ring per drawn element on a deck layer, counter-clockwise (a hole
    /// clockwise), open, as the flattener pushes it before placing.
    ring_layer: std.ArrayList(LayerId) = .empty,
    ring_vert_start: std.ArrayList(u32) = .empty,
    ring_vert_len: std.ArrayList(u32) = .empty,
    ring_bbox: std.ArrayList(Bbox) = .empty,
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,
    /// One row per `SREF` (a 1 x 1 array) or `AREF`.
    ref_child: std.ArrayList(CellId) = .empty,
    ref_mag: std.ArrayList(u32) = .empty,
    ref_flip: std.ArrayList(bool) = .empty,
    ref_quadrant: std.ArrayList(u2) = .empty,
    ref_origin: std.ArrayList([2]i64) = .empty,
    ref_col_step: std.ArrayList([2]i64) = .empty,
    ref_row_step: std.ArrayList([2]i64) = .empty,
    ref_cols: std.ArrayList(u32) = .empty,
    ref_rows: std.ArrayList(u32) = .empty,
    /// Filled by `finish`: per cell, CSR over the layer rows.
    cell_layer_start: std.ArrayList(u32) = .empty,
    /// Filled by `finish`: one row per (cell, layer) whose subtree holds a
    /// ring on that layer: the layer, the cell's own rings on it, the
    /// subtree's flat ring count and box in the cell's frame.
    layer_id: std.ArrayList(LayerId) = .empty,
    layer_own: std.ArrayList(Rows) = .empty,
    layer_flat: std.ArrayList(u32) = .empty,
    layer_box: std.ArrayList(Bbox) = .empty,
    /// Filled by `finish`: every cell after every cell it places.
    topo: std.ArrayList(CellId) = .empty,
    /// Filled by `finish`: the cells no placement names, in cell order.
    roots: std.ArrayList(CellId) = .empty,
    /// Filled by `finish`: how many times each cell is placed in the flat
    /// layout (a root once), saturating.
    instances: std.ArrayList(u64) = .empty,
    /// Filled by `finish`: the layers holding a ring with an edge neither
    /// horizontal nor vertical, ascending.
    slanted: std.ArrayList(LayerId) = .empty,
    /// Filled by `finish`, `layer_count + 1` long: the flat id of each
    /// layer's first ring, as the flat store numbers it (`firstId`).
    layer_start: std.ArrayList(u32) = .empty,

    pub const empty: HierStore = .{};

    pub fn deinit(hs: *HierStore, gpa: Allocator) void {
        inline for (@typeInfo(HierStore).@"struct".field_names) |name| {
            if (@typeInfo(@FieldType(HierStore, name)) == .@"struct") @field(hs, name).deinit(gpa);
        }
    }

    pub fn cellCount(hs: *const HierStore) u32 {
        return @intCast(@max(hs.cell_ring_start.items.len, 1) - 1);
    }

    /// The cell's own rings, ascending by layer once finished.
    pub fn rings(hs: *const HierStore, cell: CellId) Rows {
        const c = @backingInt(cell);
        assert(c < hs.cellCount());
        return .{ .start = hs.cell_ring_start.items[c], .end = hs.cell_ring_start.items[c + 1] };
    }

    /// The cell's placements, in file order.
    pub fn refs(hs: *const HierStore, cell: CellId) Rows {
        const c = @backingInt(cell);
        assert(c < hs.cellCount());
        return .{ .start = hs.cell_ref_start.items[c], .end = hs.cell_ref_start.items[c + 1] };
    }

    /// The cell's layer rows, ascending by layer. Asserts `finish` ran.
    pub fn layerRows(hs: *const HierStore, cell: CellId) Rows {
        const c = @backingInt(cell);
        assert(hs.cell_layer_start.items.len == hs.cellCount() + 1);
        return .{ .start = hs.cell_layer_start.items[c], .end = hs.cell_layer_start.items[c + 1] };
    }

    /// The cell's row for `layer`, or null when its subtree holds none.
    pub fn layerRow(hs: *const HierStore, cell: CellId, layer: LayerId) ?u32 {
        const r = hs.layerRows(cell);
        const ids = hs.layer_id.items[r.start..r.end];
        const at = std.sort.lowerBound(LayerId, ids, layer, orderLayer);
        if (at == ids.len or ids[at] != layer) return null;
        return r.start + @as(u32, @intCast(at));
    }

    /// Placement row `ref`'s own transform: its array's element (0, 0).
    pub fn refPlace(hs: *const HierStore, ref: u32) Place {
        const o = hs.ref_origin.items[ref];
        return .{ .mag = hs.ref_mag.items[ref], .flip = hs.ref_flip.items[ref], .quadrant = hs.ref_quadrant.items[ref], .dx = o[0], .dy = o[1] };
    }

    /// Element `(row, col)` of placement `ref`, relative to its parent: the
    /// placement moved by the steps (`ingest.gds.Ref.element`). Asserts the
    /// element exists.
    pub fn elementPlace(hs: *const HierStore, ref: u32, row: u32, col: u32) Place {
        assert(row < hs.ref_rows.items[ref] and col < hs.ref_cols.items[ref]);
        var p = hs.refPlace(ref);
        const cs = hs.ref_col_step.items[ref];
        const rs = hs.ref_row_step.items[ref];
        p.dx = p.dx + @as(i64, col) * cs[0] + @as(i64, row) * rs[0];
        p.dy = p.dy + @as(i64, col) * cs[1] + @as(i64, row) * rs[1];
        return p;
    }

    /// One ring's vertex columns, open.
    pub fn ringVerts(hs: *const HierStore, ring: u32) [2][]const Dbu {
        const start = hs.ring_vert_start.items[ring];
        const len = hs.ring_vert_len.items[ring];
        return .{ hs.xs.items[start..][0..len], hs.ys.items[start..][0..len] };
    }

    /// Ring `ring` placed by `p` and pushed onto `builder` on its layer, as
    /// the flattener pushes a ring: every vertex placed, and under a
    /// reflection the run after vertex 0 reversed, so the ring keeps its
    /// winding and vertex 0 (the report point) stays first. False, pushing
    /// nothing, when a vertex leaves ±`max_abs_dbu` (the flattener refuses
    /// it; a caller falls back to the flat store).
    pub fn pushPlaced(hs: *const HierStore, gpa: Allocator, ring: u32, p: Place, scratch: *Scratch, builder: *GeometryStoreBuilder) Allocator.Error!bool {
        const v = hs.ringVerts(ring);
        assert(v[0].len >= 3);
        try scratch.xs.resize(gpa, v[0].len);
        try scratch.ys.resize(gpa, v[0].len);
        for (v[0], v[1], scratch.xs.items, scratch.ys.items) |x, y, *ox, *oy| {
            const q = p.apply(x, y) orelse return false;
            if (@max(@abs(q[0]), @abs(q[1])) > max_abs_dbu) return false;
            ox.* = q[0];
            oy.* = q[1];
        }
        if (p.flip) {
            std.mem.reverse(Dbu, scratch.xs.items[1..]);
            std.mem.reverse(Dbu, scratch.ys.items[1..]);
        }
        _ = try builder.push(gpa, hs.ring_layer.items[ring], scratch.xs.items, scratch.ys.items);
        return true;
    }

    /// The flat id of `layer`'s first ring: the rings of every lower
    /// layer, all roots' subtrees, come first. Asserts `finish` ran.
    pub fn firstId(hs: *const HierStore, layer: LayerId) u32 {
        assert(hs.layer_start.items.len == @as(usize, hs.layer_count) + 1);
        assert(@backingInt(layer) < hs.layer_count);
        return hs.layer_start.items[@backingInt(layer)];
    }

    /// How many rings the layout flattens to, every layer: one past the
    /// last flat id.
    pub fn idCount(hs: *const HierStore) u32 {
        assert(hs.layer_start.items.len == @as(usize, hs.layer_count) + 1);
        return hs.layer_start.items[hs.layer_count];
    }

    /// Whether `layer` holds a ring with a slanted edge anywhere.
    pub fn isSlanted(hs: *const HierStore, layer: LayerId) bool {
        return std.sort.binarySearch(LayerId, hs.slanted.items, layer, orderLayer) != null;
    }
};

// ---- private ----

fn orderLayer(a: LayerId, b: LayerId) std.math.Order {
    return std.math.order(@backingInt(a), @backingInt(b));
}

// ---- tests ----

test "a place composes as its two placements applied in turn" {
    // Oracle: law. For every orientation pair and a few points,
    // `compose(a, b).apply(p) == a.apply(b.apply(p))`.
    var a: Place = .{ .mag = 2, .flip = false, .quadrant = 0, .dx = 7, .dy = -3 };
    for (0..2) |fa| for (0..4) |qa| for (0..2) |fb| for (0..4) |qb| {
        a.flip = fa == 1;
        a.quadrant = @intCast(qa);
        const b: Place = .{ .mag = 3, .flip = fb == 1, .quadrant = @intCast(qb), .dx = -11, .dy = 5 };
        const ab = a.compose(b).?;
        for ([_][2]i64{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ -4, 9 } }) |p| {
            const inner = b.apply(p[0], p[1]).?;
            try std.testing.expectEqual(a.apply(inner[0], inner[1]).?, ab.apply(p[0], p[1]).?);
        }
    };
}

test "a quarter turn maps the unit x vector onto y" {
    // Oracle: hand-worked. GDSII turns counter-clockwise: (1, 0) → (0, 1);
    // reflection about x first: (0, 1) → (0, -1) → turned to (1, 0).
    const turn: Place = .{ .mag = 1, .flip = false, .quadrant = 1, .dx = 0, .dy = 0 };
    try std.testing.expectEqual([2]i64{ 0, 1 }, turn.apply(1, 0).?);
    const flip_turn: Place = .{ .mag = 1, .flip = true, .quadrant = 1, .dx = 0, .dy = 0 };
    try std.testing.expectEqual([2]i64{ 1, 0 }, flip_turn.apply(0, 1).?);
    try std.testing.expectEqual(@as(?Bbox, .{ .xlo = -4, .ylo = 1, .xhi = -2, .yhi = 3 }), turn.applyBox(.{ .xlo = 1, .ylo = 2, .xhi = 3, .yhi = 4 }));
}
