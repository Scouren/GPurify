//! The LVS report a designer opens: one table a comparison fills, which
//! the text and the JSON writers (export/lvs_report.zig) both print, and
//! the cross-reference databases (xref/write.zig) read. In: the loaded and
//! extracted design, both graphs as the comparison was given them, the
//! comparison (`Traced`), the run's findings. Out: a `Report`, its
//! sections in the order every report prints them: settings, counts per
//! side and model, reference cells, matching, shorts and opens,
//! discrepancies grouped per cell under a named limit (gap reports L31,
//! L32, L33; catalog LVS-080 to LVS-082).
//!
//! Contents:
//! - `pub const Mode = enum(u8) { full, early }`, `pub const How = struct { mode, report }`, `pub const early_left_out`
//! - `pub const Cells = struct`, `pub const Shorts = struct`, `pub const Report = struct`
//! - `pub const Inputs = struct`
//! - `pub fn buildInto(arena: Allocator, scratch: Allocator, in: Inputs, out: *Report) Allocator.Error!void`
//! - `pub fn placeName(arena: Allocator, grid: Grid, what: []const u8, x: i64, y: i64) Allocator.Error![]const u8`
//! - `pub const pairs`, `counts`, `places`, `settings`, `early`, `notes`, `cell_pairs`, `ends` (the tables' files)

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const Grid = geom.Grid;
const float = geom.float;
const check = @import("check");
const lvs = check.lvs;
const report = check.report;
const ingest = @import("ingest");
const Netlist = ingest.netlist.Netlist;
const SubcktId = ingest.netlist.SubcktId;
const Loaded = @import("../load.zig").Loaded;
const Lost = @import("../unplaced.zig").Lost;
const Extracted = @import("../extracted.zig").Extracted;

pub const pairs = @import("pairs.zig");
pub const counts = @import("counts.zig");
pub const places = @import("places.zig");
pub const settings = @import("settings.zig");
pub const early = @import("early.zig");
pub const notes = @import("notes.zig");
pub const cell_pairs = @import("cell_pairs.zig");
pub const ends = @import("ends.zig");

/// A full comparison, or the early one (`--early`): blocks by name and
/// pins, top-level connectivity, no device parameters, no bulk terminals.
pub const Mode = enum(u8) { full, early };

/// How LVS runs: the comparison's mode, and whether to build the report.
pub const How = struct { mode: Mode = .full, report: bool = false };

/// What an early comparison leaves out, every report saying so.
pub const early_left_out = [_][]const u8{
    "the devices inside every subcircuit: each placement is compared as a box, by its name and its pins",
    "device parameters",
    "substrate and well (bulk) connections",
};

/// The reference's cells below its top, by name: how many placements each
/// has and how many devices one placement holds (its inner placements'
/// included).
pub const Cells = struct {
    cell: std.ArrayList(StrId) = .empty,
    placements: std.ArrayList(u32) = .empty,
    devices: std.ArrayList(u32) = .empty,
};

/// The short and open isolation's findings (`lvs.net_seed_conflict`,
/// `lvs.short_*`, `lvs.open_*`): each shorted pair of names, supply
/// shorts first, and each such rule's row count. The analysis itself is
/// the short finder's (shorts.zig); this is its slot in the report.
pub const Shorts = struct {
    a: std.ArrayList(StrId) = .empty,
    b: std.ArrayList(StrId) = .empty,
    /// Both names are `lvs supply` nets: a power-to-ground short.
    supply: std.ArrayList(bool) = .empty,
    rule: std.ArrayList(StrId) = .empty,
    rows: std.ArrayList(u32) = .empty,
};

/// One comparison, every section filled; strings in the run's table.
pub const Report = struct {
    mode: Mode = .full,
    reference_top: StrId = undefined,
    verdict: lvs.Verdict = .match,
    settings: settings.Settings = .{},
    models: counts.ModelCounts = .{},
    layout: counts.SideCounts = undefined,
    reference: counts.SideCounts = undefined,
    cells: Cells = .{},
    shorts: Shorts = .{},
    entries: places.Entries = .{},
    classes: places.Classes = .{},
    /// Each layout graph row's name as the report prints it.
    layout_device: []const []const u8 = &.{},
    layout_net: []const []const u8 = &.{},
    origin: pairs.Origin = .{},
    pairs: pairs.Pairs = .{},
    /// Both graphs as the comparison was given them, kept for the
    /// cross-reference databases.
    layout_graph: lvs.Graph = .{},
    reference_graph: lvs.Graph = .{},
    /// Every merge each side's reduction made, rows of those graphs.
    layout_merges: lvs.Merges = .{},
    reference_merges: lvs.Merges = .{},
    /// Each reference graph row's name with its placement's path,
    /// `X1.M0`; a top-level device by its own name.
    reference_device_name: []const []const u8 = &.{},
    /// A comparison made cell pair by cell pair (`lvs hierarchical`): one
    /// row per pair; empty for a flat one, whose sections it replaces.
    cell_pairs: cell_pairs.CellPairs = .{},
    /// The names only labels on no shape carry (unplaced.zig).
    lost: []const Lost = &.{},
    /// Why a deck stating `lvs hierarchical` was compared flat.
    flat_because: ?[]const u8 = null,
    /// `Outputs.lvs_notes`.
    notes: []const []const u8 = &.{},
};

/// What `buildInto` reads. `layout` and `reference` are the graphs as the
/// comparison was given them (`checks_lvs.compareInto`'s, after it ran);
/// `traced` concluded and outlives the report, which borrows its merges.
pub const Inputs = struct {
    loaded: *const Loaded,
    extracted: *const Extracted,
    options: lvs.CompareOptions,
    mode: Mode,
    top: SubcktId,
    layout: *const lvs.Graph,
    /// Each extracted device's black box, or `no_box` for one `layout`
    /// keeps (`checks_lvs.compareInto`'s).
    box_owner: []const u32,
    reference: *const lvs.Graph,
    traced: *const lvs.Traced,
    unpaired: []const lvs.UnpairedInstance,
    violations: *const report.Violations,
    runs: []const report.RuleRun,
};

/// Orders cell rows by name.
const CellOrder = struct {
    cells: []const StrId,
    strings: *const StrTable,
    fn less(c: CellOrder, a: u32, b: u32) bool {
        return std.mem.lessThan(u8, c.strings.resolve(c.cells[a]), c.strings.resolve(c.cells[b]));
    }
};

/// Fills `out` from `in`. Asserts the comparison concluded and that the
/// pairing covers both graphs.
pub fn buildInto(arena: Allocator, scratch: Allocator, in: Inputs, out: *Report) Allocator.Error!void {
    assert(in.traced.verdict != .inconclusive);
    const loaded = in.loaded;
    const strings = &loaded.strings;
    const netlist = &loaded.reference.?;
    const controls = &loaded.deck.deck.lvs;
    const t = in.traced;
    out.* = .{ .mode = in.mode, .reference_top = netlist.subckt_name.items[@backingInt(in.top)], .verdict = t.verdict };
    try settings.settingsInto(arena, controls, in.options, in.mode == .early, strings, &out.settings);

    const p = &loaded.provenance;
    try pairs.layoutOriginInto(arena, in.extracted, in.layout, in.box_owner, p.blackBoxCount(), &out.origin);
    try pairs.pairsInto(arena, in.extracted, &out.origin, in.reference, t, &out.pairs);
    try counts.modelCountsInto(arena, scratch, .layout, in.layout, t.layout_row_start.items, t.layout_row.items, &t.layout_merges, controls, strings, &out.models);
    try counts.modelCountsInto(arena, scratch, .reference, in.reference, t.reference_row_start.items, t.reference_row.items, &t.reference_merges, null, strings, &out.models);
    out.layout = counts.sideCountsOf(.layout, in.layout, t);
    out.reference = counts.sideCountsOf(.reference, in.reference, t);
    try cellsInto(arena, scratch, netlist, strings, &out.cells);
    try shortsInto(arena, strings, controls.supply, in.violations, in.runs, &out.shorts);

    out.layout_device = try layoutDeviceNames(arena, in, &out.origin);
    out.layout_net = try layoutNetNames(arena, in, &out.origin);
    var reference_net: std.ArrayList(?StrId) = try .initCapacity(scratch, in.reference.netCount());
    reference_net.appendSliceAssumeCapacity(in.reference.net_name.items);
    const names: places.Names = .{
        .strings = strings,
        .placements = netlist.placements.items,
        .device_name = netlist.device_name.items[netlist.devicesOf(in.top)[0]..netlist.devicesOf(in.top)[1]],
        .device_kind = netlist.device_kind.items,
        .device_base = netlist.devicesOf(in.top)[0],
        .reference_net = reference_net.items,
        .layout_device = out.layout_device,
        .layout_net = out.layout_net,
    };
    try places.entriesInto(arena, scratch, &names, t, in.unpaired, &out.entries, &out.classes);
    out.layout_graph = try in.layout.clone(arena);
    out.reference_graph = try in.reference.clone(arena);
    out.layout_merges = t.layout_merges;
    out.reference_merges = t.reference_merges;
    out.reference_device_name = try referenceDeviceNames(arena, scratch, strings, &names);
    assert(out.pairs.layout_device_status.len == in.extracted.devices.len());
    assert(out.pairs.reference_device_status.len == in.reference.deviceCount());
}

/// `what at (x, y) um`: a point of `grid` in micrometres, as every LVS
/// report names an unlabelled net or a layout device.
pub fn placeName(arena: Allocator, grid: Grid, what: []const u8, x: i64, y: i64) Allocator.Error![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    w.print("{s} at (", .{what}) catch return error.OutOfMemory;
    float.display(w, @as(f64, @floatFromInt(x)) / per_um) catch return error.OutOfMemory;
    w.writeAll(", ") catch return error.OutOfMemory;
    float.display(w, @as(f64, @floatFromInt(y)) / per_um) catch return error.OutOfMemory;
    w.writeAll(") um") catch return error.OutOfMemory;
    return text.written();
}

// ---- private ----

fn cellsInto(arena: Allocator, scratch: Allocator, netlist: *const Netlist, strings: *const StrTable, out: *Cells) Allocator.Error!void {
    var order: std.ArrayList(StrId) = .empty;
    for (netlist.placements.items) |pl| {
        const at = std.mem.indexOfScalar(StrId, order.items, pl.cell) orelse blk: {
            try order.append(scratch, pl.cell);
            try out.cell.append(arena, pl.cell);
            try out.placements.append(arena, 0);
            try out.devices.append(arena, pl.devices[1] - pl.devices[0]);
            break :blk order.items.len - 1;
        };
        out.placements.items[at] += 1;
        assert(out.devices.items[at] == pl.devices[1] - pl.devices[0]);
    }
    // By name: the order sorts once, and the columns follow it.
    const perm = try scratch.alloc(u32, order.items.len);
    for (perm, 0..) |*q, k| q.* = @intCast(k);
    std.mem.sortUnstable(u32, perm, CellOrder{ .cells = out.cell.items, .strings = strings }, CellOrder.less);
    inline for (.{ "cell", "placements", "devices" }) |f| {
        const column = @field(out, f).items;
        const copy = try scratch.dupe(@TypeOf(column[0]), column);
        for (perm, 0..) |from, to| column[to] = copy[from];
    }
}

fn shortsInto(arena: Allocator, strings: *const StrTable, supply: []const StrId, violations: *const report.Violations, runs: []const report.RuleRun, out: *Shorts) Allocator.Error!void {
    const seed = strings.get("lvs.net_seed_conflict");
    for (0..2) |pass| {
        for (0..violations.len()) |row| {
            if (seed == null or violations.rule.items[row] != seed.?) continue;
            const names = violations.labelsOf(@intCast(row)) orelse continue;
            const both = std.mem.indexOfScalar(StrId, supply, names[0]) != null and std.mem.indexOfScalar(StrId, supply, names[1]) != null;
            if (both != (pass == 0)) continue;
            try out.a.append(arena, names[0]);
            try out.b.append(arena, names[1]);
            try out.supply.append(arena, both);
        }
    }
    for (runs) |r| {
        const name = strings.resolve(r.rule);
        const slot = std.mem.eql(u8, name, "lvs.net_seed_conflict") or std.mem.startsWith(u8, name, "lvs.short_") or std.mem.startsWith(u8, name, "lvs.open_");
        if (!slot) continue;
        try out.rule.append(arena, r.rule);
        try out.rows.append(arena, r.violations);
    }
    assert(out.a.items.len == out.supply.items.len);
}

/// `path.name` by the innermost placement holding the row; `name` at the
/// top.
fn referenceDeviceNames(arena: Allocator, scratch: Allocator, strings: *const StrTable, names: *const places.Names) Allocator.Error![]const []const u8 {
    const out = try arena.alloc([]const u8, names.device_name.len);
    const placed = try places.innermost(scratch, names.placements, names.device_kind);
    for (out, names.device_name, placed[names.device_base..][0..out.len]) |*name, own, at| {
        const text = strings.resolve(own);
        name.* = if (at == places.none) text else try std.fmt.allocPrint(arena, "{s}.{s}", .{ strings.resolve(names.placements[at].path), text });
    }
    assert(out.len == names.device_name.len);
    return out;
}

/// A kept device by its model and its marker's lower-left corner in um;
/// a black box by its cell.
fn layoutDeviceNames(arena: Allocator, in: Inputs, origin: *const pairs.Origin) Allocator.Error![]const []const u8 {
    const loaded = in.loaded;
    const names = try arena.alloc([]const u8, origin.device.len);
    var box: u32 = 0;
    for (origin.device, names) |d, *name| {
        if (d == pairs.none) {
            name.* = try std.fmt.allocPrint(arena, "box {s}", .{loaded.strings.resolve(loaded.provenance.box_cell.items[box])});
            box += 1;
            continue;
        }
        const devices = &in.extracted.devices;
        const extent = loaded.store.polyBbox(devices.marker.items[d]);
        name.* = try placeName(arena, loaded.grid, loaded.strings.resolve(devices.model.items[d]), extent.xlo, extent.ylo);
    }
    assert(box == loaded.provenance.box_cell.items.len);
    return names;
}

/// A named net by its name; an unnamed one by its first shape's corner.
fn layoutNetNames(arena: Allocator, in: Inputs, origin: *const pairs.Origin) Allocator.Error![]const []const u8 {
    const loaded = in.loaded;
    const names = try arena.alloc([]const u8, in.layout.netCount());
    for (names, in.layout.net_name.items, 0..) |*name, label, g| {
        if (label) |s| {
            name.* = loaded.strings.resolve(s);
            continue;
        }
        const nets = origin.netsOf(@intCast(g));
        if (nets.len == 0) {
            name.* = "unnamed";
            continue;
        }
        const polys = in.extracted.nets.polysOf(@fromBackingInt(nets[0]));
        const extent = loaded.store.polyBbox(polys[0]);
        name.* = try placeName(arena, loaded.grid, "net", extent.xlo, extent.ylo);
    }
    return names;
}
