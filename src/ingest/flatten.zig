//! Flatten: a parsed `Library` and the deck's `LayerTable` → one flat,
//! layer-sorted `GeometryStore` of the drawn layers, the placed `TEXT`s
//! that label nets, those selections read (`selection_texts.zig`),
//! each stored row's `in_cells` tag, and each box a `placements` layer
//! selects (`Provenance.placement_box`). A depth-first walk from each root in
//! file order, each cell's own shapes before its references', an array row
//! by row: that order fixes every `PolyId`, and so the report bytes. Every
//! transform is exact or refused. Derived layers come next (`layoutInto`
//! runs both; `derive_layers.zig`), then label binding (`label_bind.zig`). Ported from
//! crates/ingest/src/layout.rs (`Library::flatten`, `flatten_labels`,
//! `Flatten::{visit, layer, place, emit_placed, emit, push}`, `shift`, `block`).
//!
//! Contents:
//! - `pub const UnknownLayers = enum { reject, drop }`, `pub const LabelDepth = TextDepth`
//! - `pub fn flattenInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, unknown: UnknownLayers, depth: LabelDepth, store: *GeometryStore, provenance: *Provenance, cell_tags: *std.ArrayList(u64), diag: *Diagnostic) Error!void`
//! - `pub fn layoutInto(scratch: Allocator, gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, unknown: UnknownLayers, depth: LabelDepth, store: *GeometryStore, provenance: *Provenance, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const gds = @import("gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const Xform = gds.Xform;
const LayerTable = @import("deck/layers.zig").LayerTable;
const DerivedOp = @import("deck/layers.zig").DerivedOp;
const TextDepth = @import("deck/layers.zig").TextDepth;
const provenance_mod = @import("provenance.zig");
const Provenance = provenance_mod.Provenance;
const PlacedLabel = provenance_mod.PlacedLabel;
const no_box = provenance_mod.no_box;
const counting = @import("flat_count.zig");
const selection_texts = @import("selection_texts.zig");
const globMatches = @import("glob.zig").globMatches;
const deriveLayersInto = @import("derive_layers.zig").deriveLayersInto;

/// What to do with geometry on a stream pair the deck neither declares nor
/// ignores. A pair listed with `ignore gds(L, D)` is dropped either way.
pub const UnknownLayers = enum {
    /// Refuse the layout. What a signoff run uses.
    reject,
    /// Drop the shape or label, uncounted. Not for signoff.
    drop,
};

/// Which cells' `TEXT`s are placed as labels.
pub const LabelDepth = TextDepth;

/// The hierarchy walk and the tables it fills.
const Walk = struct {
    /// The walk's own tables: freed on return.
    gpa: Allocator,
    /// What the walk returns: the placed labels.
    out: Allocator,
    lib: *const Library,
    layers: *const LayerTable,
    unknown: UnknownLayers,
    depth: LabelDepth,
    provenance: *Provenance,
    diag: *Diagnostic,
    /// Each cell's flat `[polygons, texts]`.
    counts: []const [2]u64,
    /// Per library text, whether a selection reads it, and per cell how
    /// many of those one placement flattens to; both empty when the deck
    /// selects by no text.
    chosen: std.ArrayList(bool) = .empty,
    chosen_below: std.ArrayList(u64) = .empty,
    builder: geom.GeometryStoreBuilder = .empty,
    /// Each cell's own tag; empty when the deck makes no `in_cells`
    /// selection, and then nothing is tagged.
    own: std.ArrayList(u64) = .empty,
    /// The tag of the current placement path: its cells' own tags, or-ed.
    tag: u64 = 0,
    /// One tag per pushed ring, in arrival order, while `own` is not empty.
    tags: std.ArrayList(u64) = .empty,
    /// Each cell's `placements` tag; empty when the deck has no such layer.
    place_own: std.ArrayList(u64) = .empty,
    /// The open placements a `placements` layer selects, innermost last:
    /// each one's tag and the extent of the rings pushed under it so far.
    frames: std.ArrayList(struct { tag: u64, box: Bbox }) = .empty,
    /// Each cell's largest |coordinate| over its own elements, 0 for none.
    max_coord: std.ArrayList(u64) = .empty,
    /// `emit`'s placed vertices, before the domain check.
    rx: std.ArrayList(i64) = .empty,
    ry: std.ArrayList(i64) = .empty,
    /// The placed vertices `push` reads.
    tx: std.ArrayList(Dbu) = .empty,
    ty: std.ArrayList(Dbu) = .empty,
    /// Per cell, whether its placements are the provenance's black boxes;
    /// empty when it holds none, and then no row's box is kept.
    boxed: std.ArrayList(bool) = .empty,
    /// Per cell, the black boxes `blackBoxesInto` lists below one placement
    /// of it: what a skipped placement still numbers.
    boxes_below: std.ArrayList(u64) = .empty,
    /// The box the walk is under, or `no_box`; the next box's number.
    box: u32 = no_box,
    next_box: u64 = 0,
    /// One box per pushed ring, in arrival order, while `boxed` is not empty.
    row_box: std.ArrayList(u32) = .empty,

    fn deinit(w: *Walk) void {
        inline for (.{ &w.builder, &w.own, &w.tags, &w.place_own, &w.frames, &w.max_coord, &w.rx, &w.ry, &w.tx, &w.ty, &w.chosen, &w.chosen_below, &w.boxed, &w.boxes_below, &w.row_box }) |list| list.deinit(w.gpa);
    }

    /// Emits one cell's geometry under `at`, then recurses into its
    /// references. Labels are placed when `root`, or under `.all`, and the
    /// texts selections read likewise under their own depth. The count
    /// refused cycles and chains past the cap, so recursion is bounded.
    fn visit(w: *Walk, cell: u32, at: Xform, root: bool, level: u32) Error!void {
        assert(level <= counting.max_hierarchy_depth);
        const parent = w.tag;
        if (w.own.items.len != 0) w.tag |= w.own.items[cell];
        const framed = w.place_own.items.len != 0 and w.place_own.items[cell] != 0;
        if (framed) try w.frames.append(w.gpa, .{ .tag = w.place_own.items[cell], .box = .empty });
        const entry = w.lib.cells.get(cell);
        if (!try w.emitPlaced(entry.elem_start, entry.elem_end, w.max_coord.items[cell], at)) {
            for (entry.elem_start..entry.elem_end) |e| try w.emit(@intCast(e), at);
        }
        if (root or w.depth == .all) {
            for (entry.text_start..entry.text_end) |t| try w.place(@intCast(t), entry.name, at);
        }
        const select = w.chosen.items.len != 0 and (root or w.layers.select_text_depth == .all);
        if (select) for (entry.text_start..entry.text_end) |t| {
            if (w.chosen.items[t]) try w.provenance.selection_texts.append(w.out, (try w.textAt(@intCast(t), entry.name, at)).?);
        };
        const refs = w.lib.refs.slice();
        for (entry.ref_start..entry.ref_end) |i| {
            const r = refs.get(i);
            // Below the root only polygons are placed, and texts under
            // `.all`, a label's or a selection's: a cell holding none, at
            // any depth, is not walked, since an array of an empty cell is
            // up to 32767² placements.
            const c = w.counts[r.child];
            // A box opens where the walk is under none, as the box list numbers them.
            const opens = w.boxed.items.len != 0 and w.box == no_box and w.boxed.items[r.child];
            if (c[0] == 0 and (w.depth == .top or c[1] == 0) and !w.selectsBelow(r.child)) {
                if (w.boxed.items.len != 0 and w.box == no_box) w.next_box += @as(u64, r.rows) * r.cols * (if (opens) 1 else w.boxes_below.items[r.child]);
                continue;
            }
            for (0..r.rows) |row| for (0..r.cols) |col| {
                const placed = at.compose(r.element(@intCast(row), @intCast(col))) orelse return error.UnsupportedTransform;
                if (opens) {
                    w.box = @intCast(w.next_box);
                    w.next_box += 1;
                }
                try w.visit(r.child, placed, false, level + 1);
                if (opens) w.box = no_box;
            };
        }
        w.tag = parent;
        if (framed) {
            const f = w.frames.pop().?;
            if (!f.box.isEmpty()) try w.provenance.placeBox(w.out, f.tag, f.box);
        }
    }

    /// Whether a placement of `cell` below a root places a text a
    /// selection reads.
    fn selectsBelow(w: *const Walk, cell: u32) bool {
        if (w.chosen_below.items.len == 0 or w.layers.select_text_depth == .top) return false;
        return w.chosen_below.items[cell] != 0;
    }

    /// The deck layer for a stream pair; null drops it. A pair the deck
    /// ignores is dropped whatever `unknown` says.
    fn layer(w: *const Walk, stream: u16, datatype: u16) Error!?LayerId {
        if (w.layers.ofStream(stream, datatype)) |id| return id;
        if (w.layers.isIgnored(stream, datatype)) return null;
        switch (w.unknown) {
            .reject => {
                w.diag.stream = .{ stream, datatype };
                return error.UnknownLayer;
            },
            .drop => return null,
        }
    }

    /// Records text `t` of `cell` as a label, its point in the root frame.
    fn place(w: *Walk, t: u32, cell: geom.StrId, at: Xform) Error!void {
        try w.provenance.placeLabel(w.out, try w.textAt(t, cell, at) orelse return);
    }

    /// Text `t` of `cell` with its point in the root frame; null on a dropped pair.
    fn textAt(w: *const Walk, t: u32, cell: geom.StrId, at: Xform) Error!?PlacedLabel {
        const text = w.lib.texts.get(t);
        const id = try w.layer(text.layer, text.texttype) orelse return null;
        const p = at.apply(text.x, text.y) orelse return error.UnsupportedTransform;
        return .{ .x = try inDomain(p[0], w.diag), .y = try inDomain(p[1], w.diag), .layer = id, .name = text.string, .cell = cell };
    }

    /// One placement's elements `first..past` at once: their vertex runs are
    /// one contiguous block of `lib.xs`, whose largest |coordinate| is
    /// `max_coord`. False leaves it to per-element `emit` (magnified, or a
    /// bound this cannot prove), which reports any error exactly.
    // ponytail: a CPU loop per placement. GPU path when a profile asks: per-cell
    // vertex counts → exclusive scan of placements → one vertex-map kernel.
    fn emitPlaced(w: *Walk, first: u32, past: u32, max_coord: u64, at: Xform) Error!bool {
        if (first == past) return true;
        if (at.mag != 1) return false;
        // With mag 1 every output is ±one input + d, so |out| <= max|in| + |d|.
        const reach = @addWithOverflow(max_coord, @max(@abs(at.dx), @abs(at.dy)));
        if (reach[1] != 0 or reach[0] > geom.max_abs_dbu) return false;
        const elems = w.lib.elems.slice();
        const base = elems.items(.vert_start)[first];
        const end = elems.items(.vert_start)[past - 1] + elems.items(.vert_len)[past - 1];
        const xs = w.lib.xs.items[base..end];
        const ys = w.lib.ys.items[base..end];
        // A quarter turn swaps the axes.
        const l = at.linear();
        if (l[0] == 0) {
            try shiftInto(w.gpa, ys, l[1] < 0, at.dx, &w.tx);
            try shiftInto(w.gpa, xs, l[2] < 0, at.dy, &w.ty);
        } else {
            try shiftInto(w.gpa, xs, l[0] < 0, at.dx, &w.tx);
            try shiftInto(w.gpa, ys, l[3] < 0, at.dy, &w.ty);
        }
        for (first..past) |e| {
            const id = try w.layer(elems.items(.layer)[e], elems.items(.datatype)[e]) orelse continue;
            const start = elems.items(.vert_start)[e] - base;
            try w.push(id, start, start + elems.items(.vert_len)[e], at.flip);
        }
        return true;
    }

    /// Transforms element `e` into the root frame and pushes it.
    fn emit(w: *Walk, e: u32, at: Xform) Error!void {
        const elem = w.lib.elems.get(e);
        const id = try w.layer(elem.layer, elem.datatype) orelse return;
        const xs = w.lib.xs.items[elem.vert_start..][0..elem.vert_len];
        const ys = w.lib.ys.items[elem.vert_start..][0..elem.vert_len];
        w.rx.clearRetainingCapacity();
        w.ry.clearRetainingCapacity();
        var worst: u64 = 0;
        for (xs, ys) |x, y| {
            const p = at.apply(x, y) orelse return error.UnsupportedTransform;
            worst = @max(worst, @abs(p[0]), @abs(p[1]));
            try w.rx.append(w.gpa, p[0]);
            try w.ry.append(w.gpa, p[1]);
        }
        // The ±max_abs_dbu bound every downstream i128 product rests on.
        if (worst > geom.max_abs_dbu) {
            for (w.rx.items) |v| _ = try inDomain(v, w.diag);
            for (w.ry.items) |v| _ = try inDomain(v, w.diag);
            unreachable; // `worst` is one of the columns' values
        }
        try w.tx.resize(w.gpa, w.rx.items.len);
        try w.ty.resize(w.gpa, w.ry.items.len);
        @memcpy(w.tx.items, w.rx.items);
        @memcpy(w.ty.items, w.ry.items);
        try w.push(id, 0, @intCast(w.tx.items.len), at.flip);
    }

    /// Pushes `tx/ty[from..to]` as one ring. A mirror turns a
    /// counter-clockwise ring clockwise, which validation reads as a hole:
    /// reverse `[1..]` in place, so vertex 0, the report point, stays put.
    fn push(w: *Walk, id: LayerId, from: u32, to: u32, flip: bool) Error!void {
        const xs = w.tx.items[from..to];
        const ys = w.ty.items[from..to];
        if (flip) {
            std.mem.reverse(Dbu, xs[1..]);
            std.mem.reverse(Dbu, ys[1..]);
        }
        _ = try w.builder.push(w.gpa, id, xs, ys);
        if (w.own.items.len != 0) try w.tags.append(w.gpa, w.tag);
        if (w.frames.items.len != 0) {
            const box: Bbox = .ofPoints(xs, ys);
            for (w.frames.items) |*f| f.box = f.box.merge(box);
        }
        if (w.boxed.items.len != 0) try w.row_box.append(w.gpa, w.box);
    }
};

/// Resolves the hierarchy into `store` (replaced; `layers.len()` layers,
/// derived ones empty), placing labels into `provenance.placed`, the texts
/// selections read into `provenance.selection_texts` (each cleared and
/// refilled), and each stored row's cell tag into `cell_tags` (cleared and
/// refilled): bit `k` when a cell on its placement path matches the deck's
/// `k`th `in_cells` selection, empty when the deck makes none. A root is a
/// structure no reference names; several roots all flatten, each at the
/// origin. A placement of a cell holding nothing the walk would emit is
/// skipped, never expanded. `strings` is read for `in_cells` names, never
/// written. When `provenance` already holds the black boxes
/// (`blackBoxesInto`), each drawn row's box is recorded with them
/// (`Provenance.boxOfRow`): a row belongs to the placement it was drawn
/// under, never to the box whose extent it lies in.
///
/// From the count, before anything is expanded: `CyclicHierarchy`,
/// `HierarchyTooDeep`, `TooManyPolygons`, then (under `.all`, or for the
/// texts selections read) `TooManyLabels`. While placing: `UnknownLayer` (under `.reject`),
/// `UnsupportedTransform`, `CoordinateOutOfRange`.
pub fn flattenInto(
    gpa: Allocator,
    lib: *const Library,
    layers: *const LayerTable,
    strings: *const StrTable,
    unknown: UnknownLayers,
    depth: LabelDepth,
    store: *GeometryStore,
    provenance: *Provenance,
    cell_tags: *std.ArrayList(u64),
    diag: *Diagnostic,
) Error!void {
    return walkInto(gpa, gpa, lib, layers, strings, unknown, depth, store, provenance, cell_tags, diag);
}

/// The layout as a check reads it: `lib` flattened and every derived layer
/// of `layers` computed (`derive_layers.deriveLayersInto`), into `store`
/// (replaced) with exactly the columns' rows on `gpa`; the placed labels
/// grow `provenance` on `gpa`. Everything it is built from (the unsorted
/// rows, the sort's permutation, the tags, the derived layers' working
/// tables, columns grown past their rows) lives on `scratch` and is freed
/// before it returns, so a caller whose `gpa` is an arena keeps the store
/// and nothing else. Errors as `flattenInto`.
pub fn layoutInto(
    scratch: Allocator,
    gpa: Allocator,
    lib: *const Library,
    layers: *const LayerTable,
    strings: *const StrTable,
    unknown: UnknownLayers,
    depth: LabelDepth,
    store: *GeometryStore,
    provenance: *Provenance,
    diag: *Diagnostic,
) Error!void {
    var work: GeometryStore = .empty;
    defer work.deinit(scratch);
    var tags: std.ArrayList(u64) = .empty;
    defer tags.deinit(scratch);
    try walkInto(scratch, gpa, lib, layers, strings, unknown, depth, &work, provenance, &tags, diag);
    diag.deriving = true;
    try deriveLayersInto(scratch, &work, layers, provenance, strings, tags.items);
    diag.deriving = false;
    const exact = try work.moveExact(scratch, gpa);
    store.deinit(gpa);
    store.* = exact;
}

// ---- private ----

/// `flattenInto`'s walk: its tables, `store` and `cell_tags` on `scratch`,
/// the placed labels on `gpa`.
fn walkInto(
    scratch: Allocator,
    gpa: Allocator,
    lib: *const Library,
    layers: *const LayerTable,
    strings: *const StrTable,
    unknown: UnknownLayers,
    depth: LabelDepth,
    store: *GeometryStore,
    provenance: *Provenance,
    cell_tags: *std.ArrayList(u64),
    diag: *Diagnostic,
) Error!void {
    var counts: std.ArrayList([2]u64) = .empty;
    defer counts.deinit(scratch);
    const total = try counting.flatCountsInto(scratch, lib, &counts, diag);
    if (total[0] > counting.max_flat_polygons) {
        diag.count = total[0];
        return error.TooManyPolygons;
    }
    if (depth == .all and total[1] > counting.max_flat_polygons) {
        diag.count = total[1];
        return error.TooManyLabels;
    }

    var w: Walk = .{ .gpa = scratch, .out = gpa, .lib = lib, .layers = layers, .unknown = unknown, .depth = depth, .provenance = provenance, .counts = counts.items, .diag = diag };
    defer w.deinit();
    try ownTags(scratch, lib, layers, strings, .in_cells, &w.own);
    try ownTags(scratch, lib, layers, strings, .placements, &w.place_own);
    try maxCoords(scratch, lib, &w.max_coord);
    try boxedCells(scratch, lib, provenance, &w.boxed, &w.boxes_below);
    try selection_texts.chosenInto(scratch, lib, layers, strings, &w.chosen);
    if (w.chosen.items.len != 0) try selection_texts.belowInto(scratch, lib, w.chosen.items, &w.chosen_below);
    try w.builder.ensureUnusedCapacity(scratch, lib.elems.len, lib.xs.items.len);
    provenance.placed.clearRetainingCapacity();
    provenance.selection_texts.clearRetainingCapacity();
    provenance.placement_box.clearRetainingCapacity();
    provenance.placement_tag.clearRetainingCapacity();

    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(scratch);
    try counting.rootsInto(scratch, lib, &roots);
    var selecting: u64 = 0;
    for (roots.items) |root| selecting +|= if (w.chosen.items.len != 0) w.chosen_below.items[root] else 0;
    if (layers.select_text_depth == .all and selecting > counting.max_flat_polygons) {
        diag.count = selecting;
        return error.TooManyLabels;
    }
    for (roots.items) |root| try w.visit(root, .identity, true, 1);

    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(scratch);
    try w.builder.finish(scratch, @intCast(layers.len()), store, &order);
    if (w.boxed.items.len != 0) {
        // Both walks number the same placements in the same order.
        assert(w.next_box == provenance.blackBoxCount());
        const row_box = try scratch.alloc(u32, order.items.len);
        defer scratch.free(row_box);
        for (order.items, row_box) |old, *box| box.* = w.row_box.items[old];
        try provenance.setBoxRows(gpa, row_box);
    }
    cell_tags.clearRetainingCapacity();
    if (w.tags.items.len == 0) return;
    try cell_tags.resize(scratch, order.items.len);
    for (order.items, cell_tags.items) |old, *tag| tag.* = w.tags.items[old];
}

/// `out = ±src + d`, negated when `neg`; the caller has proven every result
/// in the domain. The sign is chosen outside the loop, so each arm is a
/// branch-free pass the vectorizer takes.
fn shiftInto(gpa: Allocator, src: []const i64, neg: bool, d: i64, out: *std.ArrayList(Dbu)) Allocator.Error!void {
    try out.resize(gpa, src.len);
    if (neg) {
        for (src, out.items) |v, *o| o.* = d - v;
    } else {
        for (src, out.items) |v, *o| o.* = v + d;
    }
}

/// `v` as a coordinate, refused outside ±`max_abs_dbu`.
fn inDomain(v: i64, diag: *Diagnostic) Error!Dbu {
    if (geom.inDomain(v)) return v;
    diag.coordinate = v;
    return error.CoordinateOutOfRange;
}

/// Each cell's tag into `own`: bit `k` when its name matches one of the
/// deck's `k`th `which` selection's patterns (`in_cells` or `placements`).
/// Empty without such a selection.
fn ownTags(gpa: Allocator, lib: *const Library, layers: *const LayerTable, strings: *const StrTable, comptime which: std.meta.Tag(DerivedOp), own: *std.ArrayList(u64)) Allocator.Error!void {
    comptime assert(which == .in_cells or which == .placements);
    own.clearRetainingCapacity();
    var any = false;
    for (layers.derived_ops.items) |op| any = any or op == which;
    if (!any) return;
    for (lib.cells.items(.name)) |name_id| {
        const name = strings.resolve(name_id);
        var tag: u64 = 0;
        var k: u6 = 0;
        for (layers.derived_ops.items) |op| {
            if (op != which) continue;
            for (layers.cellSelection(op)) |pattern| {
                if (globMatches(pattern, name)) tag |= @as(u64, 1) << k;
            }
            k +%= 1;
        }
        try own.append(gpa, tag);
    }
}

/// Each cell's largest |coordinate| over its own elements into `out`, 0 for
/// none: placed unmagnified, no vertex moves further than that plus the
/// translation.
fn maxCoords(gpa: Allocator, lib: *const Library, out: *std.ArrayList(u64)) Allocator.Error!void {
    const elems = lib.elems.slice();
    try out.resize(gpa, lib.cells.len);
    for (lib.cells.items(.elem_start), lib.cells.items(.elem_end), out.items) |first, past, *m| {
        m.* = 0;
        if (first == past) continue;
        const base = elems.items(.vert_start)[first];
        const end = elems.items(.vert_start)[past - 1] + elems.items(.vert_len)[past - 1];
        for (lib.xs.items[base..end], lib.ys.items[base..end]) |x, y| m.* = @max(m.*, @abs(x), @abs(y));
    }
}

/// Per cell, whether its name is one of `provenance`'s black boxes', into
/// `boxed`, and the boxes `blackBoxesInto` lists below one placement of it
/// into `below` (a box itself counts one, its inside none); both empty
/// when `provenance` holds no box. Cells in topological order would do;
/// a memoised walk from each cell is as bounded, the hierarchy acyclic.
fn boxedCells(gpa: Allocator, lib: *const Library, provenance: *const Provenance, boxed: *std.ArrayList(bool), below: *std.ArrayList(u64)) Allocator.Error!void {
    boxed.clearRetainingCapacity();
    below.clearRetainingCapacity();
    if (provenance.blackBoxCount() == 0) return;
    try boxed.resize(gpa, lib.cells.len);
    for (lib.cells.items(.name), boxed.items) |name, *b| b.* = std.mem.indexOfScalar(geom.StrId, provenance.box_cell.items, name) != null;
    try below.resize(gpa, lib.cells.len);
    const known = try gpa.alloc(bool, lib.cells.len);
    defer gpa.free(known);
    @memset(known, false);
    for (0..lib.cells.len) |cell| _ = boxesBelow(lib, boxed.items, below.items, known, @intCast(cell), 0);
}

/// `boxesBelow` for one cell, memoised in `below`/`known`. The count
/// refused cycles and chains past the depth cap, so recursion is bounded.
fn boxesBelow(lib: *const Library, boxed: []const bool, below: []u64, known: []bool, cell: u32, level: u32) u64 {
    assert(level <= counting.max_hierarchy_depth);
    if (known[cell]) return below[cell];
    var count: u64 = 0;
    const entry = lib.cells.get(cell);
    const refs = lib.refs.slice();
    for (entry.ref_start..entry.ref_end) |i| {
        const r = refs.get(i);
        const each = if (boxed[r.child]) 1 else boxesBelow(lib, boxed, below, known, r.child, level + 1);
        count +|= @as(u64, r.rows) * r.cols * each;
    }
    below[cell] = count;
    known[cell] = true;
    return count;
}
