//! The PEX stage's excluded regions (P34): the deck's `pex_exclude` marker
//! layers erased from the shapes PEX extracts, as IHP's `noqrc` layer
//! keeps a region out of extraction. In: the loaded store, its per-polygon
//! net column, the marker layers. Out: `pex_corners.Shapes`, every other
//! layer's shapes less the markers' union, each piece on its net; or the
//! layer whose shapes are not valid geometry. New.
//!
//! Connectivity is the drawn layout's: LVS, the devices and the net names
//! see every shape, and a piece the marker leaves keeps its net. So the
//! network is the one of the layout with the marked region erased, nets
//! numbered as drawn: a net wholly inside leaves the network, a wire
//! running in loses the length inside. A net the marker cuts in two keeps
//! both halves on one name, with no path between them.
//!
//! Contents:
//! - `pub const Excluded = union(enum) { none, shapes, refused }`
//! - `pub fn excludedShapes(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Excluded`
//! - `pub fn erasedInto(gpa: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, markers: []const LayerId, out: *Shapes) Allocator.Error!?LayerId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const GeometryStoreBuilder = geom.GeometryStoreBuilder;
const ValidatedLayer = geom.view.ValidatedLayer;
const Shapes = @import("pex_corners.zig").Shapes;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;

/// What the deck's `pex_exclude` lines make of the drawn shapes: nothing
/// (no line), the erased shapes, or why they cannot be.
pub const Excluded = union(enum) {
    none,
    shapes: *const Shapes,
    refused: []const u8,
};

/// The deck's markers erased from the loaded shapes, in `run_arena`.
pub fn excludedShapes(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted) Allocator.Error!Excluded {
    const deck = &loaded.deck.deck;
    const names = deck.pex_models.exclude.items;
    if (names.len == 0) return .none;
    const markers = try run_arena.alloc(LayerId, names.len);
    // The lowering checked every marker names a layer.
    for (names, markers) |name, *m| m.* = deck.layers.id(&loaded.strings, name).?;
    const out = try run_arena.create(Shapes);
    out.* = .{};
    const store = &loaded.store;
    if (try erasedInto(run_arena, store, extracted.nets.netColumn(), extracted.nets.netCount(), markers, out)) |layer| {
        const name = if (@backingInt(layer) < deck.layers.len()) loaded.strings.resolve(deck.layers.name(layer)) else "a derived layer";
        return .{ .refused = try std.fmt.allocPrint(run_arena, "pex_exclude: layer {s} is not valid geometry, so no region can be erased from it", .{name}) };
    }
    return .{ .shapes = out };
}

/// `store` with every layer but `markers` less their union into `out`
/// (cleared first): a polygon clear of the markers copied as it is, a
/// net's polygons on a layer that reach one merged and erased there. Null
/// on success, else the layer that is not valid geometry; `out` then holds
/// a partial store the caller drops.
pub fn erasedInto(gpa: Allocator, store: *const GeometryStore, poly_net: []const u32, net_count: u32, markers: []const LayerId, out: *Shapes) Allocator.Error!?LayerId {
    assert(poly_net.len == store.polyCount());
    assert(markers.len > 0);
    var region: ValidatedLayer = .empty;
    defer region.deinit(gpa);
    var marked: GeometryStoreBuilder = .empty;
    defer marked.deinit(gpa);
    for (markers) |m| {
        const rows = store.polysOnLayer(m);
        for (rows.start..rows.end) |row| try pushRow(gpa, store, @intCast(row), @fromBackingInt(0), &marked);
    }
    if (marked.poly_layer.items.len != 0) if (!try validOf(gpa, &marked, &region)) return markers[0];

    var builder: GeometryStoreBuilder = .empty;
    defer builder.deinit(gpa);
    var nets: std.ArrayList(u32) = .empty;
    defer nets.deinit(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    var one: GeometryStoreBuilder = .empty;
    defer one.deinit(gpa);
    var drawn: ValidatedLayer = .empty;
    defer drawn.deinit(gpa);
    var left: ValidatedLayer = .empty;
    defer left.deinit(gpa);
    const layer_count = store.layerCount();
    for (0..layer_count) |l| {
        const layer: LayerId = @fromBackingInt(@intCast(l));
        if (store.isSkipped(layer)) continue;
        const rows = store.polysOnLayer(layer);
        order.clearRetainingCapacity();
        for (rows.start..rows.end) |row| {
            const hit = std.mem.findScalar(LayerId, markers, layer) == null and touches(&region, store.polyBbox(@fromBackingInt(@intCast(row))));
            if (!hit) {
                try pushRow(gpa, store, @intCast(row), layer, &builder);
                try nets.append(gpa, poly_net[row]);
            } else try order.append(gpa, @intCast(row));
        }
        // Each net's polygons that reach a marker, erased together.
        std.mem.sort(u32, order.items, poly_net, byNet);
        var at: usize = 0;
        while (at < order.items.len) {
            const net = poly_net[order.items[at]];
            var end = at + 1;
            while (end < order.items.len and poly_net[order.items[end]] == net) end += 1;
            defer at = end;
            one.deinit(gpa);
            one = .empty;
            for (order.items[at..end]) |row| try pushRow(gpa, store, row, @fromBackingInt(0), &one);
            if (!try validOf(gpa, &one, &drawn)) return layer;
            try geom.boolean.subtractionInto(gpa, &drawn, &region, &left);
            for (0..left.len()) |p| {
                const polygon = left.get(@intCast(p));
                for (0..polygon.ringCount()) |k| {
                    const ring = polygon.ring(@intCast(k));
                    _ = try builder.push(gpa, layer, ring.xs, ring.ys);
                    try nets.append(gpa, net);
                }
            }
        }
    }
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try builder.finish(gpa, @intCast(layer_count), &out.store, &permutation);
    try out.store.skipAs(gpa, store);
    try out.poly_net.resize(gpa, permutation.items.len);
    for (out.poly_net.items, permutation.items) |*n, old| n.* = nets.items[old];
    try out.nets.buildInto(gpa, out.poly_net.items, net_count);
    assert(out.poly_net.items.len == out.store.polyCount());
    return null;
}

// ---- private ----

/// Store row `row`'s ring pushed onto `layer` of `b`.
fn pushRow(gpa: Allocator, store: *const GeometryStore, row: u32, layer: LayerId, b: *GeometryStoreBuilder) Allocator.Error!void {
    const ring = store.polyVerts(@fromBackingInt(row));
    _ = try b.push(gpa, layer, ring.xs, ring.ys);
}

/// `b`'s rings (layer 0) validated at any angle into `out`; false when
/// they are not valid polygons.
fn validOf(gpa: Allocator, b: *const GeometryStoreBuilder, out: *ValidatedLayer) Allocator.Error!bool {
    assert(b.poly_layer.items.len > 0);
    var raw: GeometryStore = .empty;
    defer raw.deinit(gpa);
    var permutation: std.ArrayList(u32) = .empty;
    defer permutation.deinit(gpa);
    try b.finish(gpa, 1, &raw, &permutation);
    return try geom.view.validateLayer(gpa, &raw, @fromBackingInt(0), .any, out) == null;
}

/// Whether `box` overlaps any of `region`'s polygons' boxes.
fn touches(region: *const ValidatedLayer, box: Bbox) bool {
    for (region.bboxes()) |b| if (b.overlaps(box)) return true;
    return false;
}

fn byNet(poly_net: []const u32, a: u32, b: u32) bool {
    return poly_net[a] < poly_net[b] or (poly_net[a] == poly_net[b] and a < b);
}
