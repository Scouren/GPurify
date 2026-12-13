//! The scans `root.zig` measures with: a layer's polygons sorted for a
//! window, the intervals a line crosses inside a layer (holes read as
//! holes), the strips a span falls into, and a gate cut into slices across
//! its width (catalog LVS-074). In: the store, a layer's hole bindings, the
//! polygons near a gate. Out: intervals and strips, in database units.
//!
//! Contents:
//! - `pub const Scratch = struct`, `deinit`
//! - `pub const Sorted = struct`, `deinit`, `fillLayer`, `fillPolys`, `meetingInto`
//! - `pub const Slice = struct { from, to, lo, hi }`
//! - `pub const Gate = struct { bbox, along_x, slices }`, `spans`, `width`, `length`, `sliceAt`
//! - `pub fn lineIntervals(gpa: Allocator, store: *const GeometryStore, holes: ?*const Holes, polys: []const PolyId, horizontal: bool, at: f64, s: *Scratch) Allocator.Error!void`
//! - `pub fn strips(gpa: Allocator, store: *const GeometryStore, polys: []const PolyId, horizontal: bool, span: [2]i64, extra: []const Slice, s: *Scratch) Allocator.Error!void`
//! - `pub fn gateOf(gpa: Allocator, store: *const GeometryStore, marker: PolyId, along_x: bool, s: *Scratch) Allocator.Error!?Gate`
//! - `pub fn channel(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, od: []const PolyId, bbox: Bbox, s: *Scratch) Allocator.Error!?bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Holes = @import("../../rects.zig").Holes;

/// The working lists of one `addLdeParams` call, reused across devices.
pub const Scratch = struct {
    od: std.ArrayList(PolyId) = .empty,
    near: std.ArrayList(PolyId) = .empty,
    gates: std.ArrayList(PolyId) = .empty,
    spans: std.ArrayList([2]f64) = .empty,
    crossings: std.ArrayList(f64) = .empty,
    merged: std.ArrayList([2]f64) = .empty,
    cuts: std.ArrayList(i64) = .empty,
    strips: std.ArrayList([2]f64) = .empty,
    seen: std.ArrayList([2]f64) = .empty,
    slices: std.ArrayList(Slice) = .empty,

    pub fn deinit(s: *Scratch, gpa: Allocator) void {
        inline for (@typeInfo(Scratch).@"struct".field_names) |f| @field(s, f).deinit(gpa);
    }
};

/// Polygons sorted by left edge, and the widest's width, so a window's
/// candidates are a scan from one point.
pub const Sorted = struct {
    left: std.ArrayList(i64) = .empty,
    poly: std.ArrayList(PolyId) = .empty,
    widest: i64 = 0,

    pub fn deinit(t: *Sorted, gpa: Allocator) void {
        t.left.deinit(gpa);
        t.poly.deinit(gpa);
    }

    /// Every polygon of `layer`.
    pub fn fillLayer(t: *Sorted, gpa: Allocator, store: *const GeometryStore, layer: LayerId) Allocator.Error!void {
        const rows = store.polysOnLayer(layer);
        t.left.clearRetainingCapacity();
        t.poly.clearRetainingCapacity();
        for (rows.start..rows.end) |p| try t.poly.append(gpa, @fromBackingInt(@intCast(p)));
        try t.sort(gpa, store);
    }

    /// The polygons `polys`.
    pub fn fillPolys(t: *Sorted, gpa: Allocator, store: *const GeometryStore, polys: []const PolyId) Allocator.Error!void {
        t.left.clearRetainingCapacity();
        t.poly.clearRetainingCapacity();
        try t.poly.appendSlice(gpa, polys);
        try t.sort(gpa, store);
    }

    /// The polygons whose box meets `window`, into `out`.
    ///
    /// ponytail: a scan from the first left edge a polygon as wide as the
    /// widest could start at; a layer of a few very wide polygons scans
    /// more, and a bucket grid is the upgrade.
    pub fn meetingInto(t: *const Sorted, gpa: Allocator, store: *const GeometryStore, window: Bbox, out: *std.ArrayList(PolyId)) Allocator.Error!void {
        out.clearRetainingCapacity();
        var at: usize = 0;
        while (at < t.left.items.len and t.left.items[at] < window.xlo - t.widest) at += 1;
        while (at < t.left.items.len and t.left.items[at] <= window.xhi) : (at += 1) {
            const p = t.poly.items[at];
            const b = store.polyBbox(p);
            if (b.xhi >= window.xlo and b.ylo <= window.yhi and b.yhi >= window.ylo) try out.append(gpa, p);
        }
    }

    fn sort(t: *Sorted, gpa: Allocator, store: *const GeometryStore) Allocator.Error!void {
        var pairs: std.ArrayList([2]i64) = .empty;
        defer pairs.deinit(gpa);
        t.widest = 0;
        for (t.poly.items) |p| {
            const b = store.polyBbox(p);
            try pairs.append(gpa, .{ b.xlo, @backingInt(p) });
            t.widest = @max(t.widest, b.xhi - b.xlo);
        }
        std.mem.sortUnstable([2]i64, pairs.items, {}, struct {
            fn less(_: void, a: [2]i64, b: [2]i64) bool {
                return if (a[0] != b[0]) a[0] < b[0] else a[1] < b[1];
            }
        }.less);
        t.poly.clearRetainingCapacity();
        for (pairs.items) |pr| {
            try t.left.append(gpa, pr[0]);
            try t.poly.append(gpa, @fromBackingInt(@intCast(pr[1])));
        }
    }
};

/// A strip `from..to` across a gate's width, and the gate's extent
/// `lo..hi` along the channel there.
pub const Slice = struct { from: i64, to: i64, lo: i64, hi: i64 };

/// A gate measured as slices across its width: one slice for a rectangle,
/// one per run of constant length for any other rectilinear gate.
pub const Gate = struct {
    bbox: Bbox,
    along_x: bool,
    /// Ascending across the width, abutting, covering it.
    slices: []const Slice,

    /// `(lo, hi)` of the box along the channel, then across it.
    pub fn spans(g: Gate) [2][2]i64 {
        const x: [2]i64 = .{ g.bbox.xlo, g.bbox.xhi };
        const y: [2]i64 = .{ g.bbox.ylo, g.bbox.yhi };
        return if (g.along_x) .{ x, y } else .{ y, x };
    }

    /// `W`, the slices' widths summed.
    pub fn width(g: Gate) f64 {
        const s = g.spans();
        return @floatFromInt(s[1][1] - s[1][0]);
    }

    /// `L`, the slice sum: `W / L = Σ wᵢ / lᵢ`, each slice a channel in
    /// parallel; a rectangle's own length.
    pub fn length(g: Gate) f64 {
        if (g.slices.len == 1) return @floatFromInt(g.slices[0].hi - g.slices[0].lo);
        var conductance: f64 = 0.0;
        for (g.slices) |sl| conductance += @as(f64, @floatFromInt(sl.to - sl.from)) / @as(f64, @floatFromInt(sl.hi - sl.lo));
        assert(conductance > 0.0);
        return g.width() / conductance;
    }

    /// The slice whose strip holds `across`, which lies inside the width.
    pub fn sliceAt(g: Gate, across: f64) Slice {
        for (g.slices) |sl| if (across < @as(f64, @floatFromInt(sl.to))) return sl;
        return g.slices[g.slices.len - 1];
    }
};

/// The intervals along x (`horizontal`) or y where the line at `at` on the
/// other axis lies inside some polygon, a polygon's bound holes out,
/// merged and ascending, into `s.merged`. A hole row of `polys` is read
/// through its outer. `at` is never a vertex coordinate (a strip's middle).
pub fn lineIntervals(gpa: Allocator, store: *const GeometryStore, holes: ?*const Holes, polys: []const PolyId, horizontal: bool, at: f64, s: *Scratch) Allocator.Error!void {
    s.spans.clearRetainingCapacity();
    for (polys) |poly| {
        if (holes != null and holes.?.isHole(poly)) continue;
        s.crossings.clearRetainingCapacity();
        const own = [1]PolyId{poly};
        const inner: []const PolyId = if (holes) |h| h.holesOf(poly) else &.{};
        for ([2][]const PolyId{ &own, inner }) |rows| for (rows) |row| {
            const r = store.polyVerts(row);
            const along = if (horizontal) r.xs else r.ys;
            const across = if (horizontal) r.ys else r.xs;
            for (0..along.len) |i| {
                const j = (i + 1) % along.len;
                const a0: f64 = @floatFromInt(along[i]);
                const c0: f64 = @floatFromInt(across[i]);
                const a1: f64 = @floatFromInt(along[j]);
                const c1: f64 = @floatFromInt(across[j]);
                if ((c0 < at) != (c1 < at)) try s.crossings.append(gpa, a0 + (at - c0) * (a1 - a0) / (c1 - c0));
            }
        };
        // Even-odd within one polygon: its holes lie inside it, apart.
        std.mem.sortUnstable(f64, s.crossings.items, {}, lessF64);
        var k: usize = 0;
        while (k + 1 < s.crossings.items.len) : (k += 2) try s.spans.append(gpa, .{ s.crossings.items[k], s.crossings.items[k + 1] });
    }
    std.mem.sortUnstable([2]f64, s.spans.items, {}, lessFirst);
    s.merged.clearRetainingCapacity();
    for (s.spans.items) |sp| {
        if (s.merged.items.len > 0 and sp[0] <= s.merged.items[s.merged.items.len - 1][1]) {
            const last = &s.merged.items[s.merged.items.len - 1];
            last[1] = @max(last[1], sp[1]);
        } else try s.merged.append(gpa, sp);
    }
}

/// The strips the span `lo..hi` falls into at every vertex coordinate of
/// `polys` (holes included) and every boundary of `extra` inside it:
/// `(middle, width)` each, into `s.strips`.
pub fn strips(gpa: Allocator, store: *const GeometryStore, polys: []const PolyId, horizontal: bool, span: [2]i64, extra: []const Slice, s: *Scratch) Allocator.Error!void {
    s.cuts.clearRetainingCapacity();
    try s.cuts.appendSlice(gpa, &span);
    for (polys) |poly| {
        const r = store.polyVerts(poly);
        for (if (horizontal) r.ys else r.xs) |c| if (c > span[0] and c < span[1]) try s.cuts.append(gpa, c);
    }
    for (extra) |sl| if (sl.from > span[0] and sl.from < span[1]) try s.cuts.append(gpa, sl.from);
    std.mem.sortUnstable(i64, s.cuts.items, {}, std.sort.asc(i64));
    s.strips.clearRetainingCapacity();
    for (s.cuts.items[0 .. s.cuts.items.len - 1], s.cuts.items[1..]) |a, b| {
        if (a == b) continue;
        try s.strips.append(gpa, .{ @as(f64, @floatFromInt(a + b)) / 2.0, @floatFromInt(b - a) });
    }
}

/// `marker` cut into slices across its width, into `s.slices`; null where
/// it is not rectilinear, or a strip of it is not one run along the
/// channel (a U, a gap).
pub fn gateOf(gpa: Allocator, store: *const GeometryStore, marker: PolyId, along_x: bool, s: *Scratch) Allocator.Error!?Gate {
    const r = store.polyVerts(marker);
    for (0..r.xs.len) |i| {
        const j = (i + 1) % r.xs.len;
        if (r.xs[i] != r.xs[j] and r.ys[i] != r.ys[j]) return null;
    }
    const b = store.polyBbox(marker);
    if (!(b.xlo < b.xhi and b.ylo < b.yhi)) return null;
    const across: [2]i64 = if (along_x) .{ b.ylo, b.yhi } else .{ b.xlo, b.xhi };
    const own = [1]PolyId{marker};
    try strips(gpa, store, &own, along_x, across, &.{}, s);
    const cut = try gpa.dupe([2]f64, s.strips.items);
    defer gpa.free(cut);
    s.slices.clearRetainingCapacity();
    for (cut) |st| {
        try lineIntervals(gpa, store, null, &own, along_x, st[0], s);
        if (s.merged.items.len != 1) return null;
        const half = st[1] / 2.0;
        try s.slices.append(gpa, .{
            .from = @intFromFloat(st[0] - half),
            .to = @intFromFloat(st[0] + half),
            .lo = @intFromFloat(@round(s.merged.items[0][0])),
            .hi = @intFromFloat(@round(s.merged.items[0][1])),
        });
    }
    // Coalesce runs of one extent: a rectangle is one slice.
    var kept: usize = 0;
    for (s.slices.items) |sl| {
        if (kept > 0 and s.slices.items[kept - 1].lo == sl.lo and s.slices.items[kept - 1].hi == sl.hi) {
            s.slices.items[kept - 1].to = sl.to;
        } else {
            s.slices.items[kept] = sl;
            kept += 1;
        }
    }
    s.slices.shrinkRetainingCapacity(kept);
    assert(kept > 0);
    return .{ .bbox = b, .along_x = along_x, .slices = s.slices.items };
}

/// The channel's direction: the axis along which the OD runs on past the
/// gate's box on both sides, and not the other; null when not one axis.
pub fn channel(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, od: []const PolyId, bbox: Bbox, s: *Scratch) Allocator.Error!?bool {
    const cx = @as(f64, @floatFromInt(bbox.xlo + bbox.xhi)) / 2.0;
    const cy = @as(f64, @floatFromInt(bbox.ylo + bbox.yhi)) / 2.0;
    var beyond: [2]bool = undefined;
    for ([_]bool{ true, false }, &beyond) |horizontal, *out| {
        const centre = if (horizontal) cy else cx;
        const along = if (horizontal) cx else cy;
        const lo: f64 = @floatFromInt(if (horizontal) bbox.xlo else bbox.ylo);
        const hi: f64 = @floatFromInt(if (horizontal) bbox.xhi else bbox.yhi);
        try lineIntervals(gpa, store, holes, od, horizontal, centre, s);
        out.* = for (s.merged.items) |m| (if (m[0] <= along and along <= m[1] and m[0] < lo and m[1] > hi) break true) else false;
    }
    if (beyond[0] and !beyond[1]) return true;
    if (!beyond[0] and beyond[1]) return false;
    return null;
}

// ---- private ----

fn lessF64(_: void, a: f64, b: f64) bool {
    return a < b;
}

fn lessFirst(_: void, a: [2]f64, b: [2]f64) bool {
    return a[0] < b[0];
}
