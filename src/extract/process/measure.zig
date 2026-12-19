//! What the process tables are read at, per region of one layer: the
//! spacing to the nearest facing shape of another region on the layer,
//! the layer's drawn density in a window around the region, and the mask
//! a region is on. In: the regions (rectangles, layer by region) and,
//! for colour, the store holding the mask layers. Out: one value per
//! region of the layer, in region order. No citation: plane geometry.
//!
//! Contents:
//! - `pub fn spacingsInto(gpa: Allocator, regions: *const Regions, layer: LayerId, reach: Dbu, out: []f64) Allocator.Error!void`
//! - `pub fn densitiesInto(regions: *const Regions, layer: LayerId, window: Dbu, out: []f64) void`
//! - `pub fn coloursInto(store: *const GeometryStore, regions: *const Regions, layer: LayerId, masks: [2]LayerId, out: []u8) ?u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const GeometryStore = geom.GeometryStore;
const Regions = @import("../conductor.zig").Regions;
const no_colour = @import("root.zig").no_colour;

/// One rectangle of a region, for the sweep.
const Row = struct {
    box: Bbox,
    region: u32,

    fn less(_: void, a: Row, b: Row) bool {
        return a.box.xlo < b.box.xlo or (a.box.xlo == b.box.xlo and a.region < b.region);
    }
};

/// For each region on `layer`, the least gap (dbu, as f64) between one of
/// its rectangles and a facing rectangle of another region on the layer
/// (their projections overlapping by a positive run), within `reach`;
/// `inf` where none faces it. `out` has one slot per region; others are
/// left as they are.
pub fn spacingsInto(gpa: Allocator, regions: *const Regions, layer: LayerId, reach: Dbu, out: []f64) Allocator.Error!void {
    assert(out.len == regions.len() and reach >= 0);
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(gpa);
    for (0..regions.len()) |r| {
        if (regions.layer.items[r] != layer) continue;
        out[r] = std.math.inf(f64);
        for (regions.rectsOf(@intCast(r))) |box| try rows.append(gpa, .{ .box = box, .region = @intCast(r) });
    }
    std.mem.sortUnstable(Row, rows.items, {}, Row.less);
    // Sweep by left edge: a pair is met once, from its leftmost row.
    for (rows.items, 0..) |a, i| {
        for (rows.items[i + 1 ..]) |b| {
            if (b.box.xlo > a.box.xhi + reach) break;
            if (a.region == b.region) continue;
            const gap = facingGap(a.box, b.box) orelse continue;
            if (gap > reach) continue;
            const g: f64 = @floatFromInt(gap);
            out[a.region] = @min(out[a.region], g);
            out[b.region] = @min(out[b.region], g);
        }
    }
}

/// For each region on `layer`, the fraction of the square of side
/// `window` centred on its bounding box's centre that the layer's regions
/// cover. Regions are disjoint, so their areas add.
///
/// ponytail: every window scans every rectangle of the layer; a sweep by
/// x when a layer of tens of thousands of regions carries a density table.
pub fn densitiesInto(regions: *const Regions, layer: LayerId, window: Dbu, out: []f64) void {
    assert(out.len == regions.len() and window > 0);
    const side: f64 = @floatFromInt(window);
    for (0..regions.len()) |r| {
        if (regions.layer.items[r] != layer) continue;
        const centre = geom.ops.centre(bboxOf(regions.rectsOf(@intCast(r))));
        const half = @divFloor(window, 2);
        const win: Bbox = .{ .xlo = centre.x - half, .ylo = centre.y - half, .xhi = centre.x - half + window, .yhi = centre.y - half + window };
        var covered: f64 = 0.0;
        for (0..regions.len()) |o| {
            if (regions.layer.items[o] != layer) continue;
            for (regions.rectsOf(@intCast(o))) |box| {
                const overlap = box.intersection(win) orelse continue;
                covered += @floatFromInt(overlap.area());
            }
        }
        out[r] = covered / (side * side);
    }
}

/// For each region on `layer`, the mask (0 or 1) one of whose shapes
/// holds the centre of the region's first rectangle, mask 1 first; the
/// region's index when it is on neither (`out` then partly written).
pub fn coloursInto(store: *const GeometryStore, regions: *const Regions, layer: LayerId, masks: [2]LayerId, out: []u8) ?u32 {
    assert(out.len == regions.len());
    for (0..regions.len()) |r| {
        if (regions.layer.items[r] != layer) continue;
        const centre = geom.ops.centre(regions.rectsOf(@intCast(r))[0]);
        out[r] = no_colour;
        for (masks, 0..) |mask, m| {
            const rows = store.polysOnLayer(mask);
            for (rows.start..rows.end) |p| if (store.polyContainsPoint(@fromBackingInt(@intCast(p)), centre)) {
                out[r] = @intCast(m);
                break;
            };
            if (out[r] != no_colour) break;
        }
        if (out[r] == no_colour) return @intCast(r);
    }
    return null;
}

// ---- private ----

/// The gap between two boxes whose projections on one axis overlap by a
/// positive length and are apart on the other; null otherwise.
fn facingGap(a: Bbox, b: Bbox) ?Dbu {
    const along_x = @min(a.xhi, b.xhi) - @max(a.xlo, b.xlo);
    const along_y = @min(a.yhi, b.yhi) - @max(a.ylo, b.ylo);
    if (along_x > 0 and along_y < 0) return -along_y;
    if (along_y > 0 and along_x < 0) return -along_x;
    return null;
}

fn bboxOf(boxes: []const Bbox) Bbox {
    var out = boxes[0];
    for (boxes[1..]) |b| out = out.merge(b);
    return out;
}

// ---- tests ----

test "spacing is the nearest facing gap of another region; density the covered share" {
    // Oracle: hand count. Three 100-wide bars on one layer, gaps 50 and
    // 300: the middle one's spacing is 50, the right one's 300, the left
    // one's 50. A 400-square window on the middle bar's centre (x 175)
    // covers x -25..375: the left bar 0..100 (100), the middle 150..250
    // (100) and none of the right (550..650), each 400 tall in a 400 window
    // whose y span 0..400 the bars fill: 200·400 / 400² = 0.5.
    const gpa = std.testing.allocator;
    var store: geom.GeometryStore = .empty;
    defer store.deinit(gpa);
    var regions: Regions = .empty;
    defer regions.deinit(gpa);
    try buildBars(gpa, &store, &regions, &.{ 0, 150, 550 });
    var spacing: [3]f64 = undefined;
    try spacingsInto(gpa, &regions, @fromBackingInt(0), 1000, &spacing);
    try std.testing.expectEqualSlices(f64, &.{ 50, 50, 300 }, &spacing);
    try spacingsInto(gpa, &regions, @fromBackingInt(0), 100, &spacing);
    try std.testing.expectEqual(std.math.inf(f64), spacing[2]);
    var density: [3]f64 = undefined;
    densitiesInto(&regions, @fromBackingInt(0), 400, &density);
    try std.testing.expectEqual(0.5, density[1]);
}

/// Bars 100 wide and 400 tall at each left edge in `xs`, on layer 0, one
/// net each, as their regions.
fn buildBars(gpa: Allocator, store: *geom.GeometryStore, regions: *Regions, xs: []const Dbu) !void {
    var b: geom.GeometryStoreBuilder = .empty;
    defer b.deinit(gpa);
    for (xs) |x| _ = try b.push(gpa, @fromBackingInt(0), &.{ x, x + 100, x + 100, x }, &.{ 0, 0, 400, 400 });
    var perm: std.ArrayList(u32) = .empty;
    defer perm.deinit(gpa);
    try b.finish(gpa, 1, store, &perm);
    const keep = [_]bool{true};
    for (0..xs.len) |i| {
        const poly: geom.PolyId = @fromBackingInt(@intCast(i));
        try std.testing.expectEqual(@as(?LayerId, null), try regions.pushNet(gpa, store, &.{poly}, @intCast(i), &keep, .rectilinear));
    }
}
