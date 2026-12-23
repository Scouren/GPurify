//! Every conductor rectangle and via cut of an extraction, in one store:
//! what the couplings (lateral.zig, overlap.zig), the vias (joins.zig) and the pattern
//! lookup read. In: the drawn store, the nets' regions, each region's node.
//! Out: `RectStore`, each row tagged with its region's net and node. Ported
//! from crates/extract/src/analytical.rs (`rect_store`).
//!
//! Contents:
//! - `pub const RectStore = struct`, `RectStore.empty`, `deinit`,
//!   `build(rs: *RectStore, gpa: Allocator, store: *const GeometryStore, cut_layers: []const LayerId, regions: *const Regions, node_of: []const NodeId) Allocator.Error!void`,
//!   `touches(rs: *const RectStore, row: PolyId, box: Bbox) bool`, `holds(rs: *const RectStore, row: PolyId, x: Dbu, y: Dbu) bool`,
//!   `isAbsent(rs: *const RectStore, row: u32) bool`, `sameNet(rs: *const RectStore, a: u32, b: u32) bool`,
//!   `isOwn(rs: *const RectStore, piece: u32, a: u32, b: u32) bool`,
//!   `couple(rs: *const RectStore, gpa: Allocator, rows: [2]u32, ff: f64, out: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const none = @import("stack.zig").none;
const Regions = @import("conductor.zig").Regions;
const Own = @import("capacitors.zig").Own;
const trapezoid = @import("trapezoid.zig");
const Slopes = trapezoid.Slopes;
const Trap = trapezoid.Trap;
const Edge = trapezoid.Edge;
const network_mod = @import("network.zig");
const NodeId = network_mod.NodeId;
const ParasiticNetwork = network_mod.ParasiticNetwork;

/// Every region's rectangles (a slanted region's trapezoids) on its layer
/// and every cut on a via layer, in one store, rows grouped by layer.
/// `net[row]` and `node[row]` are the row's region's; a cut's are `none`
/// and `ground`. `slopes[row]` is the row's trapezoid's sides (flat for a
/// rectangle or a cut), and `slant[row]` its slanted region's index in
/// `slant_row`, or `none`: slanted region `k` has row `slant_row[k]` and
/// boundary `edges[edge_start[k]..edge_start[k + 1]]`.
pub const RectStore = struct {
    store: GeometryStore = .empty,
    net: std.ArrayList(u32) = .empty,
    node: std.ArrayList(NodeId) = .empty,
    slopes: std.ArrayList(Slopes) = .empty,
    slant: std.ArrayList(u32) = .empty,
    slant_row: std.ArrayList(u32) = .empty,
    edge_start: std.ArrayList(u32) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    /// The row's region (`none` for a cut).
    region: std.ArrayList(u32) = .empty,
    /// Each region's width, database units: the short side of the rectangle
    /// with its area and perimeter (`Regions.sides`).
    width: std.ArrayList(f64) = .empty,
    /// Each region's mask (`process.no_colour` for none), set by the
    /// caller after `build`; empty: no region has one.
    region_colour: []const u8 = &.{},
    /// Nets whose rows neither couple nor hide, ascending (borrowed).
    absent: []const u32 = &.{},
    /// Where a recognised capacitor's plates do not couple (borrowed), set
    /// by the caller after `build`; null: nowhere.
    own: ?*const Own = null,

    pub const empty: RectStore = .{};

    pub fn deinit(rs: *RectStore, gpa: Allocator) void {
        rs.store.deinit(gpa);
        rs.net.deinit(gpa);
        rs.node.deinit(gpa);
        rs.slopes.deinit(gpa);
        rs.slant.deinit(gpa);
        rs.slant_row.deinit(gpa);
        rs.edge_start.deinit(gpa);
        rs.edges.deinit(gpa);
        rs.region.deinit(gpa);
        rs.width.deinit(gpa);
    }

    /// Whether `row` shares a point with `box`, boundaries included.
    pub fn touches(rs: *const RectStore, row: PolyId, box: Bbox) bool {
        const slopes = rs.slopes.items[@backingInt(row)];
        const own = rs.store.polyBbox(row);
        return if (slopes.isFlat()) own.overlaps(box) else trapezoid.touches(.of(own, slopes), box);
    }

    /// Whether `row` holds the point `(x, y)`, boundary included.
    pub fn holds(rs: *const RectStore, row: PolyId, x: Dbu, y: Dbu) bool {
        const slopes = rs.slopes.items[@backingInt(row)];
        const own = rs.store.polyBbox(row);
        if (!slopes.isFlat()) return trapezoid.holds(.of(own, slopes), x, y);
        return x >= own.xlo and x <= own.xhi and y >= own.ylo and y <= own.yhi;
    }

    /// Rebuilds from `regions` (each region's node in `node_of`) and every
    /// polygon of `store` on `cut_layers`.
    pub fn build(rs: *RectStore, gpa: Allocator, store: *const GeometryStore, cut_layers: []const LayerId, regions: *const Regions, node_of: []const NodeId) Allocator.Error!void {
        assert(node_of.len == regions.len());
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        var arrival_net: std.ArrayList(u32) = .empty;
        defer arrival_net.deinit(gpa);
        var arrival_node: std.ArrayList(NodeId) = .empty;
        defer arrival_node.deinit(gpa);
        var arrival_slopes: std.ArrayList(Slopes) = .empty;
        defer arrival_slopes.deinit(gpa);
        var arrival_slant: std.ArrayList(u32) = .empty;
        defer arrival_slant.deinit(gpa);
        var arrival_region: std.ArrayList(u32) = .empty;
        defer arrival_region.deinit(gpa);
        rs.edges.clearRetainingCapacity();
        rs.edge_start.clearRetainingCapacity();
        try rs.edge_start.append(gpa, 0);
        try rs.width.resize(gpa, regions.len());
        for (rs.width.items, 0..) |*w, region| w.* = regions.sides(@intCast(region))[1];
        for (0..regions.len()) |region| {
            const slanted = regions.isSlanted(@intCast(region));
            const k: u32 = if (slanted) @intCast(rs.edge_start.items.len - 1) else none;
            if (slanted) {
                try rs.edges.appendSlice(gpa, regions.edgesOf(@intCast(region)));
                try rs.edge_start.append(gpa, @intCast(rs.edges.items.len));
            }
            for (regions.rectsOf(@intCast(region)), regions.slopesOf(@intCast(region))) |r, slopes| {
                if (slopes.isFlat()) {
                    _ = try builder.push(gpa, regions.layer.items[region], &.{ r.xlo, r.xhi, r.xhi, r.xlo }, &.{ r.ylo, r.ylo, r.yhi, r.yhi });
                } else {
                    var xs: [4]Dbu = undefined;
                    var ys: [4]Dbu = undefined;
                    const n = Trap.of(r, slopes).ringOf(&xs, &ys);
                    _ = try builder.push(gpa, regions.layer.items[region], xs[0..n], ys[0..n]);
                }
                try arrival_net.append(gpa, regions.net.items[region]);
                try arrival_node.append(gpa, node_of[region]);
                try arrival_slopes.append(gpa, slopes);
                try arrival_slant.append(gpa, k);
                try arrival_region.append(gpa, @intCast(region));
            }
        }
        const layers = try gpa.dupe(LayerId, cut_layers);
        defer gpa.free(layers);
        std.mem.sortUnstable(LayerId, layers, {}, layerLess);
        for (layers, 0..) |layer, k| {
            if (k > 0 and layers[k - 1] == layer) continue;
            const rows = store.polysOnLayer(layer);
            for (rows.start..rows.end) |row| {
                const ring = store.polyVerts(@fromBackingInt(@intCast(row)));
                _ = try builder.push(gpa, layer, ring.xs, ring.ys);
                try arrival_net.append(gpa, none);
                try arrival_node.append(gpa, .ground);
                try arrival_slopes.append(gpa, .flat);
                try arrival_slant.append(gpa, none);
                try arrival_region.append(gpa, none);
            }
        }
        var permutation: std.ArrayList(u32) = .empty;
        defer permutation.deinit(gpa);
        try builder.finish(gpa, @intCast(store.layerCount()), &rs.store, &permutation);
        try rs.net.resize(gpa, permutation.items.len);
        try rs.node.resize(gpa, permutation.items.len);
        try rs.slopes.resize(gpa, permutation.items.len);
        try rs.slant.resize(gpa, permutation.items.len);
        try rs.region.resize(gpa, permutation.items.len);
        for (permutation.items, rs.region.items) |old, *region| region.* = arrival_region.items[old];
        try rs.slant_row.resize(gpa, rs.edge_start.items.len - 1);
        @memset(rs.slant_row.items, none);
        for (permutation.items, rs.net.items, rs.node.items, rs.slopes.items, rs.slant.items, 0..) |old, *net, *node, *slopes, *slant, row| {
            net.* = arrival_net.items[old];
            node.* = arrival_node.items[old];
            slopes.* = arrival_slopes.items[old];
            slant.* = arrival_slant.items[old];
            if (slant.* != none and rs.slant_row.items[slant.*] == none) rs.slant_row.items[slant.*] = @intCast(row);
        }
        for (rs.slant_row.items) |row| assert(row != none);
    }

    /// Whether `row` is on a net read as not drawn (`absent`).
    pub fn isAbsent(rs: *const RectStore, row: u32) bool {
        return std.sort.binarySearch(u32, rs.absent, rs.net.items[row], struct {
            fn order(want: u32, item: u32) std.math.Order {
                return std.math.order(want, item);
            }
        }.order) != null;
    }

    /// Whether two rows are on one net, or one is a cut (no net).
    pub fn sameNet(rs: *const RectStore, a: u32, b: u32) bool {
        const net = rs.net.items;
        return net[a] == net[b] or net[a] == none or net[b] == none;
    }

    /// Whether the coupling of two rows inside `piece` of `own` is its
    /// capacitor's: each is on the layer and the net of one of its plates.
    pub fn isOwn(rs: *const RectStore, piece: u32, a: u32, b: u32) bool {
        const own = rs.own orelse return false;
        const layers = [2]LayerId{ rs.store.polyLayer(@fromBackingInt(a)), rs.store.polyLayer(@fromBackingInt(b)) };
        return own.holds(piece, layers, .{ rs.net.items[a], rs.net.items[b] });
    }

    /// Appends the coupling of `ff` between two rows' nodes, lower net
    /// first; none when it is not positive and finite.
    pub fn couple(rs: *const RectStore, gpa: Allocator, rows: [2]u32, ff: f64, out: *ParasiticNetwork) Allocator.Error!void {
        assert(!rs.sameNet(rows[0], rows[1]));
        if (!(ff > 0.0 and std.math.isFinite(ff))) return;
        const first = rs.net.items[rows[0]] < rs.net.items[rows[1]];
        const lo = if (first) rows[0] else rows[1];
        const hi = if (first) rows[1] else rows[0];
        try out.push(gpa, rs.node.items[lo], rs.node.items[hi], .coupling_cap, ff);
    }
};

// ---- private ----

fn layerLess(_: void, a: LayerId, b: LayerId) bool {
    return @backingInt(a) < @backingInt(b);
}
