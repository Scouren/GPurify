//! The LVS stage: a loaded and extracted design and its reference → the
//! layout checks' rows, the comparison and its discrepancy rows in
//! `Outputs`. Ported from src/engine/run.rs (`run_lvs`, `param_names`).
//!
//! The layout-only checks run on the unreduced graph, then both sides are
//! compared flat, reduced, on the reference's unique top cell, or cell
//! pair by cell pair under `lvs hierarchical` (lvs_by_cell.zig). A comparison
//! that did not conclude refuses the stage; a mismatch ran, its failure
//! carried by its error rows. Guessing which subcircuit was meant is the
//! one thing a comparison must never do, so no unique top is inconclusive.
//! The comparison alone (`layoutGraph`, `compareInto`) is also what ERC
//! places a simulator's terminal currents through (catalog ERC-E14).
//!
//! Contents:
//! - `pub fn runLvs(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, selection: shorts.Selection, markers: bool, how: lvs_result.How, out: *Outputs) Allocator.Error!StageStatus`
//! - `pub fn checkLayout(scratch: Allocator, gpa: Allocator, loaded: *const Loaded, extracted: *const Extracted, layout: *const lvs.Graph, selection: shorts.Selection, markers: bool, violations: *report.Violations, runs: *std.ArrayList(report.RuleRun)) Allocator.Error!void`
//! - `pub fn layoutGraph(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *lvs.Graph) Allocator.Error!void`
//! - `pub fn compareInto(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, mode: lvs_result.Mode, layout: *lvs.Graph, ref_graph: *lvs.Graph, traced: *lvs.Traced, box_owner: *[]const u32) Allocator.Error!?[]const u8`
//! - `pub fn paramNames(strings: *const StrTable) ParamNames`
//! - `Drawn.bent(d: Drawn, row: u32) bool`, for `markBentGates`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const check = @import("check");
const report = check.report;
const lvs = check.lvs;
const topology = check.topology;
const no_box = @import("ingest").provenance.no_box;
const CompareOptions = lvs.CompareOptions;
const ParamNames = lvs.ParamNames;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const shorts = @import("shorts.zig");
const unplaced = @import("unplaced.zig");
const must_join = @import("must_join.zig");
const lvs_result = @import("lvs_result/root.zig");
const lvs_by_cell = @import("lvs_by_cell.zig");

/// The devices behind the compared layout graph's rows, black boxes after
/// the last (`lvs.records.markBentGates`).
const Drawn = struct {
    devices: *const topology.DeviceTable,
    of_row: []const topology.DeviceId,

    pub fn bent(d: Drawn, row: u32) bool {
        return row < d.of_row.len and lvs.records.isBent(d.devices, d.of_row[row]);
    }
};

/// Runs the layout checks and the comparison, in `how.mode`, into `out`;
/// with `how.report`, also fills `out.lvs_report` from a comparison that
/// concluded (lvs_result/root.zig).
pub fn runLvs(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, selection: shorts.Selection, markers: bool, how: lvs_result.How, out: *Outputs) Allocator.Error!StageStatus {
    const reference = if (loaded.reference) |*r| r else return .{ .skipped = "no reference netlist was supplied, so no comparison was made" };
    const strings = &loaded.strings;
    const deck = &loaded.deck.deck;
    // Loaded by cell, the comparison alone (`Inputs.lvs_by_cell`).
    if (loaded.hierarchy != null) return lvs_by_cell.compareAlone(scratch, gpa, run_arena, loaded, extracted, options, selection, markers, how, out);

    // The layout graph, then the layout checks.
    var layout: lvs.Graph = .{};
    try layoutGraph(scratch, loaded, extracted, &layout);
    var violations: report.Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    try checkLayout(scratch, gpa, loaded, extracted, &layout, selection, markers, &violations, &runs);
    try run_.appendStage(run_arena, out, &violations, runs.items);
    // A supply error under `lvs abort_on_supply_error` stops before the
    // comparison (catalog LVS-021).
    if (deck.lvs.abort_on_supply_error) {
        const supply_error = report.ruleId(strings, "lvs.supply_error");
        if (std.mem.indexOfScalar(StrId, violations.rule.items, supply_error) != null) {
            const named = try std.mem.concat(scratch, StrId, &.{ deck.lvs.power, deck.lvs.ground });
            return .{ .refused = try std.fmt.allocPrint(run_arena, "a supply error, and the deck aborts on one (lvs abort_on_supply_error){s}", .{try unplaced.clauseOfAny(run_arena, loaded, &extracted.ports, named)}) };
        }
    }

    // So does a soft conflict under `lvs abort_on_soft_check` (LVS-003).
    if (deck.lvs.abort_on_soft_check and extracted.nets.soft_conflicts.items.len > 0) {
        return .{ .refused = "a soft conflict, and the deck aborts on one (lvs abort_on_soft_check)" };
    }

    // Under `lvs hierarchical`, cell pair by cell pair, unless the deck or
    // the input reads across cells (catalog LVS-010).
    if (deck.lvs.hierarchical) {
        if (try lvs_by_cell.compareCells(scratch, run_arena, loaded, options, how, out)) |status| return status;
    }
    var ref_graph: lvs.Graph = .{};
    var traced: lvs.Traced = .{};
    var box_owner: []const u32 = &.{};
    out.lvs_mode = how.mode;
    if (try compareInto(scratch, run_arena, loaded, extracted, options, how.mode, &layout, &ref_graph, &traced, &box_owner)) |why| {
        if (traced.verdict == .inconclusive) out.lvs = traced;
        return .{ .refused = why };
    }
    out.lvs = traced;
    out.lvs_notes = try lvs_result.notes.notesOf(run_arena, strings, &layout, &ref_graph, &traced);
    if (traced.verdict == .mismatch) {
        // The instances a mismatch left whole and unpaired, named by the
        // flattening's placements (catalog LVS-017).
        try lvs.records.unpairedInstancesInto(run_arena, traced.found.items, traced.reference_row_start.items, traced.reference_row.items, reference.placements.items, &out.lvs_unpaired);
        try lvs.records.recordUnpairedInstances(run_arena, out.lvs_unpaired.items, reference.placements.items, strings, &out.violations);
        var located: std.ArrayList(lvs.Located) = .empty;
        try lvs_result.ends.flatInto(scratch, .{ .loaded = loaded, .extracted = extracted, .top = (try reference.top(scratch)).?, .layout = &layout, .box_owner = box_owner, .reference = &ref_graph, .traced = &traced }, &located);
        try lvs.records.recordDiscrepancies(run_arena, traced.found.items, located.items, strings, &out.violations);
    }
    if (how.report and traced.verdict != .inconclusive) {
        const in: lvs_result.Inputs = .{
            .loaded = loaded,
            .extracted = extracted,
            .options = options,
            .mode = how.mode,
            .top = (try reference.top(scratch)).?,
            .layout = &layout,
            .box_owner = box_owner,
            .reference = &ref_graph,
            .traced = &traced,
            .unpaired = out.lvs_unpaired.items,
            .violations = &out.violations,
            .runs = out.runs.items,
        };
        out.lvs_report = .{};
        try lvs_result.buildInto(run_arena, scratch, in, &out.lvs_report.?);
        out.lvs_report.?.flat_because = out.lvs_flat_because;
        out.lvs_report.?.notes = out.lvs_notes;
    }
    return switch (traced.verdict) {
        .match, .mismatch => .ran,
        .inconclusive => |why| .{ .refused = switch (why) {
            .round_limit => "the comparison did not conclude: RoundLimit",
            .ambiguous_top => "the comparison did not conclude: AmbiguousTop",
        } },
    };
}

/// The layout checks over `extracted` and its graph `layout` (from
/// `layoutGraph`) into `violations` and `runs`: floating nets, label and
/// net-seed conflicts, topology, supplies, must-join, shorts and opens,
/// parameter ranges and device counts, each as the deck and its defaults
/// enable it.
pub fn checkLayout(scratch: Allocator, gpa: Allocator, loaded: *const Loaded, extracted: *const Extracted, layout: *const lvs.Graph, selection: shorts.Selection, markers: bool, violations: *report.Violations, runs: *std.ArrayList(report.RuleRun)) Allocator.Error!void {
    const strings = &loaded.strings;
    const deck = &loaded.deck.deck;
    const design: lvs.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    try lvs.checkLayout(scratch, layout, design, &extracted.ports, strings, &deck.lvs, violations, runs);
    try must_join.checkMustJoin(scratch, loaded, extracted, violations, runs);
    if (deck.connectivity.soft_cut.len > 0) try lvs.checkSoftConflicts(scratch, design, strings, &deck.lvs, violations, runs);
    try shorts.isolateShorts(gpa, scratch, loaded, extracted, selection, markers, violations, runs);
    try shorts.isolateOpens(scratch, loaded, extracted, selection, markers, violations, runs);
    try lvs.checkParamRanges(scratch, design, deck.lvs.range, strings, violations, runs);
    try lvs.checkDeviceCounts(scratch, design, deck.lvs.count, strings, violations, runs);
}

/// The layout's LVS graph: the extraction projected, its ports those the
/// deck's port text layers name when it states any, its layout-dependent
/// effects added. Device row `k` is `DeviceId` `k`.
pub fn layoutGraph(scratch: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *lvs.Graph) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    const design: lvs.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    try lvs.fromLayoutInto(scratch, &extracted.nets, &extracted.devices, &extracted.ports, &loaded.strings, loaded.grid, out);
    // Under `lvs port_text` a port is a net a port text names (LVS-022).
    if (deck.lvs.port_text.len > 0) lvs.keepPorts(out, deck.lvs.port_names);
    // Under `lvs open_names keep_one` one piece of an open keeps its name (LVS-001).
    if (deck.lvs.open_names == .keep_one) try lvs.keepOneName(scratch, out, &loaded.strings, &deck.lvs);
    try lvs.addLdeParams(scratch, out, design, deck.lvs.lde, &deck.layers, &loaded.strings, loaded.grid);
}

/// Compares `layout` (from `layoutGraph`; its black boxes added and its
/// must-connect nets joined here) with the reference's unique top,
/// projected into `ref_graph`, into `traced` (its tables in `run_arena`);
/// `box_owner` gets each extracted device's black box, or `no_box` for a
/// device the comparison kept (in `run_arena`).
/// Returns why no comparison could be made, or null; no unique top also
/// sets `traced.verdict` inconclusive. `loaded.reference` is non-null.
/// An `early` comparison compares no parameter and no bulk terminal.
pub fn compareInto(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, options: CompareOptions, mode: lvs_result.Mode, layout: *lvs.Graph, ref_graph: *lvs.Graph, traced: *lvs.Traced, box_owner: *[]const u32) Allocator.Error!?[]const u8 {
    const reference = &loaded.reference.?;
    const deck = &loaded.deck.deck;
    const strings = &loaded.strings;
    const top = try reference.top(scratch) orelse {
        traced.verdict = .{ .inconclusive = .ambiguous_top };
        return "the comparison did not conclude: AmbiguousTop";
    };
    // A parameter with no tolerance row of its own agrees within the
    // deck's default, which no foundry shares with another.
    const tolerance = deck.lvs.default_tolerance orelse return "the deck states no `lvs tolerance default`, so no parameter tolerance is the deck's";
    var compare = options;
    compare.params = paramNames(strings);
    compare.strings = strings;
    compare.param_tolerance = tolerance;

    // Each black box is one device on its pins; what its cell drew is left
    // out (catalog LVS-033).
    const ports: lvs.blackbox.BoxPorts = .{ .cell = reference.black_box_cell.items, .port_start = reference.black_box_port_start.items, .port = reference.black_box_port.items };
    const boxes: lvs.blackbox.Inputs = .{
        .design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices },
        .layers = &deck.layers,
        .provenance = &loaded.provenance,
        .ports = ports,
        .swappable = deck.lvs.swappable,
        .strings = strings,
    };
    const owner = try run_arena.alloc(u32, extracted.devices.len());
    box_owner.* = owner;
    var bad_name: StrId = undefined;
    lvs.addBlackBoxes(scratch, layout, boxes, owner, &bad_name) catch |err| return switch (err) {
        error.TooManyPins => try std.fmt.allocPrint(run_arena, "black box {s} has more pins than a compared cell holds", .{strings.resolve(bad_name)}),
        error.AmbiguousPins => try std.fmt.allocPrint(run_arena, "black box {s} has unlabelled pins that pair with its ports in more than one way; label them", .{strings.resolve(bad_name)}),
        error.InvalidLayer => try std.fmt.allocPrint(run_arena, "black box membership reads layer {s}, which does not validate", .{strings.resolve(bad_name)}),
        error.OutOfMemory => error.OutOfMemory,
    };
    // `lvs swappable` pins of a kept cell are one role (report id L26),
    // each a port of the subcircuit of its cell's name.
    if (try unknownSwappable(scratch, run_arena, loaded)) |why| return why;
    try lvs.swappable.swapCellPins(scratch, layout, deck.lvs.swappable, ports.cell, ports.port_start, ports.port);
    // Must-connect nets are one net to compare, though the layout keeps the
    // open, which `checkLayout` reported.
    try lvs.joinMustConnect(scratch, layout, &deck.lvs, strings);
    try lvs.fromReferenceInto(scratch, reference, top, ref_graph);
    try lvs.swappable.swapCellPins(scratch, ref_graph, deck.lvs.swappable, ports.cell, ports.port_start, ports.port);
    // Port policy (catalog LVS-022): no port on either side, or each
    // reference `.global` net a port of the top.
    if (deck.lvs.ignore_ports) {
        lvs.dropPorts(layout);
        lvs.dropPorts(ref_graph);
    }
    if (deck.lvs.globals_are_ports) try lvs.addGlobalPorts(scratch, ref_graph, reference.global_net.items);
    if (mode == .early) {
        try lvs_result.early.strip(scratch, layout);
        try lvs_result.early.strip(scratch, ref_graph);
    }
    try lvs.compareTraced(run_arena, layout, ref_graph, compare, &deck.lvs, traced);
    if (extracted.devices.bent.items.len != 0) {
        // Layout row `k` is the `k`-th device no black box drew.
        var kept: std.ArrayList(topology.DeviceId) = try .initCapacity(scratch, owner.len);
        for (owner, 0..) |box, d| if (box == no_box) kept.appendAssumeCapacity(@fromBackingInt(@intCast(d)));
        lvs.records.markBentGates(traced, compare.params, Drawn{ .devices = &extracted.devices, .of_row = kept.items });
    }
    return null;
}

/// The SPICE names of width, length, fingers, fins, folds, multiplier, the diffusions,
/// the passive values, inductance and stress, as both netlists intern
/// them; null for a name no netlist interned.
pub fn paramNames(strings: *const StrTable) ParamNames {
    return .{
        .width = strings.get("w"),
        .length = strings.get("l"),
        .fingers = strings.get("nf"),
        .fins = strings.get("nfin"),
        .bends = strings.get("b"),
        .multiplier = strings.get("m"),
        .diffusion = .{ strings.get("as"), strings.get("ad"), strings.get("ps"), strings.get("pd") },
        .values = .{ strings.get("r"), strings.get("c"), strings.get("area"), strings.get("perim"), strings.get("ae"), strings.get("pe") },
        .inductance = strings.get("ind"),
        .stress = .{ strings.get("sa"), strings.get("sb") },
    };
}

// ---- private ----

/// Why the deck's `lvs swappable` rows cannot be read against the
/// reference: a pin that is no port of the subcircuit of its row's cell
/// name; null when every row reads (a row whose cell the reference does
/// not define names no port to check).
fn unknownSwappable(scratch: Allocator, run_arena: Allocator, loaded: *const Loaded) Allocator.Error!?[]const u8 {
    const rows = loaded.deck.deck.lvs.swappable;
    const cells = if (loaded.reference_cells) |*c| c else return null;
    const strings = &loaded.strings;
    var names: std.ArrayList(StrId) = .empty;
    defer names.deinit(scratch);
    for (rows) |row| for (0..cells.subcktCount()) |s| {
        if (cells.subckt_name.items[s] != row.cell) continue;
        names.clearRetainingCapacity();
        for (cells.portsOf(@fromBackingInt(@as(u32, @intCast(s))))) |port| try names.append(scratch, cells.net_name.items[@backingInt(port)]);
        if (lvs.swappable.unknownPin(&.{row}, row.cell, names.items)) |pin| {
            return try std.fmt.allocPrint(run_arena, "lvs swappable names pin {s}, which is no port of {s}", .{ strings.resolve(pin), strings.resolve(row.cell) });
        }
    };
    return null;
}
