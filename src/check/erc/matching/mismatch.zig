//! Predicted mismatch of matched devices (`matching_mismatch`), from the
//! deck's `matching` coefficients: for each pair of a group's devices,
//! Pelgrom's σ(ΔV_T) = √(A_VT²/2 · (1/(W·L)₁ + 1/(W·L)₂) + S_VT²·D²), which
//! for two devices of one gate area is his A_VT/√(W·L) with the distance
//! term, and σ(Δβ/β) = A_β·√((1/(W·L)₁ + 1/(W·L)₂)/2), each device's W·L its
//! units' summed drawn gate areas and D the distance between the devices'
//! centroids (gate centres weighted by gate box area). M. J. M. Pelgrom,
//! A. C. J. Duinmaijer and A. P. G. Welbers, "Matching properties of MOS
//! transistors", IEEE JSSC 24(5), 1989, eq. (2). In: the store, devices,
//! the grid, the deck's `matching` rows, the group layer. Out: violations
//! and one run per row; a row whose limit needs a coefficient the deck does
//! not give a group's model is skipped (not in the deck), and a unit
//! without a drawn width or length refuses its row.
//!
//! Contents:
//! - `pub fn checkMismatch(r: Record, design: Design, grid: Grid, coefficients: []const MatchingRow, t: *const MismatchTable) Allocator.Error!void`
//! - `pub fn pairCoefficients(row: MatchingRow) Matching`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const StrId = geom.StrId;
const deck = @import("ingest").deck;
const Matching = deck.Matching;
const MatchingRow = deck.MatchingRow;
const report = @import("../../report.zig");
const Outcome = report.Outcome;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const MismatchTable = @import("tables.zig").MismatchTable;
const group = @import("group.zig");
const Unit = group.Unit;

/// One device of a group: its model, first unit, summed gate area in m²
/// and area-weighted centroid in metres.
const Device = struct { model: StrId, first: u32, area_m2: f64, x_m: f64, y_m: f64, weight: f64 };

/// Every row over every group polygon. `examined` counts the units in
/// groups. A finding sits at the second device of each pair whose
/// predicted σ exceeds a stated limit, measuring σ(ΔV_T) in mV or σ(Δβ/β)
/// as a fraction against it.
pub fn checkMismatch(r: Record, design: Design, grid: Grid, coefficients: []const MatchingRow, t: *const MismatchTable) Allocator.Error!void {
    const store = design.store;
    const metre = 1e-6 / @as(f64, @floatFromInt(grid.dbu_per_um));
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(r.gpa);
    var device_of: std.ArrayList(u32) = .empty;
    defer device_of.deinit(r.gpa);
    var devices: std.ArrayList(Device) = .empty;
    defer devices.deinit(r.gpa);
    for (t.head.rule.items, t.head.severity.items, t.group.items, t.max_sigma_vt_mv.items, t.max_sigma_beta.items) |rule, severity, group_layer, max_vt, max_beta| {
        const before = r.out.len();
        assert(max_vt != null or max_beta != null);
        var examined: u64 = 0;
        const groups = store.polysOnLayer(group_layer);
        const outcome: Outcome = groups: for (groups.start..groups.end) |g| {
            if (!try group.unitsInto(r.gpa, design, @fromBackingInt(@as(u32, @intCast(g))), &units)) continue;
            examined += units.items.len;
            const n = try group.devicesInto(r.gpa, units.items, &device_of);
            devices.clearRetainingCapacity();
            try devices.appendNTimes(r.gpa, .{ .model = undefined, .first = undefined, .area_m2 = 0, .x_m = 0, .y_m = 0, .weight = 0 }, n);
            for (units.items, device_of.items) |u, at| {
                const w = u.width orelse break :groups .refused;
                const l = u.length orelse break :groups .refused;
                const d = &devices.items[at];
                if (d.weight == 0) {
                    d.model = u.model;
                    d.first = u.device;
                }
                const box: f64 = @floatFromInt(store.polyBbox(u.marker).area());
                const c = group.centre2(store, u.marker);
                d.area_m2 += @as(f64, @floatFromInt(w)) * metre * @as(f64, @floatFromInt(l)) * metre;
                d.x_m += box * @as(f64, @floatFromInt(c[0])) / 2.0 * metre;
                d.y_m += box * @as(f64, @floatFromInt(c[1])) / 2.0 * metre;
                d.weight += box;
            }
            for (devices.items, 0..) |a, i| for (devices.items[i + 1 ..]) |b| {
                const row = for (coefficients) |row| (if (row.model == a.model) break row) else break :groups .{ .skipped = .not_in_deck };
                const k = pairCoefficients(row);
                const spread = (1.0 / a.area_m2 + 1.0 / b.area_m2) / 2.0;
                if (max_vt) |limit| {
                    const avt = k.avt orelse break :groups .{ .skipped = .not_in_deck };
                    const dx = a.x_m / a.weight - b.x_m / b.weight;
                    const dy = a.y_m / a.weight - b.y_m / b.weight;
                    const gradient = (k.svt orelse 0.0) * @sqrt(dx * dx + dy * dy);
                    const sigma_mv = @sqrt(avt * avt * spread + gradient * gradient) * 1000.0;
                    if (sigma_mv > limit) try r.deviceViolation(design, b.first, rule, severity, .voltage(.{ .raw = sigma_mv }), .voltage(.{ .raw = limit }));
                }
                if (max_beta) |limit| {
                    const abeta = k.abeta orelse break :groups .{ .skipped = .not_in_deck };
                    const sigma = abeta * @sqrt(spread);
                    if (sigma > limit) try r.deviceViolation(design, b.first, rule, severity, .ratio(sigma), .ratio(limit));
                }
            };
        } else .ran;
        if (outcome != .ran) {
            r.out.truncate(before);
            try r.run(rule, before, outcome, 0);
            continue;
        }
        try r.run(rule, before, .ran, examined);
    }
}

/// A `matching` statement's coefficients for a pair of devices: a
/// `single` statement's area coefficients times √2, since two independent
/// devices' difference has twice one's variance; `svt`, a gradient, as
/// stated.
pub fn pairCoefficients(row: MatchingRow) Matching {
    var pair = row.stated;
    if (row.basis == .single) {
        inline for (.{ "avt", "abeta", "ar", "ka" }) |f| if (@field(pair, f)) |v| {
            @field(pair, f) = v * std.math.sqrt2;
        };
    }
    return pair;
}
