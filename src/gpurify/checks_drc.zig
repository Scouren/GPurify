//! The DRC stage: a loaded and extracted design → its DRC findings and rule
//! records appended to `Outputs`. Ported from src/engine/run.rs (`run_drc`,
//! and the integration call `run_checks` makes before it).
//!
//! On a DEF layout the integration checks run first. Then every DRC rule,
//! the deck's custom rules and `measure` rules after them; in a staged
//! deck, stage by stage (a custom rule in the last), and once a stage finds an error the later
//! stages' rules are not run but recorded `skipped: earlier_stage`. The
//! pair-distance kernel reads the store from the run's `resident` copy.
//! Under `.hierarchical` the deck's local rules run per cell (`hier_drc`);
//! under `.tiled` those on drawn layers run tile by tile (`tile`), the rest
//! as under `.hierarchical`.
//! Flat, a stage's rules run on the rule scheduler (schedule.zig) unless
//! `plan` and the device leave it sequential: one thread, deck order,
//! nothing split, one rule at a time, the reference it is held to.
//! `request` says whether the findings carry their markers. Under
//! `--incremental` (`How.incremental`) the region cache answers each deck
//! rule it takes from the previous run's state (incremental/cache.zig) on
//! the flat store, before the rest run as above: the same findings and
//! records. A per-cell or tiled run leaves every rule to its route.
//!
//! Contents:
//! - `pub fn runDrc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, device: Device, plan: schedule.Plan, how: How, request: Request, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Error!StageStatus`
//! - `pub const How = struct { mode, tile, incremental }`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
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
const tile = @import("tile/root.zig");
const schedule = @import("schedule.zig");
const checkpoint = @import("checkpoint/root.zig");
const incremental = @import("incremental/root.zig");

/// How the stage runs the deck's rules: the mode, under `.tiled` the tile
/// edge, the checkpoint each rule is a unit of, and the incremental
/// session (`RunOptions.checkpoint`, `RunOptions.incremental`; null for
/// none, and never both).
pub const How = struct { mode: hier_drc.Mode, tile: tile.Options = .{}, checkpoint: ?*checkpoint.Session = null, incremental: ?*incremental.Session = null };

/// Findings and run rows computed on `gpa`, appended to the stage's lists
/// on `scratch` once the check that made them is done.
const Found = struct {
    violations: Violations = .{},
    runs: std.ArrayList(RuleRun) = .empty,

    fn deinit(f: *Found, gpa: Allocator) void {
        f.violations.deinit(gpa);
        f.runs.deinit(gpa);
    }

    fn appendTo(f: *const Found, scratch: Allocator, violations: *Violations, runs: *std.ArrayList(RuleRun)) Allocator.Error!void {
        try violations.extend(scratch, &f.violations);
        try runs.appendSlice(scratch, f.runs.items);
    }
};

/// Every check computes on `gpa`, which frees each rule's working memory
/// before the next rule allocates; the stage's own lists, and the findings
/// copied into them, live in `scratch`.
pub fn runDrc(scratch: Allocator, gpa: Allocator, run_arena: Allocator, device: Device, plan: schedule.Plan, how: How, request: Request, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Error!StageStatus {
    const mode = how.mode;
    const deck = &loaded.deck;
    var violations: Violations = .{};
    var runs: std.ArrayList(RuleRun) = .empty;
    if (loaded.design) |*design| {
        // The integration checks free nothing themselves: an arena of
        // their own, gone before the first rule runs.
        var own: std.heap.ArenaAllocator = .init(gpa);
        defer own.deinit();
        var found: Found = .{};
        try integration.check(own.allocator(), design, &loaded.strings, &found.violations, &found.runs);
        try found.appendTo(scratch, &violations, &runs);
        try run_.appendStage(run_arena, out, &violations, runs.items);
    }
    // The hierarchy once per run, read by every stage: load's, when it
    // left out the flat store or read it to decide so, else read here.
    var store: geom.hier.HierStore = .empty;
    defer store.deinit(scratch);
    const hierarchy: ?*const geom.hier.HierStore = if (loaded.hierarchy) |*h| h else if (mode == .flat) null else if (loaded.read_hierarchy) |*h| h else if (try hier_drc.prepare(scratch, loaded, &store)) &store else null;
    // Read from the library the flat store was flattened from.
    if (hierarchy) |h| if (loaded.hierarchy == null) assert(hier_drc.agrees(loaded, h));
    // An asked tile edge too small for the layout is raised, and recorded.
    var used = how;
    if (how.mode == .tiled) if (hierarchy) |h| {
        used.tile.size = tile.edgeUsed(how.tile.size, h);
        if (used.tile.size != how.tile.size) out.tile_raised = .{ how.tile.size.?, used.tile.size.? };
    };
    const stages = deck.deck.stages.name.len;
    if (stages == 0) {
        try rulesInto(scratch, gpa, device, plan, used, hierarchy, request, resident, loaded, extracted, &deck.drc, deck.custom.items, deck.measures.items, &violations, &runs);
        try run_.appendStage(run_arena, out, &violations, runs.items);
        return .ran;
    }
    var staged = deck.drc;
    var customs: std.ArrayList(CustomRule) = .empty;
    var measures: std.ArrayList(Measure) = .empty;
    var dirty = false;
    for (0..stages) |s| {
        const stage: u16 = @intCast(s);
        staged.order = .empty;
        staged.id = .empty;
        staged.severity = .empty;
        for (deck.drc.order.items, deck.drc.id.items, deck.drc.severity.items) |slot, id, severity| {
            if (stageOf(loaded, id) != stage) continue;
            try staged.order.append(scratch, slot);
            try staged.id.append(scratch, id);
            try staged.severity.append(scratch, severity);
        }
        customs.clearRetainingCapacity();
        for (deck.custom.items) |rule| if (stageOf(loaded, rule.id) == stage) try customs.append(scratch, rule);
        measures.clearRetainingCapacity();
        for (deck.measures.items) |rule| if (stageOf(loaded, rule.id) == stage) try measures.append(scratch, rule);
        if (dirty) {
            for (staged.id.items) |id| try out.runs.append(run_arena, held(id));
            for (customs.items) |rule| try out.runs.append(run_arena, held(rule.id));
            for (measures.items) |rule| try out.runs.append(run_arena, held(rule.id));
            continue;
        }
        try rulesInto(scratch, gpa, device, plan, used, hierarchy, request, resident, loaded, extracted, &staged, customs.items, measures.items, &violations, &runs);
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
/// draw no markers (their findings keep their points). Every rule, flat or
/// per cell, custom or measure, computes on `gpa`, and its findings are
/// copied into `scratch`.
fn rulesInto(scratch: Allocator, gpa: Allocator, device: Device, plan: schedule.Plan, how: How, hierarchy: ?*const geom.hier.HierStore, request: Request, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, all_rules: *const RuleSet, customs: []const CustomRule, measures: []const Measure, violations: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    if (how.checkpoint != null) return checkpointedInto(scratch, gpa, device, plan, how, hierarchy, request, resident, loaded, extracted, all_rules, customs, measures, violations, runs);
    const nets = extracted.nets.netColumn();
    // Flat or per cell, the rules compute on `gpa`, which frees each
    // rule's working memory (and each per-cell evaluation's arena) as it
    // ends; the stage's `scratch` is an arena that frees nothing until the
    // stage ends. Their findings are copied into `scratch`.
    var found: Found = .{};
    defer found.deinit(gpa);
    // The rules that ran inside the load (rule_groups.zig) and those the
    // region cache answers leave the set; the rest run below. A per-cell or
    // tiled run takes none: both are held to the flat run.
    var cached: Found = .{};
    defer cached.deinit(gpa);
    var rest: RuleSet = all_rules.*;
    if (how.incremental != null or loaded.early != null) if (hierarchy == null) {
        const taken = try scratch.alloc(bool, all_rules.len());
        @memset(taken, false);
        if (loaded.early) |*early| {
            assert(how.incremental == null);
            for (taken, all_rules.id.items) |*t, id| t.* = early.has(id);
            try cached.violations.extend(gpa, &early.violations);
            try cached.runs.appendSlice(gpa, early.runs);
        }
        if (how.incremental) |session| try incremental.cache.run(gpa, session, device, all_rules, &loaded.store, nets, &loaded.strings, request, taken, &cached.violations, &cached.runs);
        rest.order = .empty;
        rest.id = .empty;
        rest.severity = .empty;
        for (taken, all_rules.order.items, all_rules.id.items, all_rules.severity.items) |t, slot, id, severity| if (!t) {
            try rest.order.append(scratch, slot);
            try rest.id.append(scratch, id);
            try rest.severity.append(scratch, severity);
        };
    };
    const rules = &rest;
    const jobs: schedule.Jobs = .{ .rules = rules, .customs = customs, .measures = measures };
    if (hierarchy == null and !schedule.sequential(device, plan)) {
        const in: schedule.Inputs = .{ .store = &loaded.store, .nets = &extracted.nets, .poly_net = nets, .grid = loaded.grid, .strings = &loaded.strings, .exprs = loaded.deck.deck.measures.exprs.slice(), .request = request };
        try schedule.run(gpa, device, plan, jobs, in, &found.violations, &found.runs);
        violations.truncate(0);
        runs.clearRetainingCapacity();
        try found.appendTo(scratch, violations, runs);
        return cached.appendTo(scratch, violations, runs);
    }
    if (hierarchy) |hs| {
        if (how.mode == .tiled) {
            try tile.run(gpa, device, resident, rules, loaded, hs, nets, request, how.tile, &found.violations, &found.runs, null);
        } else try hier_drc.run(gpa, gpa, device, resident, rules, loaded, hs, nets, request, &found.violations, &found.runs, null);
    } else try check.drc.runWith(gpa, device, resident, rules, &loaded.store, nets, request, &found.violations, &found.runs);
    violations.truncate(0);
    runs.clearRetainingCapacity();
    try found.appendTo(scratch, violations, runs);
    try cached.appendTo(scratch, violations, runs);
    try extrasInto(scratch, gpa, device, resident, loaded, extracted, rules, customs, measures, violations, runs);
}

/// `rulesInto` under a checkpoint (checkpoint/drc.zig): the jobs the
/// directory holds are restored, the rest run as a set of their own, each
/// stored the moment it finishes: by its worker on the rule scheduler,
/// else one job at a time here. A job that fails is named to the session,
/// the jobs stored before it kept.
fn checkpointedInto(scratch: Allocator, gpa: Allocator, device: Device, plan: schedule.Plan, how: How, hierarchy: ?*const geom.hier.HierStore, request: Request, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, rules: *const RuleSet, customs: []const CustomRule, measures: []const Measure, violations: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    // The CLI refuses --incremental with a checkpoint (E4608): one cache.
    assert(how.incremental == null);
    var units = try checkpoint.drc.Plan.init(scratch, how.checkpoint.?, loaded, rules, customs, measures);
    violations.truncate(0);
    runs.clearRetainingCapacity();
    try violations.extend(scratch, &units.restored);
    try runs.appendSlice(scratch, units.restored_runs.items);
    if (hierarchy == null and !schedule.sequential(device, plan)) {
        var found: Found = .{};
        defer found.deinit(gpa);
        const in: schedule.Inputs = .{ .store = &loaded.store, .nets = &extracted.nets, .poly_net = extracted.nets.netColumn(), .grid = loaded.grid, .strings = &loaded.strings, .exprs = loaded.deck.deck.measures.exprs.slice(), .request = request, .done = &units };
        try schedule.run(gpa, device, plan, .{ .rules = &units.rules, .customs = units.customs, .measures = units.measures }, in, &found.violations, &found.runs);
        return found.appendTo(scratch, violations, runs);
    }
    var bare = how;
    bare.checkpoint = null;
    const n_rules = units.rules.len();
    const n_customs = units.customs.len;
    // Each job's findings, on `scratch` as the stage's own lists are.
    var job_found: Violations = .{};
    var job_runs: std.ArrayList(RuleRun) = .empty;
    for (0..units.pending()) |job| {
        job_found.truncate(0);
        job_runs.clearRetainingCapacity();
        // Job `job` alone: a one-rule view of the set, or one custom or
        // one measure rule.
        const done = if (job < n_rules) blk: {
            var rule = units.rules;
            rule.order = .fromOwnedSlice(units.rules.order.items[job..][0..1]);
            rule.id = .fromOwnedSlice(units.rules.id.items[job..][0..1]);
            rule.severity = .fromOwnedSlice(units.rules.severity.items[job..][0..1]);
            break :blk rulesInto(scratch, gpa, device, plan, bare, hierarchy, request, resident, loaded, extracted, &rule, &.{}, &.{}, &job_found, &job_runs);
        } else if (job < n_rules + n_customs)
            extrasInto(scratch, gpa, device, resident, loaded, extracted, rules, units.customs[job - n_rules ..][0..1], &.{}, &job_found, &job_runs)
        else
            extrasInto(scratch, gpa, device, resident, loaded, extracted, rules, &.{}, units.measures[job - n_rules - n_customs ..][0..1], &job_found, &job_runs);
        done catch |e| {
            try units.fail(job);
            return e;
        };
        units.store(gpa, job, &job_found, job_runs.items);
        try violations.extend(scratch, &job_found);
        try runs.appendSlice(scratch, job_runs.items);
    }
    assert(runs.items.len == units.restored_runs.items.len + units.pending());
}

/// `customs`, then `measures`, appended to `violations` and `runs`: they
/// always read the flat store, and draw no markers.
fn extrasInto(scratch: Allocator, gpa: Allocator, device: Device, resident: *ResidentStore, loaded: *const Loaded, extracted: *const Extracted, rules: *const RuleSet, customs: []const CustomRule, measures: []const Measure, violations: *Violations, runs: *std.ArrayList(RuleRun)) Error!void {
    {
        var custom: Found = .{};
        defer custom.deinit(gpa);
        try check.deck.custom.runCustom(gpa, customs, &loaded.store, &extracted.nets, loaded.grid, &loaded.strings, &custom.violations, &custom.runs);
        try custom.appendTo(scratch, violations, runs);
    }
    var measured: Found = .{};
    defer measured.deinit(gpa);
    try check.deck.measure.run(gpa, device, resident, measures, loaded.deck.deck.measures.exprs.slice(), rules, &loaded.store, extracted.nets.netColumn(), &measured.violations, &measured.runs);
    try measured.appendTo(scratch, violations, runs);
}

fn stageOf(loaded: *const Loaded, rule: StrId) ?u16 {
    return loaded.deck.deck.stages.of(rule);
}

fn held(rule: StrId) RuleRun {
    return .{ .rule = rule, .outcome = .{ .skipped = .earlier_stage }, .examined = 0, .violations = 0 };
}
