//! The LVS stage's comparison cell pair by cell pair, under the deck's
//! `lvs hierarchical` (report ids L22, S02; catalog LVS-010, LVS-017):
//! the layout's hierarchy extracted per cell (hier_lvs), compared with the
//! reference's hierarchy as read. A deck statement or input the
//! cell-by-cell comparison cannot honour as the flat one would sends the
//! run to the flat comparison, the reason kept in `Outputs.lvs_flat_because`
//! and the report.
//!
//! Contents:
//! - `pub fn compareCells(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, options: CompareOptions, how: lvs_result.How, out: *Outputs) Allocator.Error!?StageStatus`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const ingest = @import("ingest");
const check = @import("check");
const lvs = check.lvs;
const CompareOptions = lvs.CompareOptions;
const Loaded = @import("load.zig").Loaded;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const lvs_result = @import("lvs_result/root.zig");
const hier_lvs = @import("hier_lvs/root.zig");
const paramNames = @import("checks_lvs.zig").paramNames;

/// The layout's hierarchy to compare, or why the run compares flat.
const Cells = union(enum) { cells: *const geom.hier.HierStore, flat: []const u8 };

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
    hier_lvs.extractInto(run_arena, hs, lib, hs.roots.items[0], deck, &loaded.strings, ext, &hdiag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            out.lvs_flat_because = try std.fmt.allocPrint(run_arena, "the extraction of cell {s} alone could not be made ({t})", .{ loaded.strings.resolve(lib.cells.items(.name)[@backingInt(hdiag.cell)]), err });
            return null;
        },
    };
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
            out.lvs_flat_because = "a cell kept whole has more pins than a compared cell holds (65536)";
            return null;
        },
        error.UnknownSwappablePin => {
            out.lvs_flat_because = "an lvs swappable row names a pin that is no port of its cell";
            return null;
        },
    };
    var traced: lvs.Traced = .{ .verdict = compared.verdict };
    for (compared.traced) |t| try traced.found.appendSlice(run_arena, t.found.items);
    out.lvs = traced;
    out.lvs_mode = how.mode;
    out.lvs_cells = compared;
    if (traced.verdict == .mismatch) try lvs.records.recordDiscrepancies(run_arena, traced.found.items, &loaded.strings, &out.violations);
    if (how.report and traced.verdict != .inconclusive) {
        out.lvs_report = .{};
        try lvs_result.cell_pairs.buildInto(run_arena, scratch, loaded, compared, compare, &out.lvs_report.?);
    }
    return switch (traced.verdict) {
        .match, .mismatch => .ran,
        .inconclusive => .{ .refused = "the comparison of a cell pair did not conclude: RoundLimit" },
    };
}

// ---- private ----

/// The layout's hierarchy, the one load read or one read here, or why
/// the run compares flat.
fn layoutCells(run_arena: Allocator, loaded: *const Loaded, how: lvs_result.How) Allocator.Error!Cells {
    const deck = &loaded.deck.deck;
    if (how.mode == .early) return .{ .flat = "an early comparison keeps every placed cell a black box" };
    if (deck.lvs.default_tolerance == null) return .{ .flat = "the deck states no `lvs tolerance default`" };
    if (hier_lvs.flatReason(deck)) |why| return .{ .flat = why };
    if (loaded.reference_cells == null) return .{ .flat = "the reference has no unique top subcircuit" };
    if (hier_lvs.compareFlatReason(&deck.lvs, &loaded.reference_cells.?)) |why| return .{ .flat = why };
    const lib = if (loaded.library) |*l| l else return .{ .flat = "the layout is not a cell library (a DEF is drawn flat)" };
    const hs: *const geom.hier.HierStore = if (loaded.read_hierarchy) |*read| read else read: {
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
