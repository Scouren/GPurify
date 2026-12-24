//! The two columns every ERC rule table has (`RuleHead`: the deck id and
//! severity per row), the design every rule reads, and the run records
//! every kind shares: a whole table recorded skipped or refused, and one
//! violation per flagged net. In: a table's head, the violations so far.
//! Out: `RuleRun`s and violations. Ported from crates/check/src/erc/mod.rs
//! (`Design`, `fill_rows`, `skip_rows`, `push_net_violations`), ruleset.rs
//! (`RuleHead`, `no_temperature`) and rules/domain.rs (`terminal`,
//! `push_device`).
//!
//! Contents:
//! - `pub const Design = struct { store, nets, devices, names }`, `pub const Names = struct { net, device }`
//! - `pub const RuleHead = struct`, `deinit`, `len(h) u32`, `push(h, gpa: Allocator, rule: StrId, severity: Severity) Allocator.Error!void`
//! - `pub const Record = struct { gpa, out, runs, spared }`, `fillRows(r, head: *const RuleHead, outcome: Outcome) Allocator.Error!void`,
//!   `skipRows(r, head) Allocator.Error!void`, `noTemperature(r, usable: bool, head) Allocator.Error!void`,
//!   `run(r, rule: StrId, before: u32, outcome: Outcome, examined: u64) Allocator.Error!void`,
//!   `netViolations(r, design: Design, flagged: []const u32, rule: StrId, severity: Severity, measured: Measurement, limit: Measurement) Allocator.Error!void`,
//!   `deviceViolation(r, design: Design, device: u32, rule: StrId, severity: Severity, measured: Measurement, limit: Measurement) Allocator.Error!void`
//! - `pub fn terminalNet(nets: []const NetId, roles: []const TerminalRole, role: TerminalRole) NetId`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrId = geom.StrId;
const GeometryStore = geom.GeometryStore;
const report = @import("../report.zig");
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const Outcome = report.Outcome;
const Severity = report.Severity;
const Measurement = report.Measurement;
const net_ = @import("../topology/net.zig");
const NetId = net_.NetId;
const NetTable = net_.NetTable;
const device_ = @import("../topology/device.zig");
const DeviceTable = device_.DeviceTable;
const TerminalRole = device_.TerminalRole;

/// The extracted layout every rule reads.
/// ponytail: the same three fields as lvs/project.zig's `Design`; one type
/// once the engine spine (wave 5) owns it below both.
pub const Design = struct {
    store: *const GeometryStore,
    nets: *const NetTable,
    devices: *const DeviceTable,
    /// A netlist-only design's net and device names (report E02): its nets
    /// have no polygon and its devices `report.no_shape` markers, so each
    /// finding names its net or device instead. Null for a layout.
    names: ?*const Names = null,
};

/// Each net's and each device's netlist name, by `NetId` and `DeviceId`.
pub const Names = struct { net: []const StrId, device: []const StrId };

/// The deck id and severity of each row of one kind's table. Invariant:
/// the columns are parallel; every other per-row column of the table has
/// `len()` rows.
pub const RuleHead = struct {
    rule: std.ArrayList(StrId) = .empty,
    /// `.warning` when the deck row is marked `warning`.
    severity: std.ArrayList(Severity) = .empty,

    pub fn deinit(h: *RuleHead, gpa: Allocator) void {
        h.rule.deinit(gpa);
        h.severity.deinit(gpa);
    }

    pub fn len(h: *const RuleHead) u32 {
        return @intCast(h.rule.items.len);
    }

    pub fn push(h: *RuleHead, gpa: Allocator, rule: StrId, severity: Severity) Allocator.Error!void {
        std.debug.assert(h.rule.items.len < std.math.maxInt(u32));
        try h.rule.append(gpa, rule);
        try h.severity.append(gpa, severity);
    }
};

/// Where a rule records: its violations and its runs.
pub const Record = struct {
    gpa: Allocator,
    out: *Violations,
    runs: *std.ArrayList(RuleRun),
    /// The nets a rule spared for their label alone; null: nowhere.
    spared: ?*std.ArrayList(report.Spared),

    /// One row's run: the violations since `before`.
    pub fn run(r: Record, rule: StrId, before: u32, outcome: Outcome, examined: u64) Allocator.Error!void {
        try report.recordRun(r.gpa, r.runs, r.out, before, rule, outcome, examined);
    }

    /// Every row of a table recorded with one outcome, nothing examined.
    pub fn fillRows(r: Record, head: *const RuleHead, outcome: Outcome) Allocator.Error!void {
        for (head.rule.items) |rule| try r.run(rule, r.out.len(), outcome, 0);
    }

    /// Every row skipped for want of design intent.
    pub fn skipRows(r: Record, head: *const RuleHead) Allocator.Error!void {
        try r.fillRows(head, .{ .skipped = .no_design_intent });
    }

    /// The rows of a table that derates to the sign-off temperature, in a
    /// run that has none: skipped without usable intent, as they would be
    /// anyway, else refused (the temperature they would read is no one's).
    pub fn noTemperature(r: Record, usable: bool, head: *const RuleHead) Allocator.Error!void {
        try r.fillRows(head, if (usable) .refused else .{ .skipped = .no_design_intent });
    }

    /// One violation at device `device`'s marker polygon, or naming it in
    /// a netlist-only design.
    pub fn deviceViolation(r: Record, design: Design, device: u32, rule: StrId, severity: Severity, measured: Measurement, limit: Measurement) Allocator.Error!void {
        const marker = design.devices.marker.items[device];
        if (marker == report.no_shape) return r.named(design.names.?.device[device], .device, rule, severity, measured, limit);
        try r.out.push(r.gpa, .{
            .rule = rule,
            .layer = design.store.polyLayer(marker),
            .severity = severity,
            .at = design.store.firstVertex(marker),
            .measured = measured,
            .limit = limit,
            .shape_a = marker,
            .shape_b = report.no_shape,
        });
    }

    /// One violation per flagged net, at its lowest polygon's first
    /// vertex; a net with no polygon is named in a netlist-only design and
    /// skipped in a layout.
    pub fn netViolations(r: Record, design: Design, flagged: []const u32, rule: StrId, severity: Severity, measured: Measurement, limit: Measurement) Allocator.Error!void {
        for (flagged) |n| {
            const polys = design.nets.polysOf(@fromBackingInt(n));
            if (polys.len == 0) {
                if (design.names) |names| try r.named(names.net[n], .net, rule, severity, measured, limit);
                continue;
            }
            const poly = polys[0];
            try r.out.push(r.gpa, .{
                .rule = rule,
                .layer = design.store.polyLayer(poly),
                .severity = severity,
                .at = design.store.firstVertex(poly),
                .measured = measured,
                .limit = limit,
                .shape_a = poly,
                .shape_b = report.no_shape,
            });
        }
    }

    /// One violation with no shape, naming net or device `name`.
    fn named(r: Record, name: StrId, what: report.Subject.What, rule: StrId, severity: Severity, measured: Measurement, limit: Measurement) Allocator.Error!void {
        try r.out.push(r.gpa, .{ .rule = rule, .layer = report.no_layer, .severity = severity, .at = report.nowhere, .measured = measured, .limit = limit, .shape_a = report.no_shape, .shape_b = report.no_shape });
        try r.out.setSubject(r.gpa, r.out.len() - 1, .{ .what = what, .name = name });
    }
};

/// The net on the first terminal with `role`, or `.none`.
pub fn terminalNet(nets: []const NetId, roles: []const TerminalRole, role: TerminalRole) NetId {
    for (nets, roles) |net, r| if (std.meta.eql(r, role)) return net;
    return .none;
}
