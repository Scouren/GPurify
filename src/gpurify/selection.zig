//! Rule selection in the run spine. In: the loaded deck and the rules the
//! caller did not select (`RunOptions.deselected`, ascending ids). Out: a
//! view of `Loaded` whose DRC rule list lacks them, so DRC never runs them;
//! one `skipped: not_selected` row for each of those; and `Outputs` with
//! every other deselected rule's rows and findings withdrawn (ERC runs its
//! tables whole, so its deselected rules run and are then withdrawn; so
//! does every rule of a staged deck, whose later stages run only when the
//! earlier ones, selected or not, are clean).
//! A deck recipe (D56) lowers onto the same selection (`outsideRecipe`).
//! Read once per rule, never per shape.
//!
//! Contents:
//! - `pub fn asked(o: Outcome) bool`: false for a rule the run was never asked to check
//! - `pub fn outsideRecipe(run_arena: Allocator, loaded: *const Loaded, recipe: []const StrId, deselected: []const StrId) Allocator.Error![]const StrId`
//! - `pub fn without(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId) Allocator.Error!*const Loaded`
//! - `pub fn recordUnrun(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId, out: *Outputs) Allocator.Error!void`,
//!   `pub fn recordUnrunAs(run_arena: Allocator, loaded: *const Loaded, ids: []const StrId, reason: SkipReason, out: *Outputs) Allocator.Error!void`
//! - `pub fn withhold(run_arena: Allocator, deselected: []const StrId, out: *Outputs) Allocator.Error!void`,
//!   `pub fn withholdAs(run_arena: Allocator, ids: []const StrId, reason: SkipReason, out: *Outputs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const check = @import("check");
const report = check.report;
const RuleRun = report.RuleRun;
const SkipReason = report.SkipReason;
const Outcome = report.Outcome;
const Loaded = @import("load.zig").Loaded;
const Outputs = @import("run.zig").Outputs;

/// False for a rule the run was never asked to check (`not_selected`,
/// `not_early`, `over_budget`): it neither fails the run nor counts as
/// clean. Every other outcome was asked for, so a skip fails the run.
pub fn asked(o: Outcome) bool {
    return switch (o) {
        .ran, .refused => true,
        .skipped => |why| switch (why) {
            .no_design_intent, .not_in_deck, .empty_layer, .earlier_stage, .needs_layout => true,
            .not_selected, .not_early, .over_budget => false,
        },
    };
}

/// `deselected` and every deck rule `recipe` (one recipe's rules,
/// `Recipes.find`) does not hold, ascending and each once: the rules a run
/// under that recipe does not run, `--rule` and `--skip-rule` narrowing it.
pub fn outsideRecipe(run_arena: Allocator, loaded: *const Loaded, recipe: []const StrId, deselected: []const StrId) Allocator.Error![]const StrId {
    assert(isAscending(deselected));
    var ids: std.ArrayList(StrId) = .empty;
    try ids.appendSlice(run_arena, deselected);
    for (loaded.deck.provenance.items) |p| if (std.mem.findScalar(StrId, recipe, p.id) == null) try ids.append(run_arena, p.id);
    std.mem.sortUnstable(StrId, ids.items, {}, idLess);
    var n: usize = 0;
    for (ids.items) |id| if (n == 0 or ids.items[n - 1] != id) {
        ids.items[n] = id;
        n += 1;
    };
    assert(isAscending(ids.items[0..n]));
    return ids.items[0..n];
}

/// `loaded` with the deselected DRC, custom and measure rules removed from
/// its rule lists; everything else (tables, store, strings) is shared. The
/// view lives in `run_arena` and must not outlive `loaded`.
pub fn without(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId) Allocator.Error!*const Loaded {
    assert(isAscending(deselected));
    const all = &loaded.deck.drc;
    assert(all.id.items.len == all.order.items.len and all.id.items.len == all.severity.items.len);
    const view = try run_arena.create(Loaded);
    view.* = loaded.*;
    const rules = &view.deck.drc;
    rules.order = .empty;
    rules.id = .empty;
    rules.severity = .empty;
    for (all.order.items, all.id.items, all.severity.items) |slot, id, severity| if (!contains(deselected, id)) {
        try rules.order.append(run_arena, slot);
        try rules.id.append(run_arena, id);
        try rules.severity.append(run_arena, severity);
    };
    view.deck.custom = .empty;
    for (loaded.deck.custom.items) |rule| if (!contains(deselected, rule.id)) try view.deck.custom.append(run_arena, rule);
    view.deck.measures = .empty;
    for (loaded.deck.measures.items) |rule| if (!contains(deselected, rule.id)) try view.deck.measures.append(run_arena, rule);
    return view;
}

/// One `skipped: not_selected` row per deselected DRC, custom or measure
/// rule of `loaded`, appended to `out.runs`: what `without` kept DRC from
/// running.
pub fn recordUnrun(run_arena: Allocator, loaded: *const Loaded, deselected: []const StrId, out: *Outputs) Allocator.Error!void {
    return recordUnrunAs(run_arena, loaded, deselected, .not_selected, out);
}

/// `recordUnrun` for the rules `ids` (ascending), each row `skipped:
/// reason`, a reason the run was not asked for (`asked`).
pub fn recordUnrunAs(run_arena: Allocator, loaded: *const Loaded, ids: []const StrId, reason: SkipReason, out: *Outputs) Allocator.Error!void {
    assert(isAscending(ids));
    assert(!asked(.{ .skipped = reason }));
    const before = out.runs.items.len;
    // One row per rule, however many deck rows it compiled to.
    for (ids) |id| if (isDrc(loaded, id))
        try out.runs.append(run_arena, .{ .rule = id, .outcome = .{ .skipped = reason }, .examined = 0, .violations = 0 });
    assert(out.runs.items.len - before <= ids.len);
}

/// Every row of a deselected rule in `out` becomes `skipped: not_selected`
/// with nothing examined or found, and its findings leave
/// `out.violations`: idempotent, so a spine step that rewrites rows (a
/// staged deck's hold-back) can be followed by it again.
pub fn withhold(run_arena: Allocator, deselected: []const StrId, out: *Outputs) Allocator.Error!void {
    return withholdAs(run_arena, deselected, .not_selected, out);
}

/// `withhold` for the rules `ids` (ascending), each row becoming `skipped:
/// reason`, a reason the run was not asked for (`asked`).
pub fn withholdAs(run_arena: Allocator, ids: []const StrId, reason: SkipReason, out: *Outputs) Allocator.Error!void {
    assert(isAscending(ids));
    assert(!asked(.{ .skipped = reason }));
    if (ids.len == 0) return;
    for (out.runs.items) |*r| if (contains(ids, r.rule)) {
        r.* = .{ .rule = r.rule, .outcome = .{ .skipped = reason }, .examined = 0, .violations = 0 };
    };
    var kept: report.Violations = .{};
    for (out.violations.rule.items, 0..) |rule, row| {
        if (!contains(ids, rule)) try kept.pushRow(run_arena, &out.violations, @intCast(row));
    }
    assert(kept.len() <= out.violations.len());
    out.violations = kept;
}

// ---- private ----

/// A rule DRC runs: a DRC row, a custom rule or a measure.
fn isDrc(loaded: *const Loaded, id: StrId) bool {
    if (std.mem.findScalar(StrId, loaded.deck.drc.id.items, id) != null) return true;
    for (loaded.deck.custom.items) |rule| if (rule.id == id) return true;
    for (loaded.deck.measures.items) |rule| if (rule.id == id) return true;
    return false;
}

fn contains(sorted: []const StrId, id: StrId) bool {
    return std.sort.binarySearch(StrId, sorted, id, order) != null;
}

fn order(key: StrId, item: StrId) std.math.Order {
    return std.math.order(@backingInt(key), @backingInt(item));
}

fn idLess(_: void, a: StrId, b: StrId) bool {
    return @backingInt(a) < @backingInt(b);
}

fn isAscending(ids: []const StrId) bool {
    for (ids[0..ids.len -| 1], ids[@min(1, ids.len)..]) |a, b| if (@backingInt(a) >= @backingInt(b)) return false;
    return true;
}
