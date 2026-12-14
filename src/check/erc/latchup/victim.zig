//! The injector kinds of the latchup family: `latchup_victim` (ERC-D5,
//! GF180MCU IO.1 (b), IO.3 (b), ESDA TR18.0-02 §2.2.3: the part of a region
//! within reach of an injecting junction held to a tighter tap distance)
//! and `latchup_margin` (ERC-D5: the voltage a first-order lateral
//! injection raises at that part's well, against the voltage that turns
//! its junction on). Both select their aggressors alike: polygons of the
//! aggressor layer, on a pad net when stated, and with a bias the ones whose
//! voltage, widened by a pad's off-chip over- and undershoot, can
//! forward-bias the well or tie they lie in. In: the store, nets, the
//! intent, propagated voltages, the layer names. Out: violations, each
//! with its part's box as its marker and the part's area as a property
//! named for the region layer, and one run per row. `latchup_victim` was
//! ported from crates/check/src/erc/rules/latchup.rs
//! (`check_latchup_victim`); the shoot, the part and `latchup_margin` are
//! new.
//!
//! Contents:
//! - `pub fn checkLatchupVictim(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, names: []const StrId, t: *const LatchupVictimTable, scratch: *Scratch) Allocator.Error!void`
//! - `pub fn checkLatchupMargin(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, names: []const StrId, grid: Grid, t: *const LatchupMarginTable, scratch: *Scratch) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const Bbox = geom.Bbox;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const rects = @import("../../rects.zig");
const NetId = @import("../../topology/net.zig").NetId;
const taps = @import("../../topology/taps.zig");
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const IntentMap = @import("../facts.zig").IntentMap;
const NetVoltage = @import("../voltage.zig").NetVoltage;
const rings = @import("../rings.zig");
const ring = @import("ring.zig");
const Scratch = @import("../scratch.zig").Scratch;
const part_ = @import("part.zig");
const Part = part_.Part;
const tables = @import("tables.zig");
const Bias = tables.Bias;
const Shoot = tables.Shoot;
const LatchupVictimTable = tables.LatchupVictimTable;
const LatchupMarginTable = tables.LatchupMarginTable;

/// What selects a row's aggressors and victims: the columns both kinds
/// share.
const Select = struct {
    aggressor: LayerId,
    region: LayerId,
    tap: LayerId,
    within: Dbu,
    pad: ?LayerId,
    bias: ?Bias,
    shoot: ?Shoot,
};

/// One row's working set: the selected aggressors, the region and
/// aggressor layers cut into rectangles, the tap index, and the victim
/// being measured (its aggressors in reach, its part's rectangles).
const Work = struct {
    pads: std.ArrayList(NetId) = .empty,
    candidates: std.ArrayList(PolyId) = .empty,
    biases: std.ArrayList(PolyId) = .empty,
    aggressors: std.ArrayList(PolyId) = .empty,
    near: std.ArrayList(PolyId) = .empty,
    part: std.ArrayList(Bbox) = .empty,
    region_rects: rects.LayerRects = .{},
    aggressor_rects: rects.LayerRects = .{},
    drawn: geom.ValidatedLayer = .empty,
    index: taps.TapIndex = .{},
    /// The next region row `nextVictim` looks at.
    cursor: u32 = 0,

    fn deinit(w: *Work, gpa: Allocator) void {
        w.pads.deinit(gpa);
        w.candidates.deinit(gpa);
        w.biases.deinit(gpa);
        w.aggressors.deinit(gpa);
        w.near.deinit(gpa);
        w.part.deinit(gpa);
        w.region_rects.deinit(gpa);
        w.aggressor_rects.deinit(gpa);
        w.drawn.deinit(gpa);
        w.index.deinit(gpa);
    }

    /// Selects the row's aggressors and indexes its layers: `.ran` when it
    /// can be measured, else the outcome it records.
    fn prepare(w: *Work, gpa: Allocator, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, sel: Select, scratch: *Scratch) Allocator.Error!report.Outcome {
        assert(sel.shoot == null or (sel.pad != null and sel.bias != null));
        if (sel.bias != null and !intent.isUsable()) return .{ .skipped = .no_design_intent };
        const store = design.store;
        if (try geom.view.validateLayer(gpa, store, sel.region, .rectilinear, &w.drawn) != null) return .refused;
        try w.region_rects.build(gpa, store, sel.region, &w.drawn);
        if (try geom.view.validateLayer(gpa, store, sel.aggressor, .rectilinear, &w.drawn) != null) return .refused;
        try w.aggressor_rects.build(gpa, store, sel.aggressor, &w.drawn);
        if (!try w.index.build(gpa, store, sel.tap, &scratch.layer_b)) return .refused;
        if (sel.pad) |p| try rings.padNetsInto(gpa, design, p, &w.pads);
        if (sel.bias) |b| try ring.outersInto(gpa, store, b.layer, &w.biases);
        try ring.outersInto(gpa, store, sel.aggressor, &w.candidates);
        w.aggressors.clearRetainingCapacity();
        for (w.candidates.items) |poly| {
            if (sel.pad != null and (w.pads.items.len == 0 or !containsNet(w.pads.items, design.nets.netOf(poly)))) continue;
            if (sel.bias) |b| if (!injects(design, voltage, w.biases.items, b.above, sel.shoot, poly)) continue;
            try w.aggressors.append(gpa, poly);
        }
        w.cursor = store.polysOnLayer(sel.region).start;
        return .ran;
    }

    /// The next outer region polygon within `within` (Euclidean) of an
    /// aggressor, its aggressors in reach in `near` and its part's
    /// rectangles in `part`; null past the last.
    fn nextVictim(w: *Work, gpa: Allocator, design: Design, sel: Select) Allocator.Error!?PolyId {
        const store = design.store;
        const rows = store.polysOnLayer(sel.region);
        const within2 = geom.mulWide(sel.within, sel.within);
        while (w.cursor < rows.end) {
            const victim: PolyId = @fromBackingInt(w.cursor);
            w.cursor += 1;
            const v = store.polyVerts(victim);
            if (geom.ops.windingOf(v.xs, v.ys) == .cw) continue;
            const vb = store.polyBbox(victim);
            w.near.clearRetainingCapacity();
            for (w.aggressors.items) |a| {
                if (store.polyBbox(a).within(vb, sel.within) and rings.regionDist2(store, victim, a) <= within2) try w.near.append(gpa, a);
            }
            if (w.near.items.len == 0) continue;
            const first_region = rows.start;
            const first_aggressor = store.polysOnLayer(sel.aggressor).start;
            const victim_rects = w.region_rects.of(polyOf(&w.region_rects, victim, first_region));
            w.part.clearRetainingCapacity();
            for (w.near.items) |a| {
                const reach = w.aggressor_rects.of(polyOf(&w.aggressor_rects, a, first_aggressor));
                try part_.reachInto(gpa, victim_rects, reach, sel.within, &w.part);
            }
            // Euclidean reach implies reach on both axes: the part holds
            // at least the victim's nearest point.
            assert(w.part.items.len > 0);
            return victim;
        }
        return null;
    }

    /// The current victim's part, its furthest point from a tap exact
    /// whenever beyond `floor`.
    fn measure(w: *Work, gpa: Allocator, floor: DbuArea) Allocator.Error!Part {
        return part_.measure(gpa, w.part.items, &w.index, floor);
    }
};

/// Every `region` polygon within `within` of an aggressor, its part in
/// reach (the region less what lies further than `within` from every
/// aggressor on either axis) held to `max_distance` from a tap. A finding
/// at the part's point furthest from a tap measures that distance.
/// `examined` counts victims. A row with `bias` is skipped without usable
/// intent; refused when the region, aggressor or tap layer will not
/// validate rectilinear.
pub fn checkLatchupVictim(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, names: []const StrId, t: *const LatchupVictimTable, scratch: *Scratch) Allocator.Error!void {
    var w: Work = .{};
    defer w.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const sel: Select = .{ .aggressor = t.aggressor.items[row], .region = t.region.items[row], .tap = t.tap.items[row], .within = t.within.items[row], .pad = t.pad.items[row], .bias = t.bias.items[row], .shoot = t.shoot.items[row] };
        const ready = try w.prepare(r.gpa, design, intent, voltage, sel, scratch);
        if (ready != .ran) {
            try r.run(rule, before, ready, 0);
            continue;
        }
        const limit = t.max_distance.items[row];
        const limit2 = geom.mulWide(limit, limit);
        var examined: u64 = 0;
        while (try w.nextVictim(r.gpa, design, sel)) |victim| {
            examined += 1;
            const part = try w.measure(r.gpa, limit2);
            if (part.worst2 <= limit2) continue;
            try push(r, names, rule, severity, sel.region, victim, part, .length(geom.ops.isqrt(part.worst2)), .length(limit));
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Every victim as `checkLatchupVictim` selects it, measured by a
/// first-order lateral injection model on a one-dimensional strip: each
/// aggressor in reach injects `injection` per width of junction, decaying
/// over `decay` with distance; the strip, of the well's `sheet` resistance,
/// runs `D` (the part's furthest distance from a tap) from its tap to the
/// part's far end, and the aggressor lies `g` (the victim's least distance
/// to it) past that end. The voltage raised there,
/// `V = sheet · injection · Σ exp(-g/decay) · (D - decay + decay · exp(-D/decay))`,
/// is held below `trigger`; a finding at the part's furthest point measures
/// it. `examined` counts victims. Skipped and refused as `checkLatchupVictim`.
pub fn checkLatchupMargin(r: Record, design: Design, intent: *const IntentMap, voltage: *const NetVoltage, names: []const StrId, grid: Grid, t: *const LatchupMarginTable, scratch: *Scratch) Allocator.Error!void {
    var w: Work = .{};
    defer w.deinit(r.gpa);
    const metres_per_dbu = 1e-6 / @as(f64, @floatFromInt(grid.dbu_per_um));
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const sel: Select = .{ .aggressor = t.aggressor.items[row], .region = t.region.items[row], .tap = t.tap.items[row], .within = t.within.items[row], .pad = t.pad.items[row], .bias = t.bias.items[row], .shoot = t.shoot.items[row] };
        const ready = try w.prepare(r.gpa, design, intent, voltage, sel, scratch);
        if (ready != .ran) {
            try r.run(rule, before, ready, 0);
            continue;
        }
        const decay = @as(f64, @floatFromInt(t.decay.items[row])) * metres_per_dbu;
        const scale = t.sheet.items[row].raw * t.injection.items[row].raw;
        const limit: Measurement = .voltage(t.trigger.items[row]);
        var examined: u64 = 0;
        while (try w.nextVictim(r.gpa, design, sel)) |victim| {
            examined += 1;
            const part = try w.measure(r.gpa, 0);
            const strip = @sqrt(@as(f64, @floatFromInt(part.worst2))) * metres_per_dbu;
            var reach: f64 = 0;
            for (w.near.items) |a| {
                const gap = @sqrt(@as(f64, @floatFromInt(rings.regionDist2(design.store, victim, a)))) * metres_per_dbu;
                reach += @exp(-gap / decay);
            }
            const measured: Measurement = .voltage(.{ .raw = 1000.0 * scale * reach * collected(strip, decay) });
            if (measured.violates(limit, .maximum)) try push(r, names, rule, severity, sel.region, victim, part, measured, limit);
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

/// The polygon of a `LayerRects` holding store row `row` of a layer whose
/// first row is `first`.
fn polyOf(lr: *const rects.LayerRects, row: PolyId, first: u32) u32 {
    const poly = lr.poly_of_row.items[@backingInt(row) - first];
    assert(poly != rects.no_label);
    return poly;
}

fn containsNet(sorted: []const NetId, net: NetId) bool {
    return std.sort.binarySearch(NetId, sorted, net, struct {
        fn order(a: NetId, b: NetId) std.math.Order {
            return std.math.order(@backingInt(a), @backingInt(b));
        }
    }.order) != null;
}

/// The aggressor's net can forward-bias it against a bias polygon that
/// holds it: rise above that polygon net's lowest (`above`), or fall below
/// its highest. With a `shoot` (a pad driven from off-chip) its net's
/// highest reaches `shoot.over` further and its lowest `shoot.under`
/// further; a pad net no supply reaches has no rails to bound it and
/// injects whenever its bias polygon's voltage is known.
fn injects(design: Design, voltage: *const NetVoltage, biases: []const PolyId, above: bool, shoot: ?Shoot, poly: PolyId) bool {
    const store = design.store;
    const net = design.nets.netOf(poly);
    const known = voltage.known(net);
    if (!known and shoot == null) return false;
    const over = if (shoot) |s| s.over.raw else 0.0;
    const under = if (shoot) |s| s.under.raw else 0.0;
    assert(over >= 0 and under >= 0);
    const pv = store.polyVerts(poly);
    const pb = store.polyBbox(poly);
    for (biases) |b| {
        const bv = store.polyVerts(b);
        const well = design.nets.netOf(b);
        if (!(store.polyBbox(b).contains(pb) and ring.surrounds(bv.xs, bv.ys, pv.xs, pv.ys) and voltage.known(well))) continue;
        if (!known) return true;
        const n = @backingInt(net);
        const wl = @backingInt(well);
        if (if (above) voltage.hi.items[n] + over > voltage.lo.items[wl] else voltage.lo.items[n] - under < voltage.hi.items[wl]) return true;
    }
    return false;
}

/// `D - L + L·exp(-D/L)` for a strip `D` long and a decay length `L`
/// (metres): the integral `∫₀ᴰ u · exp(-(D-u)/L) du / L`. Below
/// `D/L = 5e-3`, where the closed form cancels (relative error about
/// `1e-16/x²`), its series `L·(x²/2 - x³/6 + x⁴/24 - x⁵/120)` (truncation
/// about `x⁴/360`): either side of the switch within 1e-11.
fn collected(d: f64, l: f64) f64 {
    assert(d >= 0 and l > 0);
    const x = d / l;
    if (x < 5e-3) return l * x * x * (0.5 - x / 6.0 + x * x / 24.0 - x * x * x / 120.0);
    return d - l + l * @exp(-x);
}

/// One finding on `victim`: at its part's furthest point, the part's box
/// its marker and its area a property named for the region layer.
fn push(r: Record, names: []const StrId, rule: StrId, severity: report.Severity, region: LayerId, victim: PolyId, part: Part, measured: Measurement, limit: Measurement) Allocator.Error!void {
    assert(@backingInt(region) < names.len);
    try r.out.push(r.gpa, .{ .rule = rule, .layer = region, .severity = severity, .at = part.at, .measured = measured, .limit = limit, .shape_a = victim, .shape_b = report.no_shape });
    const row = r.out.len() - 1;
    try r.out.setMarker(r.gpa, row, .{ .shape = .box, .points = &.{ .{ .x = part.box.xlo, .y = part.box.ylo }, .{ .x = part.box.xhi, .y = part.box.yhi } } });
    try r.out.addProperty(r.gpa, row, .{ .name = names[@backingInt(region)], .value = .area(part.area) });
}

// ---- tests ----

test "the collected integral matches its series across the switch" {
    // Oracle: law. The closed form and its Taylor series agree where both
    // hold: from x = 2e-3 to 1e-2 the closed form keeps 1e-16/x² of
    // relative precision and the series' truncation is x⁴/360, both under
    // 1e-9. On a strip far shorter than `L` the ramp's integral is
    // `D²/(2L)`: 5e-16 for D = 1e-10, L = 1e-5.
    const l = 1e-5;
    for ([_]f64{ 2e-3, 4.9e-3, 5e-3, 1e-2 }) |x| {
        const closed = x * l - l + l * @exp(-x);
        const series = l * x * x * (0.5 - x / 6.0 + x * x / 24.0 - x * x * x / 120.0);
        try std.testing.expectApproxEqRel(closed, series, 1e-9);
        try std.testing.expectApproxEqRel(collected(x * l, l), series, 1e-9);
    }
    try std.testing.expectApproxEqRel(@as(f64, 5e-16), collected(1e-10, l), 1e-4);
}
