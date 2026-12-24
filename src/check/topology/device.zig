//! Device recognition and terminal binding: one polygon on a recogniser's
//! marker layer is exactly one device, its terminals bound to the nets of
//! the shapes under it. In: a `GeometryStore`, its `NetTable`, and the
//! deck's `DeviceRecognition`. Out: a `DeviceTable`, rows ascending by
//! marker polygon, with the markers no recogniser could bind. Ported from
//! crates/check/src/topology/device.rs (the conduction guard is
//! channel.zig).
//!
//! Contents:
//! - `pub const DeviceId = enum(u32)`, `pub const TerminalRole = union(enum)`, `pub fn roleAt(kind: DeviceKind, position: u8) TerminalRole`
//! - `pub const DeviceParam = enum(u8)`, `pub const DeviceMeasure = union(enum)`
//! - `pub const Terminals = struct { nets: []const NetId, roles: []const TerminalRole }`,
//!   `pub const Params = struct { names: []const DeviceParam, measures: []const DeviceMeasure }`
//! - `pub const DeviceTable = struct`, `deinit`, `len(t: *const DeviceTable) u32`,
//!   `terminalsOf(t: *const DeviceTable, device: DeviceId) Terminals`,
//!   `paramsOf(t: *const DeviceTable, device: DeviceId) Params`,
//!   `devicesOn(t: *const DeviceTable, net: NetId) []const DeviceId`
//! - `pub fn recogniseInto(scratch: Allocator, gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, recognition: *const DeviceRecognition, out: *DeviceTable) Allocator.Error!void`

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const SpatialIndex = geom.index.SpatialIndex;
const Pair = geom.index.Pair;
const deck = @import("ingest").deck;
const DeviceKind = deck.DeviceKind;
const DeviceRecognition = deck.DeviceRecognition;
const DeviceValue = deck.DeviceValue;
const DeviceGeometry = deck.DeviceGeometry;
const Holes = @import("../rects.zig").Holes;
const keep = @import("keep.zig");
const meet = @import("meet.zig");
const net = @import("net.zig");
const NetId = net.NetId;
const measuring = @import("measure/root.zig");
const Measurer = measuring.Measurer;
const Mos = measuring.Mos;
const params = @import("measure/params.zig");
const NetTable = net.NetTable;
const param = @import("param.zig");
const Axis = @import("axis.zig").Axis;
const Sides = @import("axis.zig").Sides;

/// One recognised device: its row, ascending by marker polygon.
pub const DeviceId = enum(u32) { _ };

/// Which terminal a net attaches to, by family and position (the deck's
/// `terminals [..]` order): MOS gate, source, drain, bulk; BJT base,
/// emitter, collector; every other position, and every passive's, `pin`.
/// LVS treats source and drain as one, and a resistor's or inductor's two
/// ends as one.
pub const TerminalRole = union(enum) {
    gate,
    source,
    drain,
    /// Dropped from the reference when the layout extracts none.
    bulk,
    base,
    /// Never interchangeable with `collector`.
    emitter,
    collector,
    /// A passive's terminal by position, or a cell's pin by its port
    /// position: up to `ingest.netlist.max_cell_pins` of them.
    pin: u16,
};

pub const DeviceParam = param.DeviceParam;
pub const DeviceMeasure = param.DeviceMeasure;

pub const Terminals = struct { nets: []const NetId, roles: []const TerminalRole };

pub const Params = struct { names: []const DeviceParam, measures: []const DeviceMeasure };

/// Every device recognised. Row `k` is `DeviceId` `k`; every terminal is on
/// a real net (a marker that cannot bind every terminal is no device, and
/// is listed in `refused_*`). Invariant: `terminal_start` and `param_start`
/// are CSR, one longer than `kind`; `net_start` CSR over `net_device`.
pub const DeviceTable = struct {
    kind: std.ArrayList(DeviceKind) = .empty,
    marker: std.ArrayList(PolyId) = .empty,
    model: std.ArrayList(StrId) = .empty,
    /// The deck's `device` row that recognised it; a table built by hand
    /// may leave it short.
    recogniser: std.ArrayList(u32) = .empty,
    terminal_start: std.ArrayList(u32) = .empty,
    terminal_net: std.ArrayList(NetId) = .empty,
    terminal_role: std.ArrayList(TerminalRole) = .empty,
    param_start: std.ArrayList(u32) = .empty,
    param_name: std.ArrayList(DeviceParam) = .empty,
    param_measure: std.ArrayList(DeviceMeasure) = .empty,
    /// The recogniser's stated coefficients, from which LVS computes `r` and
    /// `c`; the default where the deck's table is short.
    value: std.ArrayList(DeviceValue) = .empty,
    /// Markers that are no device, ascending: each with the terminals the
    /// first recogniser naming its layer bound, of how many it lists.
    refused_marker: std.ArrayList(PolyId) = .empty,
    refused_bound: std.ArrayList(u32) = .empty,
    refused_listed: std.ArrayList(u32) = .empty,
    /// The MOS devices, ascending, with no `w` and `l` because their row
    /// measures the marker's box and the box is not the channel.
    bent: std.ArrayList(DeviceId) = .empty,
    net_start: std.ArrayList(u32) = .empty,
    net_device: std.ArrayList(DeviceId) = .empty,
    /// Each device's property-program measures (L11) under names no fixed
    /// measure of it has; empty when no recogniser has a program.
    named: @import("props/root.zig").NamedTable = .{},

    pub fn deinit(t: *DeviceTable, gpa: Allocator) void {
        inline for (@typeInfo(DeviceTable).@"struct".field_names) |name| @field(t, name).deinit(gpa);
    }

    pub fn len(t: *const DeviceTable) u32 {
        return @intCast(t.kind.items.len);
    }

    /// One device's terminals in the recogniser's layer order.
    pub fn terminalsOf(t: *const DeviceTable, device: DeviceId) Terminals {
        const d = @backingInt(device);
        const from = t.terminal_start.items[d];
        const to = t.terminal_start.items[d + 1];
        return .{ .nets = t.terminal_net.items[from..to], .roles = t.terminal_role.items[from..to] };
    }

    pub fn paramsOf(t: *const DeviceTable, device: DeviceId) Params {
        const d = @backingInt(device);
        const from = t.param_start.items[d];
        const to = t.param_start.items[d + 1];
        return .{ .names = t.param_name.items[from..to], .measures = t.param_measure.items[from..to] };
    }

    /// The devices attached to a net, ascending, each once; empty for none.
    pub fn devicesOn(t: *const DeviceTable, n: NetId) []const DeviceId {
        if (n == .none) return &.{};
        const i = @backingInt(n);
        return t.net_device.items[t.net_start.items[i]..t.net_start.items[i + 1]];
    }
};

/// No polygon: a terminal drawn in pieces, or not measured.
const no_poly: PolyId = @fromBackingInt(std.math.maxInt(u32));

/// A bound marker: its polygon, recogniser row, offset into `bound`, axis,
/// its fin count when the row names a `fins` layer, and whether the row
/// measures (`DeviceGeometry`).
const Match = struct {
    marker: PolyId,
    row: u32,
    at: u32,
    axis: Axis,
    fins: ?u32,
    how: DeviceGeometry,

    fn lessThan(_: void, a: Match, b: Match) bool {
        return @backingInt(a.marker) < @backingInt(b.marker);
    }
};

/// One terminal layer's index, shared by every recogniser naming it, and
/// that layer's polygons touching another of it (null until a recogniser
/// measures a terminal there).
const TerminalIndex = struct { layer: LayerId, index: SpatialIndex, pieced: ?std.ArrayList(PolyId) };

/// `recogniseInto`'s working tables, dead on return.
const Work = struct {
    role: std.ArrayList(TerminalRole) = .empty,
    indexes: std.ArrayList(TerminalIndex) = .empty,
    pairs: std.ArrayList(Pair) = .empty,
    exact: std.ArrayList(Pair) = .empty,
    bind: std.ArrayList(NetId) = .empty,
    bind_poly: std.ArrayList(PolyId) = .empty,
    /// Per position, its shape's lowest polygon, lone or not; `no_poly`
    /// for a surplus shape's net.
    bind_shape: std.ArrayList(PolyId) = .empty,
    /// Per marker of the row being bound: what its source and drain, or its
    /// ends, lie against.
    sides: std.ArrayList(Sides) = .empty,
    /// Per marker of the row being bound: the fin shapes under it.
    fin_count: std.ArrayList(u32) = .empty,
    positions: std.ArrayList(usize) = .empty,
    group: std.ArrayList(usize) = .empty,
    shapes: std.ArrayList(PolyId) = .empty,
    alone: std.ArrayList(bool) = .empty,
    distinct: std.ArrayList(NetId) = .empty,
    matched: std.ArrayList(Match) = .empty,
    bound: std.ArrayList(NetId) = .empty,
    bound_poly: std.ArrayList(PolyId) = .empty,
    bound_shape: std.ArrayList(PolyId) = .empty,
    /// The regions of the layers a `measure` row reads.
    measurer: Measurer = .{},
    served: std.ArrayList(PolyId) = .empty,
    /// `(marker, emitter shape)` of every `measure emitters` row, sorted
    /// by marker before devices are emitted.
    emitter_pairs: std.ArrayList([2]u32) = .empty,
    /// `(net, device)` per terminal, deduplicated before the index.
    attach: std.ArrayList([2]u32) = .empty,

    fn deinit(w: *Work, gpa: Allocator) void {
        for (w.indexes.items) |*t| {
            t.index.deinit(gpa);
            if (t.pieced) |*p| p.deinit(gpa);
        }
        inline for (@typeInfo(Work).@"struct".field_names) |name| @field(w, name).deinit(gpa);
    }
};

/// The role of terminal `position` in family `kind`.
pub fn roleAt(kind: DeviceKind, position: u8) TerminalRole {
    const named: []const TerminalRole = switch (kind) {
        .mos => &.{ .gate, .source, .drain, .bulk },
        .bjt => &.{ .base, .emitter, .collector },
        // A PDK resistor's or capacitor's third pin is its body (report id
        // L15): a bulk, never one of its ends.
        .resistor, .capacitor => &.{ .{ .pin = 0 }, .{ .pin = 1 }, .bulk },
        .diode, .inductor, .cell => &.{},
    };
    return if (position < named.len) named[position] else .{ .pin = position };
}

/// Recognises every device the deck describes into `out` (cleared and
/// refilled). Each polygon on a marker layer is a candidate (a hole row is
/// part of its polygon, never a marker). A terminal polygon is under the
/// marker when they share a point; so is a fin, and a `mos` row naming a
/// `fins` layer is sized by its fin shapes under the marker (`nfin`),
/// touching ones counted once, and measures no `w`. Polygons under it that
/// touch are one shape; each position needs a shape of its own, positions naming one
/// layer taking its shapes in ascending row order. More shapes than
/// positions are terminals drawn apart when their nets are exactly as many
/// as the positions (one net each, in order of each net's lowest shape) or
/// all one net; any other surplus refuses the marker. Of two recognisers
/// binding one marker the earlier row wins; a marker none binds is listed
/// as refused. `out` grows by `gpa`, everything else by `scratch`. `nets`
/// must come from `store`. Asserts fewer than 256 terminals a recogniser.
pub fn recogniseInto(scratch: Allocator, gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, recognition: *const DeviceRecognition, out: *DeviceTable) Allocator.Error!void {
    var built: DeviceTable = .{};
    defer built.deinit(scratch);
    try recognise(scratch, store, nets, recognition, &built);
    try keep.copyInto(gpa, &built, out);
}

// ---- private ----

/// `recogniseInto` with every table in `gpa`, into an empty `out`.
fn recognise(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, recognition: *const DeviceRecognition, out: *DeviceTable) Allocator.Error!void {
    try out.terminal_start.append(gpa, 0);
    try out.param_start.append(gpa, 0);
    var w: Work = .{};
    defer w.deinit(gpa);
    // Roles, indexed by the recogniser's terminal offsets.
    for (0..recognition.kind.len) |row| {
        const width = terminalsOfRow(recognition, row).len;
        assert(width < 256);
        for (0..width) |position| try w.role.append(gpa, roleAt(recognition.kind[row], @intCast(position)));
    }
    for (0..recognition.kind.len) |row| try bindRow(gpa, store, nets, recognition, row, &w, out);

    // Stable, so of two recognisers matching one marker the earlier wins.
    std.mem.sort(Match, w.matched.items, {}, Match.lessThan);
    dedupMatches(&w.matched);
    try settleRefused(gpa, out, w.matched.items);

    // Every source or drain polygon once per MOS it serves, sorted, so a
    // shared diffusion's count is the length of its run.
    for (w.matched.items) |m| {
        if (recognition.kind[m.row] != .mos) continue;
        const from = recognition.terminal_start[m.row];
        for (from..recognition.terminal_start[m.row + 1]) |slot| switch (w.role.items[slot]) {
            .source, .drain => {
                const poly = w.bound_poly.items[m.at + slot - from];
                if (poly != no_poly) try w.served.append(gpa, poly);
                const shape = w.bound_shape.items[m.at + slot - from];
                if (m.how == .edges and shape != no_poly) try w.measurer.serve(gpa, shape);
            },
            .gate, .bulk, .base, .emitter, .collector, .pin => {},
        };
    }
    std.mem.sortUnstable(PolyId, w.served.items, {}, lessPoly);
    std.mem.sortUnstable([2]u32, w.emitter_pairs.items, {}, params.lessPair);
    w.measurer.settle();
    for (w.matched.items, 0..) |m, device| try emitDevice(gpa, store, nets, recognition, &w, m, @intCast(device), out);
    // A recogniser's property program (L11) over its devices, by batch.
    if (recognition.code.programs.len > 0) try @import("props/root.zig").applyMatched(gpa, store, &nets.holes, recognition, w.matched.items, w.bound_poly.items, w.served.items, out);
    try buildReverseIndex(gpa, nets, w.attach.items, out);
}

fn terminalsOfRow(recognition: *const DeviceRecognition, row: usize) []const LayerId {
    return recognition.terminal[recognition.terminal_start[row]..recognition.terminal_start[row + 1]];
}

fn lessPoly(_: void, a: PolyId, b: PolyId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn containsPoly(sorted: []const PolyId, p: PolyId) bool {
    return std.sort.binarySearch(PolyId, sorted, p, struct {
        fn order(want: PolyId, item: PolyId) std.math.Order {
            return std.math.order(@backingInt(want), @backingInt(item));
        }
    }.order) != null;
}

/// Binds every marker of one recogniser row, appending the bound ones to
/// `w.matched` and the rest to `out`'s refused columns.
fn bindRow(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, recognition: *const DeviceRecognition, row: usize, w: *Work, out: *DeviceTable) Allocator.Error!void {
    const terminals = terminalsOfRow(recognition, row);
    const width = terminals.len;
    const kind = recognition.kind[row];
    const how: DeviceGeometry = if (row < recognition.measure.len) recognition.measure[row] else .box;
    assert(how == .box or how == params.ownGeometry(kind));
    const markers = store.polysOnLayer(recognition.marker[row]);
    if (markers.len() == 0) return;
    try w.bind.resize(gpa, markers.len() * width);
    @memset(w.bind.items, .none);
    try w.bind_poly.resize(gpa, markers.len() * width);
    @memset(w.bind_poly.items, no_poly);
    try w.bind_shape.resize(gpa, markers.len() * width);
    @memset(w.bind_shape.items, no_poly);
    try w.sides.resize(gpa, markers.len());
    @memset(w.sides.items, .{});
    for (terminals, 0..) |layer, k| {
        // The first position naming a layer fills them all.
        if (std.mem.indexOfScalar(LayerId, terminals[0..k], layer) != null) continue;
        w.positions.clearRetainingCapacity();
        for (terminals, 0..) |named, position| if (named == layer) try w.positions.append(gpa, position);
        var votes_axis = false;
        var measured = false;
        for (w.positions.items) |position| switch (roleAt(kind, @intCast(position))) {
            .source, .drain => {
                votes_axis = votes_axis or kind == .mos;
                measured = measured or kind == .mos;
            },
            .emitter => measured = measured or kind == .bjt,
            // A resistor's ends: its current runs between them.
            .pin => votes_axis = votes_axis or kind == .resistor,
            .gate, .bulk, .base, .collector => {},
        };
        const ti = try terminalIndex(gpa, store, nets, layer, measured, w);
        if (params.readsRegions(how, measured, roleAt(kind, @intCast(w.positions.items[0])))) try w.measurer.measureLayer(gpa, store, &nets.holes, &ti.index, layer);
        const emitter_layer = how == .emitters and std.mem.indexOfScalar(usize, w.positions.items, 1) != null;
        try geom.index.crossLayerPairsInto(gpa, store, recognition.marker[row], &ti.index, 0, &w.pairs);
        // Box-only hits must not bind: a spurious low-id pair would win.
        try meet.retainIntersectingInto(gpa, store, &nets.holes, w.pairs.items, &w.exact);
        const pieced: []const PolyId = if (ti.pieced) |p| p.items else &.{};
        // `exact` ascends by `(marker, terminal)`: one run per marker.
        var from: usize = 0;
        while (from < w.exact.items.len) {
            const marker = w.exact.items[from].a;
            var to = from;
            while (to < w.exact.items.len and w.exact.items[to].a == marker) to += 1;
            const run = w.exact.items[from..to];
            from = to;
            const offset = @backingInt(marker) - markers.start;
            if (votes_axis) for (run) |hit| w.sides.items[offset].add(store, &nets.holes, store.polyBbox(marker), hit.b);
            try groupShapes(gpa, store, nets, run, w);
            if (emitter_layer) for (w.shapes.items) |s| try w.emitter_pairs.append(gpa, .{ @backingInt(marker), @backingInt(s) });
            try fillPositions(gpa, nets, pieced, w, w.bind.items[offset * width ..][0..width], w.bind_poly.items[offset * width ..][0..width], w.bind_shape.items[offset * width ..][0..width]);
        }
    }
    const fin_layer: ?LayerId = if (kind == .mos and row < recognition.fins.len) recognition.fins[row] else null;
    if (fin_layer) |fin| try countFins(gpa, store, nets, recognition.marker[row], fin, markers.start, markers.len(), w);
    for (0..markers.len()) |offset| {
        const marker: PolyId = @fromBackingInt(@intCast(markers.start + offset));
        const slots = w.bind.items[offset * width ..][0..width];
        // A hole binds nothing, being no material, and is its outer's.
        if (nets.holes.isHole(marker)) continue;
        if (std.mem.indexOfScalar(NetId, slots, .none) != null) {
            var filled: u32 = 0;
            for (slots) |s| filled += @intFromBool(s != .none);
            try out.refused_marker.append(gpa, marker);
            try out.refused_bound.append(gpa, filled);
            try out.refused_listed.append(gpa, @intCast(width));
            continue;
        }
        try w.matched.append(gpa, .{
            .marker = marker,
            .row = @intCast(row),
            .at = @intCast(w.bound.items.len),
            .axis = w.sides.items[offset].axisOf(store, &nets.holes, marker, kind),
            .fins = if (fin_layer != null) w.fin_count.items[offset] else null,
            .how = how,
        });
        try w.bound.appendSlice(gpa, slots);
        try w.bound_poly.appendSlice(gpa, w.bind_poly.items[offset * width ..][0..width]);
        try w.bound_shape.appendSlice(gpa, w.bind_shape.items[offset * width ..][0..width]);
    }
}

/// `layer`'s shared index, built on first use, with its touching polygons
/// once a recogniser measures a terminal there.
fn terminalIndex(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, layer: LayerId, measured: bool, w: *Work) Allocator.Error!*TerminalIndex {
    const ti = for (w.indexes.items) |*t| {
        if (t.layer == layer) break t;
    } else blk: {
        try w.indexes.append(gpa, .{ .layer = layer, .index = .empty, .pieced = null });
        const t = &w.indexes.items[w.indexes.items.len - 1];
        try t.index.build(gpa, store, layer);
        break :blk t;
    };
    if (measured and ti.pieced == null) {
        // A piece is not the terminal (testing-plan F16).
        try geom.index.candidatePairsInto(gpa, store, &ti.index, 0, &w.pairs);
        try meet.retainIntersectingInto(gpa, store, &nets.holes, w.pairs.items, &w.exact);
        var touched: std.ArrayList(PolyId) = .empty;
        errdefer touched.deinit(gpa);
        for (w.exact.items) |p| try touched.appendSlice(gpa, &.{ p.a, p.b });
        std.mem.sortUnstable(PolyId, touched.items, {}, lessPoly);
        var kept: usize = 0;
        for (touched.items) |p| {
            if (kept > 0 and touched.items[kept - 1] == p) continue;
            touched.items[kept] = p;
            kept += 1;
        }
        touched.shrinkRetainingCapacity(kept);
        ti.pieced = touched;
    }
    return ti;
}

/// One marker's polygons on one layer grouped into shapes (touching or
/// overlapping polygons are one, named by the lowest), into `w.shapes`, with
/// whether each is a lone polygon into `w.alone`.
/// ponytail: pairwise over one marker's polygons on one layer, a handful in
/// practice; sweep them if a marker covers hundreds.
fn groupShapes(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, run: []const Pair, w: *Work) Allocator.Error!void {
    try w.group.resize(gpa, run.len);
    for (w.group.items, 0..) |*g, i| g.* = i;
    for (0..run.len) |i| for (0..i) |j| {
        if (!try meet.polysIntersect(gpa, store, &nets.holes, run[i].b, run[j].b)) continue;
        const a = root(w.group.items, i);
        const b = root(w.group.items, j);
        w.group.items[@max(a, b)] = @min(a, b);
    };
    w.shapes.clearRetainingCapacity();
    w.alone.clearRetainingCapacity();
    for (0..run.len) |i| {
        if (root(w.group.items, i) != i) continue;
        try w.shapes.append(gpa, run[i].b);
        var lone = true;
        for (0..run.len) |j| lone = lone and (j == i or root(w.group.items, j) != i);
        try w.alone.append(gpa, lone);
    }
}

/// Fills one marker's positions on one layer from `w.shapes`.
fn fillPositions(gpa: Allocator, nets: *const NetTable, pieced: []const PolyId, w: *Work, slots: []NetId, polys: []PolyId, shapes: []PolyId) Allocator.Error!void {
    const positions = w.positions.items;
    if (w.shapes.items.len <= positions.len) {
        // The r-th shape fills the r-th position; too few leave one with no
        // shape of its own, which refuses the marker.
        for (positions[0..w.shapes.items.len], w.shapes.items, w.alone.items) |position, terminal, lone| {
            slots[position] = nets.netOf(terminal);
            polys[position] = if (lone and !containsPoly(pieced, terminal)) terminal else no_poly;
            shapes[position] = terminal;
        }
        return;
    }
    // More shapes than positions: their nets, each at its lowest shape,
    // decide whether the surplus is terminals drawn apart on one net.
    w.distinct.clearRetainingCapacity();
    for (w.shapes.items) |terminal| {
        const n = nets.netOf(terminal);
        if (std.mem.indexOfScalar(NetId, w.distinct.items, n) == null) try w.distinct.append(gpa, n);
    }
    const unique = w.distinct.items.len;
    for (positions, 0..) |position, k| {
        // Two gates under one implant: refused.
        slots[position] = if (unique == positions.len) w.distinct.items[k] else if (unique == 1) w.distinct.items[0] else .none;
    }
}

/// The group of entry `at` in a parent forest whose roots are the lowest.
fn root(group: []const usize, at: usize) usize {
    var i = at;
    while (group[i] != i) i = group[i];
    return i;
}

/// The fin shapes under each of one row's `count` markers, rows from
/// `first`, into `w.fin_count`: the `fin` polygons sharing a point with the
/// marker, touching ones one shape, as a terminal's shapes are grouped.
fn countFins(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, marker_layer: LayerId, fin: LayerId, first: u32, count: usize, w: *Work) Allocator.Error!void {
    try w.fin_count.resize(gpa, count);
    @memset(w.fin_count.items, 0);
    const ti = try terminalIndex(gpa, store, nets, fin, false, w);
    try geom.index.crossLayerPairsInto(gpa, store, marker_layer, &ti.index, 0, &w.pairs);
    try meet.retainIntersectingInto(gpa, store, &nets.holes, w.pairs.items, &w.exact);
    // `exact` ascends by `(marker, fin)`: one run per marker.
    var from: usize = 0;
    while (from < w.exact.items.len) {
        const marker = w.exact.items[from].a;
        var to = from;
        while (to < w.exact.items.len and w.exact.items[to].a == marker) to += 1;
        try groupShapes(gpa, store, nets, w.exact.items[from..to], w);
        w.fin_count.items[@backingInt(marker) - first] = @intCast(w.shapes.items.len);
        from = to;
    }
}

fn dedupMatches(matched: *std.ArrayList(Match)) void {
    var kept: usize = 0;
    for (matched.items) |m| {
        if (kept > 0 and matched.items[kept - 1].marker == m.marker) continue;
        matched.items[kept] = m;
        kept += 1;
    }
    matched.shrinkRetainingCapacity(kept);
}

/// Refused markers ascending, each once as its earliest recogniser refused
/// it, and none another recogniser bound.
fn settleRefused(gpa: Allocator, out: *DeviceTable, matched: []const Match) Allocator.Error!void {
    const n = out.refused_marker.items.len;
    const perm = try gpa.alloc(u32, n);
    defer gpa.free(perm);
    for (perm, 0..) |*p, i| p.* = @intCast(i);
    std.mem.sort(u32, perm, out.refused_marker.items, struct {
        fn less(m: []const PolyId, a: u32, b: u32) bool {
            return @backingInt(m[a]) < @backingInt(m[b]);
        }
    }.less);
    const marker = try gpa.dupe(PolyId, out.refused_marker.items);
    defer gpa.free(marker);
    const bound = try gpa.dupe(u32, out.refused_bound.items);
    defer gpa.free(bound);
    const listed = try gpa.dupe(u32, out.refused_listed.items);
    defer gpa.free(listed);
    out.refused_marker.clearRetainingCapacity();
    out.refused_bound.clearRetainingCapacity();
    out.refused_listed.clearRetainingCapacity();
    for (perm) |p| {
        const m = marker[p];
        const last = out.refused_marker.items;
        if (last.len > 0 and last[last.len - 1] == m) continue;
        const taken = for (matched) |x| {
            if (x.marker == m) break true;
        } else false;
        if (taken) continue;
        out.refused_marker.appendAssumeCapacity(m);
        out.refused_bound.appendAssumeCapacity(bound[p]);
        out.refused_listed.appendAssumeCapacity(listed[p]);
    }
}

/// Appends one matched device's row: kind, marker, model, terminals, and
/// its measured parameters.
fn emitDevice(gpa: Allocator, store: *const GeometryStore, nets: *const NetTable, recognition: *const DeviceRecognition, w: *Work, m: Match, device: u32, out: *DeviceTable) Allocator.Error!void {
    const span_from = recognition.terminal_start[m.row];
    const span_len = recognition.terminal_start[m.row + 1] - span_from;
    const nets_of = w.bound.items[m.at..][0..span_len];
    const kind = recognition.kind[m.row];
    try out.kind.append(gpa, kind);
    try out.marker.append(gpa, m.marker);
    try out.model.append(gpa, recognition.model[m.row]);
    try out.recogniser.append(gpa, m.row);
    try out.terminal_net.appendSlice(gpa, nets_of);
    try out.terminal_role.appendSlice(gpa, w.role.items[span_from..][0..span_len]);
    try out.terminal_start.append(gpa, @intCast(out.terminal_net.items.len));
    // `measure edges`: the gate's edges shared with its source and drain
    // (measure/root.zig). Positions 1 and 2 are a MOS's source and drain.
    const geometry: Mos = if (m.how != .edges) .{} else blk: {
        assert(kind == .mos and span_len >= 3);
        const sides = [2]PolyId{ w.bound_shape.items[m.at + 1], w.bound_shape.items[m.at + 2] };
        if (sides[0] == no_poly or sides[1] == no_poly) break :blk .{};
        break :blk try w.measurer.mos(gpa, store, &nets.holes, m.marker, sides);
    };
    if (m.how == .edges) {
        if (m.fins == null) if (geometry.width) |v| try pushParam(gpa, out, .width, v);
        if (geometry.length) |v| try pushParam(gpa, out, .length, v);
    } else if (m.how == .box and (kind == .mos or kind == .resistor) and m.axis != .unknown) {
        // W and L from the marker's box: L along the channel or body, W
        // across. A finned MOS is sized by its fins and has no W; a gate
        // that is no box has no axis (`Sides.axisOf`), a bent resistor
        // reads its box (`measure path` reads its centre path).
        const b = store.polyBbox(m.marker);
        const ex = b.xhi - b.xlo;
        const ey = b.yhi - b.ylo;
        const along_x = m.axis == .x;
        if (m.fins == null) try pushParam(gpa, out, .width, .{ .length = if (along_x) ey else ex });
        try pushParam(gpa, out, .length, .{ .length = if (along_x) ex else ey });
    } else if (m.how == .box and kind == .mos) try out.bent.append(gpa, @fromBackingInt(device));
    const value: DeviceValue = if (m.row < recognition.value.len) recognition.value[m.row] else .{};
    if (m.fins) |count| try params.finnedInto(gpa, out, count, geometry, value);
    if (kind == .mos) try pushParam(gpa, out, .fingers, .{ .count = 1 });
    const own = measuring.areaAndPerimeter(store, &nets.holes, m.marker);
    try pushParam(gpa, out, .area, .{ .area = own.area });
    try pushParam(gpa, out, .perimeter, .{ .length = own.perimeter });
    if (m.how != .box and m.how != .edges) try params.measuredInto(gpa, store, &nets.holes, &w.measurer, .{
        .kind = kind,
        .marker = m.marker,
        .shapes = w.bound_shape.items[m.at..][0..span_len],
        .emitters = params.emittersOf(w.emitter_pairs.items, m.marker),
        .corner_milli = params.cornerMilli(value),
        .area = own.area,
    }, out);
    // A terminal's own area and perimeter, where it is one polygon (F16).
    for (w.role.items[span_from..][0..span_len], 0..) |role, slot| {
        const names: [2]DeviceParam = switch (role) {
            .source => if (kind == .mos) .{ .source_area, .source_perimeter } else continue,
            .drain => if (kind == .mos) .{ .drain_area, .drain_perimeter } else continue,
            // `measure emitters` gave every emitter's already.
            .emitter => if (kind == .bjt and m.how != .emitters) .{ .emitter_area, .emitter_perimeter } else continue,
            .gate, .bulk, .base, .collector, .pin => continue,
        };
        if (m.how == .edges) {
            const region = if (role == .source) geometry.source else if (role == .drain) geometry.drain else null;
            if (region) |pair| for (names, pair) |name, v| try pushParam(gpa, out, name, v);
            continue;
        }
        const poly = w.bound_poly.items[m.at + slot];
        if (poly == no_poly) continue;
        const t = measuring.areaAndPerimeter(store, &nets.holes, poly);
        if (kind == .mos) {
            const lo = std.sort.lowerBound(PolyId, w.served.items, poly, orderPoly);
            const hi = std.sort.upperBound(PolyId, w.served.items, poly, orderPoly);
            const ways: u32 = @intCast(hi - lo);
            try pushParam(gpa, out, names[0], .{ .area_share = .{ .area = t.area, .ways = ways } });
            try pushParam(gpa, out, names[1], .{ .length_share = .{ .length = t.perimeter, .ways = ways } });
        } else {
            try pushParam(gpa, out, names[0], .{ .area = t.area });
            try pushParam(gpa, out, names[1], .{ .length = t.perimeter });
        }
    }
    try out.param_start.append(gpa, @intCast(out.param_name.items.len));
    try out.value.append(gpa, value);
    for (nets_of) |n| try w.attach.append(gpa, .{ @backingInt(n), device });
}

fn orderPoly(want: PolyId, item: PolyId) std.math.Order {
    return std.math.order(@backingInt(want), @backingInt(item));
}

fn pushParam(gpa: Allocator, out: *DeviceTable, name: DeviceParam, measure: DeviceMeasure) Allocator.Error!void {
    try out.param_name.append(gpa, name);
    try out.param_measure.append(gpa, measure);
}

/// The devices attached to each net, CSR, each device once per net.
fn buildReverseIndex(gpa: Allocator, nets: *const NetTable, attach: [][2]u32, out: *DeviceTable) Allocator.Error!void {
    std.mem.sortUnstable([2]u32, attach, {}, struct {
        fn less(_: void, a: [2]u32, b: [2]u32) bool {
            return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
        }
    }.less);
    const count = nets.netCount();
    try out.net_start.resize(gpa, @as(usize, count) + 1);
    @memset(out.net_start.items, 0);
    var prev: ?[2]u32 = null;
    for (attach) |a| {
        assert(a[0] < count);
        if (prev != null and std.mem.eql(u32, &prev.?, &a)) continue;
        prev = a;
        out.net_start.items[a[0] + 1] += 1;
        try out.net_device.append(gpa, @fromBackingInt(a[1]));
    }
    for (1..out.net_start.items.len) |i| out.net_start.items[i] += out.net_start.items[i - 1];
    assert(out.net_start.items[count] == out.net_device.items.len);
}
