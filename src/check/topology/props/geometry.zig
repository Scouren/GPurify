//! A property program's loads (L11): each geometry function of a device,
//! on the places its recogniser bound (deck/props.zig `Load`). In: the
//! store, the nets' holes, a recogniser row's devices and the shapes they
//! bound. Out: one `f64` per load and device, in grid units, NaN where the
//! place is absent (a terminal not one lone polygon). A place of one
//! polygon is measured as the recogniser measures its own (`area`,
//! `perim`); a place of many, merged into one region first.
//!
//! Contents:
//! - `pub const Bound = struct`, `pub const Places = struct`, `deinit`, `layerInto`
//! - `pub fn value(c: *Places, gpa: Allocator, l: Load, device: u32) Allocator.Error!f64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const SpatialIndex = geom.index.SpatialIndex;
const Pair = geom.index.Pair;
const deck = @import("ingest").deck;
const props = deck.props;
const Load = props.Load;
const Place = props.Place;
const Holes = @import("../../rects.zig").Holes;
const meet = @import("../meet.zig");
const net = @import("../net.zig");
const measuring = @import("../measure/root.zig");
const region = @import("../measure/region.zig");
const param = @import("../param.zig");
const DeviceTable = @import("../device.zig").DeviceTable;

/// What recognition bound, per device: its recogniser row and where its
/// terminals' lone polygons start in `poly` (`none` where a terminal is
/// none); every MOS source or drain polygon once per transistor it
/// serves, sorted.
pub const Bound = struct {
    row_at: []const [2]u32,
    poly: []const PolyId,
    served: []const PolyId,
};

/// The loads' working state, reused across rows.
pub const Places = struct {
    store: *const GeometryStore,
    holes: *const Holes,
    bound: Bound,
    out: *const DeviceTable,
    marker_layer: LayerId = undefined,
    under: std.ArrayList(Under) = .empty,
    pairs: std.ArrayList(Pair) = .empty,
    exact: std.ArrayList(Pair) = .empty,
    group: std.ArrayList(u32) = .empty,
    scratch: region.Scratch = .{},
    regions: [2]ValidatedLayer = .{ .empty, .empty },

    pub fn deinit(c: *Places, gpa: Allocator) void {
        for (c.under.items) |*u| u.deinit(gpa);
        c.under.deinit(gpa);
        c.pairs.deinit(gpa);
        c.exact.deinit(gpa);
        c.group.deinit(gpa);
        c.scratch.deinit(gpa);
        for (&c.regions) |*r| r.deinit(gpa);
    }

    /// Readies `layer`'s polygons under every marker of `marker_layer`;
    /// the layers of one row at a time (cleared when the marker layer
    /// changes).
    pub fn layerInto(c: *Places, gpa: Allocator, marker_layer: LayerId, layer: LayerId) Allocator.Error!void {
        assert(layer != marker_layer);
        if (c.under.items.len > 0 and c.marker_layer != marker_layer) {
            for (c.under.items) |*u| u.deinit(gpa);
            c.under.clearRetainingCapacity();
        }
        c.marker_layer = marker_layer;
        for (c.under.items) |u| if (u.layer == layer) return;
        var index: SpatialIndex = .empty;
        defer index.deinit(gpa);
        try index.build(gpa, c.store, layer);
        try c.under.append(gpa, .{ .layer = layer });
        const u = &c.under.items[c.under.items.len - 1];
        if (index.isEmpty()) return;
        try geom.index.crossLayerPairsInto(gpa, c.store, marker_layer, &index, 0, &c.pairs);
        try meet.retainIntersectingInto(gpa, c.store, c.holes, c.pairs.items, &c.exact);
        try u.marker.ensureTotalCapacity(gpa, c.exact.items.len);
        try u.poly.ensureTotalCapacity(gpa, c.exact.items.len);
        for (c.exact.items) |pair| {
            u.marker.appendAssumeCapacity(pair.a);
            u.poly.appendAssumeCapacity(pair.b);
        }
    }
};

/// One layer's polygons sharing a point with each marker of the row being
/// evaluated: `(marker, polygon)` pairs ascending, a column each.
const Under = struct {
    layer: LayerId,
    marker: std.ArrayList(PolyId) = .empty,
    poly: std.ArrayList(PolyId) = .empty,

    fn deinit(u: *Under, gpa: Allocator) void {
        u.marker.deinit(gpa);
        u.poly.deinit(gpa);
    }
};

/// Load `l` of `device`.
pub fn value(c: *Places, gpa: Allocator, l: Load, device: u32) Allocator.Error!f64 {
    assert(device < c.bound.row_at.len);
    assert(l.func != .property);
    var bufs: [2][1]PolyId = undefined;
    const a = rowsOf(c, l.a, device, &bufs[0]) orelse return std.math.nan(f64);
    switch (l.func) {
        .area, .perimeter => {
            if (a.len == 0) return 0;
            if (a.len == 1) {
                const own = measuring.areaAndPerimeter(c.store, c.holes, a[0]);
                return @floatFromInt(if (l.func == .area) own.area else own.perimeter);
            }
            if (!try region.regionInto(gpa, c.store, c.holes, a, &c.scratch, &c.regions[0])) return std.math.nan(f64);
            const f = region.figureOf(&c.regions[0]);
            return if (l.func == .area) @as(f64, @floatFromInt(f.area2)) / 2 else @floatFromInt(f.perimeter);
        },
        .shared_edge => {
            const b = rowsOf(c, l.b, device, &bufs[1]) orelse return std.math.nan(f64);
            if (a.len == 0 or b.len == 0) return 0;
            for ([2][]const PolyId{ a, b }, &c.regions) |rows, *v| {
                if (!try region.regionInto(gpa, c.store, c.holes, rows, &c.scratch, v)) return std.math.nan(f64);
            }
            return @floatFromInt(region.sharedLength(&c.regions[0], &c.regions[1]));
        },
        .count => return @floatFromInt(try shapes(c, gpa, a)),
        .shared => {
            assert(a.len == 1);
            const lo = std.sort.lowerBound(PolyId, c.bound.served, a[0], orderPoly);
            const hi = std.sort.upperBound(PolyId, c.bound.served, a[0], orderPoly);
            return @floatFromInt(hi - lo);
        },
        .width, .length => {
            const want: param.DeviceParam = if (l.func == .width) .width else .length;
            const p = c.out.paramsOf(@fromBackingInt(device));
            for (p.names, p.measures) |name, m| if (name == want) return switch (m) {
                .length => |v| @floatFromInt(v),
                .length_share => |s| @as(f64, @floatFromInt(s.length)) / @as(f64, @floatFromInt(s.ways)),
                .length_ratio => |r| @as(f64, @floatFromInt(r.num)) / @as(f64, @floatFromInt(r.den)),
                .area, .area_share, .count => std.math.nan(f64),
            };
            return std.math.nan(f64);
        },
        .property => unreachable,
    }
}

// ---- private ----

/// The polygons place `p` names for `device`: one for the seed or a
/// terminal, the layer's under the marker for a layer; null where a
/// terminal is not one lone polygon.
fn rowsOf(c: *const Places, p: Place, device: u32, buf: *[1]PolyId) ?[]const PolyId {
    const marker = c.out.marker.items[device];
    switch (p.kind) {
        .none => unreachable,
        .seed => {
            buf[0] = marker;
            return buf;
        },
        .terminal => {
            const poly = c.bound.poly[c.bound.row_at[device][1] + p.at];
            if (poly == region.none) return null;
            buf[0] = poly;
            return buf;
        },
        .layer => {
            const layer: LayerId = @fromBackingInt(@as(u16, @intCast(p.at)));
            const u = for (c.under.items) |u| {
                if (u.layer == layer) break u;
            } else unreachable;
            const lo = std.sort.lowerBound(PolyId, u.marker.items, marker, orderPoly);
            const hi = std.sort.upperBound(PolyId, u.marker.items, marker, orderPoly);
            return u.poly.items[lo..hi];
        },
    }
}

/// How many shapes `rows` make, touching or overlapping ones one, as a
/// recogniser groups a terminal's (device.zig `groupShapes`).
/// ponytail: pairwise over one marker's polygons on one layer.
fn shapes(c: *Places, gpa: Allocator, rows: []const PolyId) Allocator.Error!u32 {
    try c.group.resize(gpa, rows.len);
    for (c.group.items, 0..) |*g, i| g.* = @intCast(i);
    for (0..rows.len) |i| for (0..i) |j| {
        if (!try meet.polysIntersect(gpa, c.store, c.holes, rows[i], rows[j])) continue;
        const a = root(c.group.items, @intCast(i));
        const b = root(c.group.items, @intCast(j));
        c.group.items[@max(a, b)] = @min(a, b);
    };
    var n: u32 = 0;
    for (0..rows.len) |i| n += @intFromBool(root(c.group.items, @intCast(i)) == i);
    assert(n <= rows.len);
    return n;
}

fn root(group: []const u32, at: u32) u32 {
    var i = at;
    while (group[i] != i) i = group[i];
    return i;
}

fn orderPoly(want: PolyId, item: PolyId) std.math.Order {
    return std.math.order(@backingInt(want), @backingInt(item));
}
