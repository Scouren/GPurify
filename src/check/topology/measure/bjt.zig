//! A bipolar transistor's emitters, base and collector measured from the
//! drawing (`measure emitters`, catalog LVS-064). In: the measurer, the
//! emitter shapes under the marker, and the base and collector shapes the
//! device bound. Out: `ne`, `ae`, `pe`, `ab`, `pb`, `ac`, `pc`.
//!
//! As KLayout's `DeviceExtractorBJT3Transistor` names them: `ne` the
//! emitters, each the region its touching pieces make on the emitter
//! layer; `ae` and `pe` their areas and perimeters summed, so one device of
//! `ne` emitters is `ne` single-emitter devices in parallel, as KLayout's
//! `combine_devices` folds them; `ab`, `pb` the base terminal's region;
//! `ac`, `pc` the part of the collector terminal's region over the base
//! (KLayout: the whole base under a vertical collector that encloses it,
//! the overlap under a lateral one). A region whose ring does not validate
//! gets nothing.
//!
//! Contents:
//! - `pub const Bjt = struct`
//! - `pub fn bjt(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, emitters: []const [2]u32, base: ?PolyId, collector: ?PolyId) Allocator.Error!Bjt`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const DbuArea = geom.DbuArea;
const Dbu = geom.Dbu;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Holes = @import("../../rects.zig").Holes;
const DeviceMeasure = @import("../device.zig").DeviceMeasure;
const Measurer = @import("root.zig").Measurer;
const region = @import("region.zig");

/// A bipolar's measures, each an area then a perimeter; null where not
/// measured.
pub const Bjt = struct {
    emitters: ?u32 = null,
    emitter: ?[2]DeviceMeasure = null,
    base: ?[2]DeviceMeasure = null,
    collector: ?[2]DeviceMeasure = null,
};

/// The measures of one bipolar (module doc). `emitters` are `(marker,
/// emitter shape)` rows under its marker, touching shapes possibly both
/// listed; every shape is on a measured layer. A null base or collector is
/// not measured.
pub fn bjt(m: *Measurer, gpa: Allocator, store: *const GeometryStore, holes: *const Holes, emitters: []const [2]u32, base: ?PolyId, collector: ?PolyId) Allocator.Error!Bjt {
    assert(emitters.len > 0);
    // No marker: a region here shares no edge with anything.
    m.gate.clear();
    var out: Bjt = .{};
    // Each emitter region once, by its root.
    m.picked.clearRetainingCapacity();
    for (emitters) |e| {
        const r = m.regions.rootOf(@fromBackingInt(e[1]));
        if (std.mem.indexOfScalar(PolyId, m.picked.items, r) == null) try m.picked.append(gpa, r);
    }
    var area2: DbuArea = 0;
    var perimeter: Dbu = 0;
    for (m.picked.items) |r| {
        const s = try m.side(gpa, store, holes, r, 0) orelse return out;
        area2 += s.figure.area2;
        perimeter += s.figure.perimeter;
    }
    assert(area2 > 0);
    out.emitters = @intCast(m.picked.items.len);
    out.emitter = .{ .{ .area = @divTrunc(area2, 2) }, .{ .length = perimeter } };
    const b = base orelse return out;
    const sb = try m.side(gpa, store, holes, b, 0) orelse return out;
    out.base = figureMeasures(sb.figure);
    const c = collector orelse return out;
    _ = try m.side(gpa, store, holes, c, 1) orelse return out;
    // The collector under the base, into the marker's slot (empty here).
    try geom.boolean.intersectionInto(gpa, &m.sides[0], &m.sides[1], &m.gate);
    if (m.gate.len() != 0) out.collector = figureMeasures(region.figureOf(&m.gate));
    return out;
}

// ---- private ----

fn figureMeasures(f: region.Figure) [2]DeviceMeasure {
    assert(f.area2 >= 0 and f.perimeter >= 0);
    return .{ .{ .area = @divTrunc(f.area2, 2) }, .{ .length = f.perimeter } };
}
