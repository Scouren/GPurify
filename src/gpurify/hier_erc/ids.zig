//! A placed polygon's flat id, two ways: from the hierarchy's path sums
//! (path_ids.zig), which needs no flat store, or by its placed box in the
//! flat store (flat_ids.zig), which needs one and survives the placements
//! hierarchical LVS expands. In: an instance's frame, a cell's store row
//! and its placement. Out: the flat id, or null when the path sums give
//! the row none (a derived or brought-in polygon), which the caller skips.
//!
//! Contents:
//! - `pub const Ids = union(enum) { path, flat }`, `pub const Error`,
//!   `Ids.root(ids: Ids, cell: CellId) Error!u32`, `Ids.enter(ids: Ids, frame: u32, cell: CellId, ref: u32, elem: u32) Error!u32`,
//!   `Ids.leave(ids: Ids, frame: u32) void`,
//!   `Ids.of(ids: Ids, frame: u32, cell: CellId, store: *const GeometryStore, row: u32, place: Place) Error!?u32`

const std = @import("std");
const geom = @import("geom");
const GeometryStore = geom.GeometryStore;
const CellId = geom.hier.CellId;
const Place = geom.hier.Place;
const path_ids = @import("path_ids.zig");
const flat_ids = @import("flat_ids.zig");
const PathIds = path_ids.PathIds;
const FlatIds = flat_ids.FlatIds;

/// Either way's errors; `Overflow`: a placement leaves the coordinates.
pub const Error = path_ids.Error || flat_ids.Error || error{Overflow};

/// The ids a walk reads (module doc).
pub const Ids = union(enum) {
    path: *PathIds,
    flat: *FlatIds,

    /// The root instance's frame.
    pub fn root(ids: Ids, cell: CellId) Error!u32 {
        return switch (ids) {
            .path => |p| p.root(cell),
            .flat => 0,
        };
    }

    /// The frame of `cell`'s placement `ref`, element `elem`, under `frame`.
    pub fn enter(ids: Ids, frame: u32, cell: CellId, ref: u32, elem: u32) Error!u32 {
        return switch (ids) {
            .path => |p| p.enter(frame, cell, ref, elem),
            .flat => 0,
        };
    }

    /// Leaves `frame`, entered last.
    pub fn leave(ids: Ids, frame: u32) void {
        switch (ids) {
            .path => |p| p.leave(frame),
            .flat => {},
        }
    }

    /// The flat id of `store`'s row `row` of `cell` at the instance of
    /// `frame`, placed by `place`; null when it has none here.
    pub fn of(ids: Ids, frame: u32, cell: CellId, store: *const GeometryStore, row: u32, place: Place) Error!?u32 {
        switch (ids) {
            .path => |p| return p.ownId(frame, cell, store, row),
            .flat => |f| {
                const poly: geom.PolyId = @fromBackingInt(row);
                const box = place.applyBox(store.polyBbox(poly)) orelse return error.Overflow;
                return @backingInt(try f.of(store.polyLayer(poly), box));
            },
        }
    }
};
