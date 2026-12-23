//! `antenna_well`: path-based plasma-damage checks over the well/diode
//! graph (Siemens, "Path-based antenna design rules reduce PID
//! susceptibility"). A gate and every junction (diode) on its net sit in a
//! well, or in the substrate outside every well; a well is a figure of the
//! row's well layer, a conductor, so wells tied on one net are one node. A
//! gate group (the gates of one net in one well node) with a junction in
//! its own well node is protected: the charge its net gathers leaves
//! through its own body (the connectivity waiver). An unprotected group's
//! net discharges only into other wells: `imbalance` measures the largest
//! such well node's area, `isolated` its own well node's area, and
//! `unintended_diode` those junctions' area, each over the group's gate
//! area. In: the design's finished nets, the gate, well and junction
//! layers. Out: violations at the group's lowest gate polygon, and the
//! number of groups the measure applied to. This port's own (catalog
//! ERC-A16).
//!
//! Contents:
//! - `pub const Row = struct`
//! - `pub fn wellRow(work: Allocator, r: Record, design: Design, row: Row, stack: Stack, scratch: *Scratch) Allocator.Error!?u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Severity = report.Severity;
const rects = @import("../../rects.zig");
const NetId = @import("../../topology/net.zig").NetId;
const head_ = @import("../head.zig");
const Record = head_.Record;
const Design = head_.Design;
const Scratch = @import("../scratch.zig").Scratch;
const tables = @import("tables.zig");
const Stack = tables.Stack;
const WellMeasure = tables.WellMeasure;
const stage_ = @import("stage.zig");
const Figures = stage_.Figures;

/// One `antenna_well` row as `wellRow` reads it.
pub const Row = struct {
    rule: StrId,
    severity: Severity,
    gate: LayerId,
    well: LayerId,
    junction: LayerId,
    measure: WellMeasure,
    max_ratio: f64,
};

/// One row's working tables, per figure (gates, junctions) or per net.
const Work = struct {
    gpa: Allocator,
    gates: Figures = .{},
    junctions: Figures = .{},
    wells: Figures = .{},
    net_of: std.ArrayList(NetId) = .empty,
    /// Doubled well area per net.
    well_area: std.ArrayList(i128) = .empty,
    /// The well polygons' rectangles, labelled by their net.
    under: rects.SortedRects = .{},
    labels: std.ArrayList(u32) = .empty,
    /// Per gate figure, then per junction figure: its own net, its well's.
    gate_net: std.ArrayList(NetId) = .empty,
    gate_well: std.ArrayList(NetId) = .empty,
    junction_net: std.ArrayList(NetId) = .empty,
    junction_well: std.ArrayList(NetId) = .empty,
    gate_order: std.ArrayList(u32) = .empty,
    junction_order: std.ArrayList(u32) = .empty,

    fn deinit(w: *Work) void {
        w.gates.deinit(w.gpa);
        w.junctions.deinit(w.gpa);
        w.wells.deinit(w.gpa);
        w.under.deinit(w.gpa);
        inline for (.{ "net_of", "well_area", "labels", "gate_net", "gate_well", "junction_net", "junction_well", "gate_order", "junction_order" }) |f| @field(w, f).deinit(w.gpa);
    }

    fn run(w: *Work, r: Record, design: Design, row: Row, stack: Stack, scratch: *Scratch) Allocator.Error!?u64 {
        const gpa = w.gpa;
        const store = design.store;
        for ([_]LayerId{ row.well, row.junction }) |l| if (std.mem.indexOfScalar(LayerId, stack.conductors, l) == null) return null;
        if (!try stage_.mergedInto(gpa, design, row.gate, scratch, &w.gates)) return null;
        if (!try stage_.mergedInto(gpa, design, row.junction, scratch, &w.junctions)) return null;
        if (!try stage_.mergedInto(gpa, design, row.well, scratch, &w.wells)) return null;
        if (w.gates.len() == 0) return 0;

        // Every row of the three layers on its finished net (a gate on its
        // device's gate conductor).
        var layers = [_]LayerId{ row.gate, row.well, row.junction };
        std.mem.sortUnstable(LayerId, &layers, {}, lessLayer);
        const distinct: usize = if (layers[1] == layers[2]) 2 else 3;
        if (layers[0] == layers[1]) return null;
        try w.net_of.resize(gpa, store.polyCount());
        @memset(w.net_of.items, .none);
        const count = try stage_.stageNetsInto(gpa, design, stack, null, layers[0..distinct], &scratch.staged_nets, w.net_of.items, scratch) orelse return null;
        try w.wells.areaPerNetInto(gpa, w.net_of.items, count, &w.well_area);
        if (!try w.wellRects(design, row.well, scratch)) return null;
        if (!try w.place(design, row.gate, &w.gates, &w.gate_net, &w.gate_well, scratch)) return null;
        if (!try w.place(design, row.junction, &w.junctions, &w.junction_net, &w.junction_well, scratch)) return null;
        return try w.judge(r, design, row);
    }

    /// The well layer's rectangles, labelled by their polygon's net.
    fn wellRects(w: *Work, design: Design, well: LayerId, scratch: *Scratch) Allocator.Error!bool {
        const gpa = w.gpa;
        if (try geom.view.validateLayer(gpa, design.store, well, .rectilinear, &scratch.layer_a) != null) return false;
        var lr: rects.LayerRects = .{};
        defer lr.deinit(gpa);
        try lr.build(gpa, design.store, well, &scratch.layer_a);
        try lr.rowLabelsInto(gpa, &w.labels);
        for (w.labels.items) |*l| l.* = @backingInt(w.net_of.items[l.*]);
        try w.under.build(gpa, lr.rects.items, w.labels.items);
        return true;
    }

    /// Each figure's own net and its well's: the lowest net of a well
    /// rectangle one of its drawn rows overlaps with positive area, none
    /// outside every well (the substrate).
    fn place(w: *Work, design: Design, layer: LayerId, figures: *const Figures, own: *std.ArrayList(NetId), in: *std.ArrayList(NetId), scratch: *Scratch) Allocator.Error!bool {
        const gpa = w.gpa;
        if (try geom.view.validateLayer(gpa, design.store, layer, .rectilinear, &scratch.layer_a) != null) return false;
        var lr: rects.LayerRects = .{};
        defer lr.deinit(gpa);
        try lr.build(gpa, design.store, layer, &scratch.layer_a);
        const first = design.store.polysOnLayer(layer).start;
        own.clearRetainingCapacity();
        in.clearRetainingCapacity();
        for (0..figures.len()) |f| {
            var best: u32 = @backingInt(NetId.none);
            for (figures.rows(f)) |row| {
                const poly = lr.poly_of_row.items[@backingInt(row) - first];
                if (poly == rects.no_label) continue;
                for (lr.of(poly)) |b| {
                    var it = w.under.overlapping(b);
                    while (it.next()) |hit| best = @min(best, hit.label);
                }
            }
            try own.append(gpa, figures.net(f, w.net_of.items));
            try in.append(gpa, @fromBackingInt(best));
        }
        assert(own.items.len == figures.len());
        return true;
    }

    /// Groups the gates by (net, well), judges each unprotected group.
    fn judge(w: *Work, r: Record, design: Design, row: Row) Allocator.Error!u64 {
        const gpa = w.gpa;
        const gate_net = w.gate_net.items;
        const gate_well = w.gate_well.items;
        w.gate_order.clearRetainingCapacity();
        for (gate_net, 0..) |n, g| if (n != .none) try w.gate_order.append(gpa, @intCast(g));
        std.mem.sortUnstable(u32, w.gate_order.items, ByNet{ .net = gate_net, .well = gate_well }, ByNet.less);
        // Junctions by their own net; a tap (a junction on its well's own
        // net) is a tie, no diode.
        w.junction_order.clearRetainingCapacity();
        for (w.junction_net.items, w.junction_well.items, 0..) |n, in, j| if (n != .none and n != in) try w.junction_order.append(gpa, @intCast(j));
        std.mem.sortUnstable(u32, w.junction_order.items, ByNet{ .net = w.junction_net.items, .well = w.junction_well.items }, ByNet.less);

        var examined: u64 = 0;
        var i: usize = 0;
        const order = w.gate_order.items;
        while (i < order.len) {
            var j = i + 1;
            while (j < order.len and gate_net[order[j]] == gate_net[order[i]] and gate_well[order[j]] == gate_well[order[i]]) j += 1;
            const group = order[i..j];
            i = j;
            var gate2: i128 = 0;
            for (group) |g| gate2 += w.gates.area2.items[g];
            const value = w.exposure(row.measure, gate_net[group[0]], gate_well[group[0]]) orelse continue;
            examined += 1;
            const ratio = @as(f64, @floatFromInt(value)) / @as(f64, @floatFromInt(gate2));
            const measured = Measurement.ratio(ratio);
            const limit = Measurement.ratio(row.max_ratio);
            if (!measured.violates(limit, .maximum)) continue;
            var poly: PolyId = @fromBackingInt(std.math.maxInt(u32));
            for (group) |g| {
                const p = w.gates.rows(g)[0];
                if (@backingInt(p) < @backingInt(poly)) poly = p;
            }
            const store = design.store;
            try r.out.push(r.gpa, .{ .rule = row.rule, .layer = store.polyLayer(poly), .severity = row.severity, .at = geom.ops.centre(store.polyBbox(poly)), .measured = measured, .limit = limit, .shape_a = poly, .shape_b = report.no_shape });
        }
        return examined;
    }

    /// The doubled area a group on `net` in well node `well` is measured
    /// by, or null when the measure does not apply: the group is protected
    /// (a junction on `net` in `well`), its net has no junction in another
    /// well node, or (`isolated`) it sits in the substrate.
    fn exposure(w: *const Work, measure: WellMeasure, net: NetId, well: NetId) ?i128 {
        const nets = w.junction_net.items;
        const at: Key = .{ .net = net, .nets = nets };
        const from, const to = std.sort.equalRange(u32, w.junction_order.items, at, Key.order);
        var largest: i128 = 0;
        var diodes: i128 = 0;
        var outside = false;
        for (w.junction_order.items[from..to]) |k| {
            assert(nets[k] == net);
            assert(from <= to);
            const in = w.junction_well.items[k];
            if (in == well) return null;
            outside = true;
            if (in == .none) continue;
            largest = @max(largest, w.well_area.items[@backingInt(in)]);
            diodes += w.junctions.area2.items[k];
        }
        if (!outside) return null;
        return switch (measure) {
            .imbalance => if (largest == 0) null else largest,
            .isolated => if (well == .none) null else w.well_area.items[@backingInt(well)],
            .unintended_diode => if (diodes == 0) null else diodes,
        };
    }
};

/// A net to find among the junctions sorted by net.
const Key = struct {
    net: NetId,
    nets: []const NetId,

    fn order(k: Key, j: u32) std.math.Order {
        return std.math.order(@backingInt(k.net), @backingInt(k.nets[j]));
    }
};

/// Orders figures by their own net, then their well's.
const ByNet = struct {
    net: []const NetId,
    well: []const NetId,

    fn less(c: ByNet, a: u32, b: u32) bool {
        if (c.net[a] != c.net[b]) return @backingInt(c.net[a]) < @backingInt(c.net[b]);
        if (c.well[a] != c.well[b]) return @backingInt(c.well[a]) < @backingInt(c.well[b]);
        return a < b;
    }
};

/// One row over the finished nets: null (refused) when the well or the
/// junction layer is not a deck conductor or a layer will not validate,
/// else the gate groups the measure applied to. Memory as `row.antennaRow`.
pub fn wellRow(work: Allocator, r: Record, design: Design, row: Row, stack: Stack, scratch: *Scratch) Allocator.Error!?u64 {
    assert(row.max_ratio > 0.0);
    assert(std.math.isFinite(row.max_ratio));
    var w: Work = .{ .gpa = work };
    defer w.deinit();
    return w.run(r, design, row, stack, scratch);
}

// ---- private ----

fn lessLayer(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
