//! The DRC stage: a loaded and extracted design → its DRC findings and rule
//! records appended to `Outputs`. Ported from src/engine/run.rs (`run_drc`,
//! and the integration call `run_checks` makes before it).
//!
//! On a DEF layout the integration checks run first. Then every DRC rule,
//! the deck's custom rules and `measure` rules after them; in a staged
//! deck, stage by stage (a custom rule in the last), and once a stage finds an error the later
//! stages' rules are not run but recorded `skipped: earlier_stage`. Under
//! a recipe (D56) only its rules run; every other deck rule is recorded
//! `not_selected`, the integration checks still run. The
//! pair-distance kernel reads the store from the run's `resident` copy.
//! Under `.hierarchical` the deck's local rules run per cell (`hier_drc`).
//! `request` says whether the findings carry their markers.
//!
//! Contents:
//! - `pub fn runDrc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, device: Device, mode: hier_drc.Mode, request: Request, selected: ?[]const StrId, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Error!StageStatus`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Device = geom.Device;
const ResidentStore = geom.ResidentStore;
const StrId = geom.StrId;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const Request = check.drc.Request;
const CustomRule = check.deck.custom.CustomRule;
const Measure = check.deck.measure.Measure;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const StageStatus = run_.StageStatus;
const Error = run_.Error;
const integration = @import("integration.zig");
const hier_drc = @import("hier_drc/root.zig");

/// The DRC rules `selected` holds (every rule when null) into `out`.
/// The flat rules run on `gpa`, which frees each rule's working memory
/// before the next rule allocates; the stage's own lists live in `scratch`.
pub fn runDrc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, device: Device, mode: hier_drc.Mode, request: Request, selected: ?[]const StrId, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Error!StageStatus {
    const deck = &loaded.deck;
    var violations: Violations = .{};
    var runs: std.ArrayList(RuleRun) = .empty;
    if (loaded.design) |*design| {
        try integration.check(scratch, design, &loaded.strings, &violations, &runs);
        try run_.appendStage(run_arena, out, &violations, runs.items);
    }
    // The hierarchy once per run, read by every stage.
    var store: geom.hier.HierStore = .empty;
    defer store.deinit(scratch);
    const hierarchy: ?*const geom.hier.HierStore = if (mode == .hierarchical and try hier_drc.prepare(scratch, loaded, &store)) &store else null;
    const stages = deck.deck.stages.name.len;
    if (selected) |rules| {
        // Recorded once here: the stage loop below never sees these rules.
        const runs_before = out.runs.items.len;
        for (deck.drc.id.items) |id| if (!picked(rules, id)) try out.runs.append(run_arena, unselected(id));
        for (deck.custom.items) |rule| if (!picked(rules, rule.id)) try out.runs.append(run_arena, unselected(rule.id));
        for (deck.measures.items) |rule| if (!picked(rules, rule.id)) try out.runs.append(run_arena, unselected(rule.id));
        assert(out.runs.items.len - runs_before <= deck.drc.id.items.len + deck.custom.items.len + deck.measures.items.len);
    }
    if (stages == 0 and selected == null) {
        try rulesInto(scratch, gpa, device, hierarchy, request, resident, loaded, extracted, &deck.drc, deck.custom.items, deck.measures.items, &violations, &runs);
        try run_.appendStage(run_arena, out, &violations, runs.items);
        return .ran;
    }
    var staged = deck.drc;
    var customs: std.ArrayList(CustomRule) = .empty;
    var measures: std.ArrayList(Measure) = .empty;
    var dirty = false;
    // An unstaged deck under a recipe is one stage: every rule's is null.
    for (0..@max(stages, 1)) |s| {
        const stage: ?u16 = if (stages == 0) null else @intCast(s);
        staged.order = .empty;
        staged.id = .empty;
        staged.severity = .empty;
        for (deck.drc.order.items, deck.drc.id.items, deck.drc.severity.items) |slot, id, severity| {
            if (!runsIn(loaded, selected, id, stage)) continue;
            try staged.order.append(scratch, slot);
            try staged.id.append(scratch, id);
            try staged.severity.append(scratch, severity);
        }
        customs.clearRetainingCapacity();
        for (deck.custom.items) |rule| if (runsIn(loaded, selected, rule.id, stage)) try customs.append(scratch, rule);
        measures.clearRetainingCapacity();
        for (deck.measures.items) |rule| if (runsIn(loaded, selected, rule.id, stage)) try measures.append(scratch, rule);
        if (dirty) {
            for (staged.id.items) |id| try out.runs.append(run_arena, held(id));
            for (customs.items) |rule| try out.runs.append(run_arena, held(rule.id));
            for (measures.items) |rule| try out.runs.append(run_arena, held(rule.id));
            continue;
        }
        try rulesInto(scratch, gpa, device, hierarchy, request, resident, loaded, extracted, &staged, customs.items, measures.items, &violations, &runs);
        dirty = std.mem.findScalar(report.Severity, violations.severity.items, .@"error") != null;
        try run_.appendStage(run_arena, out, &violations, runs.items);
    }
    return .ran;
}

// ---- private ----

/// `rules`, then `customs`, then `measures`, into `violations` and `runs`
/// (cleared first); the local rules per cell of `hierarchy` when there is
/// one. Custom and measure rules always read the flat store. `request`
/// reaches the deck's rows, flat or per cell; custom and measure rules
/// draw no markers (their findings keep their points). Flat rules compute
/// on `gpa` and their findings are copied into `scratch`.
fn rulesInto(scratch: Allocator, gpa: Allocator, device: Device, hierarchy: ?*const geom.hier.HierStore, request: Request, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, rules: *const RuleSet, customs: []const CustomRule, measures: []const Measure, violations: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    const nets = extracted.nets.netColumn();
    if (hierarchy) |hs| {
        // The page allocator, not `scratch`: the stage's scratch is an
        // arena, which frees nothing until the stage ends, so a per-rule
        // arena over it would hold every rule's evaluation at once.
        try hier_drc.run(scratch, std.heap.page_allocator, device, resident, rules, loaded, hs, nets, request, violations, runs, null);
    } else {
        var found: Violations = .{};
        defer found.deinit(gpa);
        var ran: std.ArrayList(RuleRun) = .empty;
        defer ran.deinit(gpa);
        try check.drc.runWith(gpa, device, resident, rules, &loaded.store, nets, request, &found, &ran);
        violations.truncate(0);
        runs.clearRetainingCapacity();
        try violations.extend(scratch, &found);
        try runs.appendSlice(scratch, ran.items);
    }
    try check.deck.custom.runCustom(scratch, customs, &loaded.store, &extracted.nets, loaded.grid, &loaded.strings, violations, runs);
    try check.deck.measure.run(scratch, device, resident, measures, loaded.deck.deck.measures.exprs.slice(), rules, &loaded.store, extracted.nets.netColumn(), violations, runs);
}

/// Whether `rule` runs in `stage`: its stage, and `selected` holds it.
fn runsIn(loaded: *const Loaded, selected: ?[]const StrId, rule: StrId, stage: ?u16) bool {
    if (loaded.deck.deck.stages.of(rule) != stage) return false;
    return if (selected) |rules| picked(rules, rule) else true;
}

fn picked(rules: []const StrId, rule: StrId) bool {
    return std.mem.indexOfScalar(StrId, rules, rule) != null;
}

fn unselected(rule: StrId) RuleRun {
    return .{ .rule = rule, .outcome = .not_selected, .examined = 0, .violations = 0 };
}

fn held(rule: StrId) RuleRun {
    return .{ .rule = rule, .outcome = .{ .skipped = .earlier_stage }, .examined = 0, .violations = 0 };
}
