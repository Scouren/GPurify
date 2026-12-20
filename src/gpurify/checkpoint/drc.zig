//! DRC rules as checkpoint units. In: one DRC call's jobs (checks_drc.zig:
//! a rule set, then custom rules, then measure rules, as a stage runs
//! them) and the session. Out: a `Plan`: the jobs the directory holds,
//! restored in deck order, and the jobs left to run as a set of their
//! own, each with its unit, which the caller (or the rule scheduler's
//! workers) stores the moment the job finishes.
//!
//! A job's unit is named for its place in the deck's own list
//! (`drc.rule.<k>`, `drc.custom.<k>`, `drc.measure.<k>`), found by its rule
//! id, which the deck holds once; its payload is the job's findings and
//! its one run row (`Found`). A restored unit must carry exactly one run,
//! of its own rule, and findings of that rule only, or it runs again.
//! No rule reads another rule's output (schedule.zig's dependency DAG), so
//! a job's findings do not depend on which other jobs ran with it.
//!
//! Contents:
//! - `pub const Found = struct { violations, runs }`
//! - `pub const Plan = struct`, `Plan.init`, `Plan.pending`, `Plan.store`, `Plan.fail`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const RuleRun = report.RuleRun;
const RuleSet = check.drc.RuleSet;
const CustomRule = check.deck.custom.CustomRule;
const Measure = check.deck.measure.Measure;
const Loaded = @import("../load.zig").Loaded;
const Session = @import("root.zig").Session;

/// One job's unit: its findings and its run row.
pub const Found = struct {
    violations: Violations,
    runs: []const RuleRun,
};

/// One DRC call under a checkpoint (module doc). Its tables live in the
/// scratch arena `init` was given.
pub const Plan = struct {
    session: *Session,
    /// The restored jobs' findings and runs, in deck order.
    restored: Violations = .{},
    restored_runs: std.ArrayList(RuleRun) = .empty,
    /// The jobs left: the rules (`rs`'s tables, its own order), the custom
    /// rules and the measure rules.
    rules: RuleSet,
    customs: []const CustomRule,
    measures: []const Measure,
    /// Per job left, in that order: its unit's name and label.
    names: []const []const u8,
    labels: []const []const u8,

    /// Restores every job of `rules`, `customs` and `measures` the session
    /// holds whole, and sets the rest up to run.
    pub fn init(scratch: Allocator, session: *Session, loaded: *const Loaded, rules: *const RuleSet, customs: []const CustomRule, measures: []const Measure) Allocator.Error!Plan {
        const deck = &loaded.deck;
        var p: Plan = .{ .session = session, .rules = rules.*, .customs = &.{}, .measures = &.{}, .names = &.{}, .labels = &.{} };
        p.rules.order = .empty;
        p.rules.id = .empty;
        p.rules.severity = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        var labels: std.ArrayList([]const u8) = .empty;
        const n = rules.len() + customs.len + measures.len;
        try names.ensureTotalCapacity(scratch, n);
        try labels.ensureTotalCapacity(scratch, n);
        for (0..rules.len()) |k| {
            const id = rules.id.items[k];
            const at = std.mem.findScalar(StrId, deck.drc.id.items, id).?;
            if (try p.restoreOne(scratch, loaded, "rule", at, id)) continue;
            try p.rules.order.append(scratch, rules.order.items[k]);
            try p.rules.id.append(scratch, id);
            try p.rules.severity.append(scratch, rules.severity.items[k]);
            try add(scratch, loaded, "rule", at, id, &names, &labels);
        }
        var left_customs: std.ArrayList(CustomRule) = .empty;
        for (customs) |c| {
            const at = for (deck.custom.items, 0..) |d, i| (if (d.id == c.id) break i) else unreachable;
            if (try p.restoreOne(scratch, loaded, "custom", at, c.id)) continue;
            try left_customs.append(scratch, c);
            try add(scratch, loaded, "custom", at, c.id, &names, &labels);
        }
        var left_measures: std.ArrayList(Measure) = .empty;
        for (measures) |m| {
            const at = for (deck.measures.items, 0..) |d, i| (if (d.id == m.id) break i) else unreachable;
            if (try p.restoreOne(scratch, loaded, "measure", at, m.id)) continue;
            try left_measures.append(scratch, m);
            try add(scratch, loaded, "measure", at, m.id, &names, &labels);
        }
        p.customs = left_customs.items;
        p.measures = left_measures.items;
        p.names = names.items;
        p.labels = labels.items;
        assert(p.pending() + p.restored_runs.items.len == n);
        assert(p.restored.len() == sumOf(p.restored_runs.items));
        return p;
    }

    /// Jobs left to run.
    pub fn pending(p: *const Plan) usize {
        return p.rules.len() + p.customs.len + p.measures.len;
    }

    /// Stores job `job` (of the jobs left, in their order) once it ran:
    /// `violations` holds its findings alone. Any thread.
    pub fn store(p: *const Plan, gpa: Allocator, job: usize, violations: *const Violations, runs: []const RuleRun) void {
        assert(job < p.pending());
        assert(runs.len == 1);
        const found: Found = .{ .violations = violations.*, .runs = runs };
        p.session.store(gpa, p.names[job], p.labels[job], Found, &found);
    }

    /// Records that job `job` failed (memory, a worker thread, a derived
    /// box out of range); the caller's thread.
    pub fn fail(p: *const Plan, job: usize) Allocator.Error!void {
        assert(job < p.pending());
        try p.session.failUnit(p.labels[job]);
    }

    // ---- private ----

    /// Restores the unit of deck job `kind` `at` into `restored`; false when
    /// it must run.
    fn restoreOne(p: *Plan, scratch: Allocator, loaded: *const Loaded, comptime kind: []const u8, at: usize, id: StrId) Allocator.Error!bool {
        const name = try std.fmt.allocPrint(scratch, "drc." ++ kind ++ ".{d}", .{at});
        const label = loaded.strings.resolve(id);
        const found = try p.session.restore(scratch, name, label, Found) orelse return false;
        if (!ownRule(&found, id)) {
            try p.session.reject(name, label);
            return false;
        }
        try p.restored.extend(scratch, &found.violations);
        try p.restored_runs.appendSlice(scratch, found.runs);
        return true;
    }
};

// ---- private ----

/// A restored job holds one run of its own rule `id`, and as many
/// findings as it says, every one of that rule.
fn ownRule(found: *const Found, id: StrId) bool {
    if (found.runs.len != 1 or found.runs[0].rule != id) return false;
    for (found.violations.rule.items) |r| if (r != id) return false;
    return found.runs[0].violations == found.violations.len();
}

/// Job `kind` `at`'s unit name and label, appended.
fn add(scratch: Allocator, loaded: *const Loaded, comptime kind: []const u8, at: usize, id: StrId, names: *std.ArrayList([]const u8), labels: *std.ArrayList([]const u8)) Allocator.Error!void {
    names.appendAssumeCapacity(try std.fmt.allocPrint(scratch, "drc." ++ kind ++ ".{d}", .{at}));
    labels.appendAssumeCapacity(loaded.strings.resolve(id));
}

fn sumOf(runs: []const RuleRun) u64 {
    var n: u64 = 0;
    for (runs) |r| n += r.violations;
    return n;
}
