//! Layout-dependent-effect limits (`lde_limit`, catalog LVS-074, report
//! D52): a transistor whose stress distances or well proximity, as LVS
//! measures them, fall below a deck limit. In: the design, the deck's `lvs
//! lde` rows (which say where each model's OD and well are), the distances
//! the caller measured, one table. Out: one violation per transistor under
//! a row's limit, and each row's run. The distances are LVS's own
//! (`lvs.lde.measureInto`, which the caller runs: `erc` sits below `lvs`),
//! never measured again here: `sa` and `sb` (BSIM4's length of diffusion, the
//! nearer and the farther gate edge to the OD's end), `sd` (the finger
//! spacing to the nearest other gate in the same OD, the poly spacing
//! effect) and `well` (BSIM4's `SC`, the nearest well edge). New in
//! GPurify: no Rust original.
//!
//! A row refuses when no `lvs lde` row names one of its models (nothing
//! says where that model's OD is) or the caller measured nothing. A device
//! a measure does not reach (no other gate within the row's `max` for
//! `sd`, no well for `well`, a gate LVS cannot measure) is not examined.
//!
//! Contents:
//! - `pub const Measure = enum(u8) { sa, sb, sd, well }`, `pub const LdeLimitTable = struct`
//! - `pub const Distances = struct { device, sa, sb, sd, well }`, `pub const Inputs = struct { rows, measured }`
//! - `pub fn build(c: Ctx) Error!void`
//! - `pub fn checkLdeLimit(r: Record, design: Design, in: Inputs, t: *const LdeLimitTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const StrId = geom.StrId;
const LvsLde = @import("ingest").deck.LvsLde;
const head_ = @import("head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const compile = @import("compile.zig");
const Ctx = compile.Ctx;
const Error = @import("../drc/params.zig").Error;

/// Which of LVS's measures a row limits.
pub const Measure = enum(u8) { sa, sb, sd, well };

/// `lde_limit` rows: the models (CSR), the measure, the least distance.
pub const LdeLimitTable = struct {
    head: RuleHead = .{},
    model_start: std.ArrayList(u32) = .empty,
    model: std.ArrayList(StrId) = .empty,
    measure: std.ArrayList(Measure) = .empty,
    min: std.ArrayList(Dbu) = .empty,
};

/// One transistor's distances as `lvs.lde.measureInto` measures them, in
/// database units: `well` is the nearest well edge (`Measured.single`).
/// Null where the measure does not reach.
pub const Distances = struct { device: u32, sa: f64, sb: f64, sd: ?f64, well: ?f64 };

/// What the rows compare: the deck's `lvs lde` rows and the distances of
/// the devices they name; null when the caller measured nothing.
pub const Inputs = struct {
    rows: []const LvsLde = &.{},
    measured: ?[]const Distances = null,
};

/// One deck row: `models`, `measure` (0 `sa`, 1 `sb`, 2 `sd`, 3 `well`)
/// and the least distance `min`.
pub fn build(c: Ctx) Error!void {
    _ = try c.row.layers(0);
    const models = try c.row.models("model");
    const measure = try c.row.count("measure");
    if (measure >= @typeInfo(Measure).@"enum".field_names.len) return c.row.wrong("measure");
    const min = try c.row.length("min");
    const t = &c.rs.tables.lde_limit;
    try c.row.head(c.gpa, &t.head);
    try compile.pushCsr(c.gpa, &t.model_start, &t.model, models);
    try t.measure.append(c.gpa, @fromBackingInt(@intCast(measure)));
    try t.min.append(c.gpa, min);
}

/// Every row over LVS's measures of `design` (module doc). A violation
/// names the device's gate, measures the distance floored to the grid, and
/// is raised when the exact distance is below `min`. `examined` counts the
/// devices of the row's models the measure reaches.
pub fn checkLdeLimit(r: Record, design: Design, in: Inputs, t: *const LdeLimitTable) Allocator.Error!void {
    const n = t.head.len();
    if (n == 0) return;
    assert(t.model_start.items.len == n + 1);
    assert(t.measure.items.len == n and t.min.items.len == n);
    const gpa = r.gpa;
    // A device may sit under two `lvs lde` rows of its model: the first counts.
    var seen = try std.DynamicBitSetUnmanaged.initEmpty(gpa, design.devices.len());
    defer seen.deinit(gpa);
    for (0..n) |row| {
        const rule = t.head.rule.items[row];
        const before = r.out.len();
        const models = t.model.items[t.model_start.items[row]..t.model_start.items[row + 1]];
        const placed = for (in.rows) |lr| {
            if (std.mem.indexOfScalar(StrId, models, lr.model) != null) break true;
        } else false;
        const measured = in.measured orelse &.{};
        if (!placed or in.measured == null) {
            try r.run(rule, before, .refused, 0);
            continue;
        }
        const min: f64 = @floatFromInt(t.min.items[row]);
        seen.unsetAll();
        var examined: u64 = 0;
        for (measured) |m| {
            assert(m.device < design.devices.len());
            if (seen.isSet(m.device)) continue;
            seen.set(m.device);
            if (std.mem.indexOfScalar(StrId, models, design.devices.model.items[m.device]) == null) continue;
            const value: f64 = switch (t.measure.items[row]) {
                .sa => m.sa,
                .sb => m.sb,
                .sd => m.sd orelse continue,
                .well => m.well orelse continue,
            };
            examined += 1;
            if (!(value < min)) continue;
            try r.deviceViolation(design, m.device, rule, t.head.severity.items[row], .length(@intFromFloat(@floor(value))), .length(t.min.items[row]));
        }
        try r.run(rule, before, .ran, examined);
    }
}
