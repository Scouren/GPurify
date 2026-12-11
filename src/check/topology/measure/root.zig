//! Device parameters measured from the drawn geometry (catalog LVS-060),
//! for the recognisers whose deck row says `measure edges`. In: the store,
//! its hole bindings, a MOS's gate marker and the source and drain shapes
//! it bound. Out: the `DeviceMeasure`s of `w`, `l`, `as`, `ad`, `ps`, `pd`.
//!
//! Conventions, each pinned to its source:
//! - `w` is the mean of the edge lengths the gate shares with its source
//!   and with its drain, and `l` the gate's area over `w` (KLayout's
//!   `DeviceExtractorMOS3Transistor` takes `w` the same way; the area over
//!   `w` is BSIM's equivalent rectangle of a bent gate, exact on a straight
//!   one). A gate sharing no edge with either side is not measured.
//! - A diffusion is the region its touching pieces make on its layer,
//!   however many rectangles it is drawn as. `as`, `ad` are its area and
//!   `ps`, `pd` its whole perimeter, the edge along the gate included:
//!   BSIM4's default `perMod = 1`, KLayout's MOS3 and Magic's `ext2spice`.
//! - A diffusion serving several transistors is shared evenly among them,
//!   KLayout's rule; a transistor whose source and drain are one region
//!   gets no diffusion measures.
//!
//! Contents:
//! - `pub const Mos = struct { width, length, source, drain }`
//! - `pub const Measurer = struct`, `deinit`, `measureLayer`, `serve`, `settle`, `mos`
//! - `pub fn areaAndPerimeter(store: *const GeometryStore, holes: *const Holes, poly: PolyId) struct { area: DbuArea, perimeter: Dbu }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const DbuArea = geom.DbuArea;
const LayerId = geom.LayerId;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const ValidatedLayer = geom.ValidatedLayer;
const SpatialIndex = geom.index.SpatialIndex;
const Holes = @import("../../rects.zig").Holes;
const DeviceMeasure = @import("../device.zig").DeviceMeasure;
const region = @import("region.zig");
const Regions = region.Regions;

/// One transistor's measures; null where the geometry does not give one.
pub const Mos = struct {
    width: ?DeviceMeasure = null,
    length: ?DeviceMeasure = null,
    /// Area, then perimeter, each a share.
    source: ?[2]DeviceMeasure = null,
    drain: ?[2]DeviceMeasure = null,
};

/// The regions of the measured layers and how many transistors each
/// serves; dead when recognition returns.
pub const Measurer = struct {
    regions: Regions = .{},
    /// A region root per source or drain a transistor binds, sorted once
    /// `settle` runs, so a region's count is the length of its run.
    served: std.ArrayList(PolyId) = .empty,
    scratch: region.Scratch = .{},
    gate: ValidatedLayer = .empty,
    sides: [2]ValidatedLayer = .{ .empty, .empty },
    rows: std.ArrayList(PolyId) = .empty,

    pub fn deinit(m: *Measurer, gpa: Allocator) void {
        m.regions.deinit(gpa);
        m.served.deinit(gpa);
        m.scratch.deinit(gpa);
        m.gate.deinit(gpa);
        for (&m.sides) |*s| s.deinit(gpa);
        m.rows.deinit(gpa);
    }

    /// Groups `layer`'s touching shapes into regions, once per layer.
    /// `index` must be built on `layer`.
    pub fn measureLayer(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, index: *const SpatialIndex, layer: LayerId) Allocator.Error!void {
        try m.regions.addLayer(gpa, store, holes, index, layer);
    }

    /// Notes that a transistor binds `shape` as its source or drain. Asserts
    /// `shape` is on a measured layer.
    pub fn serve(m: *Measurer, gpa: Allocator, shape: PolyId) Allocator.Error!void {
        const root = m.regions.rootOf(shape);
        assert(root != region.none);
        try m.served.append(gpa, root);
    }

    /// Ends the `serve` calls.
    pub fn settle(m: *Measurer) void {
        std.mem.sortUnstable(PolyId, m.served.items, {}, lessPoly);
    }

    /// The measures of the transistor whose gate is `marker` and whose
    /// source and drain shapes are `sides` (rows of measured layers, each
    /// served). `settle` must have run.
    pub fn mos(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, marker: PolyId, sides: [2]PolyId) Allocator.Error!Mos {
        if (!try region.regionInto(gpa, store, holes, &.{marker}, &m.scratch, &m.gate)) return .{};
        const roots = [2]PolyId{ m.regions.rootOf(sides[0]), m.regions.rootOf(sides[1]) };
        for (roots) |r| assert(r != region.none);
        const distinct = roots[0] != roots[1];
        var shared: [2]Dbu = .{ 0, 0 };
        var figures: [2]region.Figure = undefined;
        for (0..@as(usize, if (distinct) 2 else 1)) |k| {
            m.rows.clearRetainingCapacity();
            for (m.regions.membersOf(roots[k])) |key| try m.rows.append(gpa, Regions.rowOf(key));
            if (!try region.regionInto(gpa, store, holes, m.rows.items, &m.scratch, &m.sides[k])) return .{};
            shared[k] = region.sharedLength(&m.gate, &m.sides[k]);
            figures[k] = region.figureOf(&m.sides[k]);
        }
        var out: Mos = .{};
        // One region on both sides shares both edges with the gate at once.
        const total = shared[0] + shared[1];
        const sided = if (distinct) shared[0] > 0 and shared[1] > 0 else total > 0;
        if (sided and total <= std.math.maxInt(u32)) {
            const gate_area2 = region.figureOf(&m.gate).area2;
            // w = total / 2 and l = area / w = area2 / total.
            out.width = lengthOver(total, 2);
            out.length = lengthOver(gate_area2, @intCast(total));
        }
        if (distinct) {
            for ([2]*?[2]DeviceMeasure{ &out.source, &out.drain }, roots, figures) |slot, root, f| {
                const ways = m.servedCount(root);
                slot.* = .{
                    .{ .area_share = .{ .area = @divTrunc(f.area2, 2), .ways = ways } },
                    .{ .length_share = .{ .length = f.perimeter, .ways = ways } },
                };
            }
        }
        return out;
    }

    // ---- private ----

    fn servedCount(m: *const Measurer, root: PolyId) u32 {
        const from = std.sort.lowerBound(PolyId, m.served.items, root, orderPoly);
        const to = std.sort.upperBound(PolyId, m.served.items, root, orderPoly);
        // Every measured side was served before `mos` reads it.
        assert(to > from);
        return @intCast(to - from);
    }
};

/// A polygon's area with its holes taken out, and the length of every ring
/// (an edge of the material), a diagonal edge rounded down: a marker's own
/// `area` and `perim`, and a lone terminal's under every recogniser.
pub fn areaAndPerimeter(store: *const GeometryStore, holes: *const Holes, poly: PolyId) struct { area: DbuArea, perimeter: Dbu } {
    var doubled: DbuArea = 0;
    var perimeter: Dbu = 0;
    const own = [1]PolyId{poly};
    for ([2][]const PolyId{ &own, holes.holesOf(poly) }, [2]i8{ 1, -1 }) |rows, sign| {
        for (rows) |r| {
            const ring = store.polyVerts(r);
            // `@abs`: a store polygon carries no winding guarantee.
            doubled += sign * @as(DbuArea, @intCast(@abs(geom.ops.area2(ring.xs, ring.ys))));
            for (0..ring.xs.len) |i| {
                const e = geom.ops.ringEdge(ring.xs, ring.ys, i);
                const dx: DbuArea = e.b.x - e.a.x;
                const dy: DbuArea = e.b.y - e.a.y;
                perimeter += geom.ops.isqrt(dx * dx + dy * dy);
            }
        }
    }
    // Bound holes lie inside their outer and apart from one another.
    assert(doubled >= 0);
    return .{ .area = @divTrunc(doubled, 2), .perimeter = perimeter };
}

// ---- private ----

/// `num / den` units as a whole `length` where it divides, else a ratio.
fn lengthOver(num: DbuArea, den: u32) DeviceMeasure {
    assert(den > 0);
    assert(num >= 0);
    if (@rem(num, den) == 0) return .{ .length = @intCast(@divExact(num, den)) };
    return .{ .length_ratio = .{ .num = num, .den = den } };
}

fn lessPoly(_: void, a: PolyId, b: PolyId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn orderPoly(want: PolyId, item: PolyId) std.math.Order {
    return std.math.order(@backingInt(want), @backingInt(item));
}

// ---- tests ----

test "a length that divides is whole, one that does not is kept as a ratio" {
    // Oracle: hand-worked quotients.
    try std.testing.expect(std.meta.eql(DeviceMeasure{ .length = 150 }, lengthOver(300, 2)));
    try std.testing.expect(std.meta.eql(DeviceMeasure{ .length_ratio = .{ .num = 301, .den = 2 } }, lengthOver(301, 2)));
}

test {
    _ = region;
}
