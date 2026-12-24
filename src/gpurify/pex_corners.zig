//! What a process corner or a sensitivity changes before the PEX stage
//! extracts it: the drawn shapes with each edited layer's net pieces
//! widened or narrowed (`bias`) and displaced (`shift`), the stack moved by
//! a sensitivity's step, and the checks that keep an edit to values. In:
//! the loaded store, its per-polygon net column, a corner's `CornerEdit`
//! rows or a `Sensitivity`. Out: `Shapes`, the store and net column a corner
//! is extracted from; a `Refusal` when two nets' edited pieces touch;
//! `changedNet` when the corner's wire is not the nominal wire; the
//! refusals' and notes' text. New (P19, P20, P22, P23).
//!
//! A bias is the KLayout `sized(b, b)` of each net's merged pieces on the
//! layer, so a straight wire `w` wide and `L` long is `w + 2b` by `L + 2b`;
//! a shift adds `(dx, dy)` to every vertex on the layer. Connectivity is the
//! nominal extraction's: a corner changes values, never which shape is
//! which net, so a bias that joins two nets, or opens or erases a piece,
//! and a shift that moves a wire off its vias, are refused, never
//! extracted.
//!
//! A sensitivity moves one stated value of one layer by `±step`, every
//! other value held: `thickness`, `height` or `dielectric` in the stack,
//! `width` as a bias of `±step/2` on each edge.
//!
//! Contents:
//! - `pub const Shapes = struct { store, poly_net, nets }`
//! - `pub const Clash = struct { layer, nets, at }`, `pub const Refusal = union(enum)`
//! - `pub fn editedInto(gpa: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, edits: []const CornerEdit, out: *Shapes) Allocator.Error!?Refusal`
//! - `pub fn changedNet(nominal: *const ParasiticNetwork, corner: *const ParasiticNetwork) ?u32`
//! - `pub fn refusalText(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, r: Refusal) Allocator.Error![]const u8`
//! - `pub fn changedText(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: u32, edits: []const CornerEdit) Allocator.Error![]const u8`
//! - `pub fn notesOf(arena: Allocator, loaded: *const Loaded, corner: *const ProcessCorner) Allocator.Error![]const []const u8`
//! - `pub const Moved = struct { stack, edits }`
//! - `pub fn moved(arena: Allocator, grid: Grid, stack: *const ProcessStack, s: Sensitivity, sign: f64, edit: *[1]CornerEdit) Allocator.Error!?Moved`
//! - `pub fn layerName(loaded: *const Loaded, layer: LayerId) []const u8`
//! - `pub fn netName(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: u32) Allocator.Error![]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const Grid = geom.Grid;
const GeometryStore = geom.GeometryStore;
const GeometryStoreBuilder = geom.GeometryStoreBuilder;
const ValidatedLayer = geom.view.ValidatedLayer;
const ingest = @import("ingest");
const CornerEdit = ingest.deck.CornerEdit;
const ProcessCorner = ingest.deck.ProcessCorner;
const ProcessStack = ingest.deck.ProcessStack;
const Sensitivity = ingest.deck.Sensitivity;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const extract = @import("extract");
const ParasiticNetwork = extract.network.ParasiticNetwork;

/// The edited store, its per-polygon net column, and each net's rows.
pub const Shapes = struct {
    store: GeometryStore = .empty,
    poly_net: std.ArrayList(u32) = .empty,
    nets: extract.NetPolys = .empty,
};

/// Two nets whose edited pieces on `layer` touch or overlap inside `at`.
pub const Clash = struct { layer: LayerId, nets: [2]u32, at: Bbox };

/// Why a corner's edits cannot be extracted: two nets joined, or a sized
/// coordinate past the domain on `layer`.
pub const Refusal = union(enum) {
    clash: Clash,
    out_of_range: LayerId,
};

/// A sensitivity's stack and edits at one end of its step.
pub const Moved = struct { stack: ProcessStack, edits: []const CornerEdit };

/// One edited polygon: its rings, rows `lo..hi` of the corner's builder,
/// its box and its net.
const Piece = struct { lo: u32, hi: u32, box: Bbox, net: u32 };

/// `store` with `edits` applied into `out` (cleared first): an unedited
/// layer's rows copied as they are, an edited layer's pieces sized and
/// shifted per net. Null on success, else the refusal; `out` then holds a
/// partial store the caller drops. Asserts `poly_net` covers `store` and the
/// edits are sorted by layer, one row each.
pub fn editedInto(gpa: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, edits: []const CornerEdit, out: *Shapes) Allocator.Error!?Refusal {
    assert(poly_net.len == store.polyCount());
    for (edits[0..edits.len -| 1], edits[@min(1, edits.len)..]) |a, b| assert(@backingInt(a.layer) < @backingInt(b.layer));
    var builder: GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    const layer_count = store.layerCount();
    for (0..layer_count) |l| {
        const layer: LayerId = @fromBackingInt(@intCast(l));
        if (store.isSkipped(layer)) continue;
        const rows = store.polysOnLayer(layer);
        const edit = for (edits) |e| (if (e.layer == layer) break e) else null;
        if (edit) |e| {
            if (try editLayer(gpa, store, poly_net, e, &builder, &nets)) |r| return r;
            continue;
        }
        for (rows.start..rows.end) |row| {
            const ring = store.polyVerts(@fromBackingInt(@intCast(row)));
            _ = try builder.push(gpa, layer, ring.xs, ring.ys);
            try nets.append(gpa, poly_net[row]);
        }
    }
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try builder.finishAs(gpa, store, &out.store, &permutation);
    try out.poly_net.resize(gpa, permutation.items.len);
    for (out.poly_net.items, permutation.items) |*n, old| n.* = nets.items[old];
    try out.nets.buildInto(gpa, out.poly_net.items, net_count);
    assert(out.poly_net.items.len == out.store.polyCount());
    return null;
}

/// The first net (lowest) whose nodes or resistive and inductive branches
/// differ between the two networks: the corner's wire is not the nominal
/// wire. Null when every node and branch matches, values aside.
pub fn changedNet(nominal: *const ParasiticNetwork, corner: *const ParasiticNetwork) ?u32 {
    assert(nominal.node_net.items.len == nominal.node_layer.items.len);
    assert(corner.node_net.items.len == corner.node_layer.items.len);
    const a = nominal.node_net.items;
    const b = corner.node_net.items;
    for (0..@min(a.len, b.len)) |i| {
        if (a[i] != b[i] or nominal.node_layer.items[i] != corner.node_layer.items[i]) return @min(a[i], b[i]);
    }
    if (a.len != b.len) return if (a.len > b.len) a[b.len] else b[a.len];
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        i = nextBranch(nominal, i);
        j = nextBranch(corner, j);
        const end_a = i == nominal.elementCount();
        const end_b = j == corner.elementCount();
        if (end_a and end_b) return null;
        if (end_a or end_b) return netOf(if (end_a) corner else nominal, if (end_a) j else i);
        if (nominal.from.items[i] != corner.from.items[j] or nominal.to.items[i] != corner.to.items[j] or
            nominal.kind.items[i] != corner.kind.items[j]) return netOf(nominal, i);
        i += 1;
        j += 1;
    }
}

/// The refusal of `r` by name: the layer, the two nets and where they meet.
pub fn refusalText(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, r: Refusal) Allocator.Error![]const u8 {
    switch (r) {
        .clash => |c| {
            assert(c.nets[0] < c.nets[1]);
            return std.fmt.allocPrint(arena, "layer {s}: the edit joins net {s} and net {s} at ({d}, {d})-({d}, {d}), and a corner changes values, never connectivity", .{
                layerName(loaded, c.layer), try netName(arena, loaded, extracted, c.nets[0]), try netName(arena, loaded, extracted, c.nets[1]), c.at.xlo, c.at.ylo, c.at.xhi, c.at.yhi,
            });
        },
        .out_of_range => |layer| return std.fmt.allocPrint(arena, "layer {s}: the edit moves a shape past the layout's coordinate range", .{layerName(loaded, layer)}),
    }
}

/// The refusal when the edited wire of `net` is not the nominal's: the net
/// and the edited layers by name; under a `resistance` line, its terminals.
pub fn changedText(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: u32, edits: []const CornerEdit) Allocator.Error![]const u8 {
    assert(edits.len > 0);
    var layers: std.Io.Writer.Allocating = .init(arena);
    for (edits, 0..) |e, i| layers.writer.print("{s}{s}", .{ if (i == 0) "" else ", ", layerName(loaded, e.layer) }) catch return error.OutOfMemory;
    const name = try netName(arena, loaded, extracted, net);
    // Under a `resistance` line the nodes are the terminals: a pin or a
    // via landing the edit moves on or off a region changes them too.
    if (loaded.deck.deck.resistance.model != .region)
        return std.fmt.allocPrint(arena, "the edit of layer {s} moves a pin or via landing of net {s} on or off its region, or opens, erases or reroutes the net: under the deck's resistance line its nodes or resistors differ from the nominal's, and a corner changes values, never where current enters or leaves", .{ layers.written(), name });
    return std.fmt.allocPrint(arena, "the edit of layer {s} opens, erases or reroutes net {s}: its nodes or resistors differ from the nominal's, and a corner changes values, never connectivity", .{ layers.written(), name });
}

/// One note per layer whose permittivity `corner`'s temperature leaves as
/// it was at the nominal temperature.
pub fn notesOf(arena: Allocator, loaded: *const Loaded, corner: *const ProcessCorner) Allocator.Error![]const []const u8 {
    assert(corner.unmoved.len == 0 or corner.temperature_k != null);
    const out = try arena.alloc([]const u8, corner.unmoved.len);
    for (corner.unmoved, out) |layer, *o| o.* = try std.fmt.allocPrint(arena, "layer {s}'s capacitance does not move with temperature: its pex row states no dielectric_tc", .{layerName(loaded, layer)});
    assert(out.len == corner.unmoved.len);
    return out;
}

/// `stack` and the edits with sensitivity `s` moved by `sign` steps, in
/// `arena`; `edit` holds a width's bias. Null when half a width step is off
/// `grid`.
pub fn moved(arena: Allocator, grid: Grid, stack: *const ProcessStack, s: Sensitivity, sign: f64, edit: *[1]CornerEdit) Allocator.Error!?Moved {
    assert(sign == 1.0 or sign == -1.0);
    assert(s.step > 0.0);
    const at = @backingInt(s.layer);
    var out: ProcessStack = undefined;
    inline for (@typeInfo(ProcessStack).@"struct".field_names) |f| @field(out, f) = try arena.dupe(f64, @field(stack, f));
    switch (s.parameter) {
        .thickness => out.thickness_nm[at] += sign * s.step,
        .height => out.height_nm[at] += sign * s.step,
        .dielectric => out.dielectric_k[at] += sign * s.step,
        .width => {
            const half = grid.toDbu(geom.Qty(.length, .nano){ .raw = s.step / 2.0 }) catch return null;
            edit[0] = .{ .layer = s.layer, .bias = if (sign > 0) half else -half };
            return .{ .stack = out, .edits = edit };
        },
    }
    return .{ .stack = out, .edits = &.{} };
}

/// A layer as the deck names it; asserts it is one of the deck's.
pub fn layerName(loaded: *const Loaded, layer: LayerId) []const u8 {
    assert(@backingInt(layer) < loaded.deck.deck.layers.len());
    return loaded.strings.resolve(loaded.deck.deck.layers.name(layer));
}

/// A net by its label, else by its number.
pub fn netName(arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, net: u32) Allocator.Error![]const u8 {
    if (net == extract.none) return "(none)";
    if (extracted.ports.nameOf(@fromBackingInt(net))) |id| return loaded.strings.resolve(id);
    return std.fmt.allocPrint(arena, "#{d}", .{net});
}

// ---- private ----

/// One edited layer's pieces into `builder`: per net, the merged rows sized
/// by the bias and moved by the shift; then any two nets' pieces that touch
/// refused. Null on success.
fn editLayer(gpa: Allocator, store: *const GeometryStore, poly_net: []const u32, e: CornerEdit, builder: *GeometryStoreBuilder, nets: *std.ArrayList(u32)) Allocator.Error!?Refusal {
    assert(e.bias != 0 or e.shift[0] != 0 or e.shift[1] != 0);
    const rows = store.polysOnLayer(e.layer);
    // The layer's rows by net, ascending, each run one net's.
    const order = try gpa.alloc(u32, rows.len());
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(rows.start + i);
    std.mem.sort(u32, order, poly_net, byNet);
    var pieces: std.ArrayList(Piece) = .empty;
    defer pieces.deinit(gpa);
    var at: usize = 0;
    while (at < order.len) {
        const net = poly_net[order[at]];
        var end = at + 1;
        while (end < order.len and poly_net[order[end]] == net) end += 1;
        defer at = end;
        var sized: ValidatedLayer = .empty;
        defer sized.deinit(gpa);
        sizedNet(gpa, store, order[at..end], e.bias, &sized) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.OutOfRange, error.NotRectilinear, error.Invalid => return .{ .out_of_range = e.layer },
        };
        for (0..sized.len()) |p| {
            const polygon = sized.get(@intCast(p));
            const lo: u32 = @intCast(builder.poly_layer.items.len);
            for (0..polygon.ringCount()) |k| {
                const ring = polygon.ring(@intCast(k));
                const xs = try gpa.alloc(Dbu, ring.xs.len);
                defer gpa.free(xs);
                const ys = try gpa.alloc(Dbu, ring.ys.len);
                defer gpa.free(ys);
                for (xs, ys, ring.xs, ring.ys) |*x, *y, rx, ry| {
                    x.* = rx + e.shift[0];
                    y.* = ry + e.shift[1];
                    if (!geom.inDomain(x.*) or !geom.inDomain(y.*)) return .{ .out_of_range = e.layer };
                }
                _ = try builder.push(gpa, e.layer, xs, ys);
                try nets.append(gpa, net);
            }
            const b = polygon.bbox();
            const box: Bbox = .{ .xlo = b.xlo + e.shift[0], .ylo = b.ylo + e.shift[1], .xhi = b.xhi + e.shift[0], .yhi = b.yhi + e.shift[1] };
            try pieces.append(gpa, .{ .lo = lo, .hi = @intCast(builder.poly_layer.items.len), .box = box, .net = net });
        }
    }
    return clashOf(gpa, builder, pieces.items, e.layer);
}

/// One net's rows on a layer, merged and sized by `bias` on each side.
fn sizedNet(gpa: Allocator, store: *const GeometryStore, rows: []const u32, bias: Dbu, out: *ValidatedLayer) geom.derive.Error!void {
    assert(rows.len > 0);
    var b: GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (rows) |row| {
        const ring = store.polyVerts(@fromBackingInt(row));
        _ = try b.push(gpa, @fromBackingInt(0), ring.xs, ring.ys);
    }
    var merged: ValidatedLayer = .empty;
    defer merged.deinit(gpa);
    if (!try mergedOf(gpa, &b, &merged)) return error.Invalid;
    assert(merged.len() > 0);
    try geom.derive.sizedInto(gpa, &merged, bias, bias, out);
}

/// The first two pieces of different nets whose shapes touch or overlap
/// (their union is one polygon); pieces swept by box in x.
fn clashOf(gpa: Allocator, builder: *const GeometryStoreBuilder, pieces: []Piece, layer: LayerId) Allocator.Error!?Refusal {
    for (pieces) |p| assert(p.lo < p.hi and p.hi <= builder.poly_layer.items.len);
    // By left edge: a piece meets only those starting at or before its
    // right edge.
    std.mem.sort(Piece, pieces, {}, byLeft);
    var two: GeometryStoreBuilder = .empty;
    defer two.deinit(gpa);
    var joined: ValidatedLayer = .empty;
    defer joined.deinit(gpa);
    for (pieces, 0..) |first, at| for (pieces[at + 1 ..]) |second| {
        if (second.box.xlo > first.box.xhi) break;
        if (first.net == second.net or !first.box.overlaps(second.box)) continue;
        two.deinit(gpa);
        two = .empty;
        for ([2]Piece{ first, second }) |piece| for (piece.lo..piece.hi) |row| {
            const from = builder.poly_vert_start.items[row];
            const n = builder.poly_vert_len.items[row];
            _ = try two.push(gpa, @fromBackingInt(0), builder.verts_x.items[from..][0..n], builder.verts_y.items[from..][0..n]);
        };
        const valid = try mergedOf(gpa, &two, &joined);
        assert(valid); // two polygons a merge and a sizing made
        if (joined.len() >= 2) continue;
        const nets: [2]u32 = .{ @min(first.net, second.net), @max(first.net, second.net) };
        const meet = first.box.intersection(second.box) orelse unreachable; // the boxes overlap
        return .{ .clash = .{ .layer = layer, .nets = nets, .at = meet } };
    };
    return null;
}

/// `b`'s rings (layer 0) validated at any angle and merged into `out`;
/// false when they are not valid polygons.
fn mergedOf(gpa: Allocator, b: *const GeometryStoreBuilder, out: *ValidatedLayer) Allocator.Error!bool {
    assert(b.poly_layer.items.len > 0);
    var raw: GeometryStore = .empty;
    defer raw.deinit(gpa);
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try b.finish(gpa, 1, &raw, &permutation);
    var drawn: ValidatedLayer = .empty;
    defer drawn.deinit(gpa);
    if (try geom.view.validateLayer(gpa, &raw, @fromBackingInt(0), .any, &drawn) != null) return false;
    try geom.derive.mergeInto(gpa, &drawn, out);
    assert(out.len() <= drawn.len());
    return true;
}

fn byLeft(_: void, a: Piece, b: Piece) bool {
    return a.box.xlo < b.box.xlo or (a.box.xlo == b.box.xlo and a.lo < b.lo);
}

fn byNet(poly_net: []const u32, a: u32, b: u32) bool {
    return poly_net[a] < poly_net[b] or (poly_net[a] == poly_net[b] and a < b);
}

/// The first element at or after `from` that is a resistor or inductor.
fn nextBranch(n: *const ParasiticNetwork, from: usize) usize {
    assert(from <= n.elementCount());
    for (from..n.elementCount()) |e| switch (n.kind.items[e]) {
        .resistance, .inductance, .substrate_resistance => return e,
        .ground_cap, .coupling_cap, .mutual_inductance, .junction_cap => {},
    };
    return n.elementCount();
}

fn netOf(n: *const ParasiticNetwork, element: usize) u32 {
    assert(element < n.elementCount());
    const from = n.from.items[element];
    assert(from != .ground);
    return n.node_net.items[@backingInt(from)];
}

// ---- tests ----

const testing = std.testing;

fn rectStore(gpa: Allocator, boxes: []const struct { u16, Bbox }, layers: u16, out: *GeometryStore) Allocator.Error!void {
    var b: GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (boxes) |box| _ = try b.push(gpa, @fromBackingInt(box[0]), &.{ box[1].xlo, box[1].xhi, box[1].xhi, box[1].xlo }, &.{ box[1].ylo, box[1].ylo, box[1].yhi, box[1].yhi });
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, layers, out, &perm);
}

test "a bias widens a wire by twice itself both ways, and a shift moves it" {
    // Oracle: hand-derived. A 100 × 1000 wire biased by 10 a side is
    // 120 × 1020 at (-10, -10); shifted by (5, -7) it is the drawn wire at
    // (5, -7). The other layer is copied as drawn.
    const gpa = testing.allocator;
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    try rectStore(gpa, &.{ .{ 0, .{ .xlo = 0, .ylo = 0, .xhi = 100, .yhi = 1000 } }, .{ 1, .{ .xlo = 0, .ylo = 0, .xhi = 50, .yhi = 50 } } }, 2, &store);
    var out: Shapes = .{};
    defer {
        out.store.deinit(gpa);
        out.poly_net.deinit(gpa);
        out.nets.deinit(gpa);
    }
    const biased = [_]CornerEdit{.{ .layer = @fromBackingInt(0), .bias = 10 }};
    try testing.expectEqual(null, try editedInto(gpa, &store, &.{ 0, 0 }, 1, &biased, &out));
    try testing.expectEqual(Bbox{ .xlo = -10, .ylo = -10, .xhi = 110, .yhi = 1010 }, out.store.polyBbox(@fromBackingInt(0)));
    try testing.expectEqual(Bbox{ .xlo = 0, .ylo = 0, .xhi = 50, .yhi = 50 }, out.store.polyBbox(@fromBackingInt(1)));
    const shifted = [_]CornerEdit{.{ .layer = @fromBackingInt(0), .shift = .{ 5, -7 } }};
    try testing.expectEqual(null, try editedInto(gpa, &store, &.{ 0, 0 }, 1, &shifted, &out));
    try testing.expectEqual(Bbox{ .xlo = 5, .ylo = -7, .xhi = 105, .yhi = 993 }, out.store.polyBbox(@fromBackingInt(0)));
}

/// The five stores PEX makes out of the loaded one, each with its own call.
const copies = struct {
    const wire: LayerId = @fromBackingInt(0);

    pub fn corner(arena: Allocator, store: *const GeometryStore) !*const GeometryStore {
        const out = try arena.create(Shapes);
        out.* = .{};
        try testing.expectEqual(null, try editedInto(arena, store, &.{0}, 1, &.{.{ .layer = wire, .bias = 10 }}, out));
        return &out.store;
    }

    pub fn excluded(arena: Allocator, store: *const GeometryStore) !*const GeometryStore {
        const out = try arena.create(Shapes);
        out.* = .{};
        try testing.expectEqual(null, try @import("pex_exclude.zig").erasedInto(arena, store, &.{0}, 1, &.{@fromBackingInt(2)}, out));
        return &out.store;
    }

    pub fn filled(arena: Allocator, store: *const GeometryStore) !*const GeometryStore {
        const square: Bbox = .{ .xlo = 500, .ylo = 0, .xhi = 600, .yhi = 100 };
        const f = try @import("pex_fill.zig").filledOf(arena, arena, store, &.{0}, 1, &.{wire}, &.{.floating}, &.{.{ .layer = wire, .squares = &.{square} }});
        try testing.expectEqual(2, f.shapes.store.polyCount());
        return &f.shapes.store;
    }

    pub fn network(arena: Allocator, store: *const GeometryStore) !*const GeometryStore {
        const networks = @import("hier_pex/networks.zig");
        const out = try arena.create(networks.Sub);
        out.* = .{};
        try networks.subInto(arena, store, &.{0}, &.{0}, 1, out);
        return &out.store;
    }

    pub fn pieces(arena: Allocator, store: *const GeometryStore) !*const GeometryStore {
        var out: @import("hier_pex/pieces.zig").Pieces = undefined;
        try @import("hier_pex/pieces.zig").piecesInto(arena, store, &.{wire}, &out);
        try testing.expect(out.store != store);
        return out.store;
    }
};

test "a layer the load left out is left out of every store PEX makes of it" {
    // Oracle: `GeometryStore.skip`: an empty layer in the copy would read as
    // one with no shapes. The wire is an L, so that its pieces are cut.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b: GeometryStoreBuilder = .empty;
    _ = try b.push(arena, copies.wire, &.{ 0, 300, 300, 100, 100, 0 }, &.{ 0, 0, 100, 100, 1000, 1000 });
    var store: GeometryStore = .empty;
    var permutation: std.ArrayList(u32) = .empty;
    try b.finish(arena, 4, &store, &permutation);
    try store.skip(arena, @fromBackingInt(1), "left_out");
    inline for (@typeInfo(copies).@"struct".decl_names) |name| {
        const copy = @field(copies, name)(arena, &store) catch |err| {
            std.debug.print("{s}: {t}\n", .{ name, err });
            return err;
        };
        for ([_]bool{ false, true, false, false }, 0..) |left_out, l| testing.expectEqual(left_out, copy.isSkipped(@fromBackingInt(@as(u16, @intCast(l))))) catch |err| {
            std.debug.print("{s}: layer {d}\n", .{ name, l });
            return err;
        };
    }
}

test "a bias that joins two nets is refused at the join" {
    // Oracle: hand-derived. Wires at x 0..100 and 120..220 are 20 apart; a
    // bias of 10 a side closes the gap at x 110, over their shared y span
    // grown by 10: the box (110, -10)..(110, 1010).
    const gpa = testing.allocator;
    var store: GeometryStore = .empty;
    defer store.deinit(gpa);
    try rectStore(gpa, &.{ .{ 0, .{ .xlo = 0, .ylo = 0, .xhi = 100, .yhi = 1000 } }, .{ 0, .{ .xlo = 120, .ylo = 0, .xhi = 220, .yhi = 1000 } } }, 1, &store);
    var out: Shapes = .{};
    defer {
        out.store.deinit(gpa);
        out.poly_net.deinit(gpa);
        out.nets.deinit(gpa);
    }
    const nine = [_]CornerEdit{.{ .layer = @fromBackingInt(0), .bias = 9 }};
    try testing.expectEqual(null, try editedInto(gpa, &store, &.{ 0, 1 }, 2, &nine, &out));
    const ten = [_]CornerEdit{.{ .layer = @fromBackingInt(0), .bias = 10 }};
    const refusal = try editedInto(gpa, &store, &.{ 0, 1 }, 2, &ten, &out) orelse return error.TestExpectedRefusal;
    try testing.expectEqual([2]u32{ 0, 1 }, refusal.clash.nets);
    try testing.expectEqual(Bbox{ .xlo = 110, .ylo = -10, .xhi = 110, .yhi = 1010 }, refusal.clash.at);
}

test "a corner whose nodes or branches differ names the net" {
    // Oracle: construct-from-answer. Equal networks match; one more node
    // on net 1 names net 1; a resistor moved to other ends names its net.
    const gpa = testing.allocator;
    var a: ParasiticNetwork = .empty;
    defer a.deinit(gpa);
    try a.node_net.appendSlice(gpa, &.{ 0, 0, 1 });
    try a.node_layer.appendSlice(gpa, &.{ @fromBackingInt(0), @fromBackingInt(0), @fromBackingInt(0) });
    try a.push(gpa, .at(0), .at(1), .resistance, 2.0);
    try a.push(gpa, .at(2), .ground, .ground_cap, 1.0);
    var b: ParasiticNetwork = .empty;
    defer b.deinit(gpa);
    try b.node_net.appendSlice(gpa, a.node_net.items);
    try b.node_layer.appendSlice(gpa, a.node_layer.items);
    try b.push(gpa, .at(0), .at(1), .resistance, 3.0);
    try b.push(gpa, .at(2), .ground, .ground_cap, 5.0);
    try testing.expectEqual(null, changedNet(&a, &b));
    b.kind.items[0] = .ground_cap;
    try testing.expectEqual(0, changedNet(&a, &b));
    b.kind.items[0] = .resistance;
    try b.node_net.append(gpa, 1);
    try b.node_layer.append(gpa, @fromBackingInt(0));
    try testing.expectEqual(1, changedNet(&a, &b));
}
