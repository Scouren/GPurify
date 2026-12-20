//! A cell's polygon, placed, named by its row in the flat store: what
//! every hierarchical ERC finding and traced net reports, so the report
//! is the flat run's. In: the flat store; a layer and a placed box. Out:
//! the one flat polygon on that layer with that box. Each layer's boxes
//! are indexed on first use.
//!
//! A box is a name only when it is one polygon's: two flat polygons on a
//! layer with one box make it `Ambiguous`, and a box no flat polygon has
//! (a derived figure the flat layout merges with a neighbour's) is
//! `Missing`; either sends the ERC run flat. Hole rows have their own
//! boxes, inside their outer's.
//!
//! Six questions:
//! 1. In/out: (layer, box) → flat `PolyId`.
//! 2. How many: one entry per flat polygon on a layer asked for.
//! 3. How wide: a box as four `i64`, a `PolyId` `u32`, `ambiguous` the
//!    sentinel past every row.
//! 4. Access: random by key.
//! 5. Lifetime: one ERC stage, its scratch arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const FlatIds = struct`, `FlatIds.init(arena: Allocator, store: *const GeometryStore) Allocator.Error!FlatIds`,
//!   `FlatIds.of(f: *FlatIds, layer: LayerId, box: Bbox) Error!PolyId`
//! - `pub const Error`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;

/// Why a placed polygon has no flat name (module doc).
pub const Error = error{ Missing, Ambiguous } || Allocator.Error;

/// The flat store's polygons by layer and box (module doc).
pub const FlatIds = struct {
    arena: Allocator,
    store: *const GeometryStore,
    /// Per layer, its index once asked for.
    by_layer: []?std.AutoHashMapUnmanaged([4]i64, u32),

    const ambiguous: u32 = std.math.maxInt(u32);

    pub fn init(arena: Allocator, store: *const GeometryStore) Allocator.Error!FlatIds {
        const by_layer = try arena.alloc(?std.AutoHashMapUnmanaged([4]i64, u32), store.layerCount());
        @memset(by_layer, null);
        return .{ .arena = arena, .store = store, .by_layer = by_layer };
    }

    /// The flat polygon on `layer` whose box is `box`.
    pub fn of(f: *FlatIds, layer: LayerId, box: Bbox) Error!PolyId {
        assert(@backingInt(layer) < f.by_layer.len);
        const map = if (f.by_layer[@backingInt(layer)]) |*m| m else try f.build(layer);
        const row = map.get(.{ box.xlo, box.ylo, box.xhi, box.yhi }) orelse return error.Missing;
        if (row == ambiguous) return error.Ambiguous;
        assert(f.store.polyLayer(@fromBackingInt(row)) == layer);
        return @fromBackingInt(row);
    }

    // ---- private ----

    fn build(f: *FlatIds, layer: LayerId) Allocator.Error!*std.AutoHashMapUnmanaged([4]i64, u32) {
        const slot = &f.by_layer[@backingInt(layer)];
        assert(slot.* == null);
        slot.* = .empty;
        const map = &slot.*.?;
        const rows = f.store.polysOnLayer(layer);
        try map.ensureTotalCapacity(f.arena, rows.len());
        for (rows.start..rows.end) |r| {
            const b = f.store.polyBbox(@fromBackingInt(@as(u32, @intCast(r))));
            const got = map.getOrPutAssumeCapacity(.{ b.xlo, b.ylo, b.xhi, b.yhi });
            got.value_ptr.* = if (got.found_existing) ambiguous else @intCast(r);
        }
        assert(map.count() <= rows.len());
        return map;
    }
};
