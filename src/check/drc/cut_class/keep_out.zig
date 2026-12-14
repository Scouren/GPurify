//! LEF58 `KEEPOUTZONE`: another cut inside the zones round a cut of one
//! class. In: one cut layer and the row's class and zones. Out: one finding
//! per cut of the class and cut in its zones, measuring that cut's area
//! inside them. Ported from crates/check/src/drc/rules/via.rs
//! (`keep_out_zone`, `of_class`); the `EXTENSION` form (one zone) and the
//! square classes are GPurify's own (DRC-126).
//!
//! Contents:
//! - `pub fn keepOutZone(c: *const Ctx, r: KeepOutZone) Error!Verdict`

const std = @import("std");
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Verdict = report.Verdict;
const rects = @import("../../rects.zig");
const SortedRects = rects.SortedRects;
const rows = @import("../rows.zig");
const scratch = @import("../scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;

/// A cut seen inside a keep-out zone: the cut, the part of it inside, and
/// which zone (0 the side zone, 1 the end zone).
const Hit = struct { other: u32, part: Bbox, zone: u8 };

/// LEF58 `KEEPOUTZONE` as OpenROAD's detailed router checks it
/// (`checKeepOutZone_main`): round each cut of `class`, a side zone (the
/// cut lengthened by `side[1]` at each end, widened by `side[0]` each side)
/// and, in the `ENDEXTENSION` form, an end zone (lengthened by `end[0]`,
/// widened by `end[1]`); every other cut, of class `to` when given,
/// overlapping a zone with a positive area is a finding measuring its area
/// inside the zones, at the centre of that area's box. A square class
/// grows its zones alike both ways (validate.zig), so either reading of
/// its long axis gives the same zones. Refused on a layer that is not
/// rectilinear. `examined` counts the class's cuts.
pub fn keepOutZone(c: *const Ctx, r: rows.KeepOutZone) Error!Verdict {
    const gpa = c.gpa;
    const store = c.store;
    if (try c.s.p.validated.get(gpa, store, r.layer) == null) return report.refused;
    const cuts = store.polysOnLayer(r.layer);
    var boxes: std.ArrayList(Bbox) = .empty;
    defer boxes.deinit(gpa);
    var labels: std.ArrayList(u32) = .empty;
    defer labels.deinit(gpa);
    for (cuts.start..cuts.end) |row| {
        const b = store.polyBbox(@fromBackingInt(@as(u32, @intCast(row))));
        if (r.to) |to| if (!ofClass(b, to)) continue;
        try boxes.append(gpa, b);
        try labels.append(gpa, @intCast(row));
    }
    var others: SortedRects = .{};
    defer others.deinit(gpa);
    try others.build(gpa, boxes.items, labels.items);
    var hits: std.ArrayList(Hit) = .empty;
    defer hits.deinit(gpa);
    var examined: u64 = 0;
    for (cuts.start..cuts.end) |row| {
        const cut: PolyId = @fromBackingInt(@as(u32, @intCast(row)));
        const b = store.polyBbox(cut);
        if (!ofClass(b, r.class)) continue;
        examined += 1;
        hits.clearRetainingCapacity();
        const end = r.end orelse .{ 0, 0 };
        const zones = [2]Bbox{ zone(b, r.side[1], r.side[0]), zone(b, end[0], end[1]) };
        const zone_count: u8 = if (r.end == null) 1 else 2;
        for (zones[0..zone_count], 0..) |z, k| {
            var it = others.overlapping(z);
            while (it.next()) |h| if (h.label != row) try hits.append(gpa, .{ .other = h.label, .part = h.clip, .zone = @intCast(k) });
        }
        std.mem.sortUnstable(Hit, hits.items, {}, struct {
            fn less(_: void, p: Hit, q: Hit) bool {
                return p.other < q.other or (p.other == q.other and p.zone < q.zone);
            }
        }.less);
        var at: usize = 0;
        while (at < hits.items.len) {
            var stop = at + 1;
            while (stop < hits.items.len and hits.items[stop].other == hits.items[at].other) stop += 1;
            const group = hits.items[at..stop];
            assert(group.len <= zone_count);
            at = stop;
            // Inside one zone, or inside both less what the two share.
            var sum: DbuArea = 0;
            var bounds = Bbox.empty;
            for (group) |h| {
                sum += h.part.area();
                bounds = bounds.merge(h.part);
            }
            if (group.len == 2) if (group[0].part.intersection(group[1].part)) |shared| {
                sum -= shared.area();
            };
            try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = rects.centre(bounds), .measured = .area(sum), .limit = .area(0), .shape_a = cut, .shape_b = @fromBackingInt(group[0].other) });
        }
    }
    return scratch.ran(examined);
}

// ---- private ----

/// Whether `b` is a cut of the class `(short, long)`, either way round.
fn ofClass(b: Bbox, class: rows.Pair) bool {
    return @min(b.width(), b.height()) == class[0] and @max(b.width(), b.height()) == class[1];
}

/// `b` grown by `along` on its long axis and `across` on its short one (on
/// a square, `along` vertically).
fn zone(b: Bbox, along: Dbu, across: Dbu) Bbox {
    const along_x = b.width() > b.height();
    const dx = if (along_x) along else across;
    const dy = if (along_x) across else along;
    return .{ .xlo = clamped(b.xlo - dx), .ylo = clamped(b.ylo - dy), .xhi = clamped(b.xhi + dx), .yhi = clamped(b.yhi + dy) };
}

fn clamped(v: i64) Dbu {
    return std.math.clamp(v, -geom.max_abs_dbu, geom.max_abs_dbu);
}
