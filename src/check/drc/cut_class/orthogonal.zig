//! LEF `SPACINGTABLE ORTHOGONAL` on a cut layer: a third cut too close,
//! across, to the run between two cuts close together. In: one cut layer
//! and the row's `WITHIN`/`SPACING` rows. Out: one finding per such pair
//! and third cut. GPurify's own (DRC-063): no Rust counterpart.
//!
//! Contents:
//! - `pub fn orthogonal(c: *const Ctx, r: CutOrthogonalSpacing) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const SortedRects = rects.SortedRects;
const proximity = @import("../../proximity/root.zig");
const distance = proximity.distance;
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// LEF 5.8 `SPACINGTABLE ORTHOGONAL {WITHIN cutWithin SPACING
/// orthoSpacing}...`, as OpenROAD's detailed router checks it: two cuts
/// apart along one axis by a gap under a row's `within`, their projections
/// across it overlapping (a positive run), span a region (the gap, over
/// the run). Any other cut whose projection along that axis meets the
/// region's (touching counts) must be at least the row's spacing from it
/// across; the pair takes the largest spacing of the rows its gap is
/// under. One finding per pair and third cut, measuring the gap across,
/// at the middle of the space between them. Refused on a layer that is not
/// rectilinear. `examined` counts the pairs that span a region.
pub fn orthogonal(c: *const Ctx, r: rows.CutOrthogonalSpacing) Error!Verdict {
    const gpa = c.gpa;
    const store = c.store;
    const p = &c.s.p;
    if (try p.validated.get(gpa, store, r.layer) == null) return report.refused;
    const reach = r.rows[0].?[0];
    try p.index_a.build(gpa, store, r.layer);
    try geom.index.candidatePairsInto(gpa, store, &p.index_a, reach, &p.pairs);
    try distance.pairDistancesInto(gpa, p.device, p.resident, store, p.pairs.items, reach, &p.dists);
    const cuts = store.polysOnLayer(r.layer);
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    var labels: std.ArrayList(u32) = .empty;
    defer labels.deinit(gpa);
    for (cuts.start..cuts.end) |row| {
        try boxes.append(gpa, store.polyBbox(@fromBackingInt(@as(u32, @intCast(row)))));
        try labels.append(gpa, @intCast(row));
    }
    var all: SortedRects = .{};
    defer all.deinit(gpa);
    try all.build(gpa, boxes.items, labels.items);
    var examined: u64 = 0;
    for (p.pairs.items) |pair| {
        const a = store.polyBbox(pair.a);
        const b = store.polyBbox(pair.b);
        const ov_x = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
        const ov_y = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
        // Apart along exactly one axis, overlapping across it.
        const along_x = ov_x < 0 and ov_y > 0;
        if (!along_x and !(ov_y < 0 and ov_x > 0)) continue;
        const gap = -@min(ov_x, ov_y);
        const space = spaceFor(r.rows, gap) orelse continue;
        examined += 1;
        // The region between them, the gap along, the run across.
        const region: Bbox = .{ .xlo = if (along_x) @min(a.xhi, b.xhi) else @max(a.xlo, b.xlo), .xhi = if (along_x) @max(a.xlo, b.xlo) else @min(a.xhi, b.xhi), .ylo = if (along_x) @max(a.ylo, b.ylo) else @min(a.yhi, b.yhi), .yhi = if (along_x) @min(a.yhi, b.yhi) else @max(a.ylo, b.ylo) };
        assert(region.xlo < region.xhi and region.ylo < region.yhi);
        // Positive overlap with this box: meeting the region along, closer
        // than `space` across.
        const query: Bbox = if (along_x)
            .{ .xlo = region.xlo - 1, .xhi = region.xhi + 1, .ylo = region.ylo - space, .yhi = region.yhi + space }
        else
            .{ .xlo = region.xlo - space, .xhi = region.xhi + space, .ylo = region.ylo - 1, .yhi = region.yhi + 1 };
        var hits = all.overlapping(query);
        while (hits.next()) |h| {
            const third: PolyId = @fromBackingInt(h.label);
            if (third == pair.a or third == pair.b) continue;
            const t = store.polyBbox(third);
            // The span along, and the gap across (0 when they overlap).
            const lo_along, const hi_along, const lo_across, const hi_across = if (along_x)
                .{ @max(t.xlo, region.xlo), @min(t.xhi, region.xhi), @min(t.yhi, region.yhi), @max(t.ylo, region.ylo) }
            else
                .{ @max(t.ylo, region.ylo), @min(t.yhi, region.yhi), @min(t.xhi, region.xhi), @max(t.xlo, region.xlo) };
            const across = @max(0, hi_across - lo_across);
            assert(across < space and lo_along <= hi_along);
            const mid_along = @divFloor(lo_along + hi_along, 2);
            const mid_across = @divFloor(lo_across + hi_across, 2);
            const at: geom.Point = if (along_x) .{ .x = mid_along, .y = mid_across } else .{ .x = mid_across, .y = mid_along };
            try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = at, .measured = .length(across), .limit = .length(space), .shape_a = third, .shape_b = pair.a });
        }
    }
    return scratch.ran(examined);
}

// ---- private ----

/// The largest spacing among the rows whose `within` exceeds `gap`, null
/// for none.
fn spaceFor(table: [4]?rows.Pair, gap: Dbu) ?Dbu {
    var need: ?Dbu = null;
    for (table) |maybe| if (maybe) |row| {
        if (gap < row[0]) need = @max(need orelse 0, row[1]);
    };
    return need;
}
