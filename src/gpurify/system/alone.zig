//! Each die of a system compared alone with its own cell of the system
//! netlist (gap report L10, catalog LVS-073): the assembly can fail while
//! every die matches (a bonding fault), or because one die does not, and
//! this row says which. In: each die's extraction (its system-stated vias
//! joined), the system netlist and which top instance names each die.
//! Out: `system.die_mismatch`, one row per die whose extraction, its labels
//! as drawn, does not match its instance's subcircuit flattened, measured
//! the comparison's discrepancies against 0, its subject the die; one run
//! examining every die an instance names. An interposer (no instance) is
//! not examined. Refused, failing closed, when a die's deck states no
//! `lvs tolerance default` or a comparison does not conclude.
//!
//! Contents:
//! - `pub const Input = struct { spec, dies, extracted, instance_of, reference }`
//! - `pub fn compareDies(arena: Allocator, in: Input, strings: *StrTable, out: *Violations, runs: *std.ArrayList(RuleRun), diag: *ingest.netlist.Diagnostic) (Allocator.Error || ingest.netlist.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const System = ingest.system.System;
const Netlist = ingest.netlist.Netlist;
const check = @import("check");
const lvs = check.lvs;
const Graph = lvs.Graph;
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const Die = @import("../load.zig").Die;
const Extracted = @import("../extracted.zig").Extracted;
const paramNames = @import("../checks_lvs.zig").paramNames;

/// The system as read: `dies[i]`, `extracted[i]` and `instance_of[i]` (the
/// top's instance named as the die, if any) belong to `spec.dies[i]`.
pub const Input = struct {
    spec: *const System,
    dies: []const Die,
    extracted: []const *const Extracted,
    instance_of: []const ?u32,
    reference: *const Netlist,
};

/// Compares every die an instance names with that instance's subcircuit,
/// into `out` and one run of `runs`; a netlist the flattening refuses is
/// an error naming it in `diag`. Asserts the input's columns line up.
pub fn compareDies(arena: Allocator, in: Input, strings: *StrTable, out: *Violations, runs: *std.ArrayList(RuleRun), diag: *ingest.netlist.Diagnostic) (Allocator.Error || ingest.netlist.Error)!void {
    assert(in.dies.len == in.spec.dies.len);
    assert(in.extracted.len == in.dies.len and in.instance_of.len == in.dies.len);
    const rule = report.ruleId(strings, "system.die_mismatch");
    const before = out.len();
    var examined: u64 = 0;
    for (in.spec.dies, in.dies, in.extracted, in.instance_of) |d, read, ex, maybe| {
        const instance = maybe orelse continue;
        const tolerance = read.deck.deck.lvs.default_tolerance orelse return report.recordRun(arena, runs, out, before, rule, .refused, examined);
        const flat = try ingest.netlist.flattenTop(arena, in.reference, in.reference.instance_of.items[instance], strings, diag);
        var schematic: Graph = .{};
        try lvs.fromReferenceInto(arena, &flat, @fromBackingInt(0), &schematic);
        var layout: Graph = .{};
        try lvs.fromLayoutInto(arena, &ex.nets, &ex.devices, &ex.ports, strings, read.grid, &layout);
        var traced: lvs.Traced = .{};
        try lvs.compareTraced(arena, &layout, &schematic, .{ .params = paramNames(strings), .param_tolerance = tolerance }, &.{}, &traced);
        examined += 1;
        const found = switch (traced.verdict) {
            .match => continue,
            .mismatch => traced.found.items.len,
            .inconclusive => return report.recordRun(arena, runs, out, before, rule, .refused, examined),
        };
        assert(found > 0);
        try out.push(arena, .{ .rule = rule, .layer = report.no_layer, .severity = .@"error", .at = report.nowhere, .measured = .count(std.math.lossyCast(u32, found)), .limit = .count(0), .shape_a = report.no_shape, .shape_b = report.no_shape });
        try out.setSubject(arena, out.len() - 1, .{ .what = .die, .name = try strings.intern(arena, d.name) });
    }
    try report.recordRun(arena, runs, out, before, rule, .ran, examined);
}
