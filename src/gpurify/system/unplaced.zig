//! The dies' labels on no shape, in a system run (catalog LVS-001). In:
//! each die's unplaced labels, its extraction's names and its placement.
//! Out: one `lvs.unplaced_label` warning per label, named `<die>.<label>`
//! as the assembly names the die's nets, at its place in the assembly; and
//! the label a die's intent needs and lacks. The single-die form is
//! ../unplaced.zig.
//!
//! Contents:
//! - `pub const DieLabels = struct { name, grid, provenance, layers, ports, placement }`
//! - `pub fn recordInto(arena: Allocator, dies: []const DieLabels, strings: *StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void`
//! - `pub fn lostSupply(arena: Allocator, die: DieLabels, supplies: []const StrId, strings: *const StrTable) Allocator.Error!?[]const u8`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const no_cell = ingest.provenance.no_cell;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const PortTable = check.topology.PortTable;
const unplaced = @import("../unplaced.zig");
const placeName = @import("../lvs_result/root.zig").placeName;
const Placement = @import("bonds.zig").Placement;

/// One die as this file reads it.
pub const DieLabels = struct {
    name: []const u8,
    grid: geom.Grid,
    provenance: *const ingest.Provenance,
    layers: *const ingest.deck.LayerTable,
    ports: *const PortTable,
    placement: Placement,
};

/// The rows (module doc), dies in order, each on no layer of the run's, its
/// own deck's layer name with it, measured the die's nets that carry the
/// name through other labels against 1; one run row over every placed text,
/// and nothing when every label is placed.
pub fn recordInto(arena: Allocator, dies: []const DieLabels, strings: *StrTable, out: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
    const before = out.len();
    const rule = report.ruleId(strings, unplaced.rule_id);
    var examined: u64 = 0;
    for (dies) |d| {
        examined += d.provenance.placed.len;
        for (d.provenance.unplaced.items) |l| {
            const at = d.placement.apply(.{ .x = l.x, .y = l.y });
            try out.push(arena, .{ .rule = rule, .layer = report.no_layer, .severity = .warning, .at = at, .measured = .count(@intCast(d.ports.netsOf(l.name).len)), .limit = .count(1), .shape_a = report.no_shape, .shape_b = report.no_shape });
            const name = try strings.intern(arena, try std.fmt.allocPrint(arena, "{s}.{s}", .{ d.name, strings.resolve(l.name) }));
            try out.setSubject(arena, out.len() - 1, .{ .what = .label, .name = name, .layer = d.layers.name(l.layer), .cell = if (l.cell == no_cell) null else l.cell });
        }
    }
    assert(examined >= out.len() - before);
    if (out.len() > before) try report.recordRun(arena, runs, out, before, rule, .ran, examined);
}

/// Why the ESD rows cannot stand on `die`'s intent: a net of `supplies`
/// that no label of the die names but one on no shape would; null when none.
pub fn lostSupply(arena: Allocator, die: DieLabels, supplies: []const StrId, strings: *const StrTable) Allocator.Error!?[]const u8 {
    for (die.provenance.unplaced.items) |l| {
        if (std.mem.findScalar(StrId, supplies, l.name) == null or die.ports.netsOf(l.name).len > 0) continue;
        const what = try std.fmt.allocPrint(arena, "die {s}: no net carries its intent's supply {s}, and its label", .{ die.name, strings.resolve(l.name) });
        return try std.fmt.allocPrint(arena, "{s} on {s} lies on no shape", .{ try placeName(arena, die.grid, what, l.x, l.y), strings.resolve(die.layers.name(l.layer)) });
    }
    return null;
}
