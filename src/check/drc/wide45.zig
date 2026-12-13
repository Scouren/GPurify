//! Wide parts of a layer with a 45-degree edge, as gf180mcu's KLayout deck
//! takes them (M*.2b: `sized(-w/2, 0).sized(0, -w/2).sized(w/2, 0)
//! .sized(0, w/2).and(layer)`). KLayout's one-axis sizing (`sized(d, 0)`,
//! dbPolygon.cc `compute_normals`, anisotropic branch) moves every edge
//! that is not horizontal by `d` along x and leaves the horizontal ones in
//! place, then merges at positive winding: the Minkowski sum with the
//! segment `[-d, d] x {0}`, or the erosion by it; `geom.derive.sizedInto`
//! with one side 0 is that operation, exactly, on integer coordinates. A
//! part exactly `w` wide erodes to no area and is not wide (KLayout drops
//! it), where the axis path (`scratch.wideRectsInto`) counts it: a layer is
//! read one way or the other as a whole, by whether it holds a slanted edge.
//! In: validated layers. Out: merged layers and coverage verdicts.
//!
//! Contents:
//! - `pub fn openInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *ValidatedLayer) Error!bool`
//! - `pub fn partInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *ValidatedLayer) Error!bool`
//! - `pub fn covers(gpa: Allocator, wide: *const ValidatedLayer, shape: *const ValidatedLayer) Error!bool`
//! - `pub fn twiceArea(l: *const ValidatedLayer) DbuArea`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const ValidatedLayer = geom.ValidatedLayer;
const scratch = @import("scratch.zig");
const Error = scratch.Error;

/// The gf180mcu chain at width `w` on merged `drawn`, `& drawn`, into
/// `out`; false (refused) for an odd `w`, whose half-step KLayout would
/// take off the grid.
pub fn openInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *ValidatedLayer) Error!bool {
    assert(w > 0);
    if (@mod(w, 2) != 0) return false;
    const h = @divExact(w, 2);
    var a: ValidatedLayer = .empty;
    defer a.deinit(gpa);
    var b: ValidatedLayer = .empty;
    defer b.deinit(gpa);
    try geom.derive.mergeInto(gpa, drawn, &a);
    // One axis per step, in the deck's order: x in, y in, x out, y out.
    try geom.derive.sizedInto(gpa, &a, -h, 0, &b);
    try geom.derive.sizedInto(gpa, &b, 0, -h, &a);
    try geom.derive.sizedInto(gpa, &a, h, 0, &b);
    try geom.derive.sizedInto(gpa, &b, 0, h, &a);
    try geom.boolean.intersectionInto(gpa, &a, drawn, out);
    assert(out.len() == 0 or out.isOctilinear() or !drawn.isOctilinear());
    return true;
}

/// The wide part of `drawn` at `w` by its own reading: the axis squares of
/// `scratch.wideRectsInto` on a rectilinear layer, `openInto` on one with a
/// 45-degree edge. False (refused) where `openInto` refuses.
pub fn partInto(gpa: Allocator, drawn: *const ValidatedLayer, w: Dbu, out: *ValidatedLayer) Error!bool {
    assert(w > 0);
    if (!drawn.isRectilinear()) return openInto(gpa, drawn, w, out);
    var boxes: std.ArrayList(geom.Bbox) = .empty;
    defer boxes.deinit(gpa);
    try scratch.wideRectsInto(gpa, drawn, w, &boxes);
    try scratch.boxesLayer(gpa, boxes.items, out);
    assert(out.isRectilinear());
    return true;
}

/// Whether `wide` (merged) covers all of `shape`'s area, `shape` as
/// drawn, either orientation.
pub fn covers(gpa: Allocator, wide: *const ValidatedLayer, shape: *const ValidatedLayer) Error!bool {
    var merged: ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try geom.derive.mergeInto(gpa, shape, &merged);
    const whole = twiceArea(&merged);
    assert(whole >= 0);
    if (whole == 0) return false;
    var both: ValidatedLayer = .empty;
    defer both.deinit(gpa);
    try geom.boolean.intersectionInto(gpa, wide, &merged, &both);
    const shared = twiceArea(&both);
    assert(shared <= whole);
    return shared == whole;
}

/// Twice the area of a merged layer (a boolean's result): outers
/// counter-clockwise add, holes clockwise subtract.
pub fn twiceArea(l: *const ValidatedLayer) DbuArea {
    var twice: DbuArea = 0;
    for (0..l.len()) |i| {
        const p = l.get(@intCast(i));
        for (0..p.ringCount()) |k| {
            const r = p.ring(@intCast(k));
            twice += geom.ops.area2(r.xs, r.ys);
        }
    }
    return twice;
}
