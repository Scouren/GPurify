//! The extracted circuit named for a simulator (catalog PEX-017): a loaded
//! and extracted design, its run's outputs and one of its parasitic
//! networks → the `Subckt` the SPICE and DSPF writers print
//! (export/subckt.zig). Every device terminal sits on the network node of
//! the region it touches (`extract.analytical.siteNodesInto`), a pin on
//! the region its label is on.
//!
//! With a reference the names are the schematic's, read through the LVS
//! pairing (`lvs.Traced.reference_mate` and the rows each reduced node
//! stands for): the `.subckt` is the reference's top cell, its pins that
//! cell's ports in order, each net the reference net it pairs with, each
//! device the reference card it pairs with (`XM1`; flattened, ngspice's
//! `m.x1.m1`, or `x1.xm1` for a subcircuit card; the extra fingers of a
//! parallel merge `XM1_2`, `XM1_3`). A layout net no pair names (one a
//! series merge consumed, or a floating piece) is `n<id>`. Without one, the
//! cell is the layout's file stem, the nets their labels, the pins the
//! labelled nets in ascending net order and each device its family's letter
//! and layout index (`M3`, or `XM3` when the deck calls the model a
//! `subckt`). A model a `pex_device ... lde` line names also
//! carries BSIM4's layout-dependent effects, `sa`, `sb`, `sd` and with a
//! well `sca`, `scb`, `scc`, `sc` (report P14). A terminal the network
//! gives a node inside its device (`ParasiticNetwork.innerNode`, report
//! P13) sits there instead.
//!
//! Under the deck's `pex_partial` (P36) a layout the pairing cannot name
//! (LVS did not run or did not match, black boxes, must-connect joins) is
//! named as without a reference, and a label short or open is named, not
//! refused: each net, in ascending order, takes its first label no lower
//! net took; a net left without one is `n<id>`.
//!
//! Contents:
//! - `pub const Error = error{Refused} || Allocator.Error`
//! - `pub fn buildInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, layout_path: []const u8, network: *const ParasiticNetwork, out: *Subckt, why: *[]const u8) Error!void`
//! - `pub fn buildAnywayInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, reference: bool, layout_path: []const u8, network: *const ParasiticNetwork, out: *Subckt, why: *[]const u8) Error!void`
//! - `pub fn pinNodesInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, network: *const ParasiticNetwork, out: []NodeId) Error!void`:
//!   each labelled net's port node, SPEF's `*P` (export/spef.zig)
//! - `pub fn anchorsInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, network: *const ParasiticNetwork, keep: []bool) Error!void`:
//!   every node a writer names, which a reduction keeps (pex_reduce.zig)
//! - `pub fn terminalNodesInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const geom.GeometryStore, nets: *const extract.NetPolys, field_solved: []const u32, network: *const ParasiticNetwork, out: []NodeId) Error!void`:
//!   each device terminal's region node, before any node inside a device
//! - `pub fn layoutName(arena: Allocator, kind: DeviceKind, called: bool, terminals: usize, d: usize) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const check = @import("check");
const topology = check.topology;
const DeviceId = topology.DeviceId;
const lvs = check.lvs;
const extract = @import("extract");
const analytical = extract.analytical;
const NodeId = extract.network.NodeId;
const ParasiticNetwork = extract.network.ParasiticNetwork;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const Outputs = @import("run.zig").Outputs;
const subckt = @import("export/subckt.zig");
const unplaced = @import("unplaced.zig");
const Subckt = subckt.Subckt;
const naming = @import("export/network.zig");

/// `Refused`: no netlist can be written; `why` says why, naming what.
pub const Error = error{Refused} || Allocator.Error;

/// Every device terminal's and labelled net's site and the region each
/// sits on (`placeSites`).
const Placed = struct { sites: analytical.Sites, local: []u32, labelled: []const u32, place: Place };

/// Where a site's region index lands in the network written.
const Place = struct {
    network: *const ParasiticNetwork,
    /// Ascending; such a net is one node and its far end.
    field_solved: []const u32,
    /// A `c` or `cc` extraction: every net is one node.
    lumped: bool,

    /// Net `n`'s node for its region `local` (`no_site`: its first);
    /// `.ground` when the net has none.
    fn nodeOf(p: Place, n: u32, local: u32) NodeId {
        const first = p.network.firstNode(n) orelse return .ground;
        const solved = std.sort.binarySearch(u32, p.field_solved, n, orderU32) != null;
        // A net of one node takes every terminal (extract/one_node.zig).
        const nets = p.network.node_net.items;
        const lone = @backingInt(first) + 1 == nets.len or nets[@backingInt(first) + 1] != n;
        const at = @backingInt(first) + if (local == analytical.no_site or p.lumped or solved or lone) 0 else local;
        assert(p.network.node_net.items[at] == n);
        return .at(at);
    }
};

/// Fills `out` (cleared) for `network`, which must be one of `outputs`'
/// networks. Refused: with a reference, a comparison that did not run or
/// did not match, a black box or a must-connect join (their pieces are not
/// the layout's nets one to one), a reference pin no layout net pairs
/// with; without one, a label naming two nets or a net carrying two labels.
/// Under the deck's `pex_partial` none of these refuses: the names are the
/// layout's, each net its first label no lower net took (module doc).
/// Every name and row lives in `arena`.
pub fn buildInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, layout_path: []const u8, network: *const ParasiticNetwork, out: *Subckt, why: *[]const u8) Error!void {
    try out.clear(arena);
    const devices = &extracted.devices;
    const net_count = extracted.nets.netCount();
    const unit_nm = loaded.deck.deck.devices.netlist_scale_nm orelse 1e9;
    out.unit_nm = unit_nm;
    out.dbu_per_unit = unit_nm * @as(f64, @floatFromInt(loaded.grid.dbu_per_um)) / 1000.0;
    try out.net_name.appendNTimes(arena, null, net_count);
    try out.pin_node.appendNTimes(arena, .ground, net_count);
    const device_name = try arena.alloc(?[]const u8, devices.len());
    @memset(device_name, null);

    // The names: the schematic's through the pairing, else the layout's;
    // under `pex_partial` the layout's wherever the pairing cannot name.
    const partial = loaded.deck.deck.pex_models.partial;
    out.by_reference = loaded.reference != null;
    if (loaded.reference) |*reference| {
        pairedNames(arena, loaded, extracted, outputs, reference, out, device_name, why) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => if (partial) {
                @memset(out.net_name.items, null);
                out.by_reference = false;
                out.pin_net.clearRetainingCapacity();
                @memset(device_name, null);
                try labelNames(arena, loaded, extracted, layout_path, true, out, device_name, why);
            } else return error.Refused,
        };
    } else try labelNames(arena, loaded, extracted, layout_path, partial, out, device_name, why);
    try naming.nameRestInto(arena, out.net_name.items, try out.net_generated.addManyAsSlice(arena, net_count));

    // Every terminal's and pin's site, then the node each lands on.
    const terminals = devices.terminal_net.items.len;
    const pins = out.pin_net.items.len;
    const sites = try sitesOf(arena, loaded, extracted, out.pin_net.items);
    const local = try arena.alloc(u32, terminals + pins);
    var refusal: analytical.Refusal = .{};
    var nets: extract.NetPolys = .empty;
    const shapes = extractedShapes(loaded, extracted, outputs);
    try nets.buildInto(arena, shapes.poly_net, net_count);
    analytical.siteNodesInto(arena, shapes.store, &nets, loaded.deck.deck.connectivity.bare, sites, local, &refusal) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(arena, why, "layer {d} is not valid geometry, so no terminal can be placed on it", .{@backingInt(refusal.layer)}),
    };
    const place: Place = .{ .network = network, .field_solved = outputs.field_solved, .lumped = switch (loaded.deck.deck.extraction.kind) {
        .c, .cc => true,
        .r, .rc, .rcc => false,
    } };
    for (out.pin_net.items, local[terminals..]) |n, l| out.pin_node.items[n] = place.nodeOf(n, l);

    // Each device's card: terminals in card order, on their nodes; sizes.
    const lde = try ldeOf(arena, loaded, extracted);
    var order: std.ArrayList(u32) = .empty;
    for (0..devices.len()) |d| {
        const id: DeviceId = @fromBackingInt(@intCast(d));
        const kind = devices.kind.items[d];
        try out.device_name.append(arena, device_name[d].?);
        try out.device_model.append(arena, loaded.strings.resolve(devices.model.items[d]));
        try out.device_kind.append(arena, kind);
        try out.device_called.append(arena, loaded.deck.deck.devices.calls(devices.model.items[d]));
        const t = devices.terminalsOf(id);
        const first = devices.terminal_start.items[d];
        order.clearRetainingCapacity();
        for (0..t.nets.len) |i| try order.append(arena, @intCast(i));
        std.sort.insertion(u32, order.items, t.roles, rankLess);
        for (order.items) |i| {
            const n = @backingInt(t.nets[i]);
            try out.terminal_net.append(arena, n);
            const inner = if (innerOf(t.roles[i])) |terminal| network.innerNode(@intCast(d), terminal) else null;
            try out.terminal_node.append(arena, inner orelse place.nodeOf(n, local[first + i]));
        }
        try out.terminal_start.append(arena, @intCast(out.terminal_net.items.len));
        const params = devices.paramsOf(id);
        for (params.names, params.measures) |param, measure| {
            const name = topology.card.cardName(kind, param) orelse continue;
            try out.param_name.append(arena, name);
            try out.param_value.append(arena, cardValue(measure));
        }
        // A property program's own names (L11), as it writes them.
        const named = devices.named.of(id);
        for (named.names, named.measures) |name, measure| {
            try out.param_name.append(arena, name);
            try out.param_value.append(arena, cardValue(measure));
        }
        if (lde[d]) |m| try appendLde(arena, m, loaded.grid, out);
        try out.param_start.append(arena, @intCast(out.param_name.items.len));
    }
    try refuseDuplicateDevices(arena, out.device_name.items, why);
}

/// `buildInto` for a file that is written whether or not the circuit can be
/// named strictly: the reference's names when `reference` and its pairing
/// holds, else the layout's, each net its first label no lower net took,
/// as under `pex_partial`. Refused: an unplaceable layer, two devices of
/// one name.
pub fn buildAnywayInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, reference: bool, layout_path: []const u8, network: *const ParasiticNetwork, out: *Subckt, why: *[]const u8) Error!void {
    var partial = loaded.*;
    if (!reference) partial.reference = null;
    partial.deck.deck.pex_models.partial = true;
    try buildInto(arena, &partial, extracted, outputs, layout_path, network, out, why);
    assert(out.net_name.items.len == extracted.nets.netCount());
}

/// Each net's port node in `network` (one of `outputs`' networks, or a
/// corner's, which share its nodes) into `out`, one per layout net: the
/// node of the region its first label sits on, `.ground` for a net with
/// no label. Refused as `buildInto` refuses an unplaceable layer.
pub fn pinNodesInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, network: *const ParasiticNetwork, out: []NodeId) Error!void {
    assert(out.len == extracted.nets.netCount());
    @memset(out, .ground);
    const placed = try placeSites(arena, loaded, extracted, outputs, network);
    const pins = placed.local[placed.local.len - placed.labelled.len ..];
    for (placed.labelled, pins) |n, l| out[n] = placed.place.nodeOf(n, l);
}

/// Sets `keep[node]` (one per node of `network`, cleared first) for every
/// labelled net's port node and every node a device terminal sits on: the
/// nodes a writer names, which a reduction must not eliminate. Refused as
/// `buildInto` refuses an unplaceable layer.
pub fn anchorsInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, network: *const ParasiticNetwork, keep: []bool) Error!void {
    assert(keep.len == network.nodeCount());
    @memset(keep, false);
    const placed = try placeSites(arena, loaded, extracted, outputs, network);
    for (placed.sites.net, placed.local) |n, l| {
        const node = placed.place.nodeOf(n, l);
        if (node != .ground) keep[@backingInt(node)] = true;
    }
    for (network.inner_node.items) |node| keep[@backingInt(node)] = true;
}

/// Each device terminal's node in `network` over `store` and its `nets`
/// (the shapes extracted), one per terminal in the device table's order:
/// the node of the region it touches, `.ground` where none. Refused as
/// `buildInto` refuses an unplaceable layer.
pub fn terminalNodesInto(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, store: *const geom.GeometryStore, nets: *const extract.NetPolys, field_solved: []const u32, network: *const ParasiticNetwork, out: []NodeId) Error!void {
    assert(out.len == extracted.devices.terminal_net.items.len);
    const sites = try sitesOf(arena, loaded, extracted, &.{});
    assert(sites.net.len == out.len);
    const local = try arena.alloc(u32, sites.net.len);
    var refusal: analytical.Refusal = .{};
    analytical.siteNodesInto(arena, store, nets, loaded.deck.deck.connectivity.bare, sites, local, &refusal) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Refused,
    };
    const place: Place = .{ .network = network, .field_solved = field_solved, .lumped = switch (loaded.deck.deck.extraction.kind) {
        .c, .cc => true,
        .r, .rc, .rcc => false,
    } };
    for (sites.net, local, out) |n, l, *o| o.* = place.nodeOf(n, l);
}

/// A device's name by its card's prefix and layout index: `M3`, `Q0`, and
/// `XM3` for a model the deck says is `called` as a subcircuit
/// (topology/card.zig `namePrefix`).
pub fn layoutName(arena: Allocator, kind: @import("ingest").deck.DeviceKind, called: bool, terminals: usize, d: usize) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}{d}", .{ topology.card.namePrefix(kind, called, terminals), d });
}

// ---- private ----

/// Device `d`'s `layoutName` in `extracted`.
fn ownName(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, d: usize) Allocator.Error![]const u8 {
    const devices = &extracted.devices;
    const called = loaded.deck.deck.devices.calls(devices.model.items[d]);
    return layoutName(arena, devices.kind.items[d], called, devices.terminalsOf(@fromBackingInt(@intCast(d))).nets.len, d);
}

/// Each device's layout-dependent effects (report P14) when a
/// `pex_device` line names its model with `lde`, measured as its `lvs lde`
/// row says; null for the rest, and for a device whose gate the
/// measurement does not read (topology/lde/root.zig).
fn ldeOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error![]?lvs.lde.Measured {
    const deck = &loaded.deck.deck;
    const out = try arena.alloc(?lvs.lde.Measured, extracted.devices.len());
    @memset(out, null);
    var rows: std.ArrayList(@import("ingest").deck.LvsLde) = .empty;
    for (deck.lvs.lde) |row| for (deck.pex_models.device.items) |dev| {
        if (dev.lde and std.mem.eql(u8, dev.model, loaded.strings.resolve(row.model))) try rows.append(arena, row);
    };
    if (rows.items.len == 0) return out;
    const design: lvs.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    var measured: std.ArrayList(lvs.lde.Measured) = .empty;
    try lvs.lde.measureInto(arena, design, rows.items, &deck.layers, &loaded.strings, &measured);
    for (measured.items) |m| {
        assert(out[m.device] == null);
        out[m.device] = m;
    }
    return out;
}

/// BSIM4's LOD and WPE instance parameters (BSIM4.6 manual, "Layout-
/// Dependent Parasitics Model"): `sa`, `sb`, `sd` as lengths; with a well
/// `sca`, `scb`, `scc` and the single-edge `sc`. One card is one channel,
/// `nf=1`, so BSIM's per-finger sums are its own `sa` and `sb`.
fn appendLde(arena: Allocator, m: lvs.lde.Measured, grid: geom.Grid, out: *Subckt) Allocator.Error!void {
    assert(m.sa <= m.sb);
    const before = out.param_name.items.len;
    try out.param_name.appendSlice(arena, &.{ "sa", "sb" });
    try out.param_value.appendSlice(arena, &.{ .{ .length = m.sa }, .{ .length = m.sb } });
    if (m.sd) |sd| {
        try out.param_name.append(arena, "sd");
        try out.param_value.append(arena, .{ .length = sd });
    }
    const metre = 1e-6 / @as(f64, @floatFromInt(grid.dbu_per_um));
    if (m.integrals(metre)) |integrals| {
        try out.param_name.appendSlice(arena, &.{ "sca", "scb", "scc", "sc" });
        try out.param_value.appendSlice(arena, &.{ .{ .number = integrals[0] }, .{ .number = integrals[1] }, .{ .number = integrals[2] }, .{ .length = m.single().? } });
    }
    assert(out.param_name.items.len == out.param_value.items.len and out.param_name.items.len > before);
}

/// The terminal a node inside a device may carry for `role`.
fn innerOf(role: topology.TerminalRole) ?extract.network.Terminal {
    return switch (role) {
        .gate => .gate,
        .source => .source,
        .drain => .drain,
        else => null,
    };
}

/// Every device terminal's and labelled net's site (the labelled nets'
/// last, one each in `labelled` order) and the region each sits on.
fn placeSites(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, network: *const ParasiticNetwork) Error!Placed {
    var labelled: std.ArrayList(u32) = .empty;
    for (extracted.ports.net.items) |n| {
        const id = @backingInt(n);
        if (labelled.items.len == 0 or labelled.items[labelled.items.len - 1] != id) try labelled.append(arena, id);
    }
    const sites = try sitesOf(arena, loaded, extracted, labelled.items);
    const local = try arena.alloc(u32, sites.net.len);
    var refusal: analytical.Refusal = .{};
    var nets: extract.NetPolys = .empty;
    const shapes = extractedShapes(loaded, extracted, outputs);
    try nets.buildInto(arena, shapes.poly_net, extracted.nets.netCount());
    analytical.siteNodesInto(arena, shapes.store, &nets, loaded.deck.deck.connectivity.bare, sites, local, &refusal) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Refused,
    };
    const place: Place = .{ .network = network, .field_solved = outputs.field_solved, .lumped = switch (loaded.deck.deck.extraction.kind) {
        .c, .cc => true,
        .r, .rc, .rcc => false,
    } };
    return .{ .sites = sites, .local = local, .labelled = labelled.items, .place = place };
}

/// The shapes PEX extracted: the loaded store, or the one `pex_exclude`
/// erased (pex_exclude.zig), and its per-polygon net column.
fn extractedShapes(loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs) struct { store: *const geom.GeometryStore, poly_net: []const u32 } {
    if (outputs.pex_shapes) |s| return .{ .store = &s.store, .poly_net = s.poly_net.items };
    return .{ .store = &loaded.store, .poly_net = extracted.nets.netColumn() };
}

/// The schematic's names through the comparison's pairing (module doc).
fn pairedNames(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, outputs: *const Outputs, reference: *const @import("ingest").netlist.Netlist, out: *Subckt, device_name: []?[]const u8, why: *[]const u8) Error!void {
    const strings = &loaded.strings;
    const traced = if (outputs.lvs) |*t| t else return refuse(arena, why, "the layout was not compared with its reference (LVS did not run), so no device or net can be named in its terms", .{});
    switch (traced.verdict) {
        .match => {},
        .mismatch => return refuse(arena, why, "the layout does not match its reference: LVS found {d} discrepancies, so no netlist is written", .{traced.found.items.len}),
        .inconclusive => |w| return refuse(arena, why, "the comparison with the reference did not conclude ({t}), so no netlist is written", .{w}),
    }
    if (loaded.provenance.box_cell.items.len != 0) return refuse(arena, why, "the layout places black boxes, whose pins are not one layout net each, so no netlist is written", .{});
    const controls = &loaded.deck.deck.lvs;
    if (controls.connect_implicit.len + controls.connect_explicit.len != 0) return refuse(arena, why, "the deck joins must-connect nets for LVS (`lvs connect_implicit`/`connect_explicit`), whose pieces a netlist cannot keep apart", .{});

    const top = (try reference.top(arena)).?; // LVS matched on the unique top
    out.name = strings.resolve(reference.subckt_name.items[@backingInt(top)]);
    var ref_graph: lvs.Graph = .{};
    try lvs.fromReferenceInto(arena, reference, top, &ref_graph);
    const ld: u32 = @intCast(traced.layout_row_start.items.len - 1);
    const rd: u32 = @intCast(traced.reference_row_start.items.len - 1);
    const mates = traced.reference_mate.items;
    assert(mates.len == @as(usize, rd) + traced.reference_net_origin.items.len);

    // Nets: each pair names its layout net, and maps the reference's.
    const layout_of = try arena.alloc(u32, ref_graph.netCount());
    @memset(layout_of, lvs.compare.unpaired);
    for (mates[rd..], traced.reference_net_origin.items) |mate, ref_row| {
        if (mate == lvs.compare.unpaired) continue;
        const layout_row = traced.layout_net_origin.items[mate - ld];
        out.net_name.items[layout_row] = strings.resolve(ref_graph.net_name.items[ref_row].?);
        layout_of[ref_row] = layout_row;
    }
    for (ref_graph.port_net.items) |p| {
        if (layout_of[p] == lvs.compare.unpaired) return refuse(arena, why, "reference pin {s} pairs with no layout net{s}", .{ strings.resolve(ref_graph.net_name.items[p].?), try unplaced.clause(arena, loaded, strings.resolve(ref_graph.net_name.items[p].?)) });
        try out.pin_net.append(arena, layout_of[p]);
    }

    // Devices: each reduced layout device's rows take its mate's cards,
    // spread evenly when the counts differ.
    const reduced_mate = try arena.alloc(u32, ld);
    @memset(reduced_mate, lvs.compare.unpaired);
    for (mates[0..rd], 0..) |mate, r| if (mate != lvs.compare.unpaired) {
        reduced_mate[mate] = @intCast(r);
    };
    const first_card = reference.devicesOf(top)[0];
    for (reduced_mate, 0..) |mate, g| {
        assert(mate != lvs.compare.unpaired); // a match pairs every device
        const rows = traced.layoutRowsOf(@intCast(g));
        const refs = traced.referenceRowsOf(mate);
        var last: usize = refs.len;
        var again: usize = 0;
        for (rows, 0..) |d, i| {
            const j = i * refs.len / rows.len;
            again = if (j == last) again + 1 else 1;
            last = j;
            const card = try cardName(arena, reference, strings, first_card + refs[j]);
            device_name[d] = if (again == 1) card else try std.fmt.allocPrint(arena, "{s}_{d}", .{ card, again });
        }
    }
    // A device the deck's `lvs ignore` or `filter_unused` left out of the
    // comparison is still drawn: it keeps its layout name.
    for (device_name, 0..) |*name, d| if (name.* == null) {
        name.* = try ownName(arena, loaded, extracted, d);
    };
}

/// The layout's own names (module doc). `partial`: a short or an open
/// is named, not refused: each net, in ascending order, takes its first
/// label (in string order) no lower net took, else none.
fn labelNames(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, layout_path: []const u8, partial: bool, out: *Subckt, device_name: []?[]const u8, why: *[]const u8) Error!void {
    const ports = &extracted.ports;
    out.name = std.fs.path.stem(layout_path);
    var taken: std.AutoHashMapUnmanaged(geom.StrId, void) = .empty;
    for (out.net_name.items, 0..) |*name, n| {
        const id: topology.NetId = @fromBackingInt(@intCast(n));
        const labels = ports.namesOf(id);
        if (labels.len == 0) continue;
        if (!partial) {
            const text = loaded.strings.resolve(labels[0]);
            if (labels.len > 1) return refuse(arena, why, "net {d} carries {d} labels ({s} first), a short no pin can name", .{ n, labels.len, text });
            if (ports.netOf(labels[0]) == null) return refuse(arena, why, "label {s} names {d} nets, an open no pin can join", .{ text, ports.netsOf(labels[0]).len });
        }
        const label = for (labels) |l| {
            if (!(try taken.getOrPut(arena, l)).found_existing) break l;
        } else continue;
        name.* = loaded.strings.resolve(label);
        try out.pin_net.append(arena, @intCast(n));
    }
    for (device_name, 0..) |*name, d| name.* = try ownName(arena, loaded, extracted, d);
}

/// One site per device terminal (in the device table's order), then one
/// per pin: a terminal's box is its device's marker and its layers every
/// terminal layer the deck's statements for that model name; a pin's box
/// is its label's polygon, on that polygon's layer.
fn sitesOf(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, pin_net: []const u32) Allocator.Error!analytical.Sites {
    const store = &loaded.store;
    const devices = &extracted.devices;
    const rec = &loaded.deck.deck.devices;
    var net: std.ArrayList(u32) = .empty;
    var box: std.ArrayList(geom.Bbox) = .empty;
    var layer_start: std.ArrayList(u32) = .empty;
    var layer: std.ArrayList(LayerId) = .empty;
    var layers: std.ArrayList(LayerId) = .empty;
    try layer_start.append(arena, 0);
    for (0..devices.len()) |d| {
        layers.clearRetainingCapacity();
        for (rec.model, rec.kind, 0..) |model, kind, row| {
            if (model != devices.model.items[d] or kind != devices.kind.items[d]) continue;
            for (rec.terminal[rec.terminal_start[row]..rec.terminal_start[row + 1]]) |l| {
                if (std.mem.findScalar(LayerId, layers.items, l) == null) try layers.append(arena, l);
            }
        }
        const marker = store.polyBbox(devices.marker.items[d]);
        for (devices.terminalsOf(@fromBackingInt(@intCast(d))).nets) |n| {
            try net.append(arena, @backingInt(n));
            try box.append(arena, marker);
            try layer.appendSlice(arena, layers.items);
            try layer_start.append(arena, @intCast(layer.items.len));
        }
    }
    const ports = &extracted.ports;
    for (pin_net) |n| {
        try net.append(arena, n);
        // A pin LVS paired with an unlabelled net has no label to sit at.
        const row = std.sort.lowerBound(topology.NetId, ports.net.items, @as(topology.NetId, @fromBackingInt(n)), orderNet);
        if (row < ports.net.items.len and @backingInt(ports.net.items[row]) == n) {
            const poly = ports.poly.items[row];
            try box.append(arena, store.polyBbox(poly));
            try layer.append(arena, store.polyLayer(poly));
        } else try box.append(arena, .{ .xlo = 0, .ylo = 0, .xhi = 0, .yhi = 0 });
        try layer_start.append(arena, @intCast(layer.items.len));
    }
    return .{ .net = net.items, .box = box.items, .layer_start = layer_start.items, .layer = layer.items };
}

/// A reference card's name as a flat netlist calls it: its own at the top,
/// else under its innermost placement's path, ngspice's way: `x1.xm1` for
/// a subcircuit card, `m.x1.m1` for a primitive.
fn cardName(arena: Allocator, reference: *const @import("ingest").netlist.Netlist, strings: *const geom.StrTable, row: u32) Allocator.Error![]const u8 {
    const own = strings.resolve(reference.device_name.items[row]);
    var path: ?[]const u8 = null;
    var span: u32 = std.math.maxInt(u32);
    for (reference.placements.items) |p| {
        if (row < p.devices[0] or row >= p.devices[1] or p.devices[1] - p.devices[0] >= span) continue;
        span = p.devices[1] - p.devices[0];
        path = strings.resolve(p.path);
    }
    const at = path orelse return own;
    if (std.ascii.toLower(own[0]) == 'x') return std.fmt.allocPrint(arena, "{s}.{s}", .{ at, own });
    return std.fmt.allocPrint(arena, "{c}.{s}.{s}", .{ own[0], at, own });
}

/// Two cards of one name are one instance to a simulator.
fn refuseDuplicateDevices(arena: Allocator, names: []const []const u8, why: *[]const u8) Error!void {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (names) |name| {
        if ((try seen.getOrPut(arena, name)).found_existing) return refuse(arena, why, "two devices would both be named {s}", .{name});
    }
}

fn refuse(arena: Allocator, why: *[]const u8, comptime fmt: []const u8, args: anytype) Error {
    why.* = try std.fmt.allocPrint(arena, fmt, args);
    return error.Refused;
}

fn rankLess(roles: []const topology.TerminalRole, a: u32, b: u32) bool {
    return topology.card.cardRank(roles[a]) < topology.card.cardRank(roles[b]);
}

fn orderU32(want: u32, item: u32) std.math.Order {
    return std.math.order(want, item);
}

fn orderNet(want: topology.NetId, item: topology.NetId) std.math.Order {
    return std.math.order(@backingInt(want), @backingInt(item));
}

/// A measure in the card's units: grid units, a share its fraction.
fn cardValue(measure: topology.DeviceMeasure) subckt.Value {
    return switch (measure) {
        .length => |v| .{ .length = @floatFromInt(v) },
        .area => |v| .{ .area = @floatFromInt(v) },
        .count => |v| .{ .count = v },
        .length_share => |s| .{ .length = @as(f64, @floatFromInt(s.length)) / @as(f64, @floatFromInt(s.ways)) },
        .area_share => |s| .{ .area = @as(f64, @floatFromInt(s.area)) / @as(f64, @floatFromInt(s.ways)) },
        .length_ratio => |r| .{ .length = @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)) },
    };
}
