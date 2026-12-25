//! The validated and the merged form of a layer, each made once for every
//! derived layer that reads it, and the segments of an edge layer. In: the store as the pass over the derived
//! layers fills it, and the layers each one reads. Out: a form, kept while a
//! layer still to be computed reads its layer and freed after the last one. A
//! layer only this pass reads is never stored: its form is all there is of it.
//!
//! Contents:
//! - `pub const LayerForms = struct`, `LayerForms.once(store: *const GeometryStore) LayerForms`,
//!   `LayerForms.init(gpa: Allocator, store: *const GeometryStore, layers: *const LayerTable, from: usize, to: usize) Allocator.Error!LayerForms`,
//!   `LayerForms.deinit`, `LayerForms.passes(f: *const LayerForms, id: LayerId) bool`,
//!   `LayerForms.validated(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer`,
//!   `LayerForms.region(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer`,
//!   `LayerForms.merged(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer`,
//!   `LayerForms.keep(f: *LayerForms, at: LayerId, result: *ValidatedLayer, is_merged: bool) void`,
//!   `LayerForms.edges(f: *const LayerForms, id: LayerId) []const Seg`, `LayerForms.keepEdges(f: *LayerForms, at: LayerId, result: *std.ArrayList(Seg)) void`,
//!   `LayerForms.release(f: *LayerForms, gpa: Allocator, layers: *const LayerTable, at: LayerId) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const Seg = geom.Seg;
const ValidatedLayer = geom.ValidatedLayer;
const layers_mod = @import("deck/layers.zig");
const LayerTable = layers_mod.LayerTable;
const DerivedOp = layers_mod.DerivedOp;

/// The forms of the layers one pass reads. Every `at` is the derived layer
/// being computed, each later in the pass than the one before.
pub const LayerForms = struct {
    store: *const GeometryStore,
    /// By layer id; empty in a pass over one layer, which keeps nothing.
    kept: []Kept = &.{},
    /// By layer id: the last layer of the pass that reads it, 0 for none.
    last_reader: []u16 = &.{},
    /// By layer id: only this pass reads it, so only as a form (`passes`).
    passing: []bool = &.{},
    /// A validated form no later layer reads, on its way to be merged.
    raw: ValidatedLayer = .empty,

    /// For one derived layer: every form is made in its reader's scratch.
    pub fn once(store: *const GeometryStore) LayerForms {
        return .{ .store = store };
    }

    /// For a pass over the derived layers `from..to` of `layers`, whose
    /// later ones another pass computes from the store.
    pub fn init(gpa: Allocator, store: *const GeometryStore, layers: *const LayerTable, from: usize, to: usize) Allocator.Error!LayerForms {
        assert(from <= to and to <= layers.len());
        const kept = try gpa.alloc(Kept, layers.len());
        errdefer gpa.free(kept);
        @memset(kept, .{});
        const last_reader = try gpa.alloc(u16, layers.len());
        errdefer gpa.free(last_reader);
        @memset(last_reader, 0);
        const passing = try gpa.alloc(bool, layers.len());
        for (passing, 0..) |*p, i| {
            const layer: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
            p.* = i >= from and i < to and layers.useOf(layer) == .operand;
        }
        for (from..layers.len()) |i| {
            const reader: LayerId = @fromBackingInt(@as(u16, @intCast(i)));
            if (layers.useOf(reader) == .none) continue;
            const copies = copiesRows(layers.op(reader).?);
            for (layers.operands(reader)) |id| {
                // A pass copies no rows of a layer it derives itself: those
                // may not be stored. The deck's lowering sees to it.
                assert(!copies or i >= to or @backingInt(id) < from);
                if (i < to) last_reader[@backingInt(id)] = @intCast(i) else passing[@backingInt(id)] = false;
            }
        }
        return .{ .store = store, .kept = kept, .last_reader = last_reader, .passing = passing };
    }

    pub fn deinit(f: *LayerForms, gpa: Allocator) void {
        for (f.kept) |*k| k.deinit(gpa);
        gpa.free(f.kept);
        gpa.free(f.last_reader);
        gpa.free(f.passing);
        f.raw.deinit(gpa);
        f.* = undefined;
    }

    /// Whether layer `id` is not to be stored: every layer that reads it is
    /// of this pass and reads the form `keep` took, freed after the last.
    pub fn passes(f: *const LayerForms, id: LayerId) bool {
        return f.passing.len > 0 and f.passing[@backingInt(id)];
    }

    /// Layer `id` validated at any angle: kept, or in `scratch` when no
    /// layer after `at` reads it. Null when it has a defect.
    pub fn validated(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer {
        if (f.kept.len > 0) if (f.kept[@backingInt(id)].whole) |*l| return l;
        var out = scratch;
        if (f.readAfter(id, at)) {
            const k = &f.kept[@backingInt(id)];
            k.whole = .empty;
            out = &k.whole.?;
        }
        if (try geom.view.validateLayer(gpa, f.store, id, .any, out) == null) return out;
        // Nothing is kept of a refused layer, so its next reader is refused too.
        if (out != scratch) f.kept[@backingInt(id)].deinit(gpa);
        return null;
    }

    /// Layer `id` as `validated` gives it, or merged when that is the form
    /// kept: for a reader the area alone matters to. Null when it has a defect.
    pub fn region(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer {
        if (f.kept.len > 0) {
            const k = &f.kept[@backingInt(id)];
            if (k.whole == null and !k.slanted) if (k.merged) |*l| return l;
        }
        return f.validated(gpa, id, at, scratch);
    }

    /// Layer `id` merged, kept as `validated`'s is. Null when it has a defect.
    /// The drawn form of a stored layer with no slanted edge is freed once the
    /// merged one is kept: `region` gives that, and `validated` can read the
    /// store again. Slanted pieces may cover a rectilinear area, and their
    /// drawn edges still move a boolean's ring starts, so those stay.
    pub fn merged(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer {
        var whole: *const ValidatedLayer = &f.raw;
        if (f.kept.len > 0) {
            const k = &f.kept[@backingInt(id)];
            if (k.merged) |*l| return l;
            if (k.whole) |*l| {
                if (k.whole_is_merged) return l;
                whole = l;
            }
        }
        if (whole == &f.raw and try geom.view.validateLayer(gpa, f.store, id, .any, &f.raw) != null) return null;
        var out = scratch;
        if (f.readAfter(id, at)) {
            const k = &f.kept[@backingInt(id)];
            k.merged = .empty;
            out = &k.merged.?;
        }
        try geom.derive.mergeInto(gpa, whole, out);
        if (out != scratch) {
            const k = &f.kept[@backingInt(id)];
            k.slanted = !whole.isRectilinear();
            assert(k.slanted or out.isRectilinear());
            if (!k.slanted and !f.passes(id)) {
                if (k.whole) |*l| l.deinit(gpa);
                k.whole = null;
            }
        }
        return out;
    }

    /// Takes the result just computed as layer `at` when a later layer reads
    /// it, leaving `result` empty: validating it again would give the same
    /// polygons. `is_merged` says whether merging it would, too.
    pub fn keep(f: *LayerForms, at: LayerId, result: *ValidatedLayer, is_merged: bool) void {
        if (!f.readAfter(at, at)) return;
        const k = &f.kept[@backingInt(at)];
        assert(k.whole == null and k.merged == null);
        k.* = .{ .whole = result.*, .whole_is_merged = is_merged };
        result.* = .empty;
    }

    /// Edge layer `id`'s segments: those `keepEdges` took, or the store's.
    /// Stops, in every build mode, on a layer whose segments are freed or
    /// were never made, by the layer's name (`GeometryStore.skip`).
    pub fn edges(f: *const LayerForms, id: LayerId) []const Seg {
        if (f.kept.len > 0) if (f.kept[@backingInt(id)].edges) |l| return l.items;
        return f.store.edgesOnLayer(id);
    }

    /// Takes the segments just computed as edge layer `at`, which the store
    /// does not hold (`passes`), leaving `result` empty.
    pub fn keepEdges(f: *LayerForms, at: LayerId, result: *std.ArrayList(Seg)) void {
        assert(f.passes(at) and f.store.isSkipped(at));
        if (!f.readAfter(at, at)) return;
        const k = &f.kept[@backingInt(at)];
        assert(k.edges == null and k.whole == null and k.merged == null);
        k.edges = result.*;
        result.* = .empty;
    }

    /// Frees the forms `at` was the last to read, once it is computed.
    pub fn release(f: *LayerForms, gpa: Allocator, layers: *const LayerTable, at: LayerId) void {
        if (f.kept.len == 0) return;
        for (layers.operands(at)) |id| {
            if (!f.readAfter(id, at)) f.kept[@backingInt(id)].deinit(gpa);
        }
    }

    fn readAfter(f: *const LayerForms, id: LayerId, at: LayerId) bool {
        return f.kept.len > 0 and f.last_reader[@backingInt(id)] > @backingInt(at);
    }
};

const Kept = struct {
    whole: ?ValidatedLayer = null,
    merged: ?ValidatedLayer = null,
    /// `whole` is its own merge.
    whole_is_merged: bool = false,
    /// The layer `merged` was made of has a slanted edge, `merged` or not.
    slanted: bool = false,
    /// An edge layer's segments, when the store does not hold them.
    edges: ?std.ArrayList(Seg) = null,

    fn deinit(k: *Kept, gpa: Allocator) void {
        if (k.whole) |*l| l.deinit(gpa);
        if (k.merged) |*l| l.deinit(gpa);
        if (k.edges) |*l| l.deinit(gpa);
        k.* = .{};
    }
};

// ---- private ----

/// Whether `op` copies stored rows, or reads their boxes, in place of a
/// form: of drawn layers, or for a selection by net of the pass before.
fn copiesRows(op: DerivedOp) bool {
    return switch (op) {
        .in_cells, .placements, .extent, .nets, .nets_touching, .supply_nets => true,
        .@"and", .@"or", .not, .sized, .gaps, .interacting, .touching, .inside, .outside, .overlapping, .covering, .holes, .extents, .corners, .with_area, .with_width, .with_bbox, .with_holes, .with_rect, .rectangles, .edges, .part, .with_length, .oriented, .with_text, .texts_outside, .extended, .decompose => false,
    };
}
