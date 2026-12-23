//! The validated and the merged form of a layer, each made once for every
//! derived layer that reads it. In: the store as the pass over the derived
//! layers fills it, and the layers each one reads. Out: a form, kept while a
//! layer still to be computed reads its layer and freed after the last one.
//!
//! Contents:
//! - `pub const LayerForms = struct`, `LayerForms.once(store: *const GeometryStore) LayerForms`,
//!   `LayerForms.init(gpa: Allocator, store: *const GeometryStore, layers: *const LayerTable, from: usize, to: usize) Allocator.Error!LayerForms`,
//!   `LayerForms.deinit`,
//!   `LayerForms.validated(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer`,
//!   `LayerForms.merged(f: *LayerForms, gpa: Allocator, id: LayerId, at: LayerId, scratch: *ValidatedLayer) Allocator.Error!?*const ValidatedLayer`,
//!   `LayerForms.keep(f: *LayerForms, at: LayerId, result: *ValidatedLayer, is_merged: bool) void`,
//!   `LayerForms.release(f: *LayerForms, gpa: Allocator, layers: *const LayerTable, at: LayerId) void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const LayerTable = @import("deck/layers.zig").LayerTable;

/// The forms of the layers one pass reads. Every `at` is the derived layer
/// being computed, each later in the pass than the one before.
pub const LayerForms = struct {
    store: *const GeometryStore,
    /// By layer id; empty in a pass over one layer, which keeps nothing.
    kept: []Kept = &.{},
    /// By layer id: the last layer of the pass that reads it, 0 for none.
    last_reader: []u16 = &.{},
    /// A validated form no later layer reads, on its way to be merged.
    raw: ValidatedLayer = .empty,

    /// For one derived layer: every form is made in its reader's scratch.
    pub fn once(store: *const GeometryStore) LayerForms {
        return .{ .store = store };
    }

    /// For a pass over the derived layers `from..to` of `layers`.
    pub fn init(gpa: Allocator, store: *const GeometryStore, layers: *const LayerTable, from: usize, to: usize) Allocator.Error!LayerForms {
        assert(from <= to and to <= layers.len());
        const kept = try gpa.alloc(Kept, layers.len());
        errdefer gpa.free(kept);
        @memset(kept, .{});
        const last_reader = try gpa.alloc(u16, layers.len());
        @memset(last_reader, 0);
        for (from..to) |i| {
            const reader: u16 = @intCast(i);
            if (layers.isUnread(@fromBackingInt(reader))) continue;
            for (layers.operands(@fromBackingInt(reader))) |id| last_reader[@backingInt(id)] = reader;
        }
        return .{ .store = store, .kept = kept, .last_reader = last_reader };
    }

    pub fn deinit(f: *LayerForms, gpa: Allocator) void {
        for (f.kept) |*k| k.deinit(gpa);
        gpa.free(f.kept);
        gpa.free(f.last_reader);
        f.raw.deinit(gpa);
        f.* = undefined;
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

    /// Layer `id` merged, kept as `validated`'s is. Null when it has a defect.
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
        return out;
    }

    /// Takes the result just stored as layer `at` when a later layer reads
    /// it, leaving `result` empty: validating it again would give the same
    /// polygons. `is_merged` says whether merging it would, too.
    pub fn keep(f: *LayerForms, at: LayerId, result: *ValidatedLayer, is_merged: bool) void {
        if (!f.readAfter(at, at)) return;
        const k = &f.kept[@backingInt(at)];
        assert(k.whole == null and k.merged == null);
        k.* = .{ .whole = result.*, .whole_is_merged = is_merged };
        result.* = .empty;
    }

    /// Frees the forms `at` was the last to read, once it is stored.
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

    fn deinit(k: *Kept, gpa: Allocator) void {
        if (k.whole) |*l| l.deinit(gpa);
        if (k.merged) |*l| l.deinit(gpa);
        k.* = .{};
    }
};
