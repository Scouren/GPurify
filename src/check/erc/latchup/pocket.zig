//! The pocket-to-pocket kind of the latchup family (`pocket_spacing`,
//! ERC-D6, GF180MCU §14.3.4, ESDA TR18.0-02 §3.3): two isolated pockets
//! (wells or deep wells) the intent's voltages put at different potentials
//! are held at least the deck's space apart, unless a double guard ring
//! stands between them: one pocket in a hole of an inner ring figure, that
//! whole figure in a hole of an outer ring figure, and the other pocket
//! outside that outer hole. In: the store, nets, the intent, propagated
//! voltages, the pocket and ring layers. Out: one finding per pair too
//! close, and one run per row. New in this port.
//!
//! Contents:
//! - `pub fn checkPocketSpacing(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const PocketSpacingTable, scratch: *Scratch) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const report = @import("../../report.zig");
const gapMidpoint = @import("../../rects.zig").gapMidpoint;
const NetId = @import("../../topology/net.zig").NetId;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
const rings = @import("../rings.zig");
const ring = @import("ring.zig");
const Scratch = @import("../scratch.zig").Scratch;
const tables = @import("tables.zig");
const PocketSpacingTable = tables.PocketSpacingTable;

/// Every pair of outer `pocket` polygons on different nets whose voltages
/// can differ by more than `min_delta` (a pocket no supply reaches counts
/// as differing), closer than `space` (Euclidean; zero when they touch or
/// one holds the other), and not double-ringed either way: a finding at
/// the gap between their boxes, on the lower row, measuring the distance
/// rounded down against `space`. `examined` counts pockets. Skipped without
/// usable intent; refused when a ring layer will not validate rectilinear.
pub fn checkPocketSpacing(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, t: *const PocketSpacingTable, scratch: *Scratch) Allocator.Error!void {
    const gpa = r.gpa;
    const store = design.store;
    var pockets: std.ArrayList(PolyId) = .empty;
    defer pockets.deinit(gpa);
    var inner: ValidatedLayer = .empty;
    defer inner.deinit(gpa);
    var outer: ValidatedLayer = .empty;
    defer outer.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        if (!intent.isUsable()) {
            try r.run(rule, before, .{ .skipped = .no_design_intent }, 0);
            continue;
        }
        const double = t.rings.items[row];
        if (double) |d| {
            const ok = try mergedInto(gpa, store, d.inner, &scratch.layer_a, &inner) and try mergedInto(gpa, store, d.outer, &scratch.layer_a, &outer);
            if (!ok) {
                try r.run(rule, before, .refused, 0);
                continue;
            }
        }
        const space = t.space.items[row];
        const space2 = geom.mulWide(space, space);
        const min_delta = t.min_delta.items[row].raw;
        try ring.outersInto(gpa, store, t.pocket.items[row], &pockets);
        for (pockets.items, 0..) |p, i| for (pockets.items[i + 1 ..]) |q| {
            const pb = store.polyBbox(p);
            const qb = store.polyBbox(q);
            if (!pb.within(qb, space)) continue;
            if (!differ(voltage, design.nets.netOf(p), design.nets.netOf(q), min_delta)) continue;
            const d2 = rings.regionDist2(store, p, q);
            if (d2 >= space2) continue;
            if (double != null and (ringedAgainst(store, &inner, &outer, p, q) or ringedAgainst(store, &inner, &outer, q, p))) continue;
            const gap: Dbu = @intCast(std.math.sqrt(@as(u128, @intCast(d2))));
            assert(gap < space);
            try r.out.push(gpa, .{ .rule = rule, .layer = t.pocket.items[row], .severity = severity, .at = gapMidpoint(pb, qb), .measured = .length(gap), .limit = .length(space), .shape_a = p, .shape_b = q });
        };
        try r.run(rule, before, .ran, pockets.items.len);
    }
}

// ---- private ----

/// `layer` validated rectilinear (into `drawn`) and merged into `out`;
/// false when it will not validate.
fn mergedInto(gpa: Allocator, store: *const GeometryStore, layer: LayerId, drawn: *ValidatedLayer, out: *ValidatedLayer) Allocator.Error!bool {
    if (try geom.view.validateLayer(gpa, store, layer, .rectilinear, drawn) != null) return false;
    const nothing: ValidatedLayer = .empty;
    try geom.boolean.unionInto(gpa, drawn, &nothing, out);
    return true;
}

/// Two pockets' nets can sit more than `min_delta` mV apart: different
/// nets, and either one no supply reaches or their worst difference above
/// it. A pocket on no net is unknown.
fn differ(voltage: *const NetVoltage, a: NetId, b: NetId, min_delta: f64) bool {
    assert(min_delta >= 0);
    if (a != .none and a == b) return false;
    const delta = voltage.worstDelta(a, b) orelse return true;
    return delta > min_delta;
}

/// `p` lies in a hole of an `inner` figure whose outline lies in a hole of
/// an `outer` figure that does not also surround `q`.
fn ringedAgainst(store: *const GeometryStore, inner: *const ValidatedLayer, outer: *const ValidatedLayer, p: PolyId, q: PolyId) bool {
    const pv = store.polyVerts(p);
    const pb = store.polyBbox(p);
    const qv = store.polyVerts(q);
    const qb = store.polyBbox(q);
    for (0..inner.len()) |i| {
        const fi = inner.get(@intCast(i));
        if (!holeSurrounds(fi, pb, pv.xs, pv.ys)) continue;
        const fi_outline = fi.outer();
        const fib = fi.bbox();
        for (0..outer.len()) |o| {
            const fo = outer.get(@intCast(o));
            if (!fo.bbox().contains(fib)) continue;
            for (1..fo.ringCount()) |k| {
                const hole = fo.ring(@intCast(k));
                const hb = Bbox.ofPoints(hole.xs, hole.ys);
                if (!(hb.contains(fib) and ring.surrounds(hole.xs, hole.ys, fi_outline.xs, fi_outline.ys))) continue;
                if (!(hb.contains(qb) and ring.surrounds(hole.xs, hole.ys, qv.xs, qv.ys))) return true;
            }
        }
    }
    return false;
}

/// One of `figure`'s holes surrounds the polygon `(xs, ys)` of box `b`.
fn holeSurrounds(figure: geom.Polygon, b: Bbox, xs: []const Dbu, ys: []const Dbu) bool {
    if (!figure.bbox().contains(b)) return false;
    for (1..figure.ringCount()) |k| {
        const hole = figure.ring(@intCast(k));
        if (Bbox.ofPoints(hole.xs, hole.ys).contains(b) and ring.surrounds(hole.xs, hole.ys, xs, ys)) return true;
    }
    return false;
}
