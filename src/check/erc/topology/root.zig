//! The topological kinds: what is connected to what, and the well-tap
//! containment test. In: nets, devices, `NetFacts`, the well and tap
//! geometry, the intent's rails. Out: violations and one run per row.
//! `floating_gate` (ERC-G1), `fanout` (ERC-H4), `floating_well` (ERC-G2),
//! `multiple_drivers` (ERC-G3) and `unconnected_pin` (ERC-G6) here; the
//! path kinds (`supply_path`, `gate_path`, `net_type`,
//! `combinational_loop`) in paths.zig. Ported from
//! crates/check/src/erc/rules/topology.rs.
//!
//! Contents:
//! - `pub fn checkFloatingGate(r: Record, design: Design, facts: *const NetFacts, ports: *const PortTable, t: *const FloatingGateTable) Allocator.Error!void`
//! - `pub fn checkFloatingWell(r: Record, design: Design, t: *const FloatingWellTable, scratch: *Scratch) Allocator.Error!void`
//! - `pub fn checkMultipleDrivers(r: Record, design: Design, intent: *const IntentMap, t: *const MultipleDriversTable, scratch: *Scratch) Allocator.Error!void`
//! - `pub fn checkUnconnectedPin(r: Record, design: Design, facts: *const NetFacts, t: *const UnconnectedPinTable) Allocator.Error!void`
//! - `pub fn checkFanout(r: Record, design: Design, t: *const FanoutTable) Allocator.Error!void`
//! - `pub const conduct` (conduct.zig): which devices a path kind's row crosses
//! - `pub fn checkSupplyPath`, `checkGatePath`, `checkNetType`, `checkCombinationalLoop` (re-exported from paths.zig)
//! - `pub const tables` (tables.zig): the family's kind tables, which the rule set and builders fill

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const DbuArea = geom.DbuArea;
const PolyId = geom.PolyId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const rects = @import("../../rects.zig");
const NetId = @import("../../topology/net.zig").NetId;
const PortTable = @import("../../topology/port.zig").PortTable;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const facts_ = @import("../facts.zig");
const NetFacts = facts_.NetFacts;
const IntentMap = facts_.IntentMap;
const Scratch = @import("../scratch.zig").Scratch;
const rings = @import("../rings.zig");
const paths = @import("paths.zig");
pub const conduct = @import("conduct.zig");
const DeviceId = @import("../../topology/device.zig").DeviceId;
pub const tables = @import("tables.zig");
const FanoutTable = tables.FanoutTable;
const FloatingGateTable = tables.FloatingGateTable;
const FloatingWellTable = tables.FloatingWellTable;
const MultipleDriversTable = tables.MultipleDriversTable;
const UnconnectedPinTable = tables.UnconnectedPinTable;

pub const checkSupplyPath = paths.checkSupplyPath;
pub const checkGatePath = paths.checkGatePath;
pub const checkNetType = paths.checkNetType;
pub const checkCombinationalLoop = paths.checkCombinationalLoop;

/// A layer's merged figures as boxes, for `rings.encloses`.
const Cover = struct {
    raw: geom.ValidatedLayer = .empty,
    merged: geom.ValidatedLayer = .empty,
    boxes: std.ArrayList(Bbox) = .empty,
    start: std.ArrayList(u32) = .empty,

    fn deinit(c: *Cover, gpa: Allocator) void {
        c.raw.deinit(gpa);
        c.merged.deinit(gpa);
        c.boxes.deinit(gpa);
        c.start.deinit(gpa);
    }

    /// Holds `layer`, or nothing for none; false when it is not rectilinear
    /// or not valid.
    fn fill(c: *Cover, gpa: Allocator, store: *const geom.GeometryStore, layer: ?geom.LayerId) Allocator.Error!bool {
        c.raw.clear();
        if (layer) |l| if (try geom.view.validateLayer(gpa, store, l, .rectilinear, &c.raw) != null) return false;
        try geom.derive.mergeInto(gpa, &c.raw, &c.merged);
        try geom.rects.decomposeInto(gpa, &c.merged, &c.boxes, &c.start);
        return true;
    }
};

/// A gate net with nothing driving it (its role mask exactly gate);
/// `labels_are_ports` spares a labelled net, and the run names it
/// (`Record.spared`). `examined` counts nets with a gate; a finding
/// measures 0 non-gate terminals against 1.
pub fn checkFloatingGate(r: Record, design: Design, facts: *const NetFacts, ports: *const PortTable, t: *const FloatingGateTable) Allocator.Error!void {
    var examined: u64 = 0;
    var flagged: std.ArrayList(u32) = .empty;
    defer flagged.deinit(r.gpa);
    var unlabelled: std.ArrayList(u32) = .empty;
    defer unlabelled.deinit(r.gpa);
    var spared: report.Spared = .{ .rule = undefined }; // each row's own, below
    for (facts.role.items, 0..) |role, n| {
        examined += @intFromBool(role.gate);
        if (@as(u8, @bitCast(role)) != @as(u8, @bitCast(facts_.RoleMask{ .gate = true }))) continue;
        try flagged.append(r.gpa, @intCast(n));
        if (ports.nameOf(@fromBackingInt(@as(u32, @intCast(n))))) |name| spared.add(name) else try unlabelled.append(r.gpa, @intCast(n));
    }
    for (t.head.rule.items, t.head.severity.items, t.labels_are_ports.items) |rule, severity, labels| {
        const before = r.out.len();
        try r.netViolations(design, if (labels) unlabelled.items else flagged.items, rule, severity, .count(0), .count(1));
        try r.run(rule, before, .ran, examined);
        if (!labels or spared.count == 0) continue;
        spared.rule = rule;
        if (r.spared) |rows| try rows.append(r.gpa, spared);
    }
    assert(unlabelled.items.len + spared.count == flagged.items.len);
}

/// A net whose MOS gate load passes the row's limit: the gates counted
/// (`gates`), their summed width times length (`gate_area`), or their
/// summed per-model weights, a model not listed weighing 1 (`load`).
/// `examined` counts nets with a gate; a finding measures the load against
/// the limit. A `gate_area` row is refused when a gate has no `w` or `l`.
pub fn checkFanout(r: Record, design: Design, t: *const FanoutTable) Allocator.Error!void {
    const gpa = r.gpa;
    const devices = design.devices;
    const count = design.nets.netCount();
    const gates = try gpa.alloc(u32, count);
    defer gpa.free(gates);
    const area = try gpa.alloc(DbuArea, count);
    defer gpa.free(area);
    const load = try gpa.alloc(f64, count);
    defer gpa.free(load);
    @memset(gates, 0);
    @memset(area, 0);
    var sized = true;
    for (0..devices.len()) |d| {
        if (devices.kind.items[d] != .mos) continue;
        const id: DeviceId = @fromBackingInt(@as(u32, @intCast(d)));
        const term = devices.terminalsOf(id);
        const params = devices.paramsOf(id);
        const w = conduct.lengthOf(params, .width);
        const l = conduct.lengthOf(params, .length);
        for (term.nets, term.roles) |net, role| {
            if (role != .gate or net == .none or @backingInt(net) >= count) continue;
            gates[@backingInt(net)] += 1;
            if (w == null or l == null) sized = false else area[@backingInt(net)] +|= @as(DbuArea, w.?) * l.?;
        }
    }
    var examined: u64 = 0;
    for (gates) |g| examined += @intFromBool(g > 0);
    const rows = t.head.len();
    assert(t.measure.items.len == rows and t.max_gates.items.len == rows and t.max_area.items.len == rows and t.max_load.items.len == rows);
    assert(t.weight_start.items.len == rows + 1 or (rows == 0 and t.weight_start.items.len == 0));
    assert(t.weight.items.len == t.weight_model.items.len);
    for (t.head.rule.items, t.head.severity.items, t.measure.items, 0..) |rule, severity, measure, row| {
        const before = r.out.len();
        switch (measure) {
            .gates => {
                const limit = t.max_gates.items[row];
                for (gates, 0..) |g, n| if (g > limit) try r.netViolations(design, &.{@intCast(n)}, rule, severity, .count(g), .count(limit));
            },
            .gate_area => {
                if (!sized) {
                    try r.run(rule, before, .refused, examined);
                    continue;
                }
                const limit = t.max_area.items[row];
                for (area, 0..) |a, n| if (a > limit) try r.netViolations(design, &.{@intCast(n)}, rule, severity, .area(a), .area(limit));
            },
            .load => {
                const from = t.weight_start.items[row];
                const to = t.weight_start.items[row + 1];
                @memset(load, 0);
                for (0..devices.len()) |d| {
                    if (devices.kind.items[d] != .mos) continue;
                    const model = devices.model.items[d];
                    const weight = for (t.weight_model.items[from..to], t.weight.items[from..to]) |m, wt| {
                        if (m == model) break wt;
                    } else 1.0;
                    const term = devices.terminalsOf(@fromBackingInt(@as(u32, @intCast(d))));
                    for (term.nets, term.roles) |net, role| {
                        if (role == .gate and net != .none and @backingInt(net) < count) load[@backingInt(net)] += weight;
                    }
                }
                const limit = t.max_load.items[row];
                for (load, 0..) |v, n| if (v > limit) try r.netViolations(design, &.{@intCast(n)}, rule, severity, .ratio(v), .ratio(limit));
            },
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// A figure of the merged `well` layer that no tap ties: a tap ties the
/// well covering all its area. `examined` counts wells; a finding sits at
/// the well's lowest drawn polygon. Refused when a layer will not validate.
pub fn checkFloatingWell(r: Record, design: Design, t: *const FloatingWellTable, scratch: *Scratch) Allocator.Error!void {
    const gpa = r.gpa;
    const store = design.store;
    var merged: geom.ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    var well_rects: std.ArrayList(Bbox) = .empty;
    defer well_rects.deinit(gpa);
    var well_start: std.ArrayList(u32) = .empty;
    defer well_start.deinit(gpa);
    var tap_rects: std.ArrayList(Bbox) = .empty;
    defer tap_rects.deinit(gpa);
    var tap_start: std.ArrayList(u32) = .empty;
    defer tap_start.deinit(gpa);
    var labels: std.ArrayList(u32) = .empty;
    defer labels.deinit(gpa);
    var by_well: rects.SortedRects = .{};
    defer by_well.deinit(gpa);
    var drawn: rects.LayerRects = .{};
    defer drawn.deinit(gpa);
    var owners: std.ArrayList(PolyId) = .empty;
    defer owners.deinit(gpa);
    var tied: std.ArrayList(bool) = .empty;
    defer tied.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, t.well.items, t.tap.items) |rule, severity, well_layer, tap_layer| {
        const before = r.out.len();
        if (try geom.view.validateLayer(gpa, store, well_layer, .rectilinear, &scratch.layer_a) != null or
            try geom.view.validateLayer(gpa, store, tap_layer, .rectilinear, &scratch.layer_b) != null)
        {
            try r.run(rule, before, .refused, 0);
            continue;
        }
        const nothing: geom.ValidatedLayer = .empty;
        try geom.boolean.unionInto(gpa, &scratch.layer_a, &nothing, &merged);
        try geom.rects.decomposeInto(gpa, &merged, &well_rects, &well_start);
        try geom.rects.decomposeInto(gpa, &scratch.layer_b, &tap_rects, &tap_start);
        const wells = merged.len();
        labels.clearRetainingCapacity();
        for (0..wells) |w| try labels.appendNTimes(gpa, @intCast(w), well_start.items[w + 1] - well_start.items[w]);
        try by_well.build(gpa, well_rects.items, labels.items);
        tied.clearRetainingCapacity();
        try tied.appendNTimes(gpa, false, wells);
        for (0..scratch.layer_b.len()) |tap| {
            const mine = tap_rects.items[tap_start.items[tap]..tap_start.items[tap + 1]];
            if (mine.len == 0) continue;
            const area = geom.rects.coveredArea(mine);
            var hits = by_well.overlapping(mine[0]);
            while (hits.next()) |h| {
                const theirs = well_rects.items[well_start.items[h.label]..well_start.items[h.label + 1]];
                var covered: DbuArea = 0;
                for (mine) |m| covered += geom.rects.clippedArea(theirs, m);
                tied.items[h.label] = tied.items[h.label] or covered == area;
            }
        }
        try drawn.build(gpa, store, well_layer, &scratch.layer_a);
        try rects.ownersOfInto(gpa, &merged, &drawn, &owners);
        for (owners.items, tied.items) |well, is_tied| {
            if (is_tied) continue;
            try r.out.push(gpa, .{ .rule = rule, .layer = well_layer, .severity = severity, .at = store.firstVertex(well), .measured = .count(0), .limit = .count(1), .shape_a = well, .shape_b = report.no_shape });
        }
        try r.run(rule, before, .ran, wells);
    }
}

/// A net driven by more than `max_drivers` distinct pull networks (a
/// channel path to a rail; networks sharing a gate net are one driver).
/// `examined` counts the non-rail nets with a channel end. Skipped without
/// a declared supply.
pub fn checkMultipleDrivers(r: Record, design: Design, intent: *const IntentMap, t: *const MultipleDriversTable, scratch: *Scratch) Allocator.Error!void {
    if (intent.supply_net.items.len == 0) return r.skipRows(&t.head);
    try paths.driversInto(r.gpa, design, intent, &scratch.edges);
    const examined: u64 = scratch.edges.items.len;
    for (t.head.rule.items, t.head.severity.items, t.max_drivers.items) |rule, severity, max| {
        const before = r.out.len();
        for (scratch.edges.items) |e| {
            if (e[1] <= max) continue;
            try r.netViolations(design, &.{e[0]}, rule, severity, .count(e[1]), .count(max));
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Every polygon on a listed layer whose net reaches no device terminal
/// (or on no net), but for one the merged `exempt` layer covers whole.
/// `examined` counts the polygons on the row's layers. A row refuses when
/// its exempt layer will not validate.
pub fn checkUnconnectedPin(r: Record, design: Design, facts: *const NetFacts, t: *const UnconnectedPinTable) Allocator.Error!void {
    // With no classified nets, `netOf` has no column to read.
    const extracted = facts.role.items.len > 0;
    var cover: Cover = .{};
    defer cover.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        if (!try cover.fill(r.gpa, design.store, t.exempt.items[row])) {
            try r.run(rule, before, .refused, 0);
            continue;
        }
        var examined: u64 = 0;
        for (t.layer.items[t.layer_start.items[row]..t.layer_start.items[row + 1]]) |layer| {
            const polys = design.store.polysOnLayer(layer);
            examined += polys.len();
            for (polys.start..polys.end) |p| {
                const poly: PolyId = @fromBackingInt(@as(u32, @intCast(p)));
                const net: NetId = if (extracted) design.nets.netOf(poly) else .none;
                if (net != .none and @backingInt(net) < facts.role.items.len and facts.isDeviceConnected(net)) continue;
                if (rings.encloses(cover.boxes.items, cover.start.items, design.store.polyBbox(poly))) continue;
                try r.out.push(r.gpa, .{ .rule = rule, .layer = layer, .severity = severity, .at = design.store.firstVertex(poly), .measured = .count(0), .limit = .count(1), .shape_a = poly, .shape_b = report.no_shape });
            }
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- tests ----

test {
    _ = paths;
    _ = conduct;
}
