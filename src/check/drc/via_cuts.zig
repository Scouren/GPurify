//! Via family, cuts as a population counted on geometry (not nets). In: one
//! cut layer (not validated) and its candidate pairs with exact boundary
//! distances (or box centres). Out: lonely or under-served cuts, too-close
//! pairs inside an array or around a crowded cut. Ported from
//! crates/check/src/drc/rules/via.rs (`max_cut_spacing`, `redundant_via`,
//! `via_array_spacing`, `cut_spacing`, `measured_pairs`, `isqrt_up`,
//! `centres_dist2_x4`, `centres_mid`); the cut-class kinds are
//! cut_class/root.zig's.
//!
//! Contents:
//! - `pub fn maxCutSpacing(c: *const Ctx, r: MaxCutSpacing) Error!Verdict`
//! - `pub fn redundantVia(c: *const Ctx, r: RedundantVia) Error!Verdict`
//! - `pub fn viaArraySpacing(c: *const Ctx, r: ViaArraySpacing) Error!Verdict`
//! - `pub fn cutSpacing(c: *const Ctx, r: CutSpacing) Error!Verdict`
//! - `pub fn centresDist2x4(a: Bbox, b: Bbox) DbuArea`, `pub fn centresMid(a: Bbox, b: Bbox) Point`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const Point = geom.Point;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const report = @import("../report.zig");
const Verdict = report.Verdict;
const rects = @import("../rects.zig");
const SortedRects = rects.SortedRects;
const proximity = @import("../proximity/root.zig");
const distance = @import("../proximity/root.zig").distance;
const rows = @import("rows.zig");
const spacing_net = @import("spacing/net.zig");
const scratch = @import("scratch.zig");
const Ctx = scratch.Ctx;
const Error = scratch.Error;
const ran = scratch.ran;

/// `EXCEPTSAMEPGNET`'s test on a pair of cuts: both on one power or
/// ground net (`net`, one per cut from row `first`, `no_net` for a cut on
/// none). Empty `net`: never.
const SamePg = struct {
    net: []const u32,
    first: u32,

    fn holds(s: SamePg, pair: geom.index.Pair) bool {
        if (s.net.len == 0) return false;
        const a = s.net[@backingInt(pair.a) - s.first];
        return a != proximity.no_net and a == s.net[@backingInt(pair.b) - s.first];
    }
};

/// A cut's box centre, doubled so a half-unit centre stays whole.
const Centre = struct { x: i64, y: i64, b: Bbox };

/// `LEF58_MAXSPACING` as OpenROAD reads it (DRC-034): every cut needs
/// another (of `others`, or of `cut` when null, with a different box) whose
/// box centre is at most `limit` from its own. One violation per lonely
/// cut, at its centre. `examined` counts cuts.
pub fn maxCutSpacing(c: *const Ctx, r: rows.MaxCutSpacing) Error!Verdict {
    const gpa = c.gpa;
    const store = c.store;
    const from_rows = store.polysOnLayer(r.others orelse r.cut);
    const near = try gpa.alloc(Centre, from_rows.len());
    defer gpa.free(near);
    for (near, from_rows.start..) |*n, row| n.* = doubled(store.polyBbox(@fromBackingInt(@as(u32, @intCast(row)))));
    std.mem.sortUnstable(Centre, near, {}, struct {
        fn less(_: void, p: Centre, q: Centre) bool {
            return p.x < q.x or (p.x == q.x and p.y < q.y);
        }
    }.less);
    const reach: i128 = 2 * @as(i128, r.limit);
    const cuts = store.polysOnLayer(r.cut);
    for (cuts.start..cuts.end) |row_| {
        const row: PolyId = @fromBackingInt(@as(u32, @intCast(row_)));
        const own = doubled(store.polyBbox(row));
        // ponytail: a scan of the centres within `limit` along x; quadratic
        // only where many cuts share one column.
        var lo: usize = 0;
        var hi: usize = near.len;
        while (lo < hi) {
            const m = lo + (hi - lo) / 2;
            if (@as(i128, near[m].x) < @as(i128, own.x) - reach) lo = m + 1 else hi = m;
        }
        var close = false;
        for (near[lo..]) |n| {
            if (@as(i128, n.x) > @as(i128, own.x) + reach) break;
            if (!std.meta.eql(n.b, own.b) and dist2(n, own) <= reach * reach) {
                close = true;
                break;
            }
        }
        if (close) continue;
        var nearest: ?i128 = null;
        for (near) |n| if (!std.meta.eql(n.b, own.b)) {
            const d2 = dist2(n, own);
            nearest = if (nearest) |m| @min(m, d2) else d2;
        };
        // The doubled distance halved, rounded up.
        const measured: report.Measurement, const limit: report.Measurement = if (nearest) |d2|
            .{ .length(@intCast(@divTrunc(isqrtUp(d2) + 1, 2))), .length(r.limit) }
        else
            .{ .count(0), .count(1) };
        try c.push(.{ .rule = c.rule, .layer = r.cut, .severity = .@"error", .at = rects.centre(own.b), .measured = measured, .limit = limit, .shape_a = row, .shape_b = report.no_shape });
    }
    return ran(cuts.len());
}

/// Every cut needs `min_count` cuts (itself included) within `within`,
/// nearest point to nearest point. One violation per under-served cut, at
/// its centre. `examined` counts cuts.
pub fn redundantVia(c: *const Ctx, r: rows.RedundantVia) Error!Verdict {
    const s = c.s;
    const cuts = c.store.polysOnLayer(r.layer);
    try measuredPairs(c, r.layer, r.within);
    const within2 = geom.mulWide(r.within, r.within);
    const neighbours = try counters(c, cuts.len());
    for (s.p.pairs.items, s.p.dists.items) |p, d2| if (d2 <= within2) {
        neighbours[@backingInt(p.a) - cuts.start] += 1;
        neighbours[@backingInt(p.b) - cuts.start] += 1;
    };
    for (neighbours, cuts.start..) |n, row_| {
        const count = n + 1;
        if (count >= r.min_count) continue;
        const row: PolyId = @fromBackingInt(@as(u32, @intCast(row_)));
        try c.finding(r.layer, rects.centre(c.store.polyBbox(row)), .count(count), .count(r.min_count), row);
    }
    return ran(cuts.len());
}

/// Clusters (components of "within `limit`") larger than the threshold are
/// arrays; every pair inside one is held to `limit`. One violation per
/// offending pair, marked as the spacing family marks. `examined` counts
/// pairs inside a qualifying cluster.
pub fn viaArraySpacing(c: *const Ctx, r: rows.ViaArraySpacing) Error!Verdict {
    const gpa = c.gpa;
    const p = &c.s.p;
    const cuts = c.store.polysOnLayer(r.layer);
    try measuredPairs(c, r.layer, r.limit);
    const limit2 = geom.mulWide(r.limit, r.limit);
    try proximity.labelPairsInto(gpa, cuts.start, cuts.len(), p.pairs.items, p.dists.items, limit2 + 1, &p.edges, &p.labels);
    // Cluster populations, keyed by the label (the least member offset).
    const population = try counters(c, cuts.len());
    for (p.labels.items) |l| population[l] += 1;
    var examined: u64 = 0;
    for (p.pairs.items, p.dists.items) |pair, d2| {
        const la = p.labels.items[@backingInt(pair.a) - cuts.start];
        const lb = p.labels.items[@backingInt(pair.b) - cuts.start];
        // Strictly larger: at the threshold is not yet an array.
        if (la != lb or population[la] <= r.array_threshold) continue;
        examined += 1;
        if (d2 >= limit2) continue;
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = try proximity.wholeAt(gpa, c.store, pair.a, pair.b, d2), .measured = .length(geom.ops.isqrt(d2)), .limit = .length(r.limit), .shape_a = pair.a, .shape_b = pair.b });
    }
    return ran(examined);
}

/// LEF cut spacing (`CENTERTOCENTER`, `ADJACENTCUTS n WITHIN w
/// [EXCEPTSAMEPGNET]`): every pair closer than `limit` where either cut has
/// at least `adjacent` other cuts strictly closer than `within` (every cut
/// when `adjacent` is 0). Distances are centre to centre with `center`,
/// else boundary to boundary with nested cuts at 0. With `except_pg`, two
/// cuts on one net of that layer (its power and ground metal; a cut takes
/// the lowest net of its shapes the cut's box shares area with) are no
/// pair: neither counts the other nor is the pair held. Refused without
/// nets, or when a shape of that layer is on no net. One violation per
/// offending pair. `examined` counts the cuts held.
pub fn cutSpacing(c: *const Ctx, r: rows.CutSpacing) Error!Verdict {
    const gpa = c.gpa;
    const store = c.store;
    const p = &c.s.p;
    const cuts = store.polysOnLayer(r.layer);
    var pg: std.ArrayList(u32) = .empty;
    defer pg.deinit(gpa);
    if (r.except_pg) |layer| {
        const poly_net = c.poly_net orelse return report.refused;
        if (!try pgNetsInto(c, poly_net, r.layer, layer, &pg)) return report.refused;
    }
    assert(pg.items.len == 0 or pg.items.len == cuts.len());
    const same = SamePg{ .net = pg.items, .first = cuts.start };
    // A centre lies in its box, so two boxes are never further apart than
    // their centres: pruning boxes at the reach keeps every pair.
    try measuredPairs(c, r.layer, if (r.adjacent == 0) r.limit else @max(r.limit, r.within));
    // Squared distances; at 2x for centres, so each compares as `scale d²`.
    const scale: i128 = if (r.center) 4 else 1;
    if (r.center) {
        for (p.pairs.items, p.dists.items) |pair, *d2| d2.* = centresDist2x4(store.polyBbox(pair.a), store.polyBbox(pair.b));
    } else {
        try p.holes.build(gpa, store, &.{r.layer});
        proximity.joinNested(store, &p.holes, p.pairs.items, p.dists.items);
    }
    const neighbours = try counters(c, cuts.len());
    const within2 = geom.mulWide(r.within, r.within) * scale;
    if (r.adjacent > 0) for (p.pairs.items, p.dists.items) |pair, d2| if (d2 < within2 and !same.holds(pair)) {
        neighbours[@backingInt(pair.a) - cuts.start] += 1;
        neighbours[@backingInt(pair.b) - cuts.start] += 1;
    };
    const limit2 = geom.mulWide(r.limit, r.limit) * scale;
    for (p.pairs.items, p.dists.items) |pair, d2| {
        const held = neighbours[@backingInt(pair.a) - cuts.start] >= r.adjacent or neighbours[@backingInt(pair.b) - cuts.start] >= r.adjacent;
        if (d2 >= limit2 or !held or same.holds(pair)) continue;
        // floor(sqrt(4 d² / 4)) is floor(d): an integer k has k² ≤ x exactly
        // when k² ≤ floor(x).
        const measured = if (r.center) geom.ops.isqrt(@divTrunc(d2, 4)) else geom.ops.isqrt(d2);
        const at = if (r.center) centresMid(store.polyBbox(pair.a), store.polyBbox(pair.b)) else try proximity.wholeAt(gpa, store, pair.a, pair.b, d2);
        try c.push(.{ .rule = c.rule, .layer = r.layer, .severity = .@"error", .at = at, .measured = .length(measured), .limit = .length(r.limit), .shape_a = pair.a, .shape_b = pair.b });
    }
    var examined: u64 = 0;
    for (neighbours) |n| examined += @intFromBool(n >= r.adjacent);
    return ran(examined);
}

/// Squared distance between two boxes' centres at twice the scale, so a
/// centre on a half unit is whole: `4 d²`.
pub fn centresDist2x4(a: Bbox, b: Bbox) DbuArea {
    const dx: i128 = (a.xlo + a.xhi) - (b.xlo + b.xhi);
    const dy: i128 = (a.ylo + a.yhi) - (b.ylo + b.yhi);
    return dx * dx + dy * dy;
}

/// The midpoint of two boxes' centres, floored.
pub fn centresMid(a: Bbox, b: Bbox) Point {
    return .{ .x = @divFloor(a.xlo + a.xhi + b.xlo + b.xhi, 4), .y = @divFloor(a.ylo + a.yhi + b.ylo + b.yhi, 4) };
}

// ---- private ----

fn doubled(b: Bbox) Centre {
    return .{ .x = b.xlo + b.xhi, .y = b.ylo + b.yhi, .b = b };
}

fn dist2(p: Centre, q: Centre) i128 {
    const dx: i128 = p.x - q.x;
    const dy: i128 = p.y - q.y;
    return dx * dx + dy * dy;
}

/// The least integer whose square is at least `n`, for `n >= 0`.
fn isqrtUp(n: i128) i128 {
    const root: i128 = geom.ops.isqrt(n);
    return if (root * root == n) root else root + 1;
}

/// Index, prune at `radius`, and measure every candidate pair of `layer`
/// into `s.p.pairs` and `s.p.dists`.
fn measuredPairs(c: *const Ctx, layer: LayerId, radius: Dbu) Error!void {
    const p = &c.s.p;
    try p.index_a.build(c.gpa, c.store, layer);
    try geom.index.candidatePairsInto(c.gpa, c.store, &p.index_a, radius, &p.pairs);
    try distance.pairDistancesInto(c.gpa, p.device, p.resident, c.store, p.pairs.items, radius, &p.dists);
}

/// Per row of `cuts`, the lowest net of the `pg` shapes its box shares
/// area with (`no_net` for none), into `out`. False when `pg` does not
/// validate or a shape of it is on no net.
fn pgNetsInto(c: *const Ctx, poly_net: []const u32, cuts: LayerId, pg: LayerId, out: *std.ArrayList(u32)) Error!bool {
    const gpa = c.gpa;
    var own: std.ArrayList(u32) = .empty;
    defer own.deinit(gpa);
    if (!try spacing_net.rowNetsInto(c, poly_net, pg, &own)) return false;
    var lr: rects.LayerRects = .{};
    defer lr.deinit(gpa);
    try lr.build(gpa, c.store, pg, try c.s.p.validated.get(gpa, c.store, pg) orelse return false);
    var labels: std.ArrayList(u32) = .empty;
    defer labels.deinit(gpa);
    try lr.rowLabelsInto(gpa, &labels);
    const first = c.store.polysOnLayer(pg).start;
    for (labels.items) |*l| l.* = own.items[l.* - first];
    var sorted: SortedRects = .{};
    defer sorted.deinit(gpa);
    try sorted.build(gpa, lr.rects.items, labels.items);
    const on = c.store.polysOnLayer(cuts);
    try out.resize(gpa, on.len());
    for (out.items, on.start..) |*net, row| {
        net.* = proximity.no_net;
        var hits = sorted.overlapping(c.store.polyBbox(@fromBackingInt(@as(u32, @intCast(row)))));
        while (hits.next()) |h| net.* = @min(net.*, h.label);
    }
    assert(out.items.len == on.len());
    return true;
}

/// `n` zeroed counters in `s.rect_start`.
fn counters(c: *const Ctx, n: u32) Allocator.Error![]u32 {
    const list = &c.s.rect_start;
    try list.resize(c.gpa, n);
    @memset(list.items, 0);
    return list.items;
}
