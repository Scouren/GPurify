//! The hierarchical load: a parsed `Library` and the deck's `LayerTable` →
//! a finished `geom.hier.HierStore`, nothing expanded. Each element on a
//! deck layer becomes one ring of its cell, as the flattener would push it
//! before placing; each `SREF` or `AREF` one placement row, its array kept
//! whole. Reads the same library the flattener reads (from GDSII or any
//! reader that fills a `Library`), and refuses what the flattener refuses
//! before it expands anything: the same count runs first.
//!
//! Contents:
//! - `pub fn hierarchyInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, out: *HierStore, diag: *Diagnostic) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const hier = geom.hier;
const HierStore = hier.HierStore;
const gds = @import("gds/root.zig");
const Error = gds.Error;
const Diagnostic = gds.Diagnostic;
const Library = gds.Library;
const LayerTable = @import("deck/layers.zig").LayerTable;
const UnknownLayers = @import("flatten.zig").UnknownLayers;
const counting = @import("flat_count.zig");

/// Fills `out` (replaced; left empty on an error) from `lib` on `layers`' ids. From the count, as
/// the flattener: `CyclicHierarchy`, `HierarchyTooDeep`, `TooManyPolygons`.
/// Then `UnknownLayer` (under `.reject`, a shape on an undeclared pair),
/// `UnsupportedTransform` (a magnification past `u32`) and
/// `CoordinateOutOfRange` (a cell's placed box outside the domain in some
/// frame, which the flattener may accept: the caller then checks flat).
pub fn hierarchyInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, out: *HierStore, diag: *Diagnostic) Error!void {
    {
        var counts: std.ArrayList([2]u64) = .empty;
        defer counts.deinit(gpa);
        const total = try counting.flatCountsInto(gpa, lib, &counts, diag);
        if (total[0] > counting.max_flat_polygons) {
            diag.count = total[0];
            return error.TooManyPolygons;
        }
    }
    out.deinit(gpa);
    out.* = .empty;
    errdefer {
        out.deinit(gpa);
        out.* = .empty;
    }
    out.layer_count = @intCast(layers.len());
    const n = lib.cells.len;
    try out.cell_ring_start.ensureTotalCapacity(gpa, n + 1);
    try out.cell_ref_start.ensureTotalCapacity(gpa, n + 1);
    try out.xs.ensureTotalCapacity(gpa, lib.xs.items.len);
    try out.ys.ensureTotalCapacity(gpa, lib.ys.items.len);
    out.cell_ring_start.appendAssumeCapacity(0);
    out.cell_ref_start.appendAssumeCapacity(0);
    const elems = lib.elems.slice();
    const refs = lib.refs.slice();
    for (0..n) |c| {
        const cell = lib.cells.get(c);
        for (cell.elem_start..cell.elem_end) |e| {
            const id = try layerOf(layers, unknown, elems.items(.layer)[e], elems.items(.datatype)[e], diag) orelse continue;
            const xs = lib.xs.items[elems.items(.vert_start)[e]..][0..elems.items(.vert_len)[e]];
            const ys = lib.ys.items[elems.items(.vert_start)[e]..][0..elems.items(.vert_len)[e]];
            try out.ring_layer.append(gpa, id);
            try out.ring_vert_start.append(gpa, @intCast(out.xs.items.len));
            try out.ring_vert_len.append(gpa, @intCast(xs.len));
            try out.ring_bbox.append(gpa, Bbox.ofPoints(xs, ys));
            try out.xs.appendSlice(gpa, xs);
            try out.ys.appendSlice(gpa, ys);
        }
        for (cell.ref_start..cell.ref_end) |r| {
            const ref = refs.get(r);
            assert(ref.rows >= 1 and ref.cols >= 1);
            try out.ref_child.append(gpa, @fromBackingInt(ref.child));
            try out.ref_mag.append(gpa, std.math.cast(u32, ref.place.mag) orelse return error.UnsupportedTransform);
            try out.ref_flip.append(gpa, ref.place.flip);
            try out.ref_quadrant.append(gpa, ref.place.quadrant);
            try out.ref_origin.append(gpa, .{ ref.place.dx, ref.place.dy });
            try out.ref_col_step.append(gpa, ref.col_step);
            try out.ref_row_step.append(gpa, ref.row_step);
            try out.ref_cols.append(gpa, ref.cols);
            try out.ref_rows.append(gpa, ref.rows);
        }
        out.cell_ring_start.appendAssumeCapacity(@intCast(out.ring_layer.items.len));
        out.cell_ref_start.appendAssumeCapacity(@intCast(out.ref_child.items.len));
    }
    var bad: hier.CellId = .none;
    hier.finish(gpa, out, &bad) catch |err| {
        if (bad != .none) diag.cell = lib.cells.items(.name)[@backingInt(bad)];
        return switch (err) {
            // The count above refused both already.
            error.CyclicHierarchy, error.TooManyPolygons => unreachable,
            error.CoordinateOutOfRange => error.CoordinateOutOfRange,
            error.OutOfMemory => error.OutOfMemory,
        };
    };
    assert(out.cellCount() == n);
}

// ---- private ----

/// The deck layer for a stream pair, null to drop it: the flattener's rule.
fn layerOf(layers: *const LayerTable, unknown: UnknownLayers, stream: u16, datatype: u16, diag: *Diagnostic) Error!?LayerId {
    if (layers.ofStream(stream, datatype)) |id| return id;
    if (layers.isIgnored(stream, datatype)) return null;
    switch (unknown) {
        .reject => {
            diag.stream = .{ stream, datatype };
            return error.UnknownLayer;
        },
        .drop => return null,
    }
}
