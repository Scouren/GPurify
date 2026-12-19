//! Where a matched group's units sit (catalog ERC-H2): about an axis
//! (`matching_symmetry`), in rows or columns (`matching_alignment`), and
//! close together (`matching_cluster`). Positions are gate centres, doubled
//! so they are exact. The axis is the deck's word, through the centre of
//! the group polygon's box: the designer's marking places it. In: the
//! store, devices, the group layer. Out: violations and one run per row.
//!
//! Contents:
//! - `pub fn checkSymmetry(r: Record, design: Design, t: *const SymmetryTable) Allocator.Error!void`
//! - `pub fn checkAlignment(r: Record, design: Design, t: *const AlignmentTable) Allocator.Error!void`
//! - `pub fn checkCluster(r: Record, design: Design, t: *const ClusterTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const tables = @import("tables.zig");
const Axis = tables.Axis;
const group = @import("group.zig");
const Unit = group.Unit;

/// Each unit's gate centre reflected about the row's axis must lie within
/// `tolerance`, on either axis, of the centre of a unit of its model (the
/// unit itself when it sits on the axis). A finding sits at each unit whose
/// image misses, measuring the larger offset to the nearest such centre,
/// rounded up, against `tolerance`. `examined` counts the units in groups.
pub fn checkSymmetry(r: Record, design: Design, t: *const tables.SymmetryTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.axis.items, t.tolerance.items) |rule, severity, group_layer, axis, tolerance| {
        const before = r.out.len();
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        for (groups.start..groups.end) |g| {
            const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(g)));
            if (!try group.unitsInto(r.gpa, design, poly, &units)) continue;
            examined += units.items.len;
            const centre = group.centre2(store, poly);
            for (units.items) |u| {
                const c = group.centre2(store, u.marker);
                // Reflected about the doubled axis `centre`: `2 * centre - c`.
                const image = [2]i64{
                    if (axis == .horizontal) c[0] else 2 * centre[0] - c[0],
                    if (axis == .vertical) c[1] else 2 * centre[1] - c[1],
                };
                var nearest: i64 = std.math.maxInt(i64);
                for (units.items) |v| if (v.model == u.model) {
                    const d = group.centre2(store, v.marker);
                    nearest = @min(nearest, @as(i64, @intCast(@max(@abs(d[0] - image[0]), @abs(d[1] - image[1])))));
                };
                assert(nearest >= 0 and nearest < std.math.maxInt(i64));
                if (nearest <= 2 * tolerance) continue;
                try r.deviceViolation(design, u.device, rule, severity, .length(halfUp(nearest)), .length(tolerance));
            }
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Each unit must share a row (gate centres' y) or a column (x) with
/// another unit of its group, within `tolerance`. A finding sits at each
/// unit sharing neither, measuring the smallest offset that would align it
/// with another unit, rounded up, against `tolerance`; a group of one unit
/// is aligned. `examined` counts the units in groups.
pub fn checkAlignment(r: Record, design: Design, t: *const tables.AlignmentTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.tolerance.items) |rule, severity, group_layer, tolerance| {
        const before = r.out.len();
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            for (units.items) |u| {
                const c = group.centre2(store, u.marker);
                var nearest: ?i64 = null;
                for (units.items) |v| if (v.device != u.device) {
                    const d = group.centre2(store, v.marker);
                    const off: i64 = @intCast(@min(@abs(d[0] - c[0]), @abs(d[1] - c[1])));
                    nearest = @min(nearest orelse off, off);
                };
                const off = nearest orelse continue;
                if (off <= 2 * tolerance) continue;
                try r.deviceViolation(design, u.device, rule, severity, .length(halfUp(off)), .length(tolerance));
            }
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// Each unit's gate centre must lie within `radius` of its group's
/// centroid (the units' gate centres weighted by gate box area). A finding
/// sits at each unit further out, measuring its distance, rounded up,
/// against `radius`. `examined` counts the units in groups.
pub fn checkCluster(r: Record, design: Design, t: *const tables.ClusterTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.radius.items) |rule, severity, group_layer, radius| {
        const before = r.out.len();
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            if (units.items.len == 0) continue;
            var sum = [3]f64{ 0, 0, 0 };
            for (units.items) |u| {
                const area: f64 = @floatFromInt(store.polyBbox(u.marker).area());
                const c = group.centre2(store, u.marker);
                sum[0] += area * @as(f64, @floatFromInt(c[0]));
                sum[1] += area * @as(f64, @floatFromInt(c[1]));
                sum[2] += area;
            }
            assert(sum[2] > 0);
            const limit: f64 = @floatFromInt(radius);
            for (units.items) |u| {
                const c = group.centre2(store, u.marker);
                const dx = @as(f64, @floatFromInt(c[0])) - sum[0] / sum[2];
                const dy = @as(f64, @floatFromInt(c[1])) - sum[1] / sum[2];
                const d = @sqrt(dx * dx + dy * dy) / 2.0;
                if (!(d > limit)) continue;
                try r.deviceViolation(design, u.device, rule, severity, .length(@intFromFloat(@ceil(d))), .length(radius));
            }
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

/// A doubled length halved, rounded up.
fn halfUp(doubled: i64) Dbu {
    assert(doubled >= 0);
    return @divFloor(doubled + 1, 2);
}
