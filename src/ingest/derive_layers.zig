//! Derived layers: a store holding drawn layers only, the deck's
//! `LayerTable`, the texts selections read and the rows' cell tags → every derived
//! layer computed through geom's derive operations and appended to the
//! store, one forward pass in id order (operands only name lower ids); a
//! `placements` layer copies the walk's boxes (`Provenance.placement_box`). The
//! layers that read the nets (`LayerTable.netStart` on) wait for a second
//! pass after extraction. A layer that cannot be computed is left empty and
//! marked, so only the rules that read it refuse. Ported from crates/ingest/src/layout.rs
//! (`derive_layers`, `derive_layers_into`, `on_material`).
//!
//! Contents:
//! - `pub fn deriveLayersInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, provenance: *const Provenance, strings: *const StrTable, cell_tags: []const u64) Allocator.Error!void`
//! - `pub const NetPicks`
//! - `pub fn deriveNetLayersInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, provenance: *const Provenance, strings: *const StrTable, picks: NetPicks) Allocator.Error!void`
//! - `pub fn deriveLayerInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, layer: LayerId) Allocator.Error!void`
//! - `pub fn deriveTextLayerInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, layer: LayerId, placed: PlacedSlice, strings: *const StrTable) Allocator.Error!void`, `pub const PlacedSlice`
//! - `lessThan`: the sort context's hook

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const Point = geom.Point;
const Seg = geom.Seg;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrTable = geom.StrTable;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const Polygon = geom.Polygon;
const derive = geom.derive;
const boolean = geom.boolean;
const layers_mod = @import("deck/layers.zig");
const LayerTable = layers_mod.LayerTable;
const DerivedOp = layers_mod.DerivedOp;
const Provenance = @import("provenance.zig").Provenance;
const LayerForms = @import("layer_forms.zig").LayerForms;
const reads = @import("selection_texts.zig").reads;

/// What each selection by net keeps, from the extracted nets: for the
/// layer `netStart() + k`, `rows[start[k]..start[k + 1]]`, its receiver's
/// store rows, ascending; empty for a layer that only reads one.
pub const NetPicks = struct {
    start: []const u32,
    rows: []const PolyId,
    /// The selections that stay uncomputed: a label on no shape would have
    /// named one of their nets.
    unknown: []const LayerId = &.{},
};

/// Placed texts as `with_text` reads them: `Provenance.selection_texts`'s
/// rows.
pub const PlacedSlice = std.MultiArrayList(@import("provenance.zig").PlacedLabel).Slice;

const Fail = error{Uncomputed} || derive.Error;

/// One pass's operands, results and reused buffers.
const Pass = struct {
    gpa: Allocator,
    store: *GeometryStore,
    layers: *const LayerTable,
    placed: std.MultiArrayList(@import("provenance.zig").PlacedLabel).Slice,
    strings: *const StrTable,
    /// The derived layer being computed.
    at: LayerId = @fromBackingInt(0),
    forms: LayerForms,
    folded: ValidatedLayer = .empty,
    operand: ValidatedLayer = .empty,
    combined: ValidatedLayer = .empty,
    edges: std.ArrayList(Seg) = .empty,
    edges_out: std.ArrayList(Seg) = .empty,
    /// The rings appended for the current layer, as CSR.
    xs: std.ArrayList(Dbu) = .empty,
    ys: std.ArrayList(Dbu) = .empty,
    start: std.ArrayList(u32) = .empty,
    len: std.ArrayList(u32) = .empty,

    fn deinit(d: *Pass) void {
        inline for (.{ &d.folded, &d.operand, &d.combined, &d.edges, &d.edges_out, &d.xs, &d.ys, &d.start, &d.len }) |t| t.deinit(d.gpa);
        d.forms.deinit(d.gpa);
    }

    /// `layer`'s name, for a reader to stop with. Only `deriveLayersInto` and
    /// `deriveNetLayersInto` leave a layer out, and both have the names.
    fn nameOf(d: *const Pass, layer: LayerId) []const u8 {
        return d.strings.resolve(d.layers.name(layer));
    }

    fn clearRings(d: *Pass) void {
        inline for (.{ &d.xs, &d.ys, &d.start, &d.len }) |t| t.clearRetainingCapacity();
    }

    fn pushRing(d: *Pass, ring: geom.Ring) Allocator.Error!void {
        try d.start.append(d.gpa, @intCast(d.xs.items.len));
        try d.len.append(d.gpa, @intCast(ring.xs.len));
        try d.xs.appendSlice(d.gpa, ring.xs);
        try d.ys.appendSlice(d.gpa, ring.ys);
    }

    /// Derived layer `layer` (not a cell or net selection) computed from
    /// the store and appended; marked when it cannot be computed.
    fn computedInto(d: *Pass, layer: LayerId) Allocator.Error!void {
        const op = d.layers.op(layer).?;
        d.at = layer;
        const operands = d.layers.operands(layer);
        assert(op != .in_cells and op != .placements and !op.selectsByNet());
        const edge_layer = d.layers.isEdges(layer);
        const computed = if (edge_layer) d.edgeLayer(op, operands) else d.polygonLayer(op, operands);
        computed catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Uncomputed, error.NotRectilinear, error.OutOfRange, error.Invalid => {
                try d.store.markUncomputed(d.gpa, layer);
                d.folded.clear();
                d.edges.clearRetainingCapacity();
            },
        };
        if (edge_layer) {
            if (!d.forms.passes(layer)) return d.store.appendEdges(d.gpa, layer, d.edges.items);
            try d.store.skip(d.gpa, layer, d.nameOf(layer));
            if (!d.store.isUncomputed(layer)) d.forms.keepEdges(layer, &d.edges);
            return;
        }
        // Its rings lie as the store holds them: each outer, then its holes.
        const f = &d.folded;
        if (d.forms.passes(layer)) {
            try d.store.skip(d.gpa, layer, d.nameOf(layer));
        } else try d.store.appendLayer(d.gpa, layer, f.verts_x.items, f.verts_y.items, f.ring_vert_start.items, f.ring_vert_len.items);
        // At other angles a merge depends on where the operands were cut.
        if (!d.store.isUncomputed(layer)) d.forms.keep(layer, f, f.isRectilinear() and givesMerged(op));
    }

    /// Layer `id` validated at any angle, in `scratch` unless a later layer
    /// reads it too; a defect (an uncomputed layer among them) makes the
    /// derived layer uncomputed.
    fn validated(d: *Pass, id: LayerId, scratch: *ValidatedLayer) Fail!*const ValidatedLayer {
        return try d.forms.validated(d.gpa, id, d.at, scratch) orelse error.Uncomputed;
    }

    /// Layer `id` drawn or merged, whichever is kept, for a boolean.
    fn region(d: *Pass, id: LayerId, scratch: *ValidatedLayer) Fail!*const ValidatedLayer {
        return try d.forms.region(d.gpa, id, d.at, scratch) orelse error.Uncomputed;
    }

    /// An operand's polygons, merged: selections and sizing read whole shapes.
    fn merged(d: *Pass, id: LayerId, scratch: *ValidatedLayer) Fail!*const ValidatedLayer {
        return try d.forms.merged(d.gpa, id, d.at, scratch) orelse error.Uncomputed;
    }

    /// An edge layer's result into `edges`.
    fn edgeLayer(d: *Pass, op: DerivedOp, operands: []const LayerId) Fail!void {
        // An edge operand's segments are read as they are, so its own mark
        // is checked here; a polygon operand's is checked by validation.
        for (operands) |id| if (d.store.isUncomputed(id)) return error.Uncomputed;
        const gpa = d.gpa;
        // The one edge operation whose receiver is a polygon layer.
        if (op == .edges) return derive.edgesInto(gpa, try d.merged(operands[0], &d.operand), &d.edges);
        const receiver = d.forms.edges(operands[0]);
        switch (op) {
            .@"and", .@"or", .not => {
                const how: derive.EdgeOp = switch (op) {
                    .@"and" => .@"and",
                    .@"or" => .@"or",
                    else => .not, // the enclosing prong is these three
                };
                d.edges.clearRetainingCapacity();
                try d.edges.appendSlice(gpa, receiver);
                for (operands[1..]) |next| {
                    try derive.edgeBooleanInto(gpa, d.edges.items, d.forms.edges(next), how, &d.edges_out);
                    std.mem.swap(std.ArrayList(Seg), &d.edges, &d.edges_out);
                }
            },
            .interacting => |keep| {
                try derive.edgeInteractingInto(gpa, receiver, try d.merged(operands[1], &d.operand), keep, &d.edges);
            },
            .part => |inside| {
                try derive.edgePartInto(gpa, receiver, try d.merged(operands[1], &d.operand), inside, &d.edges);
            },
            .with_length => |r| try derive.withLengthInto(gpa, receiver, r.lo, r.hi, &d.edges),
            .oriented => |vertical| {
                d.edges.clearRetainingCapacity();
                for (receiver) |e| {
                    if (if (vertical) e.a.x == e.b.x else e.a.y == e.b.y) try d.edges.append(gpa, e);
                }
            },
            // The parser gives an edge result only to the edge operations above.
            .edges, .sized, .gaps, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners, .extent, .with_area, .with_width, .with_bbox, .with_holes, .with_rect, .rectangles, .with_text, .texts_outside, .extended, .in_cells, .placements, .nets, .nets_touching, .supply_nets, .decompose => unreachable,
        }
    }

    /// A polygon layer's result into `folded`.
    fn polygonLayer(d: *Pass, op: DerivedOp, operands: []const LayerId) Fail!void {
        for (operands) |id| if (d.store.isUncomputed(id)) return error.Uncomputed;
        const gpa = d.gpa;
        switch (op) {
            .@"and", .@"or", .not => {
                assert(operands.len >= 2);
                // Between horizontal and vertical edges only, a boolean gives
                // the same rings however the covered area was drawn. A slanted
                // edge cuts its sweep where drawn vertices lie, and a ring can
                // start at a cut, so then both are read as drawn.
                var left = try d.region(operands[0], &d.folded);
                for (operands[1..], 0..) |next, k| {
                    var right = try d.region(next, &d.operand);
                    if (!left.isRectilinear() or !right.isRectilinear()) {
                        if (k == 0) left = try d.validated(operands[0], &d.folded);
                        right = try d.validated(next, &d.operand);
                    }
                    switch (op) {
                        .@"and" => try boolean.intersectionInto(gpa, left, right, &d.combined),
                        .@"or" => try boolean.unionInto(gpa, left, right, &d.combined),
                        else => try boolean.subtractionInto(gpa, left, right, &d.combined), // `.not`: the enclosing prong is these three
                    }
                    std.mem.swap(ValidatedLayer, &d.folded, &d.combined);
                    left = &d.folded;
                }
            },
            .extended => |e| {
                const by: derive.Extension = .{ .begin = e.begin, .end = e.end, .outside = e.outside, .inside = e.inside };
                try derive.extendedInto(gpa, d.forms.edges(operands[0]), by, &d.folded);
            },
            .extent => {
                // Every operand's row boxes, never merged: one box around them.
                var box: Bbox = .empty;
                for (operands) |id| for (d.store.layerBboxes(id)) |b| {
                    box = box.merge(b);
                };
                d.folded.clear();
                if (!box.isEmpty()) try derive.boxesInto(gpa, &.{box}, &d.folded);
            },
            .sized, .gaps, .interacting, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners, .with_area, .with_width, .rectangles, .with_bbox, .with_holes, .with_rect, .texts_outside, .with_text, .decompose => try d.selection(op, operands),
            // Edge operations: the parser never gives them a polygon result.
            // A cell selection and a selection by net copy rows instead.
            .edges, .part, .with_length, .oriented, .in_cells, .placements, .nets, .nets_touching, .supply_nets => unreachable,
        }
    }

    /// An operation over its operands merged, into `folded`.
    fn selection(d: *Pass, op: DerivedOp, operands: []const LayerId) Fail!void {
        const gpa = d.gpa;
        const a = try d.merged(operands[0], &d.operand);
        // `with_text` reads the texts on its layer argument, not its shapes;
        // an operation of one operand reads no `b`.
        const b = if (operands.len > 1 and op != .with_text) try d.merged(operands[1], &d.combined) else &ValidatedLayer.empty;
        const out = &d.folded;
        switch (op) {
            .sized => |s| try derive.sizedInto(gpa, a, s.dx, s.dy, out),
            .gaps => |distance| try derive.gapsInto(gpa, a, if (operands.len > 1) b else null, distance, out),
            .interacting => |keep| try derive.interactingInto(gpa, a, b, keep, out),
            .touching => |t| try derive.touchingInto(gpa, a, b, t.lo, t.hi, t.keep, out),
            .inside => try derive.insideInto(gpa, a, b, out),
            .outside => try derive.outsideInto(gpa, a, b, out),
            .overlapping => try derive.overlappingInto(gpa, a, b, true, out),
            .covering => |keep| try derive.coveringInto(gpa, a, b, keep, out),
            .holes => try derive.holesInto(gpa, a, out),
            .extents => try derive.extentsInto(gpa, a, out),
            .corners => |half| try derive.cornersInto(gpa, a, half, out),
            .with_area => |r| try derive.withAreaInto(gpa, a, r.lo, r.hi, out),
            .with_width => |r| try derive.withWidthInto(gpa, a, r.lo, r.hi, out),
            .rectangles => |r| try derive.rectanglesInto(gpa, a, r.square, r.keep, out),
            .with_bbox => |r| try derive.withBboxInto(gpa, a, if (r.longer) .longer else .shorter, r.lo, r.hi, out),
            .with_holes => |r| try derive.withHolesInto(gpa, a, r.lo, r.hi, out),
            .with_rect => |r| try derive.withRectInto(gpa, a, r.w, r.h, r.keep, out),
            .texts_outside => try d.textsOutside(b),
            .with_text => |t| try d.withText(a, t.keep),
            .decompose => |m| switch (m) {
                .lele => |x| try derive.leleMaskInto(gpa, a, x.space, x.mask, out),
                .sadp => |x| try derive.sadpInto(gpa, a, x.part, x.different, x.same, x.spacer, x.overlay, out),
                .track => |x| try derive.trackMaskInto(gpa, a, x.grid, x.scheme, x.mask, out),
                .cuts => |x| try derive.trackCutsInto(gpa, a, x.grid, x.extension, out),
            },
            // `polygonLayer` handles these, or never routes them here.
            .@"and", .@"or", .not, .extended, .extent, .edges, .part, .with_length, .oriented, .in_cells, .placements, .nets, .nets_touching, .supply_nets => unreachable,
        }
    }

    /// Each text the `texts_outside` layer `at` reads lying on no polygon
    /// of `b`, as a one-unit box.
    fn textsOutside(d: *Pass, b: *const ValidatedLayer) Fail!void {
        var points = try d.pointsOf();
        defer points.deinit(d.gpa);
        const row = points.items(.row);
        const on_any = try d.gpa.alloc(bool, d.placed.len);
        defer d.gpa.free(on_any);
        @memset(on_any, false);
        for (0..b.len()) |i| {
            const poly = b.get(@intCast(i));
            const near = spanOf(points.items(.x), poly.bbox());
            for (near[0]..near[1]) |k| on_any[row[k]] = on_any[row[k]] or onMaterial(poly, .{ .x = points.items(.x)[k], .y = points.items(.y)[k] });
        }
        var boxes: std.ArrayList(Bbox) = .empty;
        defer boxes.deinit(d.gpa);
        std.mem.sortUnstable(u32, row, {}, std.sort.asc(u32));
        for (row) |r| {
            if (on_any[r]) continue;
            const x = d.placed.items(.x)[r];
            const y = d.placed.items(.y)[r];
            try boxes.append(d.gpa, .{ .xlo = x, .ylo = y, .xhi = x + 1, .yhi = y + 1 });
        }
        try derive.boxesInto(d.gpa, boxes.items, &d.folded);
    }

    /// The polygons of `a` holding (`keep`) or not holding a text
    /// the `with_text` layer `at` reads.
    fn withText(d: *Pass, a: *const ValidatedLayer, keep: bool) Fail!void {
        var points = try d.pointsOf();
        defer points.deinit(d.gpa);
        const xs = points.items(.x);
        const flags = try d.gpa.alloc(bool, a.len());
        defer d.gpa.free(flags);
        for (flags, 0..) |*f, i| {
            const poly = a.get(@intCast(i));
            const near = spanOf(xs, poly.bbox());
            const holds = for (near[0]..near[1]) |k| {
                if (onMaterial(poly, .{ .x = xs[k], .y = points.items(.y)[k] })) break true;
            } else false;
            f.* = holds == keep;
        }
        try a.selectInto(d.gpa, flags, &d.folded);
    }

    /// The texts derived layer `at` reads, ascending by `x`: each one's
    /// place and its row of `placed`. The caller frees them.
    fn pointsOf(d: *Pass) Allocator.Error!std.MultiArrayList(TextPoint).Slice {
        var out: std.MultiArrayList(TextPoint) = .empty;
        errdefer out.deinit(d.gpa);
        const p = d.placed;
        for (p.items(.x), p.items(.y), p.items(.layer), p.items(.name), 0..) |x, y, on, name, row| {
            if (reads(d.layers, d.at, on, d.strings.resolve(name))) try out.append(d.gpa, .{ .x = x, .y = y, .row = @intCast(row) });
        }
        out.sortUnstable(struct {
            xs: []const Dbu,
            pub fn lessThan(c: @This(), i: usize, j: usize) bool {
                return c.xs[i] < c.xs[j];
            }
        }{ .xs = out.items(.x) });
        return out.slice();
    }
};

/// A text's place and its row of `Pass.placed`.
const TextPoint = struct { x: Dbu, y: Dbu, row: u32 };

/// Computes every derived layer of `layers` into `store`, in id order, up
/// to `layers.netStart()`; each layer from there on reads the nets, so it
/// is left empty and marked until `deriveNetLayersInto` computes it after
/// extraction. `store` was finished with `layers.len()` layers and holds
/// shapes on drawn layers only. `provenance.selection_texts` are the texts
/// `with_text` and `texts_outside` read, named in `strings`.
/// `cell_tags[row]` is a stored row's `in_cells` tag
/// (`flatten.flattenInto`); a row past its end, as in a store built in
/// memory, is in no cell. A layer that cannot be computed (an operand that
/// was not, `sized` past the domain, an invalid operand) is marked
/// (`GeometryStore.markUncomputed`), never an error. A layer the run does
/// not read (`LayerTable.uses`) is not computed, and one only this pass
/// reads is freed after its last reader: reading either stops
/// (`GeometryStore.skip`).
pub fn deriveLayersInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, provenance: *const Provenance, strings: *const StrTable, cell_tags: []const u64) Allocator.Error!void {
    assert(store.layerCount() == layers.len());
    var d: Pass = .{ .gpa = gpa, .store = store, .layers = layers, .placed = provenance.selection_texts.slice(), .strings = strings, .forms = try .init(gpa, store, layers, layers.derived_start, layers.netStart()) };
    defer d.deinit();
    var selection: u6 = 0;
    var placement: u6 = 0;
    const first_net = layers.netStart();
    assert(first_net >= layers.derived_start and first_net <= layers.len());
    for (layers.derived_start..first_net) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        defer d.forms.release(gpa, layers, layer);
        const op = layers.op(layer).?;
        d.clearRings();
        // Each selection's bit counts those left out too.
        const bits = [2]u64{ @as(u64, 1) << selection, @as(u64, 1) << placement };
        selection +%= @intFromBool(op == .in_cells);
        placement +%= @intFromBool(op == .placements);
        if (layers.useOf(layer) == .none) {
            try store.skip(gpa, layer, d.nameOf(layer));
            continue;
        }
        // The receiver's rows as drawn, unmerged: a tag belongs to a drawn ring.
        if (op == .in_cells) {
            const bit = bits[0];
            const rows = store.polysOnLayer(layers.operands(layer)[0]);
            for (rows.start..rows.end) |row| {
                const tagged = row < cell_tags.len and cell_tags[row] & bit != 0;
                if (tagged == op.in_cells.keep) try d.pushRing(store.polyVerts(@fromBackingInt(@intCast(row))));
            }
            try store.appendLayer(gpa, layer, d.xs.items, d.ys.items, d.start.items, d.len.items);
            continue;
        }
        // The walk's boxes, one row each, unmerged.
        if (op == .placements) {
            const bit = bits[1];
            for (provenance.placement_box.items, provenance.placement_tag.items) |b, tag| {
                if (tag & bit == 0) continue;
                try d.pushRing(.{ .xs = &.{ b.xlo, b.xhi, b.xhi, b.xlo }, .ys = &.{ b.ylo, b.ylo, b.yhi, b.yhi } });
            }
            try store.appendLayer(gpa, layer, d.xs.items, d.ys.items, d.start.items, d.len.items);
            continue;
        }
        try d.computedInto(layer);
    }
    // Fail closed for a caller that never extracts: every rule reading one refuses.
    for (first_net..layers.len()) |i| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        if (layers.useOf(layer) == .none) try store.skip(gpa, layer, d.nameOf(layer)) else try store.markUncomputed(gpa, layer);
    }
}

/// The second pass: every layer of `layers` from `netStart()` on, in id
/// order, into `store` as `deriveLayersInto` left it (those layers empty
/// and marked). A selection by net copies its receiver's rows `picks`
/// lists, as stored; any other layer is computed as the first pass
/// computes it, reading the same `provenance` and `strings`. A selection
/// whose operand was not computed, or `picks` does not know, is marked again, as is any layer that
/// cannot be computed.
pub fn deriveNetLayersInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, provenance: *const Provenance, strings: *const StrTable, picks: NetPicks) Allocator.Error!void {
    const first = layers.netStart();
    assert(store.layerCount() == layers.len());
    assert(picks.start.len == layers.len() - first + 1);
    assert(picks.start[picks.start.len - 1] == picks.rows.len);
    var d: Pass = .{ .gpa = gpa, .store = store, .layers = layers, .placed = provenance.selection_texts.slice(), .strings = strings, .forms = try .init(gpa, store, layers, first, layers.len()) };
    defer d.deinit();
    for (first..layers.len(), picks.start[0 .. picks.start.len - 1], picks.start[1..]) |i, lo, hi| {
        const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
        defer d.forms.release(gpa, layers, layer);
        if (layers.useOf(layer) == .none) continue;
        assert(store.isUncomputed(layer) and store.polysOnLayer(layer).len() == 0);
        store.clearUncomputed(layer);
        const op = layers.op(layer).?;
        if (!op.selectsByNet()) {
            try d.computedInto(layer);
            continue;
        }
        d.clearRings();
        const operands = layers.operands(layer);
        const read = for (operands) |o| {
            if (store.isUncomputed(o)) break false;
        } else std.mem.findScalar(LayerId, picks.unknown, layer) == null;
        if (read) {
            for (picks.rows[lo..hi]) |row| {
                assert(store.polyLayer(row) == operands[0]);
                try d.pushRing(store.polyVerts(row));
            }
        } else try store.markUncomputed(gpa, layer);
        try store.appendLayer(gpa, layer, d.xs.items, d.ys.items, d.start.items, d.len.items);
    }
}

/// One derived layer `layer` of `layers`, polygons or edges, computed as
/// `deriveLayersInto` computes it from what `store` holds on its operands,
/// and appended (no later layer may hold rows or segments yet): the entry
/// for a store that holds one cell's frame and needs only the layers one
/// rule reads (the hierarchical DRC's residue). Its operation reads no
/// text, cell tag or net. A layer that cannot be computed is marked, as there.
pub fn deriveLayerInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, layer: LayerId) Allocator.Error!void {
    const op = layers.op(layer).?;
    assert(switch (op) {
        .in_cells, .with_text, .texts_outside, .nets, .nets_touching, .supply_nets => false,
        else => true,
    });
    const none: std.MultiArrayList(@import("provenance.zig").PlacedLabel) = .empty;
    const no_strings: StrTable = .empty;
    return deriveOneInto(gpa, store, layers, layer, none.slice(), &no_strings);
}

/// `deriveLayerInto` for a `with_text` layer: its texts are `placed`, in
/// the store's frame, named in `strings` (none in a frame that holds no
/// text, where `with_text` keeps nothing and its negation everything).
pub fn deriveTextLayerInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, layer: LayerId, placed: PlacedSlice, strings: *const StrTable) Allocator.Error!void {
    assert(layers.op(layer).? == .with_text);
    assert(placed.len == 0 or placed.items(.layer).len == placed.len);
    return deriveOneInto(gpa, store, layers, layer, placed, strings);
}

// ---- private ----

/// One derived layer computed and appended (`deriveLayerInto`), its
/// texts `placed`.
fn deriveOneInto(gpa: Allocator, store: *GeometryStore, layers: *const LayerTable, layer: LayerId, placed: PlacedSlice, strings: *const StrTable) Allocator.Error!void {
    var d: Pass = .{ .gpa = gpa, .store = store, .layers = layers, .placed = placed, .strings = strings, .forms = .once(store) };
    defer d.deinit();
    return d.computedInto(layer);
}

/// Whether an operation's result is merged whatever its operands are: no
/// two of its polygons touch.
fn givesMerged(op: DerivedOp) bool {
    return switch (op) {
        .@"and", .@"or", .not, .sized, .holes => true,
        // Selections of whole polygons out of a merged operand.
        .interacting, .touching, .inside, .outside, .overlapping, .covering, .with_area, .with_width, .rectangles, .with_bbox, .with_holes, .with_rect, .with_text => true,
        .gaps, .extents, .corners, .texts_outside, .decompose, .extended, .extent, .edges, .part, .with_length, .oriented, .in_cells, .placements, .nets, .nets_touching, .supply_nets => false,
    };
}

/// Whether `p` lies on the polygon's material, its boundary included.
fn onMaterial(poly: Polygon, p: Point) bool {
    if (!poly.bbox().contains(.point(p.x, p.y))) return false;
    const outer = poly.outer();
    if (!geom.ops.pointInRing(outer.xs, outer.ys, p)) return false;
    for (1..poly.ringCount()) |k| {
        const hole = poly.ring(@intCast(k));
        if (geom.ops.pointInRing(hole.xs, hole.ys, p) and !onRing(hole, p)) return false;
    }
    return true;
}

/// The run `[first, past]` of ascending `xs` within `box`'s x extent.
fn spanOf(xs: []const Dbu, box: Bbox) [2]usize {
    const first = std.sort.lowerBound(Dbu, xs, box.xlo, orderDbu);
    const past = std.sort.upperBound(Dbu, xs, box.xhi, orderDbu);
    assert(first <= past and past <= xs.len);
    return .{ first, past };
}

fn orderDbu(want: Dbu, x: Dbu) std.math.Order {
    return std.math.order(want, x);
}

fn onRing(ring: geom.Ring, p: Point) bool {
    for (0..ring.xs.len) |i| {
        if (geom.ops.pointSegDist2(p, geom.ops.ringEdge(ring.xs, ring.ys, i)) == 0) return true;
    }
    return false;
}
