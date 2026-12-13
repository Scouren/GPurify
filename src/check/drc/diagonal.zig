//! The steps the DRC kinds share on a layer that holds a 45-degree edge
//! (D01): the layer validated at the octilinear angles, merged, and each
//! derived figure named by the drawn rows under it. In: the store and a
//! layer, or figures and the drawn layer they come from. Out: merged figures
//! and their owner rows. A rectilinear layer keeps each kind's own
//! rectilinear path; these steps are taken once per layer, never per edge
//! pair. An edge at any other angle refuses (D02).
//!
//! Contents:
//! - `pub fn octilinearLayer(c: *const Ctx, layer: LayerId) Error!?*const ValidatedLayer`
//! - `pub fn mergedOwners(c: *const Ctx, layer: LayerId) Error!bool`
//! - `pub fn rowsUnderInto(gpa: Allocator, figures: *const ValidatedLayer, drawn: *const ValidatedLayer, out: *std.ArrayList(PolyId)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../report.zig");
const rects = @import("../rects.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// `layer` validated at any angle, or null (refused) when it does not
/// validate or holds an edge off the eight octilinear directions.
pub fn octilinearLayer(c: *const Ctx, layer: LayerId) Error!?*const ValidatedLayer {
    const drawn = try c.s.p.validated.getAny(c.gpa, c.store, layer) orelse return null;
    return if (drawn.isOctilinear()) drawn else null;
}

/// `scratch.mergedOwners` at the octilinear angles: a rectilinear layer
/// exactly as there (merged into `s.p.layer_out`, owners into `s.owners`),
/// an octilinear one merged with each figure named by the lowest drawn row
/// inside it. False (refused) as `octilinearLayer`.
pub fn mergedOwners(c: *const Ctx, layer: LayerId) Error!bool {
    const s = c.s;
    const drawn = try octilinearLayer(c, layer) orelse return false;
    if (drawn.isRectilinear()) return scratch.mergedOwners(c, layer);
    try geom.derive.mergeInto(c.gpa, drawn, &s.p.layer_out);
    try rects.ownersByPointInto(c.gpa, &s.p.layer_out, drawn, &s.owners);
    assert(s.owners.items.len == s.p.layer_out.len());
    return true;
}

/// Per figure of `figures` (each inside the union of `drawn`, as the part
/// two layers share lies inside each), the lowest drawn row whose material
/// holds a point of the figure's interior, or `report.no_shape`. Exact at
/// the octilinear angles: the point is the figure's own interior point,
/// scaled by 8 (`derive.interiorPoint8`).
pub fn rowsUnderInto(gpa: Allocator, figures: *const ValidatedLayer, drawn: *const ValidatedLayer, out: *std.ArrayList(PolyId)) Allocator.Error!void {
    assert(figures.isOctilinear() and drawn.isOctilinear());
    try out.resize(gpa, figures.len());
    @memset(out.items, report.no_shape);
    var boxes: rects.SortedRects = .{};
    defer boxes.deinit(gpa);
    const ids = try gpa.alloc(u32, drawn.len());
    defer gpa.free(ids);
    for (ids, 0..) |*id, k| id.* = @intCast(k);
    try boxes.build(gpa, drawn.bboxes(), ids);
    for (out.items, 0..) |*slot, f| {
        const p8 = geom.derive.interiorPoint8(figures.get(@intCast(f)));
        const x = @divFloor(p8[0], 8);
        const y = @divFloor(p8[1], 8);
        // Every drawn box holding the point holds its grid cell's corner.
        var hits = boxes.overlapping(.{ .xlo = x, .ylo = y, .xhi = x + 1, .yhi = y + 1 });
        while (hits.next()) |hit| {
            const poly = drawn.get(hit.label);
            if (!geom.derive.containsScaled(poly, p8[0], p8[1], 8)) continue;
            const row = poly.provenance();
            if (@backingInt(row) < @backingInt(slot.*)) slot.* = row;
        }
    }
}
