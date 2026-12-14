//! The simulated kinds (catalog ERC-H5, report E08): the dynamic checks a
//! static one cannot settle, answered by a circuit simulator the caller
//! runs on bench.zig's benches. `sim_dc_path`: a supply that is on
//! sources more DC current than `max_current` in a supply state.
//! `sim_floating_gate`: a floating gate drifts more than `max_drift` from
//! its start over `time` under the row's leakage. `sim_operating`: a
//! transistor's `|Vgs|` or `|Vds|` past its limit at the operating point.
//! In: the design, the intent, the simulated values (null when the run had
//! no simulator), a kind's table. Out: violations, each a waveform value,
//! a finding in a declared power state carrying the state's name as a
//! property; one `RuleRun` per row: skipped without usable intent, refused
//! with no simulator or with a bench the simulator did not answer.
//!
//! Contents:
//! - `pub const tables` (tables.zig), `pub const bench` (bench.zig)
//! - `pub const Simulated = struct { plan, value, answered }`
//! - `pub fn checkSimDcPath(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const SimDcPathTable) Allocator.Error!void`
//! - `pub fn checkSimFloatingGate(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const SimFloatingGateTable) Allocator.Error!void`
//! - `pub fn checkSimOperating(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const SimOperatingTable) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const Outcome = report.Outcome;
const Severity = report.Severity;
const head_ = @import("../head.zig");
const Record = head_.Record;
const Design = head_.Design;
const RuleHead = head_.RuleHead;
const IntentMap = @import("../facts.zig").IntentMap;
pub const tables = @import("tables.zig");
pub const bench = @import("bench.zig");
const Plan = bench.Plan;

/// What the simulator answered: per probe of `plan` its value (A for a
/// current, V else), meaningful where its bench is `answered`.
pub const Simulated = struct {
    plan: *const Plan,
    value: []const f64,
    answered: []const bool,
};

/// One row's reading of its benches.
const Judge = struct {
    kind: bench.Kind,
    row: u32,
    rule: StrId,
    severity: Severity,
    /// The limit of every probe but a `vds` one.
    limit: Measurement,
    vds: Measurement = .count(0),
    start_mv: f64 = 0.0,
};

/// DC current a supply sources, per supply state (catalog ERC-H5).
pub fn checkSimDcPath(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const tables.SimDcPathTable) Allocator.Error!void {
    const s = (try ready(r, intent, simulated, &t.head)) orelse return;
    for (t.head.rule.items, t.head.severity.items, t.max_current.items, 0..) |rule, severity, limit, row| {
        try judgeRow(r, design, s, .{ .kind = .dc_path, .row = @intCast(row), .rule = rule, .severity = severity, .limit = .current(limit) });
    }
}

/// A floating gate's drift under leakage (catalog ERC-H5).
pub fn checkSimFloatingGate(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const tables.SimFloatingGateTable) Allocator.Error!void {
    const s = (try ready(r, intent, simulated, &t.head)) orelse return;
    for (t.head.rule.items, t.head.severity.items, t.max_drift.items, t.start.items, 0..) |rule, severity, limit, start, row| {
        try judgeRow(r, design, s, .{ .kind = .floating_gate, .row = @intCast(row), .rule = rule, .severity = severity, .limit = .voltage(limit), .start_mv = start.raw });
    }
}

/// A transistor's operating voltages against their limits (catalog ERC-H5).
pub fn checkSimOperating(r: Record, design: Design, intent: *const IntentMap, simulated: ?*const Simulated, t: *const tables.SimOperatingTable) Allocator.Error!void {
    const s = (try ready(r, intent, simulated, &t.head)) orelse return;
    for (t.head.rule.items, t.head.severity.items, t.max_vgs.items, t.max_vds.items, 0..) |rule, severity, vgs, vds, row| {
        assert(vgs != null or vds != null);
        // The limit is chosen per probe; `.limit` is the gate's.
        const none: Measurement = .voltage(.{ .raw = std.math.inf(f64) });
        try judgeRow(r, design, s, .{ .kind = .operating, .row = @intCast(row), .rule = rule, .severity = severity, .limit = if (vgs) |v| .voltage(v) else none, .vds = if (vds) |v| .voltage(v) else none });
    }
}

// ---- private ----

/// The simulated values, or null when every row is recorded already:
/// skipped without usable intent, refused without a simulator.
fn ready(r: Record, intent: *const IntentMap, simulated: ?*const Simulated, head: *const RuleHead) Allocator.Error!?*const Simulated {
    if (head.len() == 0) return null;
    if (!intent.isUsable()) {
        try r.skipRows(head);
        return null;
    }
    const s = simulated orelse {
        try r.fillRows(head, .refused);
        return null;
    };
    assert(s.value.len == s.plan.subject.items.len);
    assert(s.answered.len == s.plan.len());
    return s;
}

/// Every bench of the row, in plan order: each probe past its limit a
/// violation; refused at the first bench the simulator did not answer.
fn judgeRow(r: Record, design: Design, s: *const Simulated, j: Judge) Allocator.Error!void {
    const before = r.out.len();
    const plan = s.plan;
    var examined: u64 = 0;
    var outcome: Outcome = .ran;
    for (0..plan.len()) |b_| {
        const b: u32 = @intCast(b_);
        if (plan.kind.items[b] != j.kind or plan.row.items[b] != j.row) continue;
        if (!s.answered[b]) {
            outcome = .refused;
            break;
        }
        const span = plan.probesOf(b);
        for (span[0]..span[1]) |k| {
            examined += 1;
            const v = s.value[k];
            const subject = plan.subject.items[k];
            const measured: Measurement, const limit = switch (plan.quantity.items[k]) {
                .supply_current => .{ .current(.{ .raw = @abs(v) * 1e6 }), j.limit },
                .gate_voltage => .{ .voltage(.{ .raw = @abs(j.start_mv - v * 1000.0) }), j.limit },
                .vgs => .{ .voltage(.{ .raw = v * 1000.0 }), j.limit },
                .vds => .{ .voltage(.{ .raw = v * 1000.0 }), j.vds },
            };
            if (!measured.violates(limit, .maximum)) continue;
            const pushed = r.out.len();
            switch (plan.quantity.items[k]) {
                .supply_current, .gate_voltage => try r.netViolations(design, &.{subject}, j.rule, j.severity, measured, limit),
                .vgs, .vds => try r.deviceViolation(design, subject, j.rule, j.severity, measured, limit),
            }
            if (plan.state.items[b]) |state| if (r.out.len() > pushed) try r.out.addProperty(r.gpa, r.out.len() - 1, .{ .name = state, .value = measured });
        }
    }
    try r.run(j.rule, before, outcome, examined);
}

// ---- tests ----

test {
    _ = bench;
}
