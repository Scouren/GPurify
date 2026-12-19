//! Masks and cuts of a layer drawn on a track grid (D41, D43): the
//! colouring self-aligned patterning gives each track, and the cut mask
//! that ends SADP lines. Track `k` is the line `offset + k * pitch` across
//! the layout (y for horizontal lines, x for vertical) and owns the window
//! of one pitch centred on it, so the windows tile the plane. In: a merged
//! `ValidatedLayer`. Out: a merged layer. Cites: Kodama et al., ASP-DAC
//! 2013 ("Self-aligned double and quadruple patterning-aware grid
//! routing"), the SAQP tracks' repeating three-colour sequence a b c b;
//! SADP and SALELE alternate two masks track by track.
//!
//! Contents:
//! - `pub const TrackScheme = enum(u8) { alternate, saqp }`, `TrackScheme.masks(s) u8`, `TrackScheme.of(s, k: i64) u8`
//! - `pub const Grid = struct { vertical: bool, pitch: Dbu, offset: Dbu }`
//! - `pub fn trackMaskInto(gpa: Allocator, a: *const ValidatedLayer, grid: Grid, scheme: TrackScheme, mask: u8, out: *ValidatedLayer) Error!void`
//! - `pub fn trackCutsInto(gpa: Allocator, a: *const ValidatedLayer, grid: Grid, extension: Dbu, out: *ValidatedLayer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("../dbu.zig");
const Dbu = dbu.Dbu;
const Bbox = @import("../bbox.zig").Bbox;
const ops = @import("../ops.zig");
const view = @import("../view.zig");
const ValidatedLayer = view.ValidatedLayer;
const boolean = @import("../boolean/root.zig");
const size = @import("size.zig");
const Error = size.Error;

/// How tracks take masks, track `k` from 0 at `offset`.
pub const TrackScheme = enum(u8) {
    /// SADP and SALELE: two masks, track by track (mandrel and gap, or the
    /// two litho passes).
    alternate,
    /// SAQP: three classes repeating a b c b (Kodama et al.): mask 0 the
    /// core lines, 1 the lines either side, 2 the lines between.
    saqp,

    /// The number of masks the scheme splits a layer into.
    pub fn masks(s: TrackScheme) u8 {
        return switch (s) {
            .alternate => 2,
            .saqp => 3,
        };
    }

    /// Track `k`'s mask.
    pub fn of(s: TrackScheme, k: i64) u8 {
        return switch (s) {
            .alternate => @intCast(@mod(k, 2)),
            .saqp => ([4]u8{ 0, 1, 2, 1 })[@intCast(@mod(k, 4))],
        };
    }
};

/// A track grid: lines along y (`vertical`) or x, `pitch` apart, track 0
/// at `offset` across them.
pub const Grid = struct { vertical: bool, pitch: Dbu, offset: Dbu };

/// The most tracks one mask is cut from: a window per track the layer
/// spans. A grid finer than this over the layer is `OutOfRange`.
const max_tracks = 1 << 24;

/// The parts of merged `a` in the windows of the tracks `scheme` puts on
/// mask `mask`, into `out`. Each window is `[t - pitch / 2, t - pitch / 2
/// + pitch)` across around its track `t` (halves rounded down), so the
/// masks are disjoint and their union is `a`. A figure astride two windows
/// is cut between them.
pub fn trackMaskInto(gpa: Allocator, a: *const ValidatedLayer, grid: Grid, scheme: TrackScheme, mask: u8, out: *ValidatedLayer) Error!void {
    assert(grid.pitch > 0);
    assert(mask < scheme.masks());
    if (a.len() == 0) return out.clear();
    var span = a.bboxes()[0];
    for (a.bboxes()[1..]) |b| span = span.merge(b);
    const lo = if (grid.vertical) span.xlo else span.ylo;
    const hi = if (grid.vertical) span.xhi else span.yhi;
    const half = @divFloor(grid.pitch, 2);
    const first = @divFloor(lo - grid.offset + half, grid.pitch);
    const last = @divFloor(hi - grid.offset + half, grid.pitch);
    if (last - first >= max_tracks) return error.OutOfRange;
    var windows: std.ArrayList(Bbox) = .empty;
    defer windows.deinit(gpa);
    var k = first;
    while (k <= last) : (k += 1) {
        if (scheme.of(k) != mask) continue;
        const w_lo = grid.offset + k * grid.pitch - half;
        const w: Bbox = if (grid.vertical)
            .{ .xlo = w_lo, .ylo = span.ylo, .xhi = w_lo + grid.pitch, .yhi = span.yhi }
        else
            .{ .xlo = span.xlo, .ylo = w_lo, .xhi = span.xhi, .yhi = w_lo + grid.pitch };
        try windows.append(gpa, w);
    }
    var strips: ValidatedLayer = .empty;
    defer strips.deinit(gpa);
    try size.boxesInto(gpa, windows.items, &strips);
    try boolean.intersectionInto(gpa, a, &strips, out);
}

/// The SADP cut mask of merged `a`, into `out`: lines print the length of
/// their track, so between two figures one after the other on a track
/// a cut ends both, spanning the gap along the track and the figures'
/// extent across it grown by `extension` each side. Every figure must be a
/// rectangle centred on a track, else `Invalid` (a figure off the grid has
/// no track to cut).
pub fn trackCutsInto(gpa: Allocator, a: *const ValidatedLayer, grid: Grid, extension: Dbu, out: *ValidatedLayer) Error!void {
    assert(grid.pitch > 0 and extension >= 0);
    const Seg = struct { track: i64, lo: Dbu, hi: Dbu, across_lo: Dbu, across_hi: Dbu };
    var segs: std.ArrayList(Seg) = .empty;
    defer segs.deinit(gpa);
    for (a.bboxes(), 0..) |b, i| {
        const p = a.get(@intCast(i));
        const outer = p.outer();
        if (p.ringCount() != 1 or ops.area2(outer.xs, outer.ys) != 2 * dbu.mulWide(b.width(), b.height())) return error.Invalid;
        const across_lo = if (grid.vertical) b.xlo else b.ylo;
        const across_hi = if (grid.vertical) b.xhi else b.yhi;
        // Centred on track k: lo + hi = 2 (offset + k pitch).
        const twice = across_lo + across_hi - 2 * grid.offset;
        if (@mod(twice, 2 * grid.pitch) != 0) return error.Invalid;
        try segs.append(gpa, .{
            .track = @divExact(twice, 2 * grid.pitch),
            .lo = if (grid.vertical) b.ylo else b.xlo,
            .hi = if (grid.vertical) b.yhi else b.xhi,
            .across_lo = across_lo,
            .across_hi = across_hi,
        });
    }
    std.mem.sortUnstable(Seg, segs.items, {}, struct {
        fn less(_: void, p: Seg, q: Seg) bool {
            return p.track < q.track or (p.track == q.track and p.lo < q.lo);
        }
    }.less);
    var cuts: std.ArrayList(Bbox) = .empty;
    defer cuts.deinit(gpa);
    for (segs.items[0..segs.items.len -| 1], segs.items[@min(1, segs.items.len)..]) |p, q| {
        if (p.track != q.track) continue;
        // Merged figures on one track neither overlap nor abut.
        assert(p.hi < q.lo);
        const c_lo = @min(p.across_lo, q.across_lo) - extension;
        const c_hi = @max(p.across_hi, q.across_hi) + extension;
        try cuts.append(gpa, if (grid.vertical)
            .{ .xlo = c_lo, .ylo = p.hi, .xhi = c_hi, .yhi = q.lo }
        else
            .{ .xlo = p.hi, .ylo = c_lo, .xhi = q.lo, .yhi = c_hi });
    }
    var raw: ValidatedLayer = .empty;
    defer raw.deinit(gpa);
    try size.boxesInto(gpa, cuts.items, &raw);
    try boolean.unionInto(gpa, &raw, &.empty, out);
}
