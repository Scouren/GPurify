//! Enclosure: each inner polygon on its best host, a figure of the merged
//! outer layer that covers all of its area, read by the rule's mode; only
//! the inner polygons the wire band (and LEF's `EXCEPTEXTRACUT` and
//! `LENGTH`) selects are held. In: two rectilinear layers. Out: one
//! violation per inner polygon enclosed less than the limit (an unhosted one
//! measures 0). Under `any` overhang pairs (LEF's several `ENCLOSURE` rows of
//! one band) a polygon is held to the pair it misses by least. The edges near
//! an inner polygon tell whether it holds; only one that does not is read
//! against its whole host, for what the violation reports. Ported from crates/check/src/drc/rules/overlay.rs
//! (`enclosure`, `wide_part`, `redundant_cuts`, `overhang_length`,
//! `pair_layers`); layers with a slanted edge go to
//! `octilinear.zig`.
//!
//! Contents:
//! - `pub fn enclosure(c: *const Ctx, outer: LayerId, inner_layer: LayerId, limit: Dbu, wire: WireBand, mode: Mode, any: []const [2]Dbu) Error!Verdict`
//! - `pub fn widePart(gpa: Allocator, drawn: *const ValidatedLayer, width: ?Dbu, out: *SortedRects) Error!bool`
//! - `pub fn covers(part: *const SortedRects, boxes: []const Bbox, area: DbuArea) bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Seg = geom.Seg;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const Measurement = report.Measurement;
const rects = @import("../../rects.zig");
const SortedRects = rects.SortedRects;
const proximity_inside = @import("../../proximity/root.zig").inside;
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const strips = @import("strips.zig");
const Mode = strips.Mode;
const octilinear = @import("octilinear.zig");

/// Below the most negative real margin: seeds the host fold.
const unhosted: i64 = -(1 << 42);

/// The overhang pair an inner polygon misses by least: how much more it
/// needs, whether on its lesser axis reading, and the overhang there.
const Miss = struct { need: i64, on_lesser: bool, limit: Dbu };

/// Every edge of a merged layer, found by place: a rail merged across a
/// block has thousands, and a cut on it needs the few beside the cut.
const Boundary = struct {
    edges: std.ArrayList(Seg) = .empty,
    /// Figure `f`'s are `edges[start[f]..start[f + 1]]`.
    start: std.ArrayList(u32) = .empty,
    /// Each edge's box grown by one unit, labelled with its row, since only
    /// boxes sharing area are found.
    places: SortedRects = .{},
    /// The answer of the last `near`.
    found: std.ArrayList(Seg) = .empty,

    fn deinit(b: *Boundary, gpa: Allocator) void {
        b.edges.deinit(gpa);
        b.start.deinit(gpa);
        b.places.deinit(gpa);
        b.found.deinit(gpa);
    }

    fn build(b: *Boundary, gpa: Allocator, merged: *const ValidatedLayer) Allocator.Error!void {
        try b.start.append(gpa, 0);
        for (0..merged.len()) |f| {
            var it = geom.width.polyEdges(merged.get(@intCast(f)));
            while (it.next()) |e| try b.edges.append(gpa, e);
            try b.start.append(gpa, @intCast(b.edges.items.len));
        }
        const boxes = try gpa.alloc(Bbox, b.edges.items.len);
        defer gpa.free(boxes);
        const labels = try gpa.alloc(u32, boxes.len);
        defer gpa.free(labels);
        for (boxes, labels, b.edges.items, 0..) |*box, *label, e, i| {
            box.* = grownBy(rects.segBbox(e), 1);
            label.* = @intCast(i);
        }
        try b.places.build(gpa, boxes, labels);
    }

    /// Figure `f`'s edges, among them every one at most `reach` from `box`;
    /// the slice lives until the next call.
    fn near(b: *Boundary, gpa: Allocator, f: u32, box: Bbox, reach: Dbu) Allocator.Error![]const Seg {
        std.debug.assert(reach >= 0);
        b.found.clearRetainingCapacity();
        var hits = b.places.overlapping(grownBy(box, reach));
        while (hits.next()) |hit| {
            if (hit.label < b.start.items[f] or hit.label >= b.start.items[f + 1]) continue;
            try b.found.append(gpa, b.edges.items[hit.label]);
        }
        return b.found.items;
    }
};

/// Per inner polygon on its best host; `examined` counts the held ones.
/// `any`, overhang pairs `(a, b)` with `a <= b` (`.opposite` only): a
/// polygon passes when its lesser axis reading reaches `a` and its greater
/// `b` for one pair; the best host misses its nearest pair by least. A
/// slanted layer under `any` is refused.
pub fn enclosure(c: *const Ctx, outer: LayerId, inner_layer: LayerId, limit: Dbu, wire: rows.WireBand, mode: Mode, any: []const [2]Dbu) Error!Verdict {
    std.debug.assert(any.len == 0 or mode == .opposite);
    for (any) |k| std.debug.assert(0 <= k[0] and k[0] <= k[1]);
    const gpa = c.gpa;
    const s = c.s;
    {
        const hosts_any = try s.p.validated.getAny(gpa, c.store, outer) orelse return report.refused;
        const drawn_any = try s.p.validated.getAny(gpa, c.store, inner_layer) orelse return report.refused;
        if (!(hosts_any.isRectilinear() and drawn_any.isRectilinear())) {
            if (any.len > 0) return report.refused;
            return octilinear.enclosureOctilinear(c, outer, inner_layer, limit, wire, mode);
        }
    }
    var redundant: std.ArrayList(bool) = .empty;
    defer redundant.deinit(gpa);
    if (wire.extra_cut) |extra| if (!try redundantCutsInto(c, inner_layer, outer, extra, &redundant)) return report.refused;
    const hosts = try s.p.validated.get(gpa, c.store, outer) orelse return report.refused;
    const drawn = try s.p.validated.get(gpa, c.store, inner_layer) orelse return report.refused;
    try s.p.index_b.build(gpa, c.store, outer);
    try geom.index.crossLayerPairsInto(gpa, c.store, inner_layer, &s.p.index_b, 0, &s.p.pairs);
    const host_rects = &s.rects_b;
    try host_rects.build(gpa, c.store, outer, hosts);
    const host_first = c.store.polysOnLayer(outer).start;
    const merged = &s.p.layer_out;
    try geom.derive.mergeInto(gpa, hosts, merged);
    // The parts of the outer layer at least `from` and `below` wide.
    var from: SortedRects = .{};
    defer from.deinit(gpa);
    var below: SortedRects = .{};
    defer below.deinit(gpa);
    const has_from = try widePart(gpa, hosts, if (wire.from > 0) wire.from else null, &from);
    const has_below = try widePart(gpa, hosts, wire.below, &below);
    const inner_rects = &s.p.rects_a;
    try inner_rects.build(gpa, c.store, inner_layer, drawn);
    const inner_boxes = drawn.bboxes();
    try geom.rects.decomposeInto(gpa, merged, &s.rects, &s.rect_start);
    // Each drawn host polygon lies in exactly one merged figure.
    var by_figure: SortedRects = .{};
    defer by_figure.deinit(gpa);
    {
        const labels = try gpa.alloc(u32, s.rects.items.len);
        defer gpa.free(labels);
        for (0..merged.len()) |f| @memset(labels[s.rect_start.items[f]..s.rect_start.items[f + 1]], @intCast(f));
        try by_figure.build(gpa, s.rects.items, labels);
    }
    const figure_of = try gpa.alloc(?u32, host_rects.len());
    defer gpa.free(figure_of);
    for (figure_of, 0..) |*f, h| {
        f.* = null;
        const mine = host_rects.of(@intCast(h));
        if (mine.len == 0) continue;
        var hits = by_figure.overlapping(mine[0]);
        if (hits.next()) |hit| f.* = hit.label;
    }
    var boundary: Boundary = .{};
    defer boundary.deinit(gpa);
    try boundary.build(gpa, merged);
    // The furthest any reading is held to.
    var reach = limit;
    for (any) |k| reach = @max(reach, k[1]);
    var examined: u64 = 0;
    var under: std.ArrayList(u32) = .empty;
    defer under.deinit(gpa);
    polys: for (0..inner_rects.len()) |poly| {
        const inner = inner_rects.row.items[poly];
        const inner_box = inner_boxes[poly];
        const mine = inner_rects.of(@intCast(poly));
        const area = geom.rects.coveredArea(mine);
        if (has_from and !covers(&from, mine, area)) continue;
        if (has_below and covers(&below, mine, area)) continue;
        if (wire.extra_cut) |extra| if (redundant.items[poly] != extra.only) continue;
        if (wire.length[0] != null or wire.length[1] != null) {
            under.clearRetainingCapacity();
            var hits = by_figure.overlapping(inner_box);
            while (hits.next()) |h| if (std.mem.indexOfScalar(u32, under.items, h.label) == null) try under.append(gpa, h.label);
            var overhang: i64 = 0;
            for (under.items) |f| overhang = @max(overhang, try overhangLength(gpa, figureRects(s, f), inner_box));
            if (wire.length[0]) |least| if (overhang < least) continue;
            if (wire.length[1]) |short| if (overhang >= short) continue;
        }
        examined += 1;
        // Best host; a tie goes to the lowest row.
        var best: i64 = unhosted;
        var best_row: u32 = std.math.maxInt(u32);
        var best_at: ?geom.Point = null;
        var best_axes: [2]strips.Reading = @splat(.{ .value = 0, .at = null });
        const lo = std.sort.lowerBound(geom.index.Pair, s.p.pairs.items, inner, pairA);
        const hi = std.sort.upperBound(geom.index.Pair, s.p.pairs.items, inner, pairA);
        for (s.p.pairs.items[lo..hi]) |pair| {
            const h = host_rects.poly_of_row.items[@backingInt(pair.b) - host_first];
            const figure = figure_of[h] orelse continue;
            const host = @backingInt(host_rects.row.items[h]);
            var covered: DbuArea = 0;
            for (mine) |box| {
                var hits = by_figure.overlapping(box);
                while (hits.next()) |hit| if (hit.label == figure) {
                    covered += hit.clip.area();
                };
            }
            if (covered != area) continue;
            // Merged figures are disjoint, so this is the only one covering
            // the polygon, and enough from it is enough.
            const near: strips.Host = .{ .near = try boundary.near(gpa, figure, inner_box, reach) };
            if (holds(drawn.get(@intCast(poly)), mine, near, limit, mode, any)) continue :polys;
            const host_figure: strips.Host = .{ .whole = merged.get(figure) };
            var axes: [2]strips.Reading = undefined;
            const reading = if (any.len == 0) strips.enclosureOf(drawn.get(@intCast(poly)), mine, host_figure, mode) else blk: {
                axes = strips.axes(drawn.get(@intCast(poly)), host_figure);
                break :blk strips.Reading{ .value = -shortfall(any, axes[0].value, axes[1].value).need, .at = null };
            };
            // A full-width reading is a maximum: the best host has the least.
            const score = if (mode == .full_width) -reading.value else reading.value;
            if (score > best or (score == best and host < best_row)) {
                best = score;
                best_row = host;
                best_at = reading.at;
                if (any.len > 0) best_axes = axes;
            }
        }
        const hosted = best > unhosted;
        const host_id: PolyId = @fromBackingInt(best_row);
        if (mode == .full_width) {
            // An unhosted inner is `must_be_inside`'s; a host spanned is met.
            if (!hosted or best == 0) continue;
            try c.push(.{ .rule = c.rule, .layer = inner_layer, .severity = .@"error", .at = best_at orelse rects.centre(inner_box), .measured = .length(@min(-best, geom.max_abs_dbu)), .limit = .length(0), .shape_a = inner, .shape_b = host_id });
            continue;
        }
        if (any.len > 0) {
            const x = best_axes[0];
            const y = best_axes[1];
            const miss = shortfall(any, x.value, y.value);
            if (miss.need <= 0) continue;
            const lesser = if (x.value <= y.value) x else y;
            const greater = if (x.value <= y.value) y else x;
            const read = if (miss.on_lesser) lesser else greater;
            const at = if (hosted and read.at != null) read.at.? else rects.centre(inner_box);
            try c.push(.{ .rule = c.rule, .layer = inner_layer, .severity = .@"error", .at = at, .measured = .length(std.math.clamp(read.value, 0, geom.max_abs_dbu)), .limit = .length(miss.limit), .shape_a = inner, .shape_b = if (hosted) host_id else report.no_shape });
            continue;
        }
        const measured: Measurement = .length(std.math.clamp(best, 0, geom.max_abs_dbu));
        if (!measured.violates(.length(limit), .minimum)) continue;
        const at = if (hosted and best_at != null) best_at.? else rects.centre(inner_box);
        try c.push(.{ .rule = c.rule, .layer = inner_layer, .severity = .@"error", .at = at, .measured = measured, .limit = .length(limit), .shape_a = inner, .shape_b = if (hosted) host_id else report.no_shape });
    }
    return scratch.ran(examined);
}

/// The part of `drawn` at least `width` wide, indexed into `out`; false
/// (and `out` untouched) for no width.
pub fn widePart(gpa: Allocator, drawn: *const ValidatedLayer, width: ?Dbu, out: *SortedRects) Error!bool {
    const w = width orelse return false;
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    try scratch.wideRectsInto(gpa, drawn, w, &boxes);
    const zeros = try gpa.alloc(u32, boxes.items.len);
    defer gpa.free(zeros);
    @memset(zeros, 0);
    try out.build(gpa, boxes.items, zeros);
    return true;
}

/// Whether `part` covers all `area` of `boxes`.
pub fn covers(part: *const SortedRects, boxes: []const Bbox, area: DbuArea) bool {
    var covered: DbuArea = 0;
    for (boxes) |box| {
        var hits = part.overlapping(box);
        while (hits.next()) |h| covered += h.clip.area();
    }
    return covered == area;
}

// ---- private ----

fn grownBy(b: Bbox, by: Dbu) Bbox {
    return .{ .xlo = b.xlo - by, .ylo = b.ylo - by, .xhi = b.xhi + by, .yhi = b.yhi + by };
}

/// Whether a covered inner polygon has what the rule asks of `host`.
fn holds(inner: geom.Polygon, mine: []const Bbox, host: strips.Host, limit: Dbu, mode: Mode, any: []const [2]Dbu) bool {
    if (any.len > 0) {
        const axes = strips.axes(inner, host);
        return shortfall(any, axes[0].value, axes[1].value).need <= 0;
    }
    const value = strips.enclosureOf(inner, mine, host, mode).value;
    return if (mode == .full_width) value == 0 else value >= limit;
}

fn pairA(want: PolyId, p: geom.index.Pair) std.math.Order {
    return std.math.order(@backingInt(want), @backingInt(p.a));
}

/// The overhang pair of `any` that axis readings `x` and `y` miss by least
/// (the first on a tie): how much more either needs (at most 0 when the
/// pair holds), whether the lesser reading is the short one, and the
/// overhang it is short of.
fn shortfall(any: []const [2]Dbu, x: Dbu, y: Dbu) Miss {
    std.debug.assert(any.len > 0);
    const lo = @min(x, y);
    const hi = @max(x, y);
    var best: ?Miss = null;
    for (any) |k| {
        const need = @max(k[0] - lo, k[1] - hi);
        if (best != null and need >= best.?.need) continue;
        best = .{ .need = need, .on_lesser = lo < k[0], .limit = if (lo < k[0]) k[0] else k[1] };
    }
    return best.?;
}

fn figureRects(s: *const scratch.Scratch, f: u32) []const Bbox {
    return s.rects.items[s.rect_start.items[f]..s.rect_start.items[f + 1]];
}

/// `EXCEPTEXTRACUT` (DRC-043): per polygon of the validated `inner` layer,
/// whether another lies on the same merged figure of `outer` and of
/// `extra.other` (the lowest figure its box overlaps) at most `within` from
/// it, box to box, into `out`. False when a layer does not validate.
fn redundantCutsInto(c: *const Ctx, inner: LayerId, outer: LayerId, extra: rows.ExtraCut, out: *std.ArrayList(bool)) Error!bool {
    const gpa = c.gpa;
    var on: [2]SortedRects = .{ .{}, .{} };
    defer for (&on) |*o| o.deinit(gpa);
    for ([2]LayerId{ outer, extra.other }, &on) |metal, *o| {
        var figures: ValidatedLayer = .empty;
        defer figures.deinit(gpa);
        if (!try proximity_inside.mergedInto(gpa, c.store, metal, &c.s.p, &figures)) return false;
        try rects.figureRectsInto(gpa, &figures, o);
    }
    const boxes = (try c.s.p.validated.get(gpa, c.store, inner) orelse return false).bboxes();
    const key = try gpa.alloc(?[2]u32, boxes.len);
    defer gpa.free(key);
    for (key, boxes) |*k, b| {
        const first = lowest(&on[0], b);
        const second = lowest(&on[1], b);
        k.* = if (first != null and second != null) .{ first.?, second.? } else null;
    }
    var near: SortedRects = .{};
    defer near.deinit(gpa);
    const ids = try gpa.alloc(u32, boxes.len);
    defer gpa.free(ids);
    for (ids, 0..) |*id, i| id.* = @intCast(i);
    try near.build(gpa, boxes, ids);
    const reach = geom.mulWide(extra.within, extra.within);
    // A box grown one past `within` overlaps, with positive area, every box
    // at most `within` from it.
    const grow = extra.within + 1;
    try out.resize(gpa, boxes.len);
    for (out.items, boxes, key, 0..) |*o, b, k, i| {
        o.* = false;
        const mine = k orelse continue;
        var hits = near.overlapping(.{ .xlo = b.xlo - grow, .ylo = b.ylo - grow, .xhi = b.xhi + grow, .yhi = b.yhi + grow });
        while (hits.next()) |h| {
            if (h.label == i) continue;
            const theirs = key[h.label] orelse continue;
            if (theirs[0] == mine[0] and theirs[1] == mine[1] and rects.bboxGap2(b, boxes[h.label]) <= reach) {
                o.* = true;
                break;
            }
        }
    }
    return true;
}

/// The lowest figure label whose rectangle overlaps `b` with positive area.
fn lowest(on: *const SortedRects, b: Bbox) ?u32 {
    var least: ?u32 = null;
    var hits = on.overlapping(b);
    while (hits.next()) |h| least = if (least) |l| @min(l, h.label) else h.label;
    return least;
}

/// LEF `ENCLOSURE ... LENGTH`'s overhang length of box `b` on a figure's
/// rectangles: the longer of the runs of material along the horizontal and
/// vertical line through `b`'s centre, each the run containing the centre,
/// ends included; 0 when the centre is on no rectangle.
// ponytail: scans the host figure's rectangles per cut; index the runs if a
// plate holds many cuts under a `length:` rule.
fn overhangLength(gpa: Allocator, boxes: []const Bbox, b: Bbox) Allocator.Error!i64 {
    // Twice the coordinates, so a half-unit centre is whole.
    const cx = b.xlo + b.xhi;
    const cy = b.ylo + b.yhi;
    var across: std.ArrayList([2]i64) = .empty;
    defer across.deinit(gpa);
    var up: std.ArrayList([2]i64) = .empty;
    defer up.deinit(gpa);
    for (boxes) |r| {
        if (2 * r.ylo <= cy and cy <= 2 * r.yhi) try across.append(gpa, .{ 2 * r.xlo, 2 * r.xhi });
        if (2 * r.xlo <= cx and cx <= 2 * r.xhi) try up.append(gpa, .{ 2 * r.ylo, 2 * r.yhi });
    }
    return @max(runThrough(across.items, cx), runThrough(up.items, cy));
}

/// The merged run of `spans` containing `at`, halved; 0 for none.
fn runThrough(spans: [][2]i64, at: i64) i64 {
    std.mem.sortUnstable([2]i64, spans, {}, struct {
        fn less(_: void, x: [2]i64, y: [2]i64) bool {
            return x[0] < y[0] or (x[0] == y[0] and x[1] < y[1]);
        }
    }.less);
    var cur: ?[2]i64 = null;
    for (spans) |s| {
        if (cur) |*cc| {
            if (s[0] <= cc[1]) {
                cc[1] = @max(cc[1], s[1]);
                continue;
            }
            if (cc[0] <= at and at <= cc[1]) break;
        }
        cur = s;
    }
    const run = cur orelse return 0;
    return if (run[0] <= at and at <= run[1]) @divTrunc(run[1] - run[0], 2) else 0;
}

// ---- tests ----

test "a cut on a long rail reads the edges beside it, all of them" {
    // Oracle: the scan of every edge of the figure, by distance; and a count
    // that does not follow the rail's length: a cut at a tooth's foot has at
    // most its tooth's, its two notches' and the rail's edges in reach.
    const gpa = std.testing.allocator;
    for ([_]u32{ 4, 400 }) |teeth| {
        var boxes: std.ArrayList(Bbox) = .empty;
        defer boxes.deinit(gpa);
        try boxes.append(gpa, .{ .xlo = 0, .ylo = 0, .xhi = 100 * @as(Dbu, teeth), .yhi = 50 });
        for (0..teeth) |t| {
            const x = 100 * @as(Dbu, @intCast(t));
            try boxes.append(gpa, .{ .xlo = x, .ylo = 50, .xhi = x + 60, .yhi = 90 });
        }
        var drawn: ValidatedLayer = .empty;
        defer drawn.deinit(gpa);
        try geom.derive.boxesInto(gpa, boxes.items, &drawn);
        var rail: ValidatedLayer = .empty;
        defer rail.deinit(gpa);
        try geom.derive.mergeInto(gpa, &drawn, &rail);
        try std.testing.expectEqual(@as(u32, 1), rail.len());
        var b: Boundary = .{};
        defer b.deinit(gpa);
        try b.build(gpa, &rail);
        for ([_]Dbu{ 0, 15, 16, 40 }) |reach| {
            const cut: Bbox = .{ .xlo = 215, .ylo = 20, .xhi = 235, .yhi = 40 };
            const near = try b.near(gpa, 0, cut, reach);
            try std.testing.expect(near.len <= 12);
            for (b.edges.items) |e| {
                if (rects.bboxGap2(cut, rects.segBbox(e)) > geom.mulWide(reach, reach)) continue;
                for (near) |n| {
                    if (std.meta.eql(n, e)) break;
                } else return error.TestMissedEdge;
            }
        }
    }
}
