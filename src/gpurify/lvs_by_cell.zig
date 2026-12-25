//! The LVS stage's comparison cell pair by cell pair, under the deck's
//! `lvs hierarchical` (report ids L22, S02; catalog LVS-010, LVS-017):
//! the layout's hierarchy extracted per cell (hier_lvs), compared with the
//! reference's hierarchy as read. A deck statement or input the
//! cell-by-cell comparison cannot honour as the flat one would sends the
//! run to the flat comparison, the reason kept in `Outputs.lvs_flat_because`
//! and the report.
//!
//! Under `Inputs.lvs_by_cell` load reads the layout's hierarchy alone
//! (`hierarchyInto`) and the run compares here without the flat layout
//! (`compareAlone`).
//!
//! Contents:
//! - `pub fn hierarchyInto(arena: Allocator, lib: *const Library, inputs: Inputs, out: *Loaded) Allocator.Error!?[]const u8`
//! - `pub fn compareAlone(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, selection: shorts.Selection, markers: bool, how: lvs_result.How, out: *Outputs) Allocator.Error!StageStatus`
//! - `pub fn compareCells(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, options: CompareOptions, how: lvs_result.How, out: *Outputs) Allocator.Error!?StageStatus`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const lvs = check.lvs;
const CompareOptions = lvs.CompareOptions;
const load_ = @import("load.zig");
const Loaded = load_.Loaded;
const Inputs = load_.Inputs;
const Library = ingest.gds.Library;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const lvs_result = @import("lvs_result/root.zig");
const hier_lvs = @import("hier_lvs/root.zig");
const checks_lvs = @import("checks_lvs.zig");
const paramNames = checks_lvs.paramNames;
const Extracted = @import("extracted.zig").Extracted;
const shorts = @import("shorts.zig");
const unplaced = @import("unplaced.zig");

/// The layout's hierarchy to compare, or why the run compares flat.
const Cells = union(enum) { cells: *const geom.hier.HierStore, flat: []const u8 };

/// Reads `lib`'s hierarchy into `out.hierarchy` for LVS by cell
/// (`Inputs.lvs_by_cell`), or returns why load must read flat instead:
/// what the comparison would refuse before it reads the reference.
/// `out.deck` is compiled; `out.hierarchy` is null on entry.
pub fn hierarchyInto(arena: Allocator, lib: *const Library, inputs: Inputs, out: *Loaded) Allocator.Error!?[]const u8 {
    assert(inputs.lvs_by_cell);
    assert(out.hierarchy == null);
    const deck = &out.deck.deck;
    if (!deck.lvs.hierarchical) return "the deck does not state `lvs hierarchical`";
    if (inputs.reference.len == 0) return "no reference netlist was supplied";
    if (load_.isDef(inputs.layout)) return "the layout is not a cell library (a DEF is drawn flat)";
    if (inputs.short_labels != null) return "temporary short labels bind to the flat layout's shapes";
    if (deckReason(deck, inputs.every_cell_a_box)) |why| return why;
    if (hier_lvs.controlsFlatReason(&deck.lvs)) |why| return why;
    if (ingest.deck.unwritten.onDerived(deck.unwritten, &deck.layers)) return "an `unwritten .. devices` line names a derived layer, which only the flat layout holds";
    var hs: geom.hier.HierStore = .empty;
    var diag: ingest.gds.Diagnostic = .{};
    ingest.layout.hierarchyInto(arena, lib, &deck.layers, .reject, &hs, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return "the layout's hierarchy could not be read cell by cell",
    };
    if (hs.roots.items.len != 1) return "the layout has several top cells";
    out.hierarchy = hs;
    assert(out.store.polyCount() == 0);
    return null;
}

/// LVS's comparison alone on a layout load read by cell
/// (`Inputs.lvs_by_cell`; `extracted` is empty): every layout check the
/// deck and its defaults enable (those `checks_lvs.checkLayout` records
/// on a layout with nothing extracted) is a refused rule run, then
/// `compareCells`. The stage is refused, naming those checks, or why the
/// comparison would be flat, which reads the flat layout load left out.
pub fn compareAlone(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, selection: shorts.Selection, markers: bool, how: lvs_result.How, out: *Outputs) Allocator.Error!StageStatus {
    assert(loaded.hierarchy != null);
    assert(loaded.reference != null);
    assert(extracted.devices.len() == 0);
    var layout: lvs.Graph = .{};
    try checks_lvs.layoutGraph(scratch, loaded, extracted, &layout);
    var violations: check.report.Violations = .{};
    var runs: std.ArrayList(check.report.RuleRun) = .empty;
    try checks_lvs.checkLayout(scratch, gpa, loaded, extracted, &layout, selection, markers, &violations, &runs);
    assert(violations.len() == 0);
    var names: std.ArrayList(u8) = .empty;
    for (runs.items, 0..) |*r, k| {
        r.* = .{ .rule = r.rule, .outcome = .refused, .examined = 0, .violations = 0 };
        try names.print(run_arena, "{s}{s}", .{ if (k == 0) "" else ", ", loaded.strings.resolve(r.rule) });
    }
    try run_.appendStage(run_arena, out, &violations, runs.items);
    const status = try compareCells(scratch, run_arena, loaded, options, how, out) orelse
        return .{ .refused = try std.fmt.allocPrint(run_arena, "the layout was read cell by cell, without the flat layout a flat comparison reads, and the comparison must be flat: {s}", .{out.lvs_flat_because.?}) };
    if (runs.items.len == 0 or status != .ran) return status;
    return .{ .refused = try std.fmt.allocPrint(run_arena, "{s} need the flat extraction; read by cell", .{names.items}) };
}

/// Compares `loaded` cell pair by cell pair into `out`: `out.lvs` holds the
/// verdict and every pair's discrepancies (rows of that pair's graphs,
/// `out.lvs_cells` saying which), each also a violation row. Null, with
/// `out.lvs_flat_because` set, when the run must compare flat instead.
pub fn compareCells(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, options: CompareOptions, how: lvs_result.How, out: *Outputs) Allocator.Error!?StageStatus {
    const deck = &loaded.deck.deck;
    assert(deck.lvs.hierarchical);
    assert(loaded.reference != null);
    const hs = switch (try layoutCells(run_arena, loaded, how)) {
        .cells => |hs| hs,
        .flat => |why| {
            out.lvs_flat_because = why;
            return null;
        },
    };
    const lib = &loaded.library.?;
    // The comparison reads the extraction's tables after this returns.
    const ext = try run_arena.create(hier_lvs.Extraction);
    var hdiag: hier_lvs.Diagnostic = .{};
    hier_lvs.extractInto(run_arena, hs, lib, hs.roots.items[0], deck, &loaded.strings, &loaded.net_names, ext, &hdiag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            out.lvs_flat_because = try std.fmt.allocPrint(run_arena, "the extraction of cell {s} alone could not be made ({t})", .{ loaded.strings.resolve(lib.cells.items(.name)[@backingInt(hdiag.cell)]), err });
            return null;
        },
    };
    // The flat extraction, when there is one, records its own.
    const top = &ext.circuits[@backingInt(ext.top)];
    if (loaded.hierarchy != null) try unplaced.recordInto(run_arena, loaded, &top.provenance, &top.extracted.ports, out);
    var compare = options;
    compare.params = paramNames(&loaded.strings);
    compare.param_tolerance = deck.lvs.default_tolerance.?;
    const compared = try run_arena.create(hier_lvs.Compared);
    hier_lvs.compareInto(run_arena, .{
        .work = &ext.work,
        .circuits = ext.circuits,
        .order = ext.order,
        .layout_top = ext.top,
        .cell_name = lib.cells.items(.name),
        .netlist = &loaded.reference_cells.?,
        .reference_top = loaded.reference_top.?,
        .controls = &deck.lvs,
        .options = compare,
        .strings = &loaded.strings,
        .grid = loaded.grid,
    }, compared) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooManyPins => {
            out.lvs_flat_because = "a cell kept whole has 65535 or more pins, more than a compared cell holds";
            return null;
        },
        error.UnknownSwappablePin => {
            out.lvs_flat_because = "an lvs swappable row names a pin that is no port of its cell";
            return null;
        },
    };
    var traced: lvs.Traced = .{ .verdict = compared.verdict };
    for (compared.traced, try lvs_result.cell_pairs.timesInto(scratch, compared)) |t, times| {
        for (t.bodiless.items) |b| try lvs.prepare.addBodiless(run_arena, &traced.bodiless, .{ .model = b.model, .devices = b.devices *| times });
        try traced.found.appendSlice(run_arena, t.found.items);
        traced.spread = traced.spread or t.spread;
        traced.unproven = traced.unproven or t.unproven;
    }
    out.lvs = traced;
    out.lvs_mode = how.mode;
    out.lvs_cells = compared;
    // Row 0 is the top; a cell it keeps whole is a device of its graph.
    out.lvs_notes = try lvs_result.notes.notesOf(run_arena, &loaded.strings, &compared.layout[0].g, &compared.reference[0].g, &traced);
    if (traced.verdict == .mismatch) {
        var located: std.ArrayList(lvs.Located) = .empty;
        try lvs_result.ends.cellsInto(scratch, loaded, compared, ext.circuits, &located);
        try lvs.records.recordDiscrepancies(run_arena, traced.found.items, located.items, &loaded.strings, &out.violations);
    }
    if (how.report and traced.verdict != .inconclusive) {
        out.lvs_report = .{};
        try lvs_result.cell_pairs.buildInto(run_arena, scratch, loaded, compared, compare, &out.lvs_report.?);
        out.lvs_report.?.notes = out.lvs_notes;
    }
    return switch (traced.verdict) {
        .match, .mismatch => .ran,
        .inconclusive => .{ .refused = "the comparison of a cell pair did not conclude: RoundLimit" },
    };
}

// ---- private ----

/// Why `deck`, or an early comparison, keeps the comparison from going
/// cell by cell, whatever the inputs; null when nothing does.
fn deckReason(deck: *const ingest.deck.Deck, early: bool) ?[]const u8 {
    if (early) return "an early comparison keeps every placed cell a black box";
    if (deck.lvs.default_tolerance == null) return "the deck states no `lvs tolerance default`";
    return hier_lvs.flatReason(deck);
}

/// The layout's hierarchy, the one load read or one read here, or why
/// the run compares flat.
fn layoutCells(run_arena: Allocator, loaded: *const Loaded, how: lvs_result.How) Allocator.Error!Cells {
    const deck = &loaded.deck.deck;
    if (deckReason(deck, how.mode == .early)) |why| return .{ .flat = why };
    if (loaded.reference_cells == null) return .{ .flat = "the reference has no unique top subcircuit" };
    if (hier_lvs.compareFlatReason(&deck.lvs, &loaded.reference_cells.?)) |why| return .{ .flat = why };
    const lib = if (loaded.library) |*l| l else return .{ .flat = "the layout is not a cell library (a DEF is drawn flat)" };
    const hs: *const geom.hier.HierStore = if (loaded.hierarchy) |*h| h else if (loaded.read_hierarchy) |*read| read else read: {
        const hs = try run_arena.create(geom.hier.HierStore);
        hs.* = .empty;
        var diag: ingest.gds.Diagnostic = .{};
        ingest.layout.hierarchyInto(run_arena, lib, &deck.layers, .reject, hs, &diag) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .flat = "the layout's hierarchy could not be read cell by cell" },
        };
        break :read hs;
    };
    if (hs.roots.items.len != 1) return .{ .flat = "the layout has several top cells" };
    return .{ .cells = hs };
}
