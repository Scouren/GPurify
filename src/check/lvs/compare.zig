//! The comparison spine: one line per transform, from the two projected
//! graphs to a verdict. In: the layout graph (black boxes added, must-
//! connect nets joined) and one reference subcircuit's graph, the options,
//! the deck's `lvs` controls. Out: a `Traced` (verdict, discrepancies,
//! merges per side, the given rows each reduced device stands for, each
//! reduced net's given row, and the pairing: the correspondence a
//! simulator's terminal currents are placed through, catalog ERC-E14).
//! Neither input is modified; the verdict is deterministic.
//! Ported from crates/check/src/lvs/compare.rs (`compare_traced`, `origin`,
//! `models_aside`, `CompareOptions`, `Traced`).
//!
//! Contents:
//! - `pub const CompareOptions = struct`
//! - `pub const Traced = struct`, `deinit(t: *Traced, gpa: Allocator) void`, `foundMate(t: *const Traced) []const u32`,
//!   `referenceRowsOf(t: *const Traced, device: u32) []const u32`,
//!   `layoutRowsOf(t: *const Traced, device: u32) []const u32`, `pub const unpaired: u32`
//! - `pub fn compareTraced(gpa: Allocator, layout: *const Graph, reference: *const Graph, options: CompareOptions, controls: *const LvsControls, out: *Traced) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const StrTable = @import("geom").StrTable;
const LvsControls = @import("ingest").deck.LvsControls;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const verdict = @import("verdict.zig");
const Verdict = verdict.Verdict;
const Discrepancy = verdict.Discrepancy;
const prepare = @import("prepare.zig");
const conventions = @import("conventions.zig");
const retain = @import("retain.zig");
const filter = @import("filter.zig");
const trace = @import("trace.zig");
const names_mod = @import("names.zig");
const controls_mod = @import("controls.zig");
const split = @import("split.zig");
const reduce = @import("reduce/root.zig");
const ParamNames = reduce.ParamNames;
const Merges = reduce.Merges;
const refine = @import("refine/root.zig");
const Partition = refine.Partition;
const interpret = @import("interpret.zig");
const interpretInto = interpret.interpretInto;
const certificate = @import("certificate.zig");
const locate = @import("locate/root.zig");

/// How to run a comparison. The default is 1000 rounds, a 2 % tolerance and
/// no parameter names; the engine takes the tolerance from the deck's `lvs
/// tolerance default` and names every `ParamNames` field by its SPICE name.
pub const CompareOptions = struct {
    /// The most refinement passes in a row that may split a class without
    /// settling; one more is `round_limit`. Restarts at each tie-break.
    max_rounds: u32 = 1000,
    /// Relative tolerance: `|a - b| <= tol·max(|a|, |b|)`; a count (`m`,
    /// `nf`) agrees only exactly (F99); a deck's `lvs tolerance` row
    /// replaces it for one parameter of one model. Netgen measures against
    /// the mean, so its `2 tol / (2 - tol)` is this `tol`.
    param_tolerance: f64 = 0.02,
    /// The run's strings, which `lvs non_user_name` patterns match net
    /// names in; required when the deck states one.
    strings: ?*const StrTable = null,
    /// Which parameters are `W`, `L`, `nf`, `m`, the diffusions...
    params: ParamNames = .{},
    /// The most times a mismatch's unpaired nodes are gone through for
    /// partners near the error (locate/root.zig).
    max_sweeps: u32 = locate.max_sweeps,
};

/// A reduced node a pairing of `Traced` pairs with nothing.
pub const unpaired: u32 = std.math.maxInt(u32);

/// What `compareTraced` concluded.
pub const Traced = struct {
    verdict: Verdict = .match,
    /// A mismatch's discrepancies, in the verdict's order; empty otherwise.
    found: std.ArrayList(Discrepancy) = .empty,
    /// Every merge each side's reduction made; rows of the graphs given.
    layout_merges: Merges = .{},
    reference_merges: Merges = .{},
    /// CSR: the rows of the reference graph given that reduced reference
    /// device `d`, the row a `Discrepancy` names, stands for, ascending. A
    /// row the deck's `lvs ignore` left out is in none.
    reference_row_start: std.ArrayList(u32) = .empty,
    reference_row: std.ArrayList(u32) = .empty,
    /// The same for each reduced layout device: rows of the layout graph
    /// given, a row `lvs filter_unused` or `lvs ignore` left out in none.
    layout_row_start: std.ArrayList(u32) = .empty,
    layout_row: std.ArrayList(u32) = .empty,
    /// Each reduced net's row in the graph given, per side.
    reference_net_origin: std.ArrayList(u32) = .empty,
    layout_net_origin: std.ArrayList(u32) = .empty,
    /// The pairing the verdict read: reduced reference node `n` (devices,
    /// then nets at `deviceCount() + net`) pairs with reduced layout node
    /// `reference_mate[n]` (numbered alike), or `unpaired`. Empty when the
    /// comparison did not conclude.
    reference_mate: std.ArrayList(u32) = .empty,
    /// The pairing `found` was read from, numbered the same, where that is
    /// another one than refinement's.
    near_mate: std.ArrayList(u32) = .empty,
    /// The reference's bulk pins the comparison left out, by model.
    bodiless: std.ArrayList(prepare.Bodiless) = .empty,
    /// `max_sweeps` ran out: the findings are refinement's own, which an
    /// error may have spread through.
    spread: bool = false,
    /// The mismatch rests on pairs of look-alikes that were only tried, not
    /// in every way (refine/trial.zig): another way might match.
    unproven: bool = false,

    pub fn deinit(t: *Traced, gpa: Allocator) void {
        inline for (@typeInfo(Traced).@"struct".field_names) |f| if (comptime !std.mem.eql(u8, f, "verdict") and !std.mem.eql(u8, f, "spread") and !std.mem.eql(u8, f, "unproven")) @field(t, f).deinit(gpa);
    }

    /// `near_mate` where there is one, else `reference_mate`.
    pub fn foundMate(t: *const Traced) []const u32 {
        return if (t.near_mate.items.len != 0) t.near_mate.items else t.reference_mate.items;
    }

    pub fn referenceRowsOf(t: *const Traced, device: u32) []const u32 {
        return t.reference_row.items[t.reference_row_start.items[device]..t.reference_row_start.items[device + 1]];
    }

    pub fn layoutRowsOf(t: *const Traced, device: u32) []const u32 {
        return t.layout_row.items[t.layout_row_start.items[device]..t.layout_row_start.items[device + 1]];
    }
};

/// `compareTraced`'s working tables, dead on return.
const Work = struct {
    ports: std.ArrayList(StrId) = .empty,
    conventional: Graph = .{},
    declared: Graph = .{},
    measured: Graph = .{},
    layout: Graph = .{},
    reference: Graph = .{},
    /// Each working device's row in the graph given, per side.
    layout_rows: std.ArrayList(u32) = .empty,
    ref_rows: std.ArrayList(u32) = .empty,
    kept: std.ArrayList(u32) = .empty,
    seeds: std.ArrayList(u32) = .empty,
    /// Every net name, while the graphs carry only the users' (L23).
    layout_names: std.ArrayList(?StrId) = .empty,
    ref_names: std.ArrayList(?StrId) = .empty,
    partition: Partition = .{},

    fn deinit(w: *Work, gpa: Allocator) void {
        inline for (@typeInfo(Work).@"struct".field_names) |f| @field(w, f).deinit(gpa);
    }
};

/// Compares the extracted `layout` against one `reference` subcircuit, as
/// the lvs module header describes, into `out` (cleared and refilled).
pub fn compareTraced(gpa: Allocator, layout: *const Graph, reference: *const Graph, options_in: CompareOptions, controls: *const LvsControls, out: *Traced) Allocator.Error!void {
    layout.assertValid();
    reference.assertValid();
    var options = options_in;
    options.params.relaxed = options.params.relaxed or controls.relaxed;
    options.params.gates = options.params.gates or controls.recognize_gates;
    options.params.rules = .{ .reduce = controls.reduce, .merge = controls.merge, .series_first = controls.reduction_priority == .series };
    out.verdict = .match;
    out.spread = false;
    out.unproven = false;
    out.found.clearRetainingCapacity();
    out.reference_mate.clearRetainingCapacity();
    out.near_mate.clearRetainingCapacity();
    const names = options.params;
    const values: [2]?StrId = .{ names.values[0], names.values[1] };
    var w: Work = .{};
    defer w.deinit(gpa);

    // The reference as its writer's conventions say to read it: what it
    // declares from here on, rows and nets as given (report id L17).
    const read_as: *const Graph = if (conventions.readsConventions(controls)) conventional: {
        w.conventional = try reference.clone(gpa);
        try conventions.applyConventions(gpa, &w.conventional, controls, names);
        break :conventional &w.conventional;
    } else reference;
    // The reference's own ports, before a label makes another net a port.
    if (controls.ports_by_name) try controls_mod.portNamesInto(gpa, read_as, &w.ports);
    w.declared = try read_as.clone(gpa);
    try identityInto(gpa, reference.netCount(), &w.declared.net_origin);
    try identityInto(gpa, reference.deviceCount(), &w.ref_rows);
    try prepare.dropUnextractedBulk(gpa, layout, &w.declared, &out.bodiless);
    // Unused devices are judged as given, before anything else leaves; a
    // threshold reads a device's own value, so devices go before measures.
    if (try retain.filterUnusedBy(gpa, &w.declared, controls, controls.filter_unused_reference, &w.kept)) compose(&w.ref_rows, w.kept.items);
    if (try retain.dropIgnoredDevices(gpa, &w.declared, controls, values, &w.kept)) compose(&w.ref_rows, w.kept.items);
    if (try filter.filterDevices(gpa, &w.declared, controls, false, &w.kept)) compose(&w.ref_rows, w.kept.items);
    prepare.sortStressPair(&w.declared, names.stress);
    prepare.sortPlateSides(&w.declared, .{ names.width, names.length });
    try prepare.protectLabelled(gpa, layout, &w.declared);
    w.measured = try layout.clone(gpa);
    try identityInto(gpa, layout.netCount(), &w.measured.net_origin);
    try identityInto(gpa, layout.deviceCount(), &w.layout_rows);
    if (try retain.filterUnused(gpa, &w.measured, controls, &w.kept)) compose(&w.layout_rows, w.kept.items);
    if (try retain.dropIgnoredDevices(gpa, &w.measured, controls, values, &w.kept)) compose(&w.layout_rows, w.kept.items);
    if (try filter.filterDevices(gpa, &w.measured, controls, true, &w.kept)) compose(&w.layout_rows, w.kept.items);
    // The layout's traced names are the reference's from here on (L28).
    try trace.renameTraced(gpa, &w.measured, controls);
    prepare.sortPlateSides(&w.measured, .{ names.width, names.length });
    try prepare.keepDeclaredParams(gpa, read_as, &w.measured, names.bends, controls.subtypes == .loose);
    if (names.bends) |b| try prepare.stateFolds(gpa, &w.measured, &w.declared, b, controls.subtypes == .loose);
    try retain.dropIgnoredParams(gpa, &w.measured, controls);
    try retain.dropIgnoredParams(gpa, &w.declared, controls);
    try conventions.dropIgnoredPins(gpa, &w.measured, controls);
    try conventions.dropIgnoredPins(gpa, &w.declared, controls);
    try controls_mod.assignRoles(gpa, &w.measured, controls);
    try controls_mod.assignRoles(gpa, &w.declared, controls);
    if (controls.split_gates) {
        try split.joinSplitGates(gpa, &w.measured, names.length);
        try split.joinSplitGates(gpa, &w.declared, names.length);
    }
    try reduce.reduceWith(gpa, &w.measured, names, &w.layout, &out.layout_merges);
    try reduce.reduceWith(gpa, &w.declared, names, &w.reference, &out.reference_merges);
    // Merge rows back to the rows given.
    retain.restoreRows(out.layout_merges.device.items, w.layout_rows.items);
    retain.restoreRows(out.reference_merges.device.items, w.ref_rows.items);
    try originInto(gpa, reference.deviceCount(), w.ref_rows.items, &out.reference_merges, &out.reference_row_start, &out.reference_row);
    assert(out.reference_row_start.items.len == @as(usize, w.reference.deviceCount()) + 1);
    try originInto(gpa, layout.deviceCount(), w.layout_rows.items, &out.layout_merges, &out.layout_row_start, &out.layout_row);
    assert(out.layout_row_start.items.len == @as(usize, w.layout.deviceCount()) + 1);
    for ([_]*std.ArrayList(u32){ &out.reference_net_origin, &out.layout_net_origin }, [_]*const Graph{ &w.reference, &w.layout }) |origin, g| {
        origin.clearRetainingCapacity();
        try origin.appendSlice(gpa, g.net_origin.items);
    }
    // Reduction returns graphs that keep the invariants refinement reads.
    w.layout.assertValid();
    w.reference.assertValid();
    if (names.multiplier) |m| {
        try prepare.stateCount(gpa, &w.layout, m);
        try prepare.stateCount(gpa, &w.reference, m);
    }
    if (controls.ports_by_name or controls.same_nets.len != 0) {
        try controls_mod.portSeedsInto(gpa, &w.layout, &w.reference, w.ports.items, controls.same_nets, controls.port_text.len > 0, &w.seeds);
    }
    // Refinement reads the users' names only; equivalence points seed with
    // them (L23). The names come back for the report.
    const users_only = controls.non_user_name.len != 0;
    if (users_only) {
        try names_mod.userNamesInto(gpa, &w.layout, controls.non_user_name, controls.any_case, options.strings, &w.layout_names);
        try names_mod.userNamesInto(gpa, &w.reference, controls.non_user_name, controls.any_case, options.strings, &w.ref_names);
    }
    if (controls.equivalence_points) {
        try names_mod.equivalenceSeedsInto(gpa, &w.layout, &w.reference, @intCast(w.ports.items.len + controls.same_nets.len), &w.seeds);
    }
    try names_mod.idleSeedsInto(gpa, &w.layout, &w.reference, &w.seeds);
    if (users_only) swapNames(&w);
    try names_mod.leaveIdleOut(gpa, &w.layout, &w.reference, &w.seeds);
    if (users_only) swapNames(&w);
    // `lvs subtypes loose`: one kind's models start in one class (L28).
    const loose = controls.subtypes == .loose;
    const settled = try refine.refineInto(gpa, &w.layout, &w.reference, options.max_rounds, options.param_tolerance, names, controls, w.seeds.items, loose, &w.partition);
    if (users_only) swapNames(&w);
    if (!settled) {
        out.verdict = .{ .inconclusive = .round_limit };
        return;
    }
    out.verdict = try interpretInto(gpa, &w.layout, &w.reference, &w.partition, options.param_tolerance, names, controls, &out.found, &out.reference_mate);
    // While no pair is kept every class stays even, or `apart` is set.
    out.unproven = out.verdict == .mismatch and !w.partition.apart;
    if (out.verdict == .mismatch and unpairedOnBothSides(out.found.items)) {
        try modelsAside(gpa, &w, options, controls, users_only, out);
    }
    if (out.verdict == .mismatch) try pairAgain(gpa, &w, options, controls, users_only, out);
    if (out.verdict == .mismatch) controls_mod.reportRoles(out.found.items, &w.reference, controls);
}

// ---- private ----

/// Trades the working graphs' net names with the saved ones: the users'
/// for every one, or back.
fn swapNames(w: *Work) void {
    assert(w.layout_names.items.len == w.layout.netCount());
    assert(w.ref_names.items.len == w.reference.netCount());
    std.mem.swap(std.ArrayList(?StrId), &w.layout.net_name, &w.layout_names);
    std.mem.swap(std.ArrayList(?StrId), &w.reference.net_name, &w.ref_names);
}

/// `rows` (each working device's given row) through a drop that kept
/// working rows `kept`.
fn compose(rows: *std.ArrayList(u32), kept: []const u32) void {
    assert(kept.len <= rows.items.len);
    for (kept, 0..) |r, at| {
        assert(r >= at);
        rows.items[at] = rows.items[r];
    }
    rows.shrinkRetainingCapacity(kept.len);
}

/// The given rows each reduced device of one side stands for, CSR into
/// `start` and `rows`: the `kept` rows grouped by the merges that joined
/// them, in the order `reduceWith` emits its groups.
fn originInto(gpa: Allocator, devices: u32, kept: []const u32, merges: *const Merges, start: *std.ArrayList(u32), out: *std.ArrayList(u32)) Allocator.Error!void {
    const root = try gpa.alloc(u32, devices);
    defer gpa.free(root);
    for (root, 0..) |*r, d| r.* = @intCast(d);
    for (0..merges.len()) |m| {
        const rows = merges.devicesOf(@intCast(m));
        if (rows.len == 0) continue;
        for (rows[1..]) |row| graph.join(root, rows[0], row);
    }
    assert(kept.len <= devices);
    try graph.groupsByRootInto(gpa, root, kept, start, out);
}

/// `0, 1, .., n - 1` into `out`.
fn identityInto(gpa: Allocator, n: u32, out: *std.ArrayList(u32)) Allocator.Error!void {
    out.clearRetainingCapacity();
    for (0..n) |i| try out.append(gpa, @intCast(i));
}

/// An unpaired device on each side: what a device whose model alone
/// differs leaves, since refinement starts different models apart.
fn unpairedOnBothSides(found: []const Discrepancy) bool {
    var sides: [2]bool = .{ false, false };
    for (found) |d| switch (d) {
        .unpaired_device => |u| sides[@backingInt(u.side)] = true,
        .unpaired_net, .terminal_mismatch, .parameter_mismatch, .undeclared_param, .model_mismatch, .class_imbalance => {},
    };
    return sides[0] and sides[1];
}

/// The comparison again with devices of one kind in one class, models
/// aside. When that pairs every node and the only differences are pairs of
/// different models, that pairing and those pairs replace the report, each a
/// `model_mismatch` (catalog LVS-013, KLayout's "identified but have
/// different device classes"). Either way the verdict is a mismatch.
fn modelsAside(gpa: Allocator, w: *Work, options: CompareOptions, controls: *const LvsControls, users_only: bool, out: *Traced) Allocator.Error!void {
    var partition: Partition = .{};
    defer partition.deinit(gpa);
    if (users_only) swapNames(w);
    const settled = try refine.refineInto(gpa, &w.layout, &w.reference, options.max_rounds, options.param_tolerance, options.params, controls, w.seeds.items, true, &partition);
    if (users_only) swapNames(w);
    if (!settled) return;
    var found: std.ArrayList(Discrepancy) = .empty;
    defer found.deinit(gpa);
    var mate: std.ArrayList(u32) = .empty;
    defer mate.deinit(gpa);
    const v = try interpretInto(gpa, &w.layout, &w.reference, &partition, options.param_tolerance, options.params, controls, &found, &mate);
    if (v != .mismatch) return;
    for (found.items) |d| if (d != .model_mismatch) return;
    std.mem.swap(std.ArrayList(Discrepancy), &out.found, &found);
    std.mem.swap(std.ArrayList(u32), &out.near_mate, &mate);
}

/// The comparison again from a pairing that keeps an error where it is
/// (locate/root.zig). When that pairs every node and leaves nothing to
/// report, the circuits are one and refinement, which tries only some of
/// the look-alikes (trial.zig, `tries`), did not get that far: the verdict
/// is `match` and the pairs are its own. Else its findings replace the
/// report when they are fewer.
fn pairAgain(gpa: Allocator, w: *Work, options: CompareOptions, controls: *const LvsControls, users_only: bool, out: *Traced) Allocator.Error!void {
    const layout_nodes = w.layout.deviceCount() + w.layout.netCount();
    var mate: std.ArrayList(u32) = .empty;
    defer mate.deinit(gpa);
    if (users_only) swapNames(w);
    const done = try locate.matesInto(gpa, .{ .layout = &w.layout, .reference = &w.reference, .split = layout_nodes, .names = options.params, .controls = controls, .seeds = w.seeds.items, .models_aside = controls.subtypes == .loose }, options.param_tolerance, options.max_sweeps, &mate);
    if (users_only) swapNames(w);
    out.spread = !done;
    if (!done) return;
    for (mate.items[0..layout_nodes]) |*m| if (m.* != locate.unpaired) {
        m.* -= layout_nodes;
    };
    var found: std.ArrayList(Discrepancy) = .empty;
    defer found.deinit(gpa);
    try interpret.matesInto(gpa, &w.layout, &w.reference, mate.items[0..layout_nodes], mate.items[layout_nodes..], options.param_tolerance, options.params, controls, &found);
    // From no finding the verdict comes from these pairs alone, so they are
    // checked whole, in every build.
    const match = found.items.len == 0;
    if (match and !certificate.holds(&w.layout, &w.reference, mate.items[0..layout_nodes], mate.items[layout_nodes..], w.seeds.items)) return;
    if (found.items.len >= out.found.items.len) return;
    std.mem.swap(std.ArrayList(Discrepancy), &out.found, &found);
    out.near_mate.clearRetainingCapacity();
    try out.near_mate.appendSlice(gpa, mate.items[layout_nodes..]);
    if (!match) return;
    out.verdict = .match;
    out.unproven = false;
    out.reference_mate.clearRetainingCapacity();
    try out.reference_mate.appendSlice(gpa, out.near_mate.items);
}
