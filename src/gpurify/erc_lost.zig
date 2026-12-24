//! ERC rules that need a net whose only label lies on no shape: refused,
//! naming the label, rather than checked on a design short of a supply
//! (catalog LVS-001). In: the run's ERC inputs, its unplaced labels and
//! the rows a check produced. Out: those rules' runs refused, their
//! findings withdrawn, one refusal each.
//!
//! A rule needs the design intent when the same check without one skips it
//! for want of intent, so the rules' own answer says which they are, and a
//! rule kind added to ERC is covered with no edit here. An `esd_bump_p2p`
//! row needs the nets it lists.
//!
//! Contents:
//! - `pub fn withholdInto(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, inputs: erc.Inputs, violations: *report.Violations, runs: []report.RuleRun, refusals: *std.ArrayList(Refusal)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const ingest = @import("ingest");
const DesignIntent = ingest.intent.DesignIntent;
const PlacedLabel = ingest.provenance.PlacedLabel;
const check = @import("check");
const erc = check.erc;
const report = check.report;
const Loaded = @import("load.zig").Loaded;
const Refusal = @import("run.zig").Refusal;
const unplaced = @import("unplaced.zig");

/// Refuses each rule of `runs` that needs a name the layout lost (module
/// doc), dropping its rows of `violations`. Nothing when every name the
/// intent, the deck's derived supplies and its bump rows use is placed.
pub fn withholdInto(scratch: Allocator, gpa: Allocator, run_arena: Allocator, loaded: *const Loaded, inputs: erc.Inputs, violations: *report.Violations, runs: []report.RuleRun, refusals: *std.ArrayList(Refusal)) Allocator.Error!void {
    const lost = try unplaced.lostOf(scratch, &loaded.provenance, inputs.ports);
    if (lost.len == 0) return;
    const before = refusals.items.len;
    if (inputs.intent) |intent| if (try firstUsed(scratch, loaded, intent, lost)) |label| {
        const why = try std.fmt.allocPrint(run_arena, "the design intent or a derived_supply names {s}, and its label {s} lies on no shape", .{ loaded.strings.resolve(label.name), try unplaced.whereOf(run_arena, loaded, label) });
        // The same rules asked with no intent: those that then say so need it.
        var bare = inputs;
        bare.intent = null;
        bare.thermal = null;
        bare.dynamic = null;
        bare.spared = null;
        var found: report.Violations = .{};
        defer found.deinit(scratch);
        var asked: std.ArrayList(report.RuleRun) = .empty;
        defer asked.deinit(scratch);
        try erc.check(gpa, scratch, &loaded.deck.erc, bare, &found, &asked);
        for (asked.items) |r| if (std.meta.eql(r.outcome, .{ .skipped = .no_design_intent })) try refuse(run_arena, r.rule, why, runs, refusals);
    };
    const bumps = &loaded.deck.erc.tables.esd_bump_p2p;
    for (bumps.head.rule.items, 0..) |rule, row| for (bumps.net.items[bumps.net_start.items[row]..bumps.net_start.items[row + 1]]) |name| {
        const label = named(lost, name) orelse continue;
        try refuse(run_arena, rule, try std.fmt.allocPrint(run_arena, "the label {s} {s} lies on no shape", .{ loaded.strings.resolve(name), try unplaced.whereOf(run_arena, loaded, label) }), runs, refusals);
    };
    if (refusals.items.len == before) return;
    var kept: report.Violations = .{};
    for (violations.rule.items, 0..) |rule, row| {
        const refused = for (refusals.items[before..]) |r| (if (r.rule == rule) break true) else false;
        if (!refused) try kept.pushRow(scratch, violations, @intCast(row));
    }
    assert(kept.len() <= violations.len());
    violations.* = kept;
}

// ---- private ----

/// Every run of `rule` that was asked and had what else it needs becomes
/// refused, with `why` once.
fn refuse(run_arena: Allocator, rule: StrId, why: []const u8, runs: []report.RuleRun, refusals: *std.ArrayList(Refusal)) Allocator.Error!void {
    var said = for (refusals.items) |r| (if (r.rule == rule) break true) else false;
    for (runs) |*r| {
        if (r.rule != rule) continue;
        switch (r.outcome) {
            .ran, .refused => {},
            .skipped => |s| if (s != .no_design_intent) continue,
        }
        r.* = .{ .rule = rule, .outcome = .refused, .examined = 0, .violations = 0 };
        if (!said) try refusals.append(run_arena, .{ .rule = rule, .why = why });
        said = true;
    }
}

/// The first of `lost` that `intent`, or a derived supply beside it, names
/// a net by.
fn firstUsed(scratch: Allocator, loaded: *const Loaded, intent: *const DesignIntent, lost: []const PlacedLabel) Allocator.Error!?PlacedLabel {
    var names: std.ArrayList(StrId) = .empty;
    defer names.deinit(scratch);
    try names.appendSlice(scratch, intent.supply_net);
    try names.appendSlice(scratch, intent.limit_net);
    for (intent.states) |s| {
        try names.appendSlice(scratch, s.off);
        try names.appendSlice(scratch, s.input_net);
    }
    // Domains, switches and strategies name declared supplies, and these.
    for (intent.switches) |s| try names.appendSlice(scratch, s.control);
    for (intent.isolation) |s| if (s.enable) |n| try names.append(scratch, n);
    for (intent.retention) |s| for ([_]?StrId{ s.save, s.restore }) |n| if (n) |name| try names.append(scratch, name);
    for (loaded.deck.erc.derived_supplies) |row| try names.append(scratch, row.net);
    for (names.items) |name| if (named(lost, name)) |label| return label;
    for (intent.net_types) |t| switch (t.by) {
        .devices => {},
        .names => |patterns| for (patterns) |p| {
            // `lvsPower` and `lvsGround` are declared supplies, above.
            if (std.mem.eql(u8, p, "lvsOutline")) return lost[0];
            const any = try scratch.dupe(u8, p);
            defer scratch.free(any);
            std.mem.replaceScalar(u8, any, '?', '*');
            for (lost) |l| if (ingest.globMatches(any, loaded.strings.resolve(l.name))) return l;
        },
    };
    return null;
}

fn named(lost: []const PlacedLabel, name: StrId) ?PlacedLabel {
    return for (lost) |l| (if (l.name == name) break l) else null;
}
