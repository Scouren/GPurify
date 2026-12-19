//! Matched devices (`matching`, ERC-H2): the units of a group must be
//! identical (GF180MCU MP.1, MP.2a; US10216888B2), run parallel (MP.7) and
//! share a centroid (Karmokar et al. ASP-DAC 2022; Hastings's area-weighted
//! centroid). In: the store, devices, the group layer. Out: violations and
//! one run per row. Ported from crates/check/src/erc/rules/matching.rs.
//!
//! Contents:
//! - `pub fn checkMatching(r: Record, design: Design, t: *const MatchingTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const Dbu = geom.Dbu;
const PolyId = geom.PolyId;
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const MatchingTable = @import("tables.zig").MatchingTable;
const group = @import("group.zig");
const Unit = group.Unit;

const Sum = struct { x: f64, y: f64, area: f64, marker: PolyId };

/// Every row over every group polygon. `examined` counts the units in
/// groups. A parameter finding measures the width or length difference
/// against 0, a differing model or crossing channel the count 1 against 0,
/// at the unit's marker; a centroid finding measures the larger axis offset
/// from the first device's centroid, rounded up, against `tolerance`.
pub fn checkMatching(r: Record, design: Design, t: *const MatchingTable) Allocator.Error!void {
    const store = design.store;
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    var device_of: std.ArrayList(u32) = .empty;
    defer device_of.deinit(r.gpa);
    var sums: std.ArrayList(Sum) = .empty;
    defer sums.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.tolerance.items) |rule, severity, group_layer, tolerance| {
        const before = r.out.len();
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            if (units.items.len == 0) continue;
            const first = units.items[0];
            // Identical units.
            for (units.items[1..]) |u| {
                if (u.model != first.model) try push(r, design, rule, severity, u.marker, .count(1), .count(0));
                for ([2][2]?Dbu{ .{ first.width, u.width }, .{ first.length, u.length } }) |p| {
                    const a = p[0] orelse continue;
                    const b = p[1] orelse continue;
                    if (a != b) try push(r, design, rule, severity, u.marker, .length(@intCast(@abs(a - b))), .length(0));
                }
            }
            // Parallel channels, against the first unit whose axis reads.
            var reference: ?bool = null;
            for (units.items) |u| if (group.alongX(store, u)) |x| {
                reference = x;
                break;
            };
            if (reference) |ref| for (units.items) |u| if (group.alongX(store, u)) |x| if (x != ref) {
                try push(r, design, rule, severity, u.marker, .count(1), .count(0));
            };
            // Common centroid: devices in order of their first unit.
            const n = try group.devicesInto(r.gpa, units.items, &device_of);
            sums.clearRetainingCapacity();
            try sums.appendNTimes(r.gpa, .{ .x = 0, .y = 0, .area = 0, .marker = first.marker }, n);
            for (units.items, device_of.items) |u, dev| {
                const b = store.polyBbox(u.marker);
                const area: f64 = @floatFromInt(b.area());
                const c = group.centre2(store, u.marker);
                const s = &sums.items[dev];
                if (s.area == 0) s.marker = u.marker;
                s.x += area * @as(f64, @floatFromInt(c[0])) / 2.0;
                s.y += area * @as(f64, @floatFromInt(c[1])) / 2.0;
                s.area += area;
            }
            const ref = sums.items[0];
            const rx = ref.x / ref.area;
            const ry = ref.y / ref.area;
            for (sums.items[1..]) |s| {
                const off = @max(@abs(s.x / s.area - rx), @abs(s.y / s.area - ry));
                const measured: Measurement = .length(@intFromFloat(@ceil(off)));
                const limit: Measurement = .length(tolerance);
                if (off > @as(f64, @floatFromInt(tolerance)) and measured.violates(limit, .maximum)) try push(r, design, rule, severity, s.marker, measured, limit);
            }
        }
        try r.run(rule, before, .ran, examined);
    }
}

// ---- private ----

fn push(r: Record, design: Design, rule: StrId, severity: report.Severity, marker: PolyId, measured: Measurement, limit: Measurement) Allocator.Error!void {
    try r.out.push(r.gpa, .{ .rule = rule, .layer = design.store.polyLayer(marker), .severity = severity, .at = design.store.firstVertex(marker), .measured = measured, .limit = limit, .shape_a = marker, .shape_b = report.no_shape });
}
