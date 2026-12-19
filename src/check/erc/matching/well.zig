//! Well-proximity distance of matched units (`matching_well`): ions
//! scattered off the well's resist edge shift a transistor's threshold the
//! more the nearer its gate is to the edge, so matched units must lie
//! equally far from it. Each unit's distance is BSIM4's `SC`, the nearest
//! of the four width-weighted median distances from the gate's edges
//! outward to the first well edge, capped at `max`, as the LDE measurement
//! takes it (topology/lde); a group's units must all lie within
//! `tolerance` of the nearest. In: the store, devices, the group, active
//! (OD) and well layers. Out: violations and one run per row; a layer that
//! was not computed, or a unit the measurement cannot read (a gate that is
//! not rectilinear, one run along the channel and inside one stretch of
//! OD), refuses its row.
//!
//! Contents:
//! - `pub fn checkWell(r: Record, design: Design, t: *const WellTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const lde = @import("../../topology/lde/root.zig");
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const WellTable = @import("tables.zig").WellTable;
const group = @import("group.zig");
const Unit = group.Unit;

/// Every row over every group polygon. `examined` counts the units in
/// groups. A finding sits at a unit whose well distance exceeds its
/// group's nearest by more than `tolerance`, measuring that excess,
/// rounded up, against `tolerance`.
pub fn checkWell(r: Record, design: Design, t: *const WellTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    var rows: std.ArrayList(lde.Row) = .empty;
    defer rows.deinit(r.gpa);
    var measured: std.ArrayList(lde.Measured) = .empty;
    defer measured.deinit(r.gpa);
    var sc: std.ArrayList(f64) = .empty;
    defer sc.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.od.items, t.well.items, t.tolerance.items, t.max.items) |rule, severity, group_layer, od, well, tolerance, max| {
        const before = r.out.len();
        assert(tolerance >= 0 and max > 0);
        if (store.isUncomputed(od) or store.isUncomputed(well)) {
            try r.run(rule, before, .refused, 0);
            continue;
        }
        const groups = store.polysOnLayer(group_layer);
        // One measurement per model any group's units have.
        rows.clearRetainingCapacity();
        for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            for (units.items) |u| {
                const known = for (rows.items) |row| (if (row.model == u.model) break true) else false;
                if (!known) try rows.append(r.gpa, .{ .model = u.model, .od = od, .well = .{ .layer = well, .scref = max }, .max = max });
            }
        }
        // ponytail: measures every transistor of those models, not only
        // the units; restrict `measureInto` to a device list if that shows.
        try lde.measureInto(r.gpa, store, design.devices, rows.items, &measured);
        var examined: u64 = 0;
        const readable = groups: for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            sc.clearRetainingCapacity();
            for (units.items) |u| {
                const m = for (measured.items) |m| (if (m.device == u.device) break m) else break :groups false;
                try sc.append(r.gpa, m.single() orelse break :groups false);
            }
            if (units.items.len == 0) continue;
            const nearest = std.mem.min(f64, sc.items);
            for (units.items, sc.items) |u, d| {
                const excess = d - nearest;
                if (!(excess > @as(f64, @floatFromInt(tolerance)))) continue;
                try r.deviceViolation(design, u.device, rule, severity, .length(@intFromFloat(@ceil(excess))), .length(tolerance));
            }
        } else true;
        if (!readable) {
            r.out.truncate(before);
            try r.run(rule, before, .refused, 0);
            continue;
        }
        try r.run(rule, before, .ran, examined);
    }
}
