//! The LVS report of a comparison made cell pair by cell pair (`lvs
//! hierarchical`; report ids L22, S02; catalog LVS-010, LVS-017): the
//! settings, then one row per compared pair, parents first: the layout cell
//! and its reference subcircuit, the pair's own verdict, whether a cell it
//! keeps whole failed, how many times the pair is placed in the flat
//! design, its devices and kept placements per side, and its discrepancies
//! by the reference's names within the subcircuit.
//!
//! Contents:
//! - `pub const CellPairs = struct`, `CellPairs.len(c: *const CellPairs) u32`, `CellPairs.foundOf(c: *const CellPairs, row: u32) []const []const u8`
//! - `pub fn buildInto(arena: Allocator, scratch: Allocator, loaded: *const Loaded, compared: *const Compared, options: lvs.CompareOptions, out: *Report) Allocator.Error!void`
//! - `pub fn timesInto(arena: Allocator, compared: *const Compared) Allocator.Error![]u64`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const lvs = @import("check").lvs;
const Loaded = @import("../load.zig").Loaded;
const hier_lvs = @import("../hier_lvs/root.zig");
const Compared = hier_lvs.Compared;
const CellGraph = hier_lvs.cellgraph.CellGraph;
const settings = @import("settings.zig");
const counts = @import("counts.zig");
const Report = @import("root.zig").Report;
const bent_gate = @import("../export/difference.zig").bent_gate;

/// One row per compared pair (module doc); `found` CSR by row, one line
/// per discrepancy.
pub const CellPairs = struct {
    layout: std.ArrayList(StrId) = .empty,
    reference: std.ArrayList(StrId) = .empty,
    verdict: std.ArrayList(std.meta.Tag(lvs.Verdict)) = .empty,
    holds_failing: std.ArrayList(bool) = .empty,
    placements: std.ArrayList(u64) = .empty,
    layout_devices: std.ArrayList(u32) = .empty,
    reference_devices: std.ArrayList(u32) = .empty,
    kept: std.ArrayList(u32) = .empty,
    found_start: std.ArrayList(u32) = .empty,
    found: std.ArrayList([]const u8) = .empty,

    pub fn len(c: *const CellPairs) u32 {
        return @intCast(c.layout.items.len);
    }

    pub fn foundOf(c: *const CellPairs, row: u32) []const []const u8 {
        return c.found.items[c.found_start.items[row]..c.found_start.items[row + 1]];
    }
};

/// Fills `out` from `compared`: the verdict, the settings, the summed
/// side counts and the cell pairs; the flat comparison's sections empty.
pub fn buildInto(arena: Allocator, scratch: Allocator, loaded: *const Loaded, compared: *const Compared, options: lvs.CompareOptions, out: *Report) Allocator.Error!void {
    assert(compared.verdict != .inconclusive);
    const strings = &loaded.strings;
    const netlist = &loaded.reference_cells.?;
    const pairs = compared.pairs;
    out.* = .{ .reference_top = netlist.subckt_name.items[@backingInt(pairs.reference.items[0])], .verdict = compared.verdict };
    try settings.settingsInto(arena, &loaded.deck.deck.lvs, options, false, strings, &out.settings);
    var sides: [2]counts.SideCounts = @splat(std.mem.zeroes(counts.SideCounts));
    const table = &out.cell_pairs;
    const times = try timesInto(scratch, compared);
    try table.found_start.append(arena, 0);
    for (compared.plan.order.items, compared.layout, compared.reference, compared.traced, compared.holds_failing, 0..) |p, *lg, *rg, *t, holding, row| {
        addCounts(&sides[0], counts.sideCountsOf(.layout, &lg.g, t));
        addCounts(&sides[1], counts.sideCountsOf(.reference, &rg.g, t));
        try table.layout.append(arena, loaded.library.?.cells.items(.name)[@backingInt(pairs.layout.items[p])]);
        try table.reference.append(arena, netlist.subckt_name.items[@backingInt(pairs.reference.items[p])]);
        try table.verdict.append(arena, t.verdict);
        try table.holds_failing.append(arena, holding);
        try table.placements.append(arena, times[row]);
        try table.layout_devices.append(arena, lg.own);
        try table.reference_devices.append(arena, rg.own);
        try table.kept.append(arena, lg.cellCount());
        for (t.found.items) |d| try table.found.append(arena, try describe(arena, netlist, rg, t, d, strings));
        try table.found_start.append(arena, @intCast(table.found.items.len));
    }
    out.layout = sides[0];
    out.reference = sides[1];
    assert(table.len() == compared.traced.len);
}

/// How many times each compared pair's circuit stands in the flat layout,
/// by row of `compared`: its placements kept whole, parents first.
pub fn timesInto(arena: Allocator, compared: *const Compared) Allocator.Error![]u64 {
    const times = try arena.alloc(u64, compared.traced.len);
    @memset(times, 0);
    times[0] = 1;
    for (compared.layout, 0..) |*lg, row| {
        for (lg.cell_pair.items) |q| times[compared.rowOf(q)] +|= times[row];
    }
    return times;
}

// ---- private ----

/// Adds `c` into `sum`, field by field.
fn addCounts(sum: *counts.SideCounts, c: counts.SideCounts) void {
    inline for (@typeInfo(counts.SideCounts).@"struct".field_names) |f| @field(sum, f) += @field(c, f);
}

/// One discrepancy of a pair's comparison as a line: its rule and the
/// reference's names within the subcircuit.
fn describe(arena: Allocator, netlist: *const Netlist, rg: *const CellGraph, t: *const lvs.Traced, d: lvs.Discrepancy, strings: *const StrTable) Allocator.Error![]const u8 {
    return switch (d) {
        .unpaired_device => |u| switch (u.side) {
            .reference => std.fmt.allocPrint(arena, "lvs.unpaired_device: reference {s} ({s})", .{ deviceName(netlist, rg, t, u.device, strings), strings.resolve(u.model) }),
            .layout => std.fmt.allocPrint(arena, "lvs.unpaired_device: layout {s}", .{strings.resolve(u.model)}),
        },
        .unpaired_net => |u| std.fmt.allocPrint(arena, "lvs.unpaired_net: {t} {s}", .{ u.side, if (u.name) |n| strings.resolve(n) else "unnamed" }),
        .terminal_mismatch => |m| std.fmt.allocPrint(arena, "lvs.terminal_mismatch: reference {s}, {t}", .{ deviceName(netlist, rg, t, m.ref_device, strings), m.role }),
        .parameter_mismatch => |m| std.fmt.allocPrint(arena, "lvs.parameter_mismatch: reference {s}, {s}: layout {e}, reference {e}", .{ deviceName(netlist, rg, t, m.ref_device, strings), strings.resolve(m.param), m.layout_value, m.ref_value }),
        .undeclared_param => |m| std.fmt.allocPrint(arena, "lvs.undeclared_param: reference {s}, {s}{s}", .{ deviceName(netlist, rg, t, m.ref_device, strings), strings.resolve(m.param), if (m.bent_gate) ": " ++ bent_gate else "" }),
        .model_mismatch => |m| std.fmt.allocPrint(arena, "lvs.model_mismatch: reference {s}: layout {s}, reference {s}", .{ deviceName(netlist, rg, t, m.ref_device, strings), strings.resolve(m.layout_model), strings.resolve(m.ref_model) }),
        .class_imbalance => |c| std.fmt.allocPrint(arena, "lvs.class_imbalance: {d} layout nodes, {d} reference", .{ c.layout_nodes, c.ref_nodes }),
    };
}

/// Reduced reference device `device`'s name: its first given row's card
/// (`M0`, an inlined cell's card by its own name), or the placement of
/// the cell it keeps whole.
fn deviceName(netlist: *const Netlist, rg: *const CellGraph, t: *const lvs.Traced, device: u32, strings: *const StrTable) []const u8 {
    const rows = t.referenceRowsOf(device);
    if (rows.len == 0) return "(left out)";
    const row = rows[0];
    if (row >= rg.own) return strings.resolve(rg.g.device_model.items[row]);
    const s: ingest.netlist.SubcktId = @fromBackingInt(rg.origin_cell.items[row]);
    return strings.resolve(netlist.device_name.items[netlist.devicesOf(s)[0] + rg.origin_row.items[row]]);
}
