//! LEF58 `SPACINGTABLE ... CUTCLASS` on a cut layer, or between two
//! (`LAYER`): every held pair of classed cuts closer than its cell. In: the
//! row, its class table and the net column. Out: one finding per offending
//! pair. Ported from crates/check/src/drc/rules/via.rs (`cut_class_spacing`,
//! the SIDE/END cells); the second (run-length) value, `CENTERTOCENTER`,
//! `CENTERANDEDGE`, `SAMENET`, `SAMEMETAL`, `LAYER` and
//! `EXACTALIGNEDSPACING` are GPurify's own (DRC-063, issue #6).
//!
//! Contents:
//! - `pub fn spacing(c: *const Ctx, r: CutClassSpacing) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const SortedRects = rects.SortedRects;
const proximity = @import("../../proximity/root.zig");
const distance = proximity.distance;
const rows = @import("../rows.zig");
const tables = @import("../tables.zig");
const CutClassTable = tables.CutClassTable;
const spacing_net = @import("../spacing/net.zig");
const via_cuts = @import("../via_cuts.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// Per cut row, the metal figures under it, CSR: cut `i`'s are
/// `figures[start[i]..start[i + 1]]`, sorted.
const Under = struct {
    start: std.ArrayList(u32) = .empty,
    figures: std.ArrayList(u32) = .empty,

    fn deinit(u: *Under, gpa: std.mem.Allocator) void {
        u.start.deinit(gpa);
        u.figures.deinit(gpa);
    }

    fn of(u: *const Under, i: u32) []const u32 {
        return u.figures.items[u.start.items[i]..u.start.items[i + 1]];
    }
};

/// A cut-class spacing table: every pair of classed cuts (one on `layer`
/// and one on `other` when it is given) that the row holds, closer than
/// the cell its classes and facing sides pick. Apart along one axis, the
/// cells of the sides facing across it (the larger when apart along both);
/// overlapping in both projections, the largest of the pair's four cells.
/// A pair whose run (the larger of its two projections' overlaps) exceeds
/// `prl` reads the cells' second values. Two exactly aligned cuts of one
/// class (equal spans across the axis `exact_axis` allows) need that
/// class's `EXACTALIGNEDSPACING` instead, where it has one. Measured edge
/// to edge, centre to centre for a `CENTERTOCENTER` class pair, and for a
/// `CENTERANDEDGE` pair centre to centre when the run exceeds `prl`, else
/// edge to edge; held strictly below the need. Held: every pair, or with
/// `nets` those on one net (or on different ones), with `metal` those
/// sharing a figure of `metal_layer` the cuts' boxes overlap (or sharing
/// none); between layers, a stacked pair (one box covering the other) only
/// with `no_stack`. Refused on a layer that is not rectilinear, and with
/// `nets` without nets or with a cut on none; with `net_metal`, a cut
/// takes the one net of that metal under it, this row's own choice. `examined` counts the held
/// pairs of classed cuts within the largest need.
pub fn spacing(c: *const Ctx, r: rows.CutClassSpacing) Error!Verdict {
    const gpa = c.gpa;
    const store = c.store;
    const p = &c.s.p;
    const table = c.rs.cutClassTable(r.table);
    const b_layer = r.other orelse r.layer;
    if (try p.validated.get(gpa, store, r.layer) == null or try p.validated.get(gpa, store, b_layer) == null) return report.refused;
    // Each side's nets and metal figures, by row offset on its layer.
    var nets_a: std.ArrayList(u32) = .empty;
    defer nets_a.deinit(gpa);
    var nets_b: std.ArrayList(u32) = .empty;
    defer nets_b.deinit(gpa);
    if (r.nets != .any) {
        const poly_net = c.poly_net orelse return report.refused;
        const own = [1]LayerId{r.net_metal orelse r.layer};
        if (!try spacing_net.rowNetsFromInto(c, poly_net, r.layer, if (r.net_metal != null) &own else c.rs.netSources(r.layer), &nets_a)) return report.refused;
        if (r.other != null and !try spacing_net.rowNetsFromInto(c, poly_net, b_layer, if (r.net_metal != null) &own else c.rs.netSources(b_layer), &nets_b)) return report.refused;
    }
    const net_b = if (r.other != null) nets_b.items else nets_a.items;
    var under_a: Under = .{};
    defer under_a.deinit(gpa);
    var under_b: Under = .{};
    defer under_b.deinit(gpa);
    if (r.metal_layer) |metal| {
        if (!try figuresUnderInto(c, metal, r.layer, &under_a)) return report.refused;
        if (r.other != null and !try figuresUnderInto(c, metal, b_layer, &under_b)) return report.refused;
    }
    const metal_b = if (r.other != null) &under_b else &under_a;
    const reach = widest(table);
    if (r.other) |other| {
        try proximity.crossPairs(gpa, store, r.layer, other, reach, p);
    } else {
        try p.index_a.build(gpa, store, r.layer);
        try geom.index.candidatePairsInto(gpa, store, &p.index_a, reach, &p.pairs);
        try distance.pairDistancesInto(gpa, p.device, p.resident, store, p.pairs.items, reach, &p.dists);
        try p.holes.build(gpa, store, &.{r.layer});
        proximity.joinNested(store, &p.holes, p.pairs.items, p.dists.items);
    }
    const first_a = store.polysOnLayer(r.layer).start;
    const first_b = store.polysOnLayer(b_layer).start;
    var examined: u64 = 0;
    for (p.pairs.items, p.dists.items) |pair, d2| {
        const ia = @backingInt(pair.a) - first_a;
        const ib = @backingInt(pair.b) - first_b;
        assert(ia < store.polysOnLayer(r.layer).len() and ib < store.polysOnLayer(b_layer).len());
        const ba = store.polyBbox(pair.a);
        const bb = store.polyBbox(pair.b);
        const ca = table.classOf(ba.width(), ba.height()) orelse continue;
        const cb = table.classOf(bb.width(), bb.height()) orelse continue;
        if (r.nets != .any and (nets_a.items[ia] == net_b[ib]) != (r.nets == .same)) continue;
        if (r.metal != .any and shareAny(under_a.of(ia), metal_b.of(ib)) != (r.metal == .same)) continue;
        if (r.other != null and !r.no_stack and (ba.contains(bb) or bb.contains(ba))) continue;
        examined += 1;
        const second = run(ba, bb) > r.prl;
        var need = cellNeed(table, ca, cb, ba, bb, second);
        if (ca == cb and table.exact.len != 0) if (table.exact[ca]) |exact| {
            if (aligned(ba, bb, r.exact_axis)) need = exact;
        };
        const centres = switch (table.measureOf(ca, cb)) {
            .edge => false,
            .center => true,
            .center_and_edge => second,
        };
        // Squared distances, centres at twice the scale (`4 d²`).
        const got: DbuArea = if (centres) via_cuts.centresDist2x4(ba, bb) else d2;
        const scale: DbuArea = if (centres) 4 else 1;
        if (got >= geom.mulWide(need, need) * scale) continue;
        const measured = geom.ops.isqrt(@divTrunc(got, scale));
        const at = if (centres) via_cuts.centresMid(ba, bb) else try proximity.wholeAt(gpa, store, pair.a, pair.b, d2);
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = at, .measured = .length(measured), .limit = .length(need), .shape_a = pair.a, .shape_b = pair.b });
    }
    return scratch.ran(examined);
}

// ---- private ----

/// Per row of `cuts`, the figures of `metal` (merged) its box shares area
/// with, into `out`. False when `metal` does not validate.
fn figuresUnderInto(c: *const Ctx, metal: LayerId, cuts: LayerId, out: *Under) Error!bool {
    const gpa = c.gpa;
    const drawn = try c.s.p.validated.get(gpa, c.store, metal) orelse return false;
    var merged: geom.ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    try geom.derive.mergeInto(gpa, drawn, &merged);
    var figures: SortedRects = .{};
    defer figures.deinit(gpa);
    try rects.figureRectsInto(gpa, &merged, &figures);
    const on = c.store.polysOnLayer(cuts);
    try out.start.append(gpa, 0);
    for (on.start..on.end) |row| {
        const from = out.figures.items.len;
        var hits = figures.overlapping(c.store.polyBbox(@fromBackingInt(@as(u32, @intCast(row)))));
        while (hits.next()) |h| try out.figures.append(gpa, h.label);
        std.mem.sortUnstable(u32, out.figures.items[from..], {}, std.sort.asc(u32));
        try out.start.append(gpa, @intCast(out.figures.items.len));
    }
    assert(out.start.items.len == on.len() + 1);
    return true;
}

/// The largest value any cell, second value or exact space states.
fn widest(t: CutClassTable) Dbu {
    var most = std.mem.max(Dbu, t.space);
    if (t.prl_space.len != 0) most = @max(most, std.mem.max(Dbu, t.prl_space));
    for (t.exact) |e| most = @max(most, e orelse 0);
    return most;
}

/// Whether two sorted lists share an element.
fn shareAny(a: []const u32, b: []const u32) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (a[i] == b[j]) return true;
        if (a[i] < b[j]) i += 1 else j += 1;
    }
    return false;
}

/// The pair's parallel run: the larger of its x and y projections'
/// overlaps, negative when apart along both.
fn run(a: Bbox, b: Bbox) i64 {
    const ov_x = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
    const ov_y = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
    return @max(ov_x, ov_y);
}

/// The cell a pair of classes `i` (cut `a`) and `j` (cut `b`) needs.
/// Row and column 2c are class c's END, 2c + 1 its SIDE; a cut shows its
/// SIDE across an axis when its long side runs along it.
fn cellNeed(t: CutClassTable, i: usize, j: usize, a: Bbox, b: Bbox, second: bool) Dbu {
    const apart_x = b.xlo > a.xhi or a.xlo > b.xhi;
    const apart_y = b.ylo > a.yhi or a.ylo > b.yhi;
    var need: Dbu = 0;
    if (apart_y) need = @max(need, t.at(2 * i + @intFromBool(a.width() > a.height()), 2 * j + @intFromBool(b.width() > b.height()), second));
    if (apart_x) need = @max(need, t.at(2 * i + @intFromBool(a.height() > a.width()), 2 * j + @intFromBool(b.height() > b.width()), second));
    if (!apart_x and !apart_y) for ([_][2]usize{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1 } }) |q| {
        need = @max(need, t.at(2 * i + q[0], 2 * j + q[1], second));
    };
    return need;
}

/// Whether two cuts are exactly aligned along an axis `axis` allows: side
/// by side in a row (equal y spans, horizontal) or in a column (equal x
/// spans, vertical).
fn aligned(a: Bbox, b: Bbox, axis: rows.Along) bool {
    const row = a.ylo == b.ylo and a.yhi == b.yhi;
    const column = a.xlo == b.xlo and a.xhi == b.xhi;
    return switch (axis) {
        .both => row or column,
        .horizontal => row,
        .vertical => column,
    };
}
