//! Which layer a findings table's shapes are on. In: each layer's first
//! row in the flat store, from the run that knows it. Out: a `PolyId` as a
//! report names it, its layer and its number within that layer from 0.
//!
//! A `PolyId` is the flat store's row, which moves with every layer below
//! the shape's; the pair moves with its own layer alone.
//!
//! Six questions:
//! 1. In/out: (layer name, first row) → `PolyId` to (layer name, number).
//! 2. How many: one entry per layer with shapes, at most the deck's.
//! 3. How wide: a `StrId` and a `u32` a layer, two columns.
//! 4. Access: by row, a binary search, twice per finding written.
//! 5. Lifetime: the findings table's (`report.Violations.layers`).
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const no_shape: PolyId`
//! - `pub const LayerShape = struct { layer: StrId, number: u32 }`
//! - `pub const ShapeLayers = struct`, `deinit`,
//!   `name(s: *ShapeLayers, gpa: Allocator, layer: StrId, start: PolyId) Allocator.Error!void`,
//!   `of(s: *const ShapeLayers, shape: PolyId) ?LayerShape`,
//!   `take(s: *ShapeLayers, gpa: Allocator, other: *const ShapeLayers, shape: PolyId) Allocator.Error!void`,
//!   `takeAll(s: *ShapeLayers, gpa: Allocator, other: *const ShapeLayers) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const PolyId = geom.PolyId;
const StrId = geom.StrId;

/// The table's sentinel for "no shape": past every row, on no layer.
pub const no_shape: PolyId = @fromBackingInt(std.math.maxInt(u32));

/// How a report names a shape: its layer, and its number among that
/// layer's shapes, counted from 0.
pub const LayerShape = struct { layer: StrId, number: u32 };

/// `layer[k]`'s shapes start at flat row `first[k]`, strictly ascending. A
/// layer without shapes is left out, so a shape's layer is the last that
/// starts at or before it.
pub const ShapeLayers = struct {
    layer: std.ArrayList(StrId) = .empty,
    first: std.ArrayList(u32) = .empty,

    pub fn deinit(s: *ShapeLayers, gpa: Allocator) void {
        s.layer.deinit(gpa);
        s.first.deinit(gpa);
        s.* = undefined;
    }

    /// Says that `layer`'s shapes start at row `start`; saying it again
    /// changes nothing. Asserts no other layer starts there: only a layer
    /// with shapes is named.
    pub fn name(s: *ShapeLayers, gpa: Allocator, layer: StrId, start: PolyId) Allocator.Error!void {
        assert(s.layer.items.len == s.first.items.len);
        assert(start != no_shape);
        const at = s.upTo(start);
        if (at != 0 and s.first.items[at - 1] == @backingInt(start)) return assert(s.layer.items[at - 1] == layer);
        try s.layer.ensureUnusedCapacity(gpa, 1);
        try s.first.insert(gpa, at, @backingInt(start));
        s.layer.insertAssumeCapacity(at, layer);
    }

    /// The layer `shape` is on and its number there; null for no shape and
    /// before its layer is named.
    pub fn of(s: *const ShapeLayers, shape: PolyId) ?LayerShape {
        if (shape == no_shape) return null;
        const at = s.upTo(shape);
        if (at == 0) return null;
        return .{ .layer = s.layer.items[at - 1], .number = @backingInt(shape) - s.first.items[at - 1] };
    }

    /// Names `shape`'s layer as `other` does, if it does.
    pub fn take(s: *ShapeLayers, gpa: Allocator, other: *const ShapeLayers, shape: PolyId) Allocator.Error!void {
        const on = other.of(shape) orelse return;
        try s.name(gpa, on.layer, @fromBackingInt(@backingInt(shape) - on.number));
    }

    /// Names every layer `other` names.
    pub fn takeAll(s: *ShapeLayers, gpa: Allocator, other: *const ShapeLayers) Allocator.Error!void {
        for (other.layer.items, other.first.items) |layer, first| try s.name(gpa, layer, @fromBackingInt(first));
    }

    /// How many named layers start at or before `shape`.
    fn upTo(s: *const ShapeLayers, shape: PolyId) usize {
        return std.sort.upperBound(u32, s.first.items, @backingInt(shape), order);
    }
};

// ---- private ----

fn order(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}
