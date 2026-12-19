//! One tile's shapes, read from the hierarchy. In: the finished
//! `HierStore`, the rule's layers and a query box. Out: every ring on those
//! layers whose placed box touches the box, pushed onto a store builder as
//! the flattener pushes it, with its flat id (the flat store's row),
//! layer by layer in ascending flat id.
//!
//! Nothing outside the box is expanded: a placement whose subtree's box on
//! the layer misses the box is skipped whole, its flat count added to the
//! running id; an array's elements that can touch the box are found by
//! arithmetic on its steps when they run along the axes, so a tile visits
//! the elements it holds, not the array. The ids follow the flat store's
//! numbering (`geom.hier.HierStore.firstId`, then in each frame its own
//! rings, then each placement's elements row by row), so ascending flat id
//! is the order the flat store holds the rings in and a kernel sees them in
//! that order.
//!
//! Contents:
//! - `pub const Error = error{ OutOfMemory, FallBack }`
//! - `pub fn gather(gpa: Allocator, hs: *const HierStore, layers: []const LayerId, query: Bbox, builder: *GeometryStoreBuilder, ids: *std.ArrayList(u32)) Error!void`
//! - `pub fn extent(hs: *const HierStore, layers: []const LayerId) Bbox`, `pub fn flatCount(hs: *const HierStore, layers: []const LayerId) u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const GeometryStoreBuilder = geom.GeometryStoreBuilder;
const hier = geom.hier;
const HierStore = hier.HierStore;
const CellId = hier.CellId;
const Place = hier.Place;

/// `OutOfMemory`, or `FallBack` when a placed coordinate leaves the domain
/// (the hierarchical reader refuses such a layout, so a caller only meets
/// it on a hierarchy it did not read).
pub const Error = error{ OutOfMemory, FallBack };

/// One layer's walk down the hierarchy, frame by frame.
const Walk = struct {
    gpa: Allocator,
    hs: *const HierStore,
    query: Bbox,
    builder: *GeometryStoreBuilder,
    ids: *std.ArrayList(u32),
    layer: LayerId = undefined,
    scratch: hier.Scratch = .{},

    /// `cell` placed by `place`, its first ring on the layer numbered
    /// `base`: its own rings that touch the query, then its placements'.
    fn frame(w: *Walk, cell: CellId, place: Place, base: u32, depth: u32) Error!void {
        // The reader refused deeper chains (`ingest.layout.max_hierarchy_depth`).
        assert(depth <= 1024);
        const hs = w.hs;
        const row = hs.layerRow(cell, w.layer).?;
        const box = place.applyBox(hs.layer_box.items[row]) orelse return error.FallBack;
        if (!box.overlaps(w.query)) return;
        const own = hs.layer_own.items[row];
        for (own.start..own.end, 0..) |ring, i| {
            const placed = place.applyBox(hs.ring_bbox.items[ring]) orelse return error.FallBack;
            if (!placed.overlaps(w.query)) continue;
            if (!try hs.pushPlaced(w.gpa, @intCast(ring), place, &w.scratch, w.builder)) return error.FallBack;
            try w.ids.append(w.gpa, base + @as(u32, @intCast(i)));
        }
        var next = base + (own.end - own.start);
        const refs = hs.refs(cell);
        for (refs.start..refs.end) |r| {
            const ref: u32 = @intCast(r);
            const child = hs.ref_child.items[ref];
            const child_row = hs.layerRow(child, w.layer) orelse continue;
            const each = hs.layer_flat.items[child_row];
            const rows = hs.ref_rows.items[ref];
            const cols = hs.ref_cols.items[ref];
            try w.elements(ref, child, hs.layer_box.items[child_row], place, next, each, depth);
            next += rows * cols * each;
        }
        assert(next - base == hs.layer_flat.items[row]);
    }

    /// The elements of placement `ref` whose box on the layer can touch
    /// the query, row by row, element `row·cols + col` numbered from
    /// `base` in steps of `each`.
    fn elements(w: *Walk, ref: u32, child: CellId, child_box: Bbox, place: Place, base: u32, each: u32, depth: u32) Error!void {
        const hs = w.hs;
        const rows = hs.ref_rows.items[ref];
        const cols = hs.ref_cols.items[ref];
        assert(rows >= 1 and cols >= 1);
        const first = Place.compose(place, hs.refPlace(ref)) orelse return error.FallBack;
        const box = first.applyBox(child_box) orelse return error.FallBack;
        const cs = turned(place, hs.ref_col_step.items[ref]) orelse return error.FallBack;
        const rs = turned(place, hs.ref_row_step.items[ref]) orelse return error.FallBack;
        // Element (r, c)'s box is `box` moved by c·cs + r·rs: along the axes
        // each index has an interval of its own; otherwise every element.
        var col_span: [2]u32 = .{ 0, cols - 1 };
        var row_span: [2]u32 = .{ 0, rows - 1 };
        if (cs[1] == 0 and rs[0] == 0) {
            col_span = span(box.xlo, box.xhi, cs[0], w.query.xlo, w.query.xhi, cols) orelse return;
            row_span = span(box.ylo, box.yhi, rs[1], w.query.ylo, w.query.yhi, rows) orelse return;
        } else if (cs[0] == 0 and rs[1] == 0) {
            col_span = span(box.ylo, box.yhi, cs[1], w.query.ylo, w.query.yhi, cols) orelse return;
            row_span = span(box.xlo, box.xhi, rs[0], w.query.xlo, w.query.xhi, rows) orelse return;
        }
        for (row_span[0]..row_span[1] + 1) |ri| for (col_span[0]..col_span[1] + 1) |ci| {
            const at = Place.compose(place, hs.elementPlace(ref, @intCast(ri), @intCast(ci))) orelse return error.FallBack;
            const element: u32 = @intCast(ri * cols + ci);
            try w.frame(child, at, base + element * each, depth + 1);
        };
    }
};

/// Appends to `builder` and `ids` every ring on `layers` (ascending,
/// distinct) whose placed box touches `query`, layer by layer, each layer's
/// in ascending flat id.
pub fn gather(gpa: Allocator, hs: *const HierStore, layers: []const LayerId, query: Bbox, builder: *GeometryStoreBuilder, ids: *std.ArrayList(u32)) Error!void {
    assert(!query.isEmpty());
    for (layers[1..], layers[0..layers.len -| 1]) |b, a| assert(@backingInt(a) < @backingInt(b));
    var w: Walk = .{ .gpa = gpa, .hs = hs, .query = query, .builder = builder, .ids = ids };
    defer w.scratch.deinit(gpa);
    for (layers) |layer| {
        w.layer = layer;
        var base = hs.firstId(layer);
        for (hs.roots.items) |root| {
            const row = hs.layerRow(root, layer) orelse continue;
            try w.frame(root, .identity, base, 0);
            base += hs.layer_flat.items[row];
        }
    }
    assert(ids.items.len == builder.poly_layer.items.len);
}

/// The box of every root's rings on `layers`; `Bbox.empty` for none.
pub fn extent(hs: *const HierStore, layers: []const LayerId) Bbox {
    var box = Bbox.empty;
    for (hs.roots.items) |root| for (layers) |layer| {
        const row = hs.layerRow(root, layer) orelse continue;
        box = box.merge(hs.layer_box.items[row]);
    };
    return box;
}

/// How many rings the layout flattens to on `layers`.
pub fn flatCount(hs: *const HierStore, layers: []const LayerId) u64 {
    var n: u64 = 0;
    for (hs.roots.items) |root| for (layers) |layer| {
        if (hs.layerRow(root, layer)) |row| n += hs.layer_flat.items[row];
    };
    return n;
}

// ---- private ----

/// Step `v` of a placement's parent frame in the frame `place` maps to:
/// its linear part alone, magnified.
fn turned(place: Place, v: [2]i64) ?[2]i64 {
    const l = place.linear();
    const x = @as(i128, l[0]) * v[0] + @as(i128, l[1]) * v[1];
    const y = @as(i128, l[2]) * v[0] + @as(i128, l[3]) * v[1];
    return .{ std.math.cast(i64, x) orelse return null, std.math.cast(i64, y) orelse return null };
}

/// The indices `i < n` whose interval `[lo + i·step, hi + i·step]` touches
/// `[q_lo, q_hi]`, as an inclusive range, or null for none.
fn span(lo: i64, hi: i64, step: i64, q_lo: i64, q_hi: i64, n: u32) ?[2]u32 {
    assert(lo <= hi and q_lo <= q_hi and n >= 1);
    if (step == 0) return if (lo <= q_hi and hi >= q_lo) .{ 0, n - 1 } else null;
    // lo + i·step <= q_hi and hi + i·step >= q_lo, solved for i by the
    // sign of the step.
    const s: i128 = step;
    const a: i128 = @as(i128, q_hi) - lo;
    const b: i128 = @as(i128, q_lo) - hi;
    const first: i128 = if (step > 0) ceilDiv(b, s) else ceilDiv(a, s);
    const last: i128 = if (step > 0) @divFloor(a, s) else @divFloor(b, s);
    const from = @max(first, 0);
    const to = @min(last, @as(i128, n) - 1);
    if (from > to) return null;
    assert(to < n);
    return .{ @intCast(from), @intCast(to) };
}

/// `a / b` rounded up, `b` non-zero.
fn ceilDiv(a: i128, b: i128) i128 {
    assert(b != 0);
    return -@divFloor(-a, b);
}

// ---- tests ----

test "an array's elements that touch a query are its arithmetic span" {
    // Oracle: brute force. Every element tested against the query one by
    // one, for positive, negative and zero steps.
    const cases = [_][5]i64{ .{ 0, 10, 100, 250, 420 }, .{ 0, 10, -100, -420, -250 }, .{ 5, 15, 0, 0, 7 }, .{ 0, 10, 100, 11, 99 }, .{ 0, 10, 100, -50, -1 } };
    for (cases) |c| {
        const n: u32 = 9;
        var want: ?[2]u32 = null;
        for (0..n) |i| {
            const lo = c[0] + @as(i64, @intCast(i)) * c[2];
            const hi = c[1] + @as(i64, @intCast(i)) * c[2];
            if (lo <= c[4] and hi >= c[3]) want = if (want) |w| .{ w[0], @intCast(i) } else .{ @intCast(i), @intCast(i) };
        }
        try std.testing.expectEqual(want, span(c[0], c[1], c[2], c[3], c[4], n));
    }
}
