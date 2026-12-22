//! Which way a device's current crosses its marker: along the axis whose
//! two sides the source and drain (a resistor's ends) lie against. In: a
//! marker's box and the terminal polygons bound to it. Out: an `Axis`, by
//! which `w` and `l` are read off the box. The sides decide and never where
//! a diffusion's bulk sits: one that leaves the gate and bends round it has
//! its centre beyond the gate's end.
//!
//! Contents:
//! - `pub const Axis = enum(u8)`
//! - `pub const Sides = struct`: `add`, `axis`, `turns`, `axisOf`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const DeviceKind = @import("ingest").deck.DeviceKind;
const Holes = @import("../rects.zig").Holes;
const areaAndPerimeter = @import("measure/root.zig").areaAndPerimeter;

/// Which axis a MOS channel's or a resistor body's current flows along.
pub const Axis = enum(u8) { unknown, x, y };

/// How much of each side of one marker's box its terminals lie against.
pub const Sides = struct {
    /// Terminal material just outside the box, per side: `xlo`, `xhi`,
    /// `ylo`, `yhi`.
    length: [4]Dbu = @splat(0),
    /// The axis the first terminal's centre sits off the marker's on, for a
    /// marker whose sides do not tell.
    offset: Axis = .unknown,

    /// Adds terminal polygon `terminal` of the marker whose box is `box`.
    /// It counts on a side where it has material beyond it: a diffusion
    /// abutting the gate, or one drawn on through it.
    pub fn add(s: *Sides, store: *const GeometryStore, holes: *const Holes, box: Bbox, terminal: PolyId) void {
        assert(box.xlo < box.xhi and box.ylo < box.yhi);
        if (s.offset == .unknown) {
            // Doubled centres, so nothing rounds; x wins a diagonal tie.
            const t = store.polyBbox(terminal);
            const dx = @abs((t.xlo + t.xhi) - (box.xlo + box.xhi));
            const dy = @abs((t.ylo + t.yhi) - (box.ylo + box.yhi));
            s.offset = if (dx >= dy) .x else .y;
        }
        const own = [1]PolyId{terminal};
        for ([2][]const PolyId{ &own, holes.holesOf(terminal) }, [2]Dbu{ 1, -1 }) |rows, sign| for (rows) |row| {
            const r = store.polyVerts(row);
            s.length[0] += sign * crossing(r.xs, r.ys, box.xlo - 1, box.ylo, box.yhi);
            s.length[1] += sign * crossing(r.xs, r.ys, box.xhi, box.ylo, box.yhi);
            s.length[2] += sign * crossing(r.ys, r.xs, box.ylo - 1, box.xlo, box.xhi);
            s.length[3] += sign * crossing(r.ys, r.xs, box.yhi, box.xlo, box.xhi);
        };
        // Two pieces drawn over each other count once at most.
        for (&s.length, [4]Dbu{ box.yhi - box.ylo, box.yhi - box.ylo, box.xhi - box.xlo, box.xhi - box.xlo }) |*n, side| n.* = @min(n.*, side);
    }

    /// The axis with terminals against both its sides, on the longer run of
    /// the shorter one; where that ties (a terminal on one side alone), the
    /// axis with more of them in all; then the centre's.
    pub fn axis(s: *const Sides) Axis {
        const n = s.length;
        const x = [2]Dbu{ @min(n[0], n[1]), n[0] + n[1] };
        const y = [2]Dbu{ @min(n[2], n[3]), n[2] + n[3] };
        for (x, y) |a, b| if (a != b) return if (a > b) .x else .y;
        return s.offset;
    }

    /// Whether terminals lie against sides of both axes, so the current
    /// turns and no axis is its own.
    pub fn turns(s: *const Sides) bool {
        const n = s.length;
        return (n[0] > 0 or n[1] > 0) and (n[2] > 0 or n[3] > 0);
    }

    /// `axis` for a `kind` device whose marker is `marker`, `unknown` for a
    /// MOS whose gate is not its bounding box with source and drain on that
    /// box's opposite sides: a bent, stepped or ring gate, or one a
    /// diffusion wraps an end of, has a `w` and an `l` only by its edges.
    pub fn axisOf(s: *const Sides, store: *const GeometryStore, holes: *const Holes, marker: PolyId, kind: DeviceKind) Axis {
        if (kind != .mos) return s.axis();
        const is_box = areaAndPerimeter(store, holes, marker).area == store.polyBbox(marker).area();
        return if (is_box and !s.turns()) s.axis() else .unknown;
    }
};

// ---- private ----

/// The length of the line `u = at + 1/2` between `lo` and `hi` that ring
/// `(us, vs)` covers. No vertex lies on that line, so the ring crosses it in
/// alternating directions and the signed crossings add up to the run inside;
/// a slanted edge's crossing is rounded down.
fn crossing(us: []const Dbu, vs: []const Dbu, at: Dbu, lo: Dbu, hi: Dbu) Dbu {
    assert(us.len == vs.len and lo < hi);
    var sum: Dbu = 0;
    for (us, vs, 0..) |ua, va, i| {
        const next = if (i + 1 == us.len) 0 else i + 1;
        const ub = us[next];
        const vb = vs[next];
        if ((ua > at) == (ub > at)) continue;
        const num = (2 * (@as(DbuArea, at) - ua) + 1) * (@as(DbuArea, vb) - va);
        const v = std.math.clamp(va + @divFloor(num, 2 * (@as(DbuArea, ub) - ua)), lo, hi);
        sum += @intCast(if (ub > ua) v else -v);
    }
    const length: Dbu = @intCast(@abs(sum));
    assert(length <= hi - lo);
    return length;
}

// ---- tests ----

test "a marker's axis is the one with terminals on both sides, a third side aside" {
    // Oracle: by hand: the current runs from a side to the opposite one.
    // A third side touched, its whole length or part of it, leaves one axis
    // with a side bare, whichever it is; `turns` says a third side is there.
    const cases = [_]struct { [4]Dbu, Axis, bool }{
        .{ .{ 100, 100, 0, 0 }, .x, false },  .{ .{ 0, 0, 100, 100 }, .y, false },
        .{ .{ 100, 100, 500, 0 }, .x, true }, .{ .{ 100, 100, 0, 500 }, .x, true },
        .{ .{ 500, 0, 100, 100 }, .y, true }, .{ .{ 0, 500, 100, 100 }, .y, true },
        .{ .{ 100, 100, 100, 0 }, .x, true }, .{ .{ 0, 100, 100, 100 }, .y, true },
        .{ .{ 60, 100, 100, 0 }, .x, true },  .{ .{ 100, 0, 100, 60 }, .y, true },
    };
    for (cases) |case| {
        const s: Sides = .{ .length = case[0], .offset = if (case[1] == .x) .y else .x };
        try std.testing.expectEqual(case[1], s.axis());
        try std.testing.expectEqual(case[2], s.turns());
    }
}

test "a ring covers the runs of a line it is inside of" {
    // Oracle: hand-worked on a U of 0..10 by 0..10 whose slot is 4..6 from
    // y = 3 up, either winding, and on a triangle whose slanted side is
    // x + y = 10.
    const us = [_]Dbu{ 0, 10, 10, 6, 6, 4, 4, 0 };
    const vs = [_]Dbu{ 0, 0, 10, 10, 3, 3, 10, 10 };
    try std.testing.expectEqual(@as(Dbu, 8), crossing(&vs, &us, 5, -5, 20));
    try std.testing.expectEqual(@as(Dbu, 3), crossing(&us, &vs, 4, -5, 20));
    try std.testing.expectEqual(@as(Dbu, 2), crossing(&vs, &us, 5, 2, 6));
    try std.testing.expectEqual(@as(Dbu, 0), crossing(&us, &vs, 10, 0, 10));
    const back_us = [_]Dbu{ 0, 0, 10 };
    const back_vs = [_]Dbu{ 0, 10, 0 };
    try std.testing.expectEqual(@as(Dbu, 7), crossing(&back_us, &back_vs, 2, 0, 10));
}
