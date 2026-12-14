//! Layout-dependent effects of a transistor (catalog LVS-074): BSIM4's STI
//! stress distances `sa`, `sb` and finger spacing `sd`, and well-proximity
//! integrals `sca`, `scb`, `scc`, measured from the drawn active area (OD)
//! and well. In: the layout graph, its design, the deck's `lvs lde` rows.
//! Out: the graph with those parameters on every transistor of a row's
//! model the geometry lets be measured, each only where its name is
//! interned. Ported from crates/check/src/lvs/lde.rs.
//!
//! BSIM4.6 ("Layout-Dependent Parasitics Model"): `SA`, `SB` are the
//! distances from the gate's two edges across the channel to the OD's
//! edges; for a ragged OD, `1/(SA + L/2) = Σ wᵢ/W · 1/(saᵢ + L/2)` over the
//! strips of the gate's width. The stress model reads them as a pair, so
//! the smaller is written `sa`. `SD` is the spacing between neighbouring
//! fingers: here, a device being one channel, the gap along the channel to
//! the nearest other gate in the same stretch of OD, the smaller side's,
//! none without a neighbour within the row's `max`. `SCA`..`SCC` are
//! Silvaco's closed forms ("Well Proximity and STI Stress Effect Parameters
//! Extraction in SmartDRC/LVS", 2022, `wpe`) from `SC1`..`SC4`, each the
//! width-weighted median distance from a gate edge to the first well edge
//! outward, capped.
//!
//! A gate that is no rectangle is cut into slices across its width, each
//! of one length `lᵢ` (scan.zig): `W = Σ wᵢ` and BSIM's slice sum
//! `W/L = Σ wᵢ/lᵢ` give its effective `W` and `L`; each slice reads its
//! own distances from its own edges, `1/(SA + L/2) = Σ wᵢ/W · 1/(saᵢ +
//! lᵢ/2)`, and its end edges' well distances enter `SC1` and `SC3`. A hole
//! in the OD or the well is an edge like any other: it ends a strip's OD
//! for `sa`/`sb`, and is the first well edge outward for `SC1`..`SC4`.
//! Limits: the gate (the marker) must be rectilinear, one run along the
//! channel at every point of its width, inside one stretch of OD; a
//! marker's own holes are not read.
//!
//! Contents:
//! - `pub fn wpe(sc: [4]f64, w: f64, l: f64, scref: f64) [3]f64`
//! - `pub const Measured = struct { device, sa, sb, sd, well, width, length }`, `Measured.Well`,
//!   `integrals(m: Measured, unit: f64) ?[3]f64`, `single(m: Measured) ?f64`
//! - `pub fn measureInto(gpa: Allocator, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(Measured)) Allocator.Error!void`:
//!   the same measures as data, for the SPICE cards `pex` writes (report P14)
//! - `pub fn addLdeParams(gpa: Allocator, g: *Graph, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, grid: Grid) Allocator.Error!void`
//! - private `AppendCtx`: its `rewrite` is `pub` only because `graph.rewriteParams` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Bbox = geom.Bbox;
const GeometryStore = geom.GeometryStore;
const Grid = geom.Grid;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const deck = @import("ingest").deck;
const LvsLde = deck.LvsLde;
const LayerTable = deck.LayerTable;
const graph = @import("../graph.zig");
const Graph = graph.Graph;
const Param = graph.Param;
const Design = @import("../project.zig").Design;
const Holes = @import("../../rects.zig").Holes;
const scan = @import("scan.zig");
const Scratch = scan.Scratch;
const Sorted = scan.Sorted;
const Gate = scan.Gate;

/// One transistor's layout-dependent effects as measured, lengths in
/// database units: `sa <= sb`, `sd` null without a neighbour, `well` null
/// without a well on its row; the gate's effective `width` and `length`.
pub const Measured = struct {
    device: u32,
    sa: f64,
    sb: f64,
    sd: ?f64,
    well: ?Well,
    width: f64,
    length: f64,

    /// `SC1`..`SC4` (low end, low side, high end, high side) and the row's
    /// `SCREF`.
    pub const Well = struct { sc: [4]f64, scref: f64 };

    /// `SCA`, `SCB`, `SCC` (`wpe`) with lengths in units of `unit` (a
    /// database unit's length in the unit `wpe` reads); null without a well.
    pub fn integrals(m: Measured, unit: f64) ?[3]f64 {
        const w = m.well orelse return null;
        return wpe(.{ w.sc[0] * unit, w.sc[1] * unit, w.sc[2] * unit, w.sc[3] * unit }, m.width * unit, m.length * unit, w.scref * unit);
    }

    /// `SC`, BSIM4's distance to a single well edge: the nearest of the
    /// four; null without a well.
    pub fn single(m: Measured) ?f64 {
        const w = m.well orelse return null;
        return @min(@min(w.sc[0], w.sc[1]), @min(w.sc[2], w.sc[3]));
    }
};

const Added = struct {
    device: u32,
    param: Param,

    fn less(_: void, a: Added, b: Added) bool {
        return a.device < b.device;
    }
};

const AppendCtx = struct {
    added: []const Added,

    pub fn rewrite(c: AppendCtx, gpa: Allocator, g: *const Graph, device: u32, out: *std.ArrayList(Param)) Allocator.Error!void {
        try out.appendSlice(gpa, g.paramsOf(device));
        var at = std.sort.lowerBound(Added, c.added, device, struct {
            fn order(want: u32, item: Added) std.math.Order {
                return std.math.order(want, item.device);
            }
        }.order);
        while (at < c.added.len and c.added[at].device == device) : (at += 1) try out.append(gpa, c.added[at].param);
    }
};

/// Which gate edge a well distance starts from: a fixed coordinate (a
/// side of length L), or each slice's low or high end (a side of length W).
const Edge = union(enum) { fixed: f64, low, high };

/// `SCA`, `SCB`, `SCC` from `sc = [SC1, SC2, SC3, SC4]`, the gate's `w`,
/// `l` and the model's `scref`, all in one unit (Silvaco's worked example:
/// 8.28, 1.351, 2.72, 2 µm, `W` 3, `L` 1, `SCREF` 0.95 give 0.345, 32.26n,
/// 10.41f): `SCA = SCREF²/(W L)·Σ` of `W (1/SC − 1/(SC+L))` for `SC1`,
/// `SC3` and `L (1/SC − 1/(SC+W))` for `SC2`, `SC4`; `SCB` (k = 10) and
/// `SCC` (k = 20) the sum over the edges of `1/(E·SCREF)·(SCREF/k·s·e^(−k s/
/// SCREF) + SCREF²/k²·e^(−k s/SCREF) − the same at s+E)`, `E` = `W` for
/// `SC2`, `SC4` and `L` for `SC1`, `SC3`.
pub fn wpe(sc: [4]f64, w: f64, l: f64, scref: f64) [3]f64 {
    const inv = struct {
        fn f(s: f64, depth: f64) f64 {
            return 1.0 / s - 1.0 / (s + depth);
        }
    }.f;
    const sca = scref * scref / (w * l) * (w * inv(sc[0], l) + l * inv(sc[1], w) + w * inv(sc[2], l) + l * inv(sc[3], w));
    const Tail = struct {
        fn term(k: f64, x: f64, r: f64) f64 {
            const e = @exp(-k * x / r);
            return r / k * x * e + r * r / (k * k) * e;
        }
        fn of(k: f64, s: f64, depth: f64, r: f64) f64 {
            return (term(k, s, r) - term(k, s + depth, r)) / (depth * r);
        }
        fn sum(k: f64, c: [4]f64, wd: f64, ln: f64, r: f64) f64 {
            return of(k, c[1], wd, r) + of(k, c[3], wd, r) + of(k, c[0], ln, r) + of(k, c[2], ln, r);
        }
    };
    return .{ sca, Tail.sum(10.0, sc, w, l, scref), Tail.sum(20.0, sc, w, l, scref) };
}

/// Adds `sa`, `sb`, `sd` and, with a well, `sca`, `scb`, `scc` to every
/// transistor of `g` whose model a row names, each where its name is
/// interned, in metres or dimensionless. `g` must be `fromLayoutInto` of
/// `design`. A device whose gate the module does not measure (module doc),
/// or whose layer was not computed, gets nothing.
pub fn addLdeParams(gpa: Allocator, g: *Graph, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, grid: Grid) Allocator.Error!void {
    var names: [6]?StrId = undefined;
    for (&names, [_][]const u8{ "sa", "sb", "sd", "sca", "scb", "scc" }) |*n, text| n.* = strings.get(text);
    const any = for (names) |n| (if (n != null) break true) else false;
    if (rows.len == 0 or !any) return;
    std.debug.assert(g.deviceCount() == design.devices.len());
    const metre = 1e-6 / @as(f64, @floatFromInt(grid.dbu_per_um));
    var measured: std.ArrayList(Measured) = .empty;
    defer measured.deinit(gpa);
    try measureInto(gpa, design, rows, layers, strings, &measured);
    // Per device, the parameters to add, CSR built in row order below.
    var added: std.ArrayList(Added) = .empty;
    defer added.deinit(gpa);
    for (measured.items) |m| {
        for ([_]?StrId{ names[0], names[1] }, [_]f64{ m.sa, m.sb }) |name, v| if (name) |n| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v * metre } });
        if (names[2]) |n| if (m.sd) |v| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v * metre } });
        const integrals = m.integrals(metre) orelse continue;
        for (names[3..], integrals) |name, v| if (name) |n| try added.append(gpa, .{ .device = m.device, .param = .{ .name = n, .value = v } });
    }
    if (added.items.len == 0) return;
    // Stable by device: each device's additions in the order made.
    std.mem.sort(Added, added.items, {}, Added.less);
    try graph.rewriteParams(gpa, g, AppendCtx{ .added = added.items });
}

/// Every transistor of `design` whose model a row names and whose gate the
/// module measures (module doc) into `out` (cleared), rows in deck order,
/// devices ascending within each; a row whose layer was not computed
/// measures nothing.
pub fn measureInto(gpa: Allocator, design: Design, rows: []const LvsLde, layers: *const LayerTable, strings: *const StrTable, out: *std.ArrayList(Measured)) Allocator.Error!void {
    out.clearRetainingCapacity();
    if (rows.len == 0) return;
    const store = design.store;
    const devices = design.devices;
    var od_sorted: Sorted = .{};
    defer od_sorted.deinit(gpa);
    var well_sorted: Sorted = .{};
    defer well_sorted.deinit(gpa);
    var s: Scratch = .{};
    defer s.deinit(gpa);
    var holes: Holes = .{};
    defer holes.deinit(gpa);
    // Every transistor's gate, any model's: the neighbours `sd` reads.
    var gates: Sorted = .{};
    defer gates.deinit(gpa);
    for (0..devices.len()) |d| if (devices.kind.items[d] == .mos) try s.gates.append(gpa, devices.marker.items[d]);
    try gates.fillPolys(gpa, store, s.gates.items);
    for (rows) |row| {
        const od_layer = layerOf(layers, strings, store, row.od) orelse continue;
        try od_sorted.fillLayer(gpa, store, od_layer);
        const well_layer: ?LayerId = if (row.well) |w| layerOf(layers, strings, store, w.layer) else null;
        if (well_layer) |wl| try well_sorted.fillLayer(gpa, store, wl);
        const both = [2]LayerId{ od_layer, well_layer orelse od_layer };
        try holes.build(gpa, store, both[0..if (well_layer != null) 2 else 1]);
        const max: f64 = @floatFromInt(row.max);
        for (0..devices.len()) |d| {
            if (devices.kind.items[d] != .mos or devices.model.items[d] != row.model) continue;
            const marker = devices.marker.items[d];
            const bbox = store.polyBbox(marker);
            const window: Bbox = .{ .xlo = bbox.xlo - row.max, .ylo = bbox.ylo - row.max, .xhi = bbox.xhi + row.max, .yhi = bbox.yhi + row.max };
            try od_sorted.meetingInto(gpa, store, window, &s.od);
            const along_x = try scan.channel(gpa, store, &holes, s.od.items, bbox, &s) orelse continue;
            const gate = try scan.gateOf(gpa, store, marker, along_x, &s) orelse continue;
            const pair = try stress(gpa, store, &holes, s.od.items, gate, max, &s) orelse continue;
            var m: Measured = .{ .device = @intCast(d), .sa = pair[0], .sb = pair[1], .sd = null, .well = null, .width = gate.width(), .length = gate.length() };
            m.sd = try spacing(gpa, store, &holes, s.od.items, &gates, marker, gate, window, &s);
            if (well_layer != null) {
                try well_sorted.meetingInto(gpa, store, window, &s.near);
                const spans = gate.spans();
                const first = gate.slices[0];
                const last = gate.slices[gate.slices.len - 1];
                // SC1, SC3: the edges of length W across the channel's ends,
                // each slice's own; SC2, SC4: the edges of length L beside it.
                const h = along_x;
                const near = s.near.items;
                m.well = .{ .scref = @floatFromInt(row.well.?.scref), .sc = .{
                    try wellDistance(gpa, store, &holes, near, h, .low, gate, -1.0, spans[1], max, &s),
                    try wellDistance(gpa, store, &holes, near, !h, .{ .fixed = @floatFromInt(spans[1][0]) }, gate, -1.0, .{ first.lo, first.hi }, max, &s),
                    try wellDistance(gpa, store, &holes, near, h, .high, gate, 1.0, spans[1], max, &s),
                    try wellDistance(gpa, store, &holes, near, !h, .{ .fixed = @floatFromInt(spans[1][1]) }, gate, 1.0, .{ last.lo, last.hi }, max, &s),
                } };
            }
            std.debug.assert(m.sa <= m.sb);
            try out.append(gpa, m);
        }
    }
}

// ---- private ----

fn layerOf(layers: *const LayerTable, strings: *const StrTable, store: *const GeometryStore, name: StrId) ?LayerId {
    const layer = layers.id(strings, strings.resolve(name)) orelse return null;
    return if (store.isUncomputed(layer)) null else layer;
}

/// `SA` and `SB`, smaller first, in database units, each strip's distance
/// from its own slice's edge capped at `max`; null where a strip of the
/// gate is not inside the OD.
fn stress(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, od: []const PolyId, gate: Gate, max: f64, s: *Scratch) Allocator.Error!?[2]f64 {
    const sp = gate.spans();
    const length = gate.length();
    const width = gate.width();
    var inverse_low: f64 = 0.0;
    var inverse_high: f64 = 0.0;
    try scan.strips(gpa, store, od, gate.along_x, sp[1], gate.slices, s);
    const owned = try gpa.dupe([2]f64, s.strips.items);
    defer gpa.free(owned);
    for (owned) |st| {
        const slice = gate.sliceAt(st[0]);
        const lo: f64 = @floatFromInt(slice.lo);
        const hi: f64 = @floatFromInt(slice.hi);
        try scan.lineIntervals(gpa, store, holes, od, gate.along_x, st[0], s);
        const iv = for (s.merged.items) |m| (if (m[0] <= lo and hi <= m[1]) break m) else return null;
        const low = @min(lo - iv[0], max);
        const high = @min(iv[1] - hi, max);
        inverse_low += st[1] / width / (low + (hi - lo) / 2.0);
        inverse_high += st[1] / width / (high + (hi - lo) / 2.0);
    }
    const low = 1.0 / inverse_low - length / 2.0;
    const high = 1.0 / inverse_high - length / 2.0;
    return .{ @min(low, high), @max(low, high) };
}

/// `SD` in database units: on the line through the middle of the gate's
/// widest slice, the gap to the nearest other gate in the same stretch of
/// OD, the smaller side's; null with no neighbour (none within `window`).
fn spacing(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, od: []const PolyId, gates: *const Sorted, own: PolyId, gate: Gate, window: Bbox, s: *Scratch) Allocator.Error!?f64 {
    var widest = gate.slices[0];
    for (gate.slices[1..]) |sl| if (sl.to - sl.from > widest.to - widest.from) {
        widest = sl;
    };
    const at = @as(f64, @floatFromInt(widest.from + widest.to)) / 2.0;
    const lo: f64 = @floatFromInt(widest.lo);
    const hi: f64 = @floatFromInt(widest.hi);
    try scan.lineIntervals(gpa, store, holes, od, gate.along_x, at, s);
    const iv = for (s.merged.items) |m| (if (m[0] <= lo and hi <= m[1]) break m) else return null;
    try gates.meetingInto(gpa, store, window, &s.near);
    var kept: usize = 0;
    for (s.near.items) |p| if (p != own) {
        s.near.items[kept] = p;
        kept += 1;
    };
    s.near.shrinkRetainingCapacity(kept);
    try scan.lineIntervals(gpa, store, null, s.near.items, gate.along_x, at, s);
    var gap = std.math.inf(f64);
    for (s.merged.items) |m| {
        if (m[0] >= hi and m[1] <= iv[1]) gap = @min(gap, m[0] - hi);
        if (m[1] <= lo and m[0] >= iv[0]) gap = @min(gap, lo - m[1]);
    }
    return if (std.math.isInf(gap)) null else gap;
}

/// The distance from the gate edge `edge` outward (`toward` ±1 along
/// `horizontal`'s axis) to the first well edge, a hole's included: the
/// width-weighted median over the edge's strips, each capped at `max`.
fn wellDistance(gpa: Allocator, store: *const GeometryStore, holes: *const Holes, well: []const PolyId, horizontal: bool, edge: Edge, gate: Gate, toward: f64, span: [2]i64, max: f64, s: *Scratch) Allocator.Error!f64 {
    try scan.strips(gpa, store, well, horizontal, span, if (edge == .fixed) &.{} else gate.slices, s);
    const owned = try gpa.dupe([2]f64, s.strips.items);
    defer gpa.free(owned);
    s.seen.clearRetainingCapacity();
    for (owned) |st| {
        const from: f64 = switch (edge) {
            .fixed => |at| at,
            .low => @floatFromInt(gate.sliceAt(st[0]).lo),
            .high => @floatFromInt(gate.sliceAt(st[0]).hi),
        };
        try scan.lineIntervals(gpa, store, holes, well, horizontal, st[0], s);
        var first = std.math.inf(f64);
        for (s.merged.items) |m| for (m) |end| {
            const d = (end - from) * toward;
            if (d > 0.0) first = @min(first, d);
        };
        try s.seen.append(gpa, .{ @min(first, max), st[1] });
    }
    std.mem.sortUnstable([2]f64, s.seen.items, {}, struct {
        fn less(_: void, a: [2]f64, b: [2]f64) bool {
            return a[0] < b[0];
        }
    }.less);
    var total: f64 = -0.0;
    for (s.seen.items) |x| total += x[1];
    var covered: f64 = 0.0;
    for (s.seen.items) |x| {
        covered += x[1];
        if (covered * 2.0 >= total) return x[0];
    }
    return max;
}

// ---- tests ----

test "the integrals reproduce the note's worked example" {
    // Oracle: the standard's worked example, Silvaco's application note
    // "Well Proximity and STI Stress Effect Parameters Extraction in
    // SmartDRC/LVS": SC1 to SC4 of 8.28, 1.351, 2.72 and 2 µm, W 3 µm,
    // L 1 µm and SCREF 0.95 µm print SCA=0.345, SCB=32.260n and
    // SCC=10.410f. SCA agrees to three figures; SCB and SCC fall off as
    // e^(-10 SC2/SCREF) and e^(-20 SC2/SCREF), so the note's SC2, printed to
    // the nanometre, carries ±0.53 % and ±1.05 % into them: held to 0.6 %
    // and 1.1 %. Breaks if an edge pairs with the wrong side length, or a
    // coefficient of the exponentials is off.
    for ([_]f64{ 1e-6, 1.0 }) |unit| {
        const r = wpe(.{ 8.28 * unit, 1.351 * unit, 2.72 * unit, 2.0 * unit }, 3.0 * unit, 1.0 * unit, 0.95 * unit);
        try std.testing.expect(@abs(r[0] - 0.345) <= 0.0015 * 0.345);
        try std.testing.expect(@abs(r[1] - 32.26e-9) <= 0.006 * 32.26e-9);
        try std.testing.expect(@abs(r[2] - 10.41e-15) <= 0.011 * 10.41e-15);
    }
}
