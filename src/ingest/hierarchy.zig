//! The hierarchical load: a parsed `Library` and the deck's `LayerTable` →
//! a finished `geom.hier.HierStore`, nothing expanded. Each element on a
//! deck layer becomes one ring of its cell, as the flattener would push it
//! before placing; each `SREF` or `AREF` one placement row, its array kept
//! whole. Reads the same library the flattener reads (from GDSII or any
//! reader that fills a `Library`), and refuses what the flattener refuses
//! before it expands anything: the same count runs first, its cap the
//! hierarchical store's (`geom.hier.max_ids`, 2^32 - 1), not the
//! flattener's 2^28, since nothing here is flattened. And whether the
//! roots' labels would land on given layers, which the flattener places,
//! and those labels themselves, placed as the flattener places them.
//!
//! Contents:
//! - `pub fn hierarchyInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, out: *HierStore, diag: *Diagnostic) Error!void`
//! - `pub fn rootLabelsOn(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, on: []const LayerId, diag: *Diagnostic) Error!bool`
//! - `pub fn rootTextsInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, out: *std.MultiArrayList(PlacedLabel)) Allocator.Error!void`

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
const PlacedLabel = @import("provenance.zig").PlacedLabel;

/// Fills `out` (replaced; left empty on an error) from `lib` on `layers`' ids. From the count, as
/// the flattener: `CyclicHierarchy`, `HierarchyTooDeep`, `TooManyPolygons`
/// (past `geom.hier.max_ids` here).
/// Then `UnknownLayer` (under `.reject`, a shape on an undeclared pair),
/// `UnsupportedTransform` (a magnification past `u32`) and
/// `CoordinateOutOfRange` (a cell's placed box outside the domain in some
/// frame, which the flattener may accept: the caller then checks flat).
pub fn hierarchyInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, out: *HierStore, diag: *Diagnostic) Error!void {
    {
        var counts: std.ArrayList([2]u64) = .empty;
        defer counts.deinit(gpa);
        const total = try counting.flatCountsInto(gpa, lib, &counts, diag);
        if (total[0] > hier.max_ids) {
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

/// Whether a root cell's `TEXT` lies on one of `on`: the labels the
/// flattener places (`LabelDepth.top`: the roots' own), read without
/// placing them. A text the flattener would refuse is refused alike:
/// `UnknownLayer` under `.reject`, `CoordinateOutOfRange` off the domain.
pub fn rootLabelsOn(gpa: Allocator, lib: *const Library, layers: *const LayerTable, unknown: UnknownLayers, on: []const LayerId, diag: *Diagnostic) Error!bool {
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    try counting.rootsInto(gpa, lib, &roots);
    assert(roots.items.len <= lib.cells.len);
    var found = false;
    for (roots.items) |root| {
        const cell = lib.cells.get(root);
        for (cell.text_start..cell.text_end) |t| {
            const text = lib.texts.get(t);
            const id = try layerOf(layers, unknown, text.layer, text.texttype, diag) orelse continue;
            for ([_]i64{ text.x, text.y }) |v| if (!geom.inDomain(v)) {
                diag.coordinate = v;
                return error.CoordinateOutOfRange;
            };
            found = found or std.mem.findScalar(LayerId, on, id) != null;
        }
    }
    return found;
}

/// The roots' `TEXT`s into `out` (cleared and refilled) as the flattener
/// places them under `LabelDepth.top` (`Provenance.placed`, before any
/// text policy): each root at the origin, in root order, its texts in
/// file order, on the deck's layers. A text the flattener would refuse
/// (an unknown pair, a point off the domain) is left out: a caller runs
/// only on a layout the load accepted.
pub fn rootTextsInto(gpa: Allocator, lib: *const Library, layers: *const LayerTable, out: *std.MultiArrayList(PlacedLabel)) Allocator.Error!void {
    out.clearRetainingCapacity();
    var roots: std.ArrayList(u32) = .empty;
    defer roots.deinit(gpa);
    try counting.rootsInto(gpa, lib, &roots);
    assert(roots.items.len <= lib.cells.len);
    for (roots.items) |root| {
        const cell = lib.cells.get(root);
        for (cell.text_start..cell.text_end) |t| {
            const text = lib.texts.get(t);
            const id = layers.ofStream(text.layer, text.texttype) orelse continue;
            if (!geom.inDomain(text.x) or !geom.inDomain(text.y)) continue;
            try out.append(gpa, .{ .x = text.x, .y = text.y, .layer = id, .name = text.string });
        }
    }
    assert(out.len <= lib.texts.len);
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
