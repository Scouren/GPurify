//! Antenna repair as output edits (catalog ERC-A17): for one gate a row
//! found, the boxes to add and remove that cut its charge path, written
//! into a `Delta` the caller applies to the layout (and re-checks). Three
//! edits, each on drawn rectangles only:
//! - jumper: a gap cut across the gate's longest wire on a layer, just past
//!   the cuts that bring the gate up to it, bridged on the layer above by
//!   two cuts; the far part joins the gate only when the layer above is
//!   etched.
//! - layer hop: the far part of that wire moved to the layer above, one
//!   cut at the hop.
//! - diode: a square junction of at least the hinted area on a free corner
//!   of the gate's shape on a conductor, one cut joining them.
//! An edit that would touch another net, or that finds no room, is not
//! written (false). In: the design, the etch stack, the gate polygon.
//! Out: the delta's rows. This port's own (report id E38).
//!
//! Contents:
//! - `pub const Op = enum(u8) { add, remove }`, `pub const Delta = struct`, `deinit`, `len(d) usize`
//! - `pub const Jumper = struct`, `pub const Diode = struct`
//! - `pub fn jumperInto(gpa: Allocator, design: Design, stack: Stack, j: Jumper, gate: PolyId, scratch: *Scratch, out: *Delta) Allocator.Error!bool`
//! - `pub fn diodeInto(gpa: Allocator, design: Design, stack: Stack, d: Diode, gate: PolyId, area: DbuArea, scratch: *Scratch, out: *Delta) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const NetId = @import("../../topology/net.zig").NetId;
const head_ = @import("../head.zig");
const Design = head_.Design;
const Scratch = @import("../scratch.zig").Scratch;
const tables = @import("tables.zig");
const Stack = tables.Stack;
const stage_ = @import("stage.zig");

/// Whether a delta row adds its box to its layer or cuts it out.
pub const Op = enum(u8) { add, remove };

/// The edits, one row per box (SoA), in the order the caller applies them:
/// removals of a wire before the additions that bridge it.
pub const Delta = struct {
    layer: std.ArrayList(LayerId) = .empty,
    box: std.ArrayList(Bbox) = .empty,
    op: std.ArrayList(Op) = .empty,

    pub fn deinit(d: *Delta, gpa: Allocator) void {
        d.layer.deinit(gpa);
        d.box.deinit(gpa);
        d.op.deinit(gpa);
    }

    pub fn len(d: *const Delta) usize {
        assert(d.layer.items.len == d.box.items.len);
        assert(d.op.items.len == d.box.items.len);
        return d.layer.items.len;
    }

    fn push(d: *Delta, gpa: Allocator, layer: LayerId, box: Bbox, op: Op) Allocator.Error!void {
        assert(box.xlo < box.xhi and box.ylo < box.yhi);
        try d.layer.append(gpa, layer);
        try d.box.append(gpa, box);
        try d.op.append(gpa, op);
    }
};

/// A jumper or layer hop on `wire`, up to `upper` through `cut`: cuts
/// `cut_side` square, enclosed by `enclosure` on both layers, the gap
/// `gap` long.
pub const Jumper = struct {
    wire: LayerId,
    upper: LayerId,
    cut: LayerId,
    cut_side: Dbu,
    enclosure: Dbu,
    gap: Dbu,
    /// Move the far part up instead of bridging a gap.
    hop: bool = false,
};

/// A protection diode drawn on every layer of `layers` (a junction and its
/// implants, as the deck derives it), joined to the gate's shape on
/// `conductor` through `cut`, `cut_side` square, enclosed by `enclosure`.
pub const Diode = struct {
    layers: []const LayerId,
    conductor: LayerId,
    cut: LayerId,
    cut_side: Dbu,
    enclosure: Dbu,
};

/// Builds a box from an axis span and a cross span.
const Orient = struct {
    along_x: bool,

    fn box(o: Orient, along: [2]Dbu, across: [2]Dbu) Bbox {
        return if (o.along_x)
            .{ .xlo = along[0], .ylo = across[0], .xhi = along[1], .yhi = across[1] }
        else
            .{ .xlo = across[0], .ylo = along[0], .xhi = across[1], .yhi = along[1] };
    }
};

/// Writes `j`'s edits for the net of `gate` (a polygon of a row's gate
/// layer) into `out`: false, writing nothing, when that net has no
/// rectangle on `wire` reached from below, or the edit has no room on it
/// or would touch a shape of `upper` or a cut it does not place.
pub fn jumperInto(gpa: Allocator, design: Design, stack: Stack, j: Jumper, gate: PolyId, scratch: *Scratch, out: *Delta) Allocator.Error!bool {
    assert(j.cut_side > 0 and j.gap > 0 and j.enclosure >= 0);
    assert(j.wire != j.upper);
    const store = design.store;
    const net = try gateNet(gpa, design, stack, gate, scratch) orelse return false;
    const wire = longest(design, j.wire, net) orelse return false;
    const box = store.polyBbox(wire);
    // Along the wire's long side: `a` the axis, `c` across it.
    const along_x = box.xhi - box.xlo >= box.yhi - box.ylo;
    const lo, const hi = if (along_x) .{ box.xlo, box.xhi } else .{ box.ylo, box.yhi };
    const c_lo, const c_hi = if (along_x) .{ box.ylo, box.yhi } else .{ box.xlo, box.xhi };
    if (c_hi - c_lo < j.cut_side + 2 * j.enclosure) return false;
    // The cuts that bring the gate up to the wire, along the axis.
    var a_lo: Dbu = std.math.maxInt(Dbu);
    var a_hi: Dbu = std.math.minInt(Dbu);
    for (stack.via_cut, stack.via_connects) |cut, pair| {
        const other = if (pair[0] == j.wire) pair[1] else if (pair[1] == j.wire) pair[0] else continue;
        if (!below(stack, other, j.wire)) continue;
        const rows = store.polysOnLayer(cut);
        for (rows.start..rows.end) |r| {
            const b = store.polyBbox(@fromBackingInt(@as(u32, @intCast(r))));
            if (!overlaps(b, box)) continue;
            a_lo = @min(a_lo, if (along_x) b.xlo else b.ylo);
            a_hi = @max(a_hi, if (along_x) b.xhi else b.yhi);
        }
    }
    if (a_lo > a_hi) return false;
    // The far part is the longer side past the anchors; `dir` points at it.
    const up = hi - a_hi >= a_lo - lo;
    const span = j.cut_side + 2 * j.enclosure;
    const need = 2 * span + (if (j.hop) 0 else j.gap);
    if ((if (up) hi - a_hi else a_lo - lo) < need) return false;
    const mid = @divTrunc(c_lo + c_hi, 2);
    const cut_c: [2]Dbu = .{ mid - @divTrunc(j.cut_side, 2), mid - @divTrunc(j.cut_side, 2) + j.cut_side };
    // Along the axis from the anchors outward: the near cut's span, the
    // gap, the far cut's span (a hop has no gap and no far cut).
    const near: [2]Dbu = if (up) .{ a_hi, a_hi + span } else .{ a_lo - span, a_lo };
    const gap: [2]Dbu = if (j.hop)
        (if (up) .{ near[1], hi } else .{ lo, near[0] })
    else if (up) .{ near[1], near[1] + j.gap } else .{ near[0] - j.gap, near[0] };
    const far: [2]Dbu = if (up) .{ gap[1], gap[1] + span } else .{ gap[0] - span, gap[0] };
    const upper: [2]Dbu = if (j.hop)
        (if (up) .{ near[0], hi } else .{ lo, near[1] })
    else if (up) .{ near[0], far[1] } else .{ far[0], near[1] };
    const orient = Orient{ .along_x = along_x };
    const bridge = orient.box(upper, .{ c_lo, c_hi });
    const removed = orient.box(gap, .{ c_lo, c_hi });
    // Nothing on `upper` under the bridge, and no cut of any via on the part
    // removed (its landing would go).
    if (touchesLayer(store, j.upper, bridge)) return false;
    for (stack.via_cut) |cut| for (store.layerBboxes(cut)) |b| if (overlaps(b, removed)) return false;
    try out.push(gpa, j.wire, removed, .remove);
    try out.push(gpa, j.upper, bridge, .add);
    try out.push(gpa, j.cut, orient.box(.{ near[0] + j.enclosure, near[0] + j.enclosure + j.cut_side }, cut_c), .add);
    if (!j.hop) try out.push(gpa, j.cut, orient.box(.{ far[0] + j.enclosure, far[0] + j.enclosure + j.cut_side }, cut_c), .add);
    return true;
}

/// Writes `d`'s edits for the net of `gate` into `out`: a square junction
/// of at least `area` (square database units) on a corner of the net's
/// first rectangle on `d.conductor` where it touches no shape but that
/// rectangle's layer. False, writing nothing, when no corner has room.
pub fn diodeInto(gpa: Allocator, design: Design, stack: Stack, d: Diode, gate: PolyId, area: DbuArea, scratch: *Scratch, out: *Delta) Allocator.Error!bool {
    assert(area > 0 and d.layers.len > 0);
    assert(d.cut_side > 0 and d.enclosure >= 0);
    const store = design.store;
    const net = try gateNet(gpa, design, stack, gate, scratch) orelse return false;
    const rows = store.polysOnLayer(d.conductor);
    const shape: PolyId = for (rows.start..rows.end) |r| {
        const p: PolyId = @fromBackingInt(@as(u32, @intCast(r)));
        if (design.nets.netOf(p) == net and store.polyVerts(p).xs.len == 4) break p;
    } else return false;
    const box = store.polyBbox(shape);
    const k = d.cut_side + 2 * d.enclosure;
    if (box.xhi - box.xlo < k or box.yhi - box.ylo < k) return false;
    const side: Dbu = @max(k, @as(Dbu, @intCast(std.math.sqrt(@as(u128, @intCast(area - 1))) + 1)));
    // Each corner: the junction reaches `k` into the shape, the cut sits in
    // that overlap.
    for ([_][2]bool{ .{ false, false }, .{ true, false }, .{ false, true }, .{ true, true } }) |corner| {
        const x: [2]Dbu = if (corner[0]) .{ box.xhi - k, box.xhi - k + side } else .{ box.xlo + k - side, box.xlo + k };
        const y: [2]Dbu = if (corner[1]) .{ box.yhi - k, box.yhi - k + side } else .{ box.ylo + k - side, box.ylo + k };
        const junction: Bbox = .{ .xlo = x[0], .ylo = y[0], .xhi = x[1], .yhi = y[1] };
        const free = for (0..store.layerCount()) |l| {
            const layer: LayerId = @fromBackingInt(@as(u16, @intCast(l)));
            if (layer != d.conductor and touchesLayer(store, layer, junction)) break false;
        } else true;
        if (!free) continue;
        const cx = if (corner[0]) box.xhi - k + d.enclosure else box.xlo + d.enclosure;
        const cy = if (corner[1]) box.yhi - k + d.enclosure else box.ylo + d.enclosure;
        for (d.layers) |l| try out.push(gpa, l, junction, .add);
        try out.push(gpa, d.cut, .{ .xlo = cx, .ylo = cy, .xhi = cx + d.cut_side, .yhi = cy + d.cut_side }, .add);
        return true;
    }
    return false;
}

// ---- private ----

/// The finished net `gate` joins (a gate layer attaches to its device's
/// gate conductor), or null for none or a layer that will not validate.
fn gateNet(gpa: Allocator, design: Design, stack: Stack, gate: PolyId, scratch: *Scratch) Allocator.Error!?NetId {
    const store = design.store;
    const net_of = try gpa.alloc(NetId, store.polyCount());
    defer gpa.free(net_of);
    @memset(net_of, .none);
    const layer = store.polyLayer(gate);
    _ = try stage_.stageNetsInto(gpa, design, stack, null, &.{layer}, &scratch.staged_nets, net_of, scratch) orelse return null;
    const net = net_of[@backingInt(gate)];
    return if (net == .none) null else net;
}

/// The largest rectangle on `layer` on `net` (the first of equals).
fn longest(design: Design, layer: LayerId, net: NetId) ?PolyId {
    const store = design.store;
    const rows = store.polysOnLayer(layer);
    var best: ?PolyId = null;
    var best_area: DbuArea = 0;
    for (rows.start..rows.end) |r| {
        const p: PolyId = @fromBackingInt(@as(u32, @intCast(r)));
        if (design.nets.netOf(p) != net or store.polyVerts(p).xs.len != 4) continue;
        const a = store.polyBbox(p).area();
        if (a > best_area) {
            best = p;
            best_area = a;
        }
    }
    return best;
}

/// Whether conductor `a` stands below conductor `b` in the stack.
fn below(stack: Stack, a: LayerId, b: LayerId) bool {
    const ia = std.mem.indexOfScalar(LayerId, stack.conductors, a) orelse return false;
    const ib = std.mem.indexOfScalar(LayerId, stack.conductors, b) orelse return false;
    return ia < ib;
}

/// Positive-area overlap.
fn overlaps(a: Bbox, b: Bbox) bool {
    return a.xlo < b.xhi and b.xlo < a.xhi and a.ylo < b.yhi and b.ylo < a.yhi;
}

/// Whether any shape of `layer` overlaps or abuts `box` (by its bounding
/// box: conservative).
fn touchesLayer(store: *const geom.GeometryStore, layer: LayerId, box: Bbox) bool {
    for (store.layerBboxes(layer)) |b| {
        if (b.xlo <= box.xhi and box.xlo <= b.xhi and b.ylo <= box.yhi and box.ylo <= b.yhi) return true;
    }
    return false;
}
