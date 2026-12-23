//! What the run spine does between and after the domains, over `Outputs`:
//! a staged deck's later stages held back, the net-seed short row and its
//! isolation, and the deck's waivers. Ported from src/engine/run.rs (`hold_back_later_stages`,
//! `apply_waivers`, and the `check_net_seed_conflicts` call of
//! `run_checks`).
//!
//! Contents:
//! - `pub fn holdBackLaterStages(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void`
//! - `pub fn netSeedShorts(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: shorts.Selection, markers: bool, out: *Outputs) Allocator.Error!void`
//! - `pub fn applyWaivers(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const geom = @import("geom");
const LayerId = geom.LayerId;
const Point = geom.Point;
const StrId = geom.StrId;
const check = @import("check");
const report = check.report;
const Violations = report.Violations;
const Loaded = @import("load.zig").Loaded;
const Extracted = @import("extracted.zig").Extracted;
const run_ = @import("run.zig");
const Outputs = run_.Outputs;
const shorts = @import("shorts.zig");
const waiver_keys = @import("waiver_keys.zig");

/// A staged deck: the first stage (deck order) whose DRC or ERC rules
/// report an error is the last one reported. Every rule of a later stage
/// becomes `skipped: earlier_stage`, its findings withdrawn. DRC already
/// stopped at its own first dirty stage; this carries an ERC error to the
/// DRC and ERC rules of later stages.
///
/// ponytail: ERC runs whole and its later stages are withdrawn, so they cost
/// their runtime; split the ERC tables by stage if that runtime matters.
pub fn holdBackLaterStages(run_arena: Allocator, loaded: *const Loaded, out: *Outputs) Allocator.Error!void {
    const stages = loaded.deck.deck.stages;
    var dirty: ?u16 = null;
    for (out.violations.severity.items, out.violations.rule.items) |s, rule| {
        if (s != .@"error") continue;
        const stage = stages.of(rule) orelse continue;
        dirty = if (dirty) |d| @min(d, stage) else stage;
    }
    const first = dirty orelse return;
    var kept: Violations = .{};
    for (out.violations.rule.items, 0..) |rule, row| {
        if (!held(loaded, rule, first)) try kept.pushRow(run_arena, &out.violations, @intCast(row));
    }
    out.violations = kept;
    for (out.runs.items) |*r| if (held(loaded, r.rule, first)) {
        r.outcome = .{ .skipped = .earlier_stage };
        r.examined = 0;
        r.violations = 0;
    };
}

/// The `lvs.net_seed_conflict` row for a net carrying two labels, then the
/// short isolation over `selection` (shorts.zig), the run's temporary
/// labels included.
pub fn netSeedShorts(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, selection: shorts.Selection, markers: bool, out: *Outputs) Allocator.Error!void {
    var violations: Violations = .{};
    var runs: std.ArrayList(report.RuleRun) = .empty;
    const design: check.lvs.Design = .{ .store = &loaded.store, .nets = &extracted.nets, .devices = &extracted.devices };
    if (extracted.ports.shortedNet() != null) try check.lvs.checkNetSeedConflicts(scratch, design, &extracted.ports, &loaded.strings, &violations, &runs);
    try shorts.isolateShorts(gpa, scratch, loaded, extracted, selection, markers, &violations, &runs);
    try run_.appendStage(run_arena, out, &violations, runs.items);
}

/// The deck's waivers: by layer (`waive <rule> <layer>`), a violation
/// whose marker lies on a shape of a layer that waives its rule, the
/// boundary counting as on it; by key (`waive <rule> net|device|path`,
/// waiver_keys.zig), one whose net, device or two shapes the key names.
/// A covered violation moves to `out.waived` and its rule's
/// `RuleRun.violations` drops by one. A waiver of a rule that ran and
/// covers nothing is stale: its deck line joins `out.stale_waivers`, in
/// deck order, layer waivers first. Layer waivers are geometry in the
/// layout, as Calibre Auto-Waivers keeps them on "a specific geometry
/// layer", so one drawn in a cell waives at every placement of it.
///
/// ponytail: every waived rule's violation tests every shape of its waiver
/// layers; a spatial index if waiver layers grow to thousands of shapes.
pub fn applyWaivers(run_arena: Allocator, loaded: *const Loaded, extracted: *const Extracted, out: *Outputs) Allocator.Error!void {
    const deck = &loaded.deck.deck;
    const layered = deck.waivers;
    const keyed = deck.keyed_waivers;
    if (layered.len + keyed.len == 0) return;
    const used = try run_arena.alloc(u32, layered.len + keyed.len);
    @memset(used, 0);
    var keys: waiver_keys.Keys = .{ .loaded = loaded, .extracted = extracted };
    var kept: Violations = .{};
    for (out.violations.rule.items, out.violations.at.items, 0..) |rule, at, row| {
        var waived = false;
        for (layered, used[0..layered.len]) |w, *n| if (w.rule == rule and covers(loaded, w.layer, at)) {
            n.* += 1;
            waived = true;
        };
        for (keyed, used[layered.len..]) |w, *n| if (w.rule == rule and try keys.matches(run_arena, &out.violations, @intCast(row), w.key)) {
            n.* += 1;
            waived = true;
        };
        if (!waived) {
            try kept.pushRow(run_arena, &out.violations, @intCast(row));
            continue;
        }
        for (out.runs.items) |*r| if (r.rule == rule) {
            r.violations -|= 1;
            break;
        };
        try out.waived.pushRow(run_arena, &out.violations, @intCast(row));
    }
    out.violations = kept;
    for (layered, used[0..layered.len]) |w, n| if (n == 0 and ran(out, w.rule)) {
        try out.stale_waivers.append(run_arena, try waiver_keys.lineOf(run_arena, loaded, w.rule, .{ .layer = w.layer }));
    };
    for (keyed, used[layered.len..]) |w, n| if (n == 0 and ran(out, w.rule)) {
        try out.stale_waivers.append(run_arena, try waiver_keys.lineOf(run_arena, loaded, w.rule, .{ .key = w.key }));
    };
}

// ---- private ----

/// Whether `rule` ran in this run: only then can its waiver be stale.
fn ran(out: *const Outputs, rule: StrId) bool {
    for (out.runs.items) |r| if (r.rule == rule) return r.outcome == .ran;
    return false;
}

fn held(loaded: *const Loaded, rule: StrId, dirty: u16) bool {
    const stage = loaded.deck.deck.stages.of(rule) orelse return false;
    return stage > dirty;
}

fn covers(loaded: *const Loaded, layer: LayerId, at: Point) bool {
    const store = &loaded.store;
    if (@backingInt(layer) >= store.layerCount()) return false;
    const rows = store.polysOnLayer(layer);
    for (rows.start..rows.end) |r| {
        const poly: geom.PolyId = @fromBackingInt(@as(u32, @intCast(r)));
        const b = store.polyBbox(poly);
        if (b.xlo <= at.x and at.x <= b.xhi and b.ylo <= at.y and at.y <= b.yhi and store.polyContainsPoint(poly, at)) return true;
    }
    return false;
}
