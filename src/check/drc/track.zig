//! Routing tracks: every right-way wire of a layer centred on a track
//! (`LEF58_RIGHTWAYONGRIDONLY` over LEF `PITCH` and `OFFSET`, `LEF58_PITCH`
//! or DEF `TRACKS`). A wire is a piece of a merged figure of constant
//! cross-section along the preferred direction: the figure cut across the
//! direction at every vertex, the pieces abutting along it with the same
//! cross-section joined again. It is right-way when it runs farther along
//! the direction than across it. Its centre line must lie on a track,
//! `offset + k * pitch` across the direction for `k` from 0 (below `count`
//! when stated). In: one rectilinear layer. Out: one violation per wire
//! off the tracks, at the wire's centre, measuring its centre line's
//! distance to the nearest track (rounded up to the grid) against 0.
//!
//! Contents:
//! - `pub fn onTrack(c: *const Ctx, r: OnTrack) Error!Verdict`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../report.zig");
const Verdict = report.Verdict;
const rows = @import("rows.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// Every right-way wire of `r.layer` on a track. `examined` counts the
/// right-way wires.
pub fn onTrack(c: *const Ctx, r: rows.OnTrack) Error!Verdict {
    assert(r.pitch > 0);
    if (!try scratch.mergedOwners(c, r.layer)) return report.refused;
    const gpa = c.gpa;
    const figures = &c.s.p.layer_out;
    var pieces: std.ArrayList(Bbox) = .empty;
    defer pieces.deinit(gpa);
    var start: std.ArrayList(u32) = .empty;
    defer start.deinit(gpa);
    try geom.rects.decomposeInto(gpa, figures, &pieces, &start);
    var wires: std.ArrayList(Bbox) = .empty;
    defer wires.deinit(gpa);
    var turned: ValidatedLayer = .empty;
    defer turned.deinit(gpa);
    var examined: u64 = 0;
    for (0..figures.len()) |figure| {
        const own = pieces.items[start.items[figure]..start.items[figure + 1]];
        // In the wires' frame they run along x: a vertical layer's figure
        // is turned (x and y swapped) and cut again.
        try wiresInto(gpa, own, r.vertical, &turned, &wires);
        for (wires.items) |w| {
            if (w.xhi - w.xlo <= w.yhi - w.ylo) continue;
            examined += 1;
            const off = offTrack(r, w.ylo + w.yhi);
            if (off == 0) continue;
            const mx = @divFloor(w.xlo + w.xhi, 2);
            const my = @divFloor(w.ylo + w.yhi, 2);
            try c.push(.{
                .rule = c.rule,
                .layer = r.layer,
                .severity = .@"error",
                .at = if (r.vertical) .{ .x = my, .y = mx } else .{ .x = mx, .y = my },
                .measured = .length(@divFloor(off + 1, 2)),
                .limit = .length(0),
                .shape_a = c.s.owners.items[figure],
                .shape_b = report.no_shape,
            });
        }
    }
    return scratch.ran(examined);
}

// ---- private ----

/// The wires of one figure (its vertical-slab pieces `own`) in the frame
/// where they run along x, into `out`: pieces of constant cross-section
/// in y, those abutting in x with the same cross-section joined.
fn wiresInto(gpa: Allocator, own: []const Bbox, vertical: bool, turned: *ValidatedLayer, out: *std.ArrayList(Bbox)) Error!void {
    out.clearRetainingCapacity();
    if (vertical) {
        var boxes: std.ArrayList(Bbox) = .empty;
        defer boxes.deinit(gpa);
        for (own) |b| try boxes.append(gpa, .{ .xlo = b.ylo, .ylo = b.xlo, .xhi = b.yhi, .yhi = b.xhi });
        var drawn: ValidatedLayer = .empty;
        defer drawn.deinit(gpa);
        try scratch.boxesLayer(gpa, boxes.items, &drawn);
        try geom.derive.mergeInto(gpa, &drawn, turned);
        var start: std.ArrayList(u32) = .empty;
        defer start.deinit(gpa);
        try geom.rects.decomposeInto(gpa, turned, out, &start);
    } else try out.appendSlice(gpa, own);
    std.mem.sortUnstable(Bbox, out.items, {}, struct {
        fn less(_: void, a: Bbox, b: Bbox) bool {
            return std.mem.order(i64, &.{ a.ylo, a.yhi, a.xlo }, &.{ b.ylo, b.yhi, b.xlo }) == .lt;
        }
    }.less);
    var kept: usize = 0;
    for (out.items) |b| {
        if (kept > 0) {
            const last = &out.items[kept - 1];
            if (last.ylo == b.ylo and last.yhi == b.yhi and last.xhi == b.xlo) {
                last.xhi = b.xhi;
                continue;
            }
        }
        out.items[kept] = b;
        kept += 1;
    }
    assert(kept <= out.items.len);
    out.shrinkRetainingCapacity(kept);
}

/// Twice the distance from the centre line at `twice / 2` to the nearest
/// track: 0 when on one.
fn offTrack(r: rows.OnTrack, twice: i64) i64 {
    const step = 2 * r.pitch;
    const d = twice - 2 * r.offset;
    var k = @divFloor(d + r.pitch, step);
    const last: i64 = if (r.count) |n| @as(i64, n) - 1 else std.math.maxInt(i64);
    k = std.math.clamp(k, 0, last);
    assert(k >= 0 and k <= last);
    return @intCast(@abs(d - k * step));
}
