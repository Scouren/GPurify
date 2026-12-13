//! Influence spacing near wide metal (LEF `SPACINGTABLE INFLUENCE`): two
//! shapes near a wire at least a row's width wide, such as two stubs
//! leaving it, need that row's spacing between them. In: one rectilinear
//! layer and one to four rows. Out: one violation per two facing edges,
//! neither on a wide part, closer than the largest space of a row whose
//! wide part lies within reach of the gap between them, at the middle of
//! the stretch they face over.
//!
//! The reading, Manhattan throughout: a row's wide parts are the union of
//! every axis-aligned `width` square inside the merged layer
//! (`scratch.wideRectsInto`); its reach is each wide part grown by `within`
//! as a box; the gap between two facing edges (the box between their
//! lines over the stretch they face over) is within reach when it shares
//! area with that grown box; an edge lying along a wide part's side
//! belongs to the wide wire, whose own spacing other rows hold.
//!
//! Contents:
//! - `pub fn influenceSpacing(c: *const Ctx, r: rows.InfluenceSpacing) Error!Verdict`
//! - a private visitor with the `visit` method `eachFacing` calls
//! - private: `gapBox`, `onWide`, `withinReach`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const proximity = @import("../../proximity/root.zig");
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const fe = @import("edges.zig");
const Edge = fe.Edge;
const Hit = fe.Hit;

/// Rows a rule holds at most, as `rows.InfluenceSpacing` stores them.
const max_rows = 4;

/// Facing pairs held to the largest space of a row whose wide part
/// reaches their gap; same-figure pairs included (two stubs of one wire).
const Visitor = struct {
    gpa: Allocator,
    rows: [max_rows]?rows.InfluenceRow,
    wide: *const [max_rows]std.ArrayList(Bbox),
    hits: *std.ArrayList(Hit),
    examined: u64 = 0,

    pub fn visit(v: *Visitor, e: Edge, f: Edge, gap: i64, lo: i64, hi: i64) Allocator.Error!void {
        assert(gap > 0 and hi > lo);
        v.examined += 1;
        const g = gapBox(e, f, lo, hi);
        var need: Dbu = 0;
        for (v.rows, v.wide) |maybe, w| {
            const row = maybe orelse break;
            if (gap >= row.space or row.space <= need) continue;
            if (onWide(w.items, e) or onWide(w.items, f)) continue;
            if (withinReach(w.items, g, row.within)) need = row.space;
        }
        if (need > 0) try v.hits.append(v.gpa, fe.hit(e, f, gap, lo, hi, need));
    }
};

/// Two shapes near a wide part closer than its row's space (module doc).
/// `examined` counts the facing pairs closer than the largest space.
pub fn influenceSpacing(c: *const Ctx, r: rows.InfluenceSpacing) Error!Verdict {
    assert(r.rows[0] != null);
    if (!try scratch.mergedOwners(c, r.layer)) return report.refused;
    const drawn = (try c.s.p.validated.get(c.gpa, c.store, r.layer)).?;
    var wide: [max_rows]std.ArrayList(Bbox) = @splat(.empty);
    defer for (&wide) |*w| w.deinit(c.gpa);
    var reach: Dbu = 0;
    for (r.rows, &wide) |maybe, *w| {
        const row = maybe orelse break;
        assert(row.width > 0 and row.space > 0);
        try scratch.wideRectsInto(c.gpa, drawn, row.width, w);
        reach = @max(reach, row.space - 1);
    }
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(c.gpa);
    try fe.figureEdgesInto(c.gpa, &c.s.p.layer_out, &edges);
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(c.gpa);
    var v: Visitor = .{ .gpa = c.gpa, .rows = r.rows, .wide = &wide, .hits = &hits };
    try fe.eachFacing(edges.items, reach, &v);
    const owners = c.s.owners.items;
    for (hits.items) |h| {
        var nearest: proximity.Nearest = .{};
        defer nearest.deinit(c.gpa);
        try nearest.add(c.gpa, h.p, h.q);
        try c.push(proximity.spacingViolation(c.rule, r.layer, owners[h.a], owners[h.b], nearest.result().?, h.need));
    }
    assert(hits.items.len <= v.examined);
    return scratch.ran(v.examined);
}

// ---- private ----

/// The box between facing edges `e` (below) and `f` over `lo..hi`.
fn gapBox(e: Edge, f: Edge, lo: i64, hi: i64) Bbox {
    assert(e.vertical == f.vertical);
    assert(e.pos < f.pos);
    return if (e.vertical)
        .{ .xlo = e.pos, .ylo = lo, .xhi = f.pos, .yhi = hi }
    else
        .{ .xlo = lo, .ylo = e.pos, .xhi = hi, .yhi = f.pos };
}

/// Whether edge `e` runs along a side of a wide part over a positive length.
fn onWide(wide: []const Bbox, e: Edge) bool {
    assert(e.hi > e.lo);
    // ponytail: a scan of the row's wide parts per edge of a near pair;
    // index them by position when a layout has many wide parts.
    for (wide) |w| {
        assert(!w.isEmpty());
        const on_line = if (e.vertical) e.pos == w.xlo or e.pos == w.xhi else e.pos == w.ylo or e.pos == w.yhi;
        const lo = if (e.vertical) w.ylo else w.xlo;
        const hi = if (e.vertical) w.yhi else w.xhi;
        if (on_line and @min(hi, e.hi) > @max(lo, e.lo)) return true;
    }
    return false;
}

/// Whether box `g` shares area with a wide part grown by `within`.
fn withinReach(wide: []const Bbox, g: Bbox, within: Dbu) bool {
    assert(within > 0);
    assert(g.xhi > g.xlo and g.yhi > g.ylo);
    for (wide) |w| {
        if (@min(g.xhi, w.xhi + within) > @max(g.xlo, w.xlo - within) and
            @min(g.yhi, w.yhi + within) > @max(g.ylo, w.ylo - within)) return true;
    }
    return false;
}
