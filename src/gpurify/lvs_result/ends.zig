//! Names and places both ends of every discrepancy of a comparison, for
//! the report's rows. In: the discrepancies, which number reduced rows, the
//! traced rows behind them, and the tables that say what a row was drawn or
//! stated as. Out: one `lvs.Located` per discrepancy, in order: the layout
//! end's layer, shape and box, its model and net; the reference end's card,
//! placement path, model and net. A device that stands for several merged
//! ones is named and placed by its first.
//!
//! What a flat comparison reads by whole-circuit tables, `--lvs-report`'s
//! names (root.zig), this reads for the rows alone; one table is as long as
//! the flattened reference (a `u32` a device).
//!
//! Compared cell by cell, a row lies in its cell's first placement in the
//! top, and names count within the cell, which the row names too.
//!
//! Six questions:
//! 1. In/out: `Discrepancy` rows of one comparison → as many `Located`.
//! 2. How many: a handful; one per device and net of two unlike circuits.
//! 3. How wide: a `Located`, names interned: no text is made.
//! 4. Access: discrepancies in order, their rows' tables at random.
//! 5. Lifetime: until the rows are recorded, in the caller's arena.
//! 6. Parallel: none.
//!
//! Contents:
//! - `pub const Flat = struct`, `pub fn flatInto(scratch: Allocator, in: Flat, out: *std.ArrayList(Located)) Allocator.Error!void`
//! - `pub fn cellsInto(scratch: Allocator, loaded: *const Loaded, compared: *const Compared, circuits: []const Circuit, out: *std.ArrayList(Located)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Point = geom.Point;
const PolyId = geom.PolyId;
const Place = geom.hier.Place;
const CellId = geom.hier.CellId;
const GeometryStore = geom.GeometryStore;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const SubcktId = ingest.netlist.SubcktId;
const no_box = ingest.provenance.no_box;
const check = @import("check");
const End = check.report.End;
const lvs = check.lvs;
const Located = lvs.Located;
const no_net = lvs.graph.no_net;
const topology = check.topology;
const DeviceId = topology.DeviceId;
const NetId = topology.NetId;
const Loaded = @import("../load.zig").Loaded;
const Extracted = @import("../extracted.zig").Extracted;
const hier_lvs = @import("../hier_lvs/root.zig");
const Compared = hier_lvs.Compared;
const Circuit = hier_lvs.Circuit;
const CellGraph = hier_lvs.cellgraph.CellGraph;
const Where = hier_lvs.where.Where;
const places = @import("places.zig");

/// A flat comparison: what `checks_lvs.compareInto` was given and left.
pub const Flat = struct {
    loaded: *const Loaded,
    extracted: *const Extracted,
    top: SubcktId,
    layout: *const lvs.Graph,
    /// Each extracted device's black box, or `no_box`.
    box_owner: []const u32,
    reference: *const lvs.Graph,
    traced: *const lvs.Traced,
};

const FlatNames = struct {
    in: Flat,
    kept: []const DeviceId,
    /// The top's first row of the flattened netlist's devices.
    base: u32,
    /// Per device of the flattened netlist, its innermost placement.
    placed: []const u32,

    fn layoutGraph(n: *const FlatNames) *const lvs.Graph {
        return n.in.layout;
    }

    fn referenceGraph(n: *const FlatNames) *const lvs.Graph {
        return n.in.reference;
    }

    fn referenceCell(_: *const FlatNames) End {
        return .{};
    }

    fn placeDevice(n: *const FlatNames, row: u32, x: *Located) void {
        x.about.layout.model = n.in.layout.device_model.items[row];
        if (row >= n.kept.len) {
            x.box = corners(n.in.loaded.provenance.box_extent.items[row - n.kept.len]);
            return;
        }
        x.shape = n.in.extracted.devices.marker.items[@backingInt(n.kept[row])];
        at(&n.in.loaded.store, x.shape, .identity, x);
    }

    fn placeNet(n: *const FlatNames, net: u32, x: *Located) void {
        const g = n.in.layout;
        const of = for (g.terminalsOn(net).devices) |d| {
            if (d < n.kept.len) break netThrough(g, net, d, n.in.extracted, n.kept[d]);
        } else found: {
            const named = n.in.extracted.ports.netsOf(g.net_name.items[net] orelse return);
            if (named.len == 0) return;
            break :found named[0];
        };
        x.shape = n.in.extracted.nets.polysOf(of)[0];
        at(&n.in.loaded.store, x.shape, .identity, x);
    }

    fn referenceDevice(n: *const FlatNames, row: u32) End {
        const netlist = &n.in.loaded.reference.?;
        const placement = n.placed[n.base + row];
        return .{
            .model = n.in.reference.device_model.items[row],
            .name = netlist.device_name.items[n.base + row],
            .path = if (placement == places.none) null else netlist.placements.items[placement].path,
        };
    }
};

const CellNames = struct {
    loaded: *const Loaded,
    compared: *const Compared,
    circuits: []const Circuit,
    lg: *const CellGraph,
    rg: *const CellGraph,
    pair: u32,
    /// Where the pair's cell lies in the top.
    top: ?Place,
    where: Where = .{},
    instances: std.ArrayList(u32) = .empty,

    fn layoutGraph(n: *const CellNames) *const lvs.Graph {
        return &n.lg.g;
    }

    fn referenceGraph(n: *const CellNames) *const lvs.Graph {
        return &n.rg.g;
    }

    fn cellName(n: *const CellNames, cell: CellId) geom.StrId {
        return n.loaded.library.?.cells.items(.name)[@backingInt(cell)];
    }

    fn inTop(n: *const CellNames, place: ?Place) ?Place {
        return Place.compose(n.top orelse return null, place orelse return null);
    }

    fn referenceCell(n: *const CellNames) End {
        return .{ .cell = n.netlist().subckt_name.items[@backingInt(n.compared.pairs.reference.items[n.pair])] };
    }

    fn netlist(n: *const CellNames) *const Netlist {
        return &n.loaded.reference_cells.?;
    }

    fn placeDevice(n: *const CellNames, row: u32, x: *Located) void {
        const own = n.compared.pairs.layout.items[n.pair];
        const end = &x.about.layout;
        end.cell = n.cellName(own);
        if (row < n.lg.own) {
            const run = n.where.runOf(row);
            const cell = n.where.cell.items[run];
            const c = &n.circuits[@backingInt(cell)];
            assert(n.lg.origin_cell.items[row] == @backingInt(cell));
            end.model = n.lg.g.device_model.items[row];
            end.cell = n.cellName(cell);
            at(&c.store, c.extracted.devices.marker.items[n.lg.origin_row.items[row]], n.inTop(n.where.place.items[run]), x);
            return;
        }
        const k = row - n.lg.own;
        if (k >= n.where.kept.items.len) {
            // The cell's own pins, seen from its parents (cellgraph.zig).
            end.model = end.cell;
            return n.placeCell(own, n.top, x);
        }
        end.model = n.cellName(n.where.kept_cell.items[k]);
        n.placeCell(n.where.kept_cell.items[k], n.inTop(n.where.kept.items[k]), x);
    }

    fn placeCell(n: *const CellNames, cell: CellId, place: ?Place, x: *Located) void {
        const hs = n.compared.plan.work.hs;
        const rows = hs.layerRows(cell);
        var box = Bbox.empty;
        for (hs.layer_box.items[rows.start..rows.end]) |b| box = box.merge(b);
        if (box.isEmpty()) return;
        x.box = corners((place orelse return).applyBox(box) orelse return);
    }

    fn placeNet(n: *const CellNames, net: u32, x: *Located) void {
        const g = &n.lg.g;
        x.about.layout.cell = n.cellName(n.compared.pairs.layout.items[n.pair]);
        for (g.terminalsOn(net).devices) |d| if (d < n.lg.own) {
            const run = n.where.runOf(d);
            const c = &n.circuits[@backingInt(n.where.cell.items[run])];
            const of = netThrough(g, net, d, &c.extracted, @fromBackingInt(n.lg.origin_row.items[d]));
            return at(&c.store, c.extracted.nets.polysOf(of)[0], n.inTop(n.where.place.items[run]), x);
        };
        // On placed cells alone: its shape in the pair's own cell, if any.
        const own = n.lg.net_of.items[net];
        const c = &n.circuits[@backingInt(n.compared.pairs.layout.items[n.pair])];
        if (own >= c.extracted.nets.netCount()) return;
        at(&c.store, c.extracted.nets.polysOf(@fromBackingInt(own))[0], n.top, x);
    }

    fn referenceDevice(n: *const CellNames, row: u32) End {
        const list = n.netlist();
        var end = n.referenceCell();
        if (row < n.rg.own) {
            const s: SubcktId = @fromBackingInt(n.rg.origin_cell.items[row]);
            end.model = n.rg.g.device_model.items[row];
            end.cell = list.subckt_name.items[@backingInt(s)];
            end.name = list.device_name.items[list.devicesOf(s)[0] + n.rg.origin_row.items[row]];
            return end;
        }
        const k = row - n.rg.own;
        if (k >= n.instances.items.len) {
            end.model = end.cell;
            return end;
        }
        const i = n.instances.items[k];
        end.model = list.subckt_name.items[@backingInt(list.instance_of.items[i])];
        end.name = list.instance_name.items[i];
        end.cell = list.subckt_name.items[@backingInt(list.instance_subckt.items[i])];
        return end;
    }
};

/// Appends a `Located` per discrepancy of `in.traced`.
pub fn flatInto(scratch: Allocator, in: Flat, out: *std.ArrayList(Located)) Allocator.Error!void {
    const netlist = &in.loaded.reference.?;
    const devices = netlist.devicesOf(in.top);
    // Layout row `k` is the `k`-th device no black box drew, then the boxes.
    var kept: std.ArrayList(DeviceId) = try .initCapacity(scratch, in.box_owner.len);
    for (in.box_owner, 0..) |box, d| if (box == no_box) kept.appendAssumeCapacity(@fromBackingInt(@intCast(d)));
    const names: FlatNames = .{
        .in = in,
        .kept = kept.items,
        .base = devices[0],
        .placed = try places.innermost(scratch, netlist.placements.items, netlist.device_kind.items),
    };
    assert(names.kept.len <= in.layout.deviceCount());
    for (in.traced.found.items) |d| try out.append(scratch, locate(names, in.traced, d));
}

/// Appends a `Located` per discrepancy of each compared pair, in
/// `compared.traced`'s order.
pub fn cellsInto(scratch: Allocator, loaded: *const Loaded, compared: *const Compared, circuits: []const Circuit, out: *std.ArrayList(Located)) Allocator.Error!void {
    const pl = compared.plan;
    const tops = try hier_lvs.where.topPlaces(scratch, pl, circuits);
    for (pl.order.items, compared.layout, compared.reference, compared.traced) |p, *lg, *rg, *t| {
        if (t.found.items.len == 0) continue;
        var names: CellNames = .{ .loaded = loaded, .compared = compared, .circuits = circuits, .lg = lg, .rg = rg, .pair = p, .top = tops[p] };
        try hier_lvs.where.layoutInto(scratch, pl, circuits, p, &names.where);
        try hier_lvs.where.instancesInto(scratch, pl, p, &names.instances);
        assert(names.where.kept.items.len == lg.cellCount());
        assert(names.instances.items.len == rg.cellCount());
        for (t.found.items) |d| try out.append(scratch, locate(names, t, d));
    }
}

// ---- private ----

/// `d`, whose rows `names` reads: a flat comparison's or a cell pair's.
fn locate(names: anytype, t: *const lvs.Traced, d: lvs.Discrepancy) Located {
    var x: Located = .{};
    switch (d) {
        .unpaired_device => |u| switch (u.side) {
            .layout => layoutDevice(names, t, u.device, &x),
            .reference => x.about.reference = referenceDevice(names, t, u.device),
        },
        .unpaired_net => |u| switch (u.side) {
            .layout => {
                const given = t.layout_net_origin.items[u.net];
                names.placeNet(given, &x);
                x.about.layout.net = netOf(names.layoutGraph(), given);
            },
            .reference => {
                x.about.reference = names.referenceCell();
                x.about.reference.net = netOf(names.referenceGraph(), t.reference_net_origin.items[u.net]);
            },
        },
        inline .terminal_mismatch, .parameter_mismatch, .undeclared_param, .model_mismatch => |m| {
            layoutDevice(names, t, m.layout_device, &x);
            x.about.reference = referenceDevice(names, t, m.ref_device);
        },
        .class_imbalance => {},
    }
    switch (d) {
        .terminal_mismatch => |m| {
            x.about.what = .{ .terminal = m.role };
            if (m.layout_net != no_net) x.about.layout.net = netOf(names.layoutGraph(), t.layout_net_origin.items[m.layout_net]);
            if (m.ref_net != no_net) x.about.reference.net = netOf(names.referenceGraph(), t.reference_net_origin.items[m.ref_net]);
        },
        .parameter_mismatch => |m| x.about.what = .{ .param = m.param },
        .undeclared_param => |m| x.about.what = if (m.bent_gate) .{ .bent_gate = m.param } else .{ .unmeasured = m.param },
        .unpaired_device, .unpaired_net, .model_mismatch, .class_imbalance => {},
    }
    return x;
}

fn layoutDevice(names: anytype, t: *const lvs.Traced, device: u32, x: *Located) void {
    const rows = t.layoutRowsOf(device);
    assert(rows.len > 0);
    names.placeDevice(rows[0], x);
    x.about.layout.more = @intCast(rows.len - 1);
}

fn referenceDevice(names: anytype, t: *const lvs.Traced, device: u32) End {
    const rows = t.referenceRowsOf(device);
    assert(rows.len > 0);
    var end = names.referenceDevice(rows[0]);
    end.more = @intCast(rows.len - 1);
    return end;
}

fn netOf(g: *const lvs.Graph, net: u32) End.Net {
    return if (g.net_name.items[net]) |name| .{ .named = name } else .unnamed;
}

/// `x` at `shape` of `store`, moved by `place`; nowhere when `place` left
/// the numbers' range.
fn at(store: *const GeometryStore, shape: PolyId, place: ?Place, x: *Located) void {
    x.layer = store.polyLayer(shape);
    const box = (place orelse return).applyBox(store.polyBbox(shape)) orelse return;
    x.box = corners(box);
}

fn corners(box: Bbox) ?[2]Point {
    if (box.isEmpty()) return null;
    return .{ .{ .x = @intCast(box.xlo), .y = @intCast(box.ylo) }, .{ .x = @intCast(box.xhi), .y = @intCast(box.yhi) } };
}

/// The extracted net graph net `net` stands for, by a device both have:
/// `rows[k]` is graph device `k`'s own.
fn netThrough(g: *const lvs.Graph, net: u32, device: u32, extracted: *const Extracted, own: DeviceId) NetId {
    const nets = g.terminalsOf(device).nets;
    const slot = std.mem.indexOfScalar(u32, nets, net).?;
    return extracted.devices.terminalsOf(own).nets[slot];
}
