//! Recognised capacitors: where the coupling between two nets is a
//! device's and no parasitic. In: each capacitor's marker rings, the two
//! layers its terminals are on and their nets (check's devices as plain
//! columns, filled by the engine). Out: `Own`, the markers cut into
//! disjoint trapezoids, which the plates (overlap.zig), the fringe
//! (fringe.zig) and the pattern tables (pattern/pieces.zig) ask before
//! they couple two shapes.
//!
//! A capacitor's model holds the capacitance between its plates, so a
//! network laid beside its device card counts it twice if it couples them
//! there too. Inside a marker, and between the two terminals' nets on the
//! two terminals' layers alone, nothing couples. A third net's shape, the
//! plates' other layers and what lies outside the marker couple as ever, and
//! so do the plates to ground. A marker that is no device (a terminal bound
//! to nothing) is no row here: its plates couple.
//!
//! A field solve gives two nets one number, the device's part in it. Taking
//! the plates' part off it would leave the solve's error, a few per cent of
//! the device, in place of a parasitic smaller than that; so between two
//! solved nets a capacitor joins, the closed forms' coupling stands
//! (`keepClosedForm`).
//!
//! Two terminals on one layer (a finger capacitor) are not handled: their
//! coupling is a sidewall's, and lateral.zig prices it.
//!
//! Contents:
//! - `pub const Capacitors = struct { store, ring, layers, nets }`
//! - `pub const Own = struct`, `deinit`, `build(own: *Own, gpa: Allocator, capacitors: Capacitors, refusal: *LayerId) (Allocator.Error || error{InvalidGeometry})!void`,
//!   `len(own: *const Own) u32`, `trapOf(own: *const Own, piece: u32) Trap`, `rowsInAppend(own: *const Own, gpa: Allocator, box: Bbox, out: *std.ArrayList(u32)) Allocator.Error!void`,
//!   `holds(own: *const Own, piece: u32, layers: [2]LayerId, nets: [2]u32) bool`
//! - `pub fn keepClosedForm(gpa: Allocator, capacitors: Capacitors, network: *const ParasiticNetwork, solved: *ParasiticNetwork) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Regions = @import("conductor.zig").Regions;
const trapezoid = @import("trapezoid.zig");
const Trap = trapezoid.Trap;
const ParasiticNetwork = @import("network.zig").ParasiticNetwork;

/// The capacitors, one row per ring of a marker (its outline, and each hole
/// in it), as parallel columns. `nets[i][k]` is the net of the terminal on
/// `layers[i][k]`.
pub const Capacitors = struct {
    /// The store `ring` is of: the drawn one, whatever is extracted. Read
    /// only where there is a row.
    store: *const GeometryStore = &.empty,
    ring: []const PolyId = &.{},
    layers: []const [2]LayerId = &.{},
    nets: []const [2]u32 = &.{},
};

/// Every marker cut into trapezoids (`pieces`), those between the same
/// plates merged first, so no two of them share area. Piece `i` is row `i`
/// of `store`'s only layer, and is between `plates[plates_of[i]]`.
pub const Own = struct {
    store: GeometryStore = .empty,
    index: geom.index.SpatialIndex = .empty,
    slopes: std.ArrayList(trapezoid.Slopes) = .empty,
    plates_of: std.ArrayList(u32) = .empty,
    plates: std.ArrayList(Plates) = .empty,

    const only: LayerId = @fromBackingInt(0);

    pub fn deinit(own: *Own, gpa: Allocator) void {
        own.store.deinit(gpa);
        own.index.deinit(gpa);
        own.slopes.deinit(gpa);
        own.plates_of.deinit(gpa);
        own.plates.deinit(gpa);
    }

    /// Cuts `capacitors`' markers into `own` (empty). `InvalidGeometry`,
    /// with the marker layer in `refusal`, for one with an edge at another
    /// angle than a multiple of 45 degrees, which no trapezoid holds.
    pub fn build(own: *Own, gpa: Allocator, capacitors: Capacitors, refusal: *LayerId) (Allocator.Error || error{InvalidGeometry})!void {
        assert(own.slopes.items.len == 0);
        const n = capacitors.ring.len;
        assert(capacitors.layers.len == n and capacitors.nets.len == n);
        if (n == 0) return;
        const order = try gpa.alloc(u32, n);
        defer gpa.free(order);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sortUnstable(u32, order, capacitors, less);
        const keep = try gpa.alloc(bool, capacitors.store.layerCount());
        defer gpa.free(keep);
        @memset(keep, true);
        var regions: Regions = .empty;
        defer regions.deinit(gpa);
        var rings: std.ArrayList(PolyId) = .empty;
        defer rings.deinit(gpa);
        for (order, 0..) |row, i| {
            const plates: Plates = .of(capacitors.layers[row], capacitors.nets[row]);
            try rings.append(gpa, capacitors.ring[row]);
            if (i + 1 < n and Plates.of(capacitors.layers[order[i + 1]], capacitors.nets[order[i + 1]]).order(plates) == .eq) continue;
            defer rings.clearRetainingCapacity();
            if (plates.layers[0] == plates.layers[1] or plates.nets[0] == plates.nets[1]) continue;
            if (try regions.pushNet(gpa, capacitors.store, rings.items, @intCast(own.plates.items.len), keep, .octilinear)) |layer| {
                refusal.* = layer;
                return error.InvalidGeometry;
            }
            try own.plates.append(gpa, plates);
        }
        try own.file(gpa, &regions);
    }

    /// The regions' trapezoids as `store`'s rows, indexed.
    fn file(own: *Own, gpa: Allocator, regions: *const Regions) Allocator.Error!void {
        var builder: geom.GeometryStoreBuilder = .empty;
        defer builder.deinit(gpa);
        var arrival: std.ArrayList([2]u32) = .empty; // plates, and the rectangle's row
        defer arrival.deinit(gpa);
        for (0..regions.len()) |region| {
            const from = regions.rect_start.items[region];
            for (regions.rectsOf(@intCast(region)), regions.slopesOf(@intCast(region)), from..) |box, slopes, row| {
                var xs: [4]Dbu = undefined;
                var ys: [4]Dbu = undefined;
                const corners = Trap.of(box, slopes).ringOf(&xs, &ys);
                _ = try builder.push(gpa, only, xs[0..corners], ys[0..corners]);
                try arrival.append(gpa, .{ regions.net.items[region], @intCast(row) });
            }
        }
        var permutation: std.ArrayList(u32) = .empty;
        defer permutation.deinit(gpa);
        try builder.finish(gpa, 1, &own.store, &permutation);
        for (permutation.items) |old| {
            try own.plates_of.append(gpa, arrival.items[old][0]);
            try own.slopes.append(gpa, regions.slopes.items[arrival.items[old][1]]);
        }
        try own.index.build(gpa, &own.store, only);
    }

    /// The number of pieces.
    pub fn len(own: *const Own) u32 {
        return @intCast(own.slopes.items.len);
    }

    pub fn trapOf(own: *const Own, piece: u32) Trap {
        return .of(own.store.polyBbox(@fromBackingInt(piece)), own.slopes.items[piece]);
    }

    /// Appends every piece whose box shares a point with `box`, ascending.
    pub fn rowsInAppend(own: *const Own, gpa: Allocator, box: Bbox, out: *std.ArrayList(u32)) Allocator.Error!void {
        if (own.len() == 0) return;
        try geom.index.rowsInAppend(gpa, &own.store, &own.index, box, out);
    }

    /// Whether `piece`'s capacitor is the one between a shape of `nets[0]`
    /// on `layers[0]` and one of `nets[1]` on `layers[1]`.
    pub fn holds(own: *const Own, piece: u32, layers: [2]LayerId, nets: [2]u32) bool {
        return own.plates.items[own.plates_of.items[piece]].order(.of(layers, nets)) == .eq;
    }
};

/// The plates a piece is between: two layers, the lower id first, and the
/// net on each.
const Plates = struct {
    layers: [2]LayerId,
    nets: [2]u32,

    fn of(layers: [2]LayerId, nets: [2]u32) Plates {
        if (@backingInt(layers[0]) <= @backingInt(layers[1])) return .{ .layers = layers, .nets = nets };
        return .{ .layers = .{ layers[1], layers[0] }, .nets = .{ nets[1], nets[0] } };
    }

    fn order(a: Plates, b: Plates) std.math.Order {
        const x = [4]u32{ @backingInt(a.layers[0]), @backingInt(a.layers[1]), a.nets[0], a.nets[1] };
        const y = [4]u32{ @backingInt(b.layers[0]), @backingInt(b.layers[1]), b.nets[0], b.nets[1] };
        return std.mem.order(u32, &x, &y);
    }
};

/// Gives `solved`, a field solve's read-out, `network`'s coupling between
/// every two nets a capacitor joins, summed over their nodes; every other
/// element stays the solve's.
pub fn keepClosedForm(gpa: Allocator, capacitors: Capacitors, network: *const ParasiticNetwork, solved: *ParasiticNetwork) Allocator.Error!void {
    if (capacitors.ring.len == 0) return;
    var coupled: std.AutoHashMapUnmanaged([2]u32, f64) = .empty;
    defer coupled.deinit(gpa);
    for (capacitors.nets) |nets| try coupled.put(gpa, pairOf(nets), 0.0);
    for (network.from.items, network.to.items, network.kind.items, network.value.items) |from, to, kind, ff| {
        if (kind != .coupling_cap or to == .ground) continue;
        const sum = coupled.getPtr(pairOf(.{ network.node_net.items[@backingInt(from)], network.node_net.items[@backingInt(to)] })) orelse continue;
        sum.* += ff;
    }
    for (solved.from.items, solved.to.items, solved.kind.items, solved.value.items) |from, to, kind, *ff| {
        if (kind != .coupling_cap or to == .ground) continue;
        ff.* = coupled.get(pairOf(.{ solved.node_net.items[@backingInt(from)], solved.node_net.items[@backingInt(to)] })) orelse continue;
    }
}

// ---- private ----

fn pairOf(nets: [2]u32) [2]u32 {
    return .{ @min(nets[0], nets[1]), @max(nets[0], nets[1]) };
}

/// By plates, then ring: a group's rings ascend, as `Regions.pushNet` asks.
fn less(c: Capacitors, a: u32, b: u32) bool {
    return switch (Plates.of(c.layers[a], c.nets[a]).order(.of(c.layers[b], c.nets[b]))) {
        .lt => true,
        .gt => false,
        .eq => @backingInt(c.ring[a]) < @backingInt(c.ring[b]),
    };
}
