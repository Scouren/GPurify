//! The circuit-pattern kinds (catalog ERC-C1): `esd_stage` (every pad net
//! is the `pad` net of a stage a listed pattern describes), `rail_clamp`
//! (every supply pair of a domain, the power intent's when it states
//! domains, has a clamp a listed pattern describes between its `power`
//! and `ground`), and `pattern_bounds` (the parts of every match of a
//! listed pattern meet the bounds the pattern states). An outer net named
//! `power` binds only a declared power supply, `ground` only a declared
//! ground. The first two read the circuit, never its sizes: a stage too
//! small is `pattern_bounds`'s. In: the design, the intent, the rule
//! set's pattern library and the three tables. Out: violations and one run
//! per row.
//!
//! Contents:
//! - `pub fn checkPatterns(r: Record, design: Design, intent: *const IntentMap, power_intent: *const PowerIntent, lib: *const Library, stage: *const EsdStageTable, clamp: *const RailClampTable, bounds: *const PatternBoundsTable) Allocator.Error!void`
//! - `pub const tables` (tables.zig), `pub const library` (library.zig), `pub const graph` (graph.zig), `pub const match` (match.zig)

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const report = @import("../../report.zig");
const Measurement = report.Measurement;
const NetId = @import("../../topology/net.zig").NetId;
const head = @import("../head.zig");
const Record = head.Record;
const Design = head.Design;
const RuleHead = head.RuleHead;
const IntentMap = @import("../facts.zig").IntentMap;
const PowerIntent = @import("../power/intent.zig").PowerIntent;
const rings = @import("../rings.zig");
pub const tables = @import("tables.zig");
pub const library = @import("library.zig");
pub const graph = @import("graph.zig");
pub const match = @import("match.zig");
const Library = library.Library;
const Netlist = graph.Netlist;
const Matches = match.Matches;
const Pin = match.Pin;
const Role = match.Role;
const EsdStageTable = tables.EsdStageTable;
const RailClampTable = tables.RailClampTable;
const PatternBoundsTable = tables.PatternBoundsTable;

/// One graph's searches, their matches reused.
const Searcher = struct {
    gpa: Allocator,
    nl: *const Netlist,
    lib: *const Library,
    roles: []const Role,
    matches: Matches = .{},
    pins: [match_outer]Pin = undefined,

    const match_outer = @import("ingest").deck.pattern.max_nets;

    /// Whether some variant of library pattern `pattern` matches with
    /// `pad`, `power` and `ground` bound as given (`graph.none`: any net of
    /// its role).
    fn exists(s: *Searcher, pattern: u32, pad: u32, power: u32, ground: u32) error{ OutOfMemory, Bounded }!bool {
        const from, const to = s.lib.variantsOf(pattern);
        for (from..to) |v| {
            s.matches.clear(s.gpa);
            const pins = s.pinsFor(pattern, @intCast(v), pad, power, ground);
            try match.matchesInto(s.gpa, s.nl, s.lib, @intCast(v), pins, s.roles, 1, &s.matches);
            if (s.matches.len() > 0) return true;
        }
        return false;
    }

    /// Every outer net free, `pad` pinned when given, `power` and `ground`
    /// pinned or held to their role.
    fn pinsFor(s: *Searcher, pattern: u32, variant: u32, pad: u32, power: u32, ground: u32) []const Pin {
        const outer = s.lib.outer.items[variant];
        const pins = s.pins[0..outer];
        @memset(pins, Pin.free);
        const lib = s.lib;
        if (lib.pad.items[pattern] != library.no_net) pins[lib.pad.items[pattern]].net = pad;
        if (lib.power.items[pattern] != library.no_net) pins[lib.power.items[pattern]] = .{ .net = power, .role = .power };
        if (lib.ground.items[pattern] != library.no_net) pins[lib.ground.items[pattern]] = .{ .net = ground, .role = .ground };
        return pins;
    }
};

/// Runs the three tables over one device graph. Every row is skipped
/// without usable intent (`power` and `ground` bind to its supplies), and
/// refused when a search passes its bound (match.zig).
///
/// `esd_stage`: a pad net (one under a polygon of the pad layer) that is
/// no listed pattern's `pad` net measures 0 against 1; `examined` counts
/// pad nets. `rail_clamp`: a supply pair with no listed pattern's match
/// between its `power` and `ground` measures 0 against 1, at the power
/// net; `examined` counts pairs. `pattern_bounds`: per match and bound a
/// part's group misses, once per group and bound, at the group's first
/// device, measuring its summed width, finger count or area, or its least
/// (`>=`) or greatest (`<=`) length; `examined` counts the distinct part
/// sets matched (one transistor whose source and drain both match outer
/// nets is one); refused when a matched group has no such measure.
pub fn checkPatterns(r: Record, design: Design, intent: *const IntentMap, power_intent: *const PowerIntent, lib: *const Library, stage: *const EsdStageTable, clamp: *const RailClampTable, bounds: *const PatternBoundsTable) Allocator.Error!void {
    if (stage.head.len() + clamp.head.len() + bounds.head.len() == 0) return;
    if (!intent.isUsable()) {
        try r.skipRows(&stage.head);
        try r.skipRows(&clamp.head);
        return r.skipRows(&bounds.head);
    }
    const gpa = r.gpa;
    var nl: Netlist = .{};
    defer nl.deinit(gpa);
    try graph.fromDesignInto(gpa, design, &nl);
    const roles = try gpa.alloc(Role, design.nets.netCount());
    defer gpa.free(roles);
    @memset(roles, .any);
    for (intent.supply_net.items, intent.supply_role.items) |net, role| if (@backingInt(net) < roles.len) {
        roles[@backingInt(net)] = switch (role) {
            .power => .power,
            .ground => .ground,
        };
    };
    var s: Searcher = .{ .gpa = gpa, .nl = &nl, .lib = lib, .roles = roles };
    defer s.matches.deinit(gpa);
    try esdStage(r, design, &s, stage);
    try railClamp(r, design, intent, power_intent, &s, clamp);
    try patternBounds(r, design, &s, bounds);
}

// ---- private ----

fn esdStage(r: Record, design: Design, s: *Searcher, t: *const EsdStageTable) Allocator.Error!void {
    const gpa = r.gpa;
    var pads: std.ArrayList(NetId) = .empty;
    defer pads.deinit(gpa);
    for (t.head.rule.items, t.head.severity.items, t.pad.items, 0..) |rule, severity, pad, row| {
        const before = r.out.len();
        try rings.padNetsInto(gpa, design, pad, &pads);
        const patterns = t.pattern.items[t.pattern_start.items[row]..t.pattern_start.items[row + 1]];
        const refused = scan: for (pads.items) |pad_net| {
            const net = @backingInt(pad_net);
            const found = for (patterns) |p| {
                if (s.exists(p, net, graph.none, graph.none) catch |e| switch (e) {
                    error.Bounded => break :scan true,
                    error.OutOfMemory => return error.OutOfMemory,
                }) break true;
            } else false;
            if (!found) try r.netViolations(design, &.{net}, rule, severity, .count(0), .count(1));
        } else false;
        try finish(r, rule, before, refused, pads.items.len);
    }
}

fn railClamp(r: Record, design: Design, intent: *const IntentMap, power_intent: *const PowerIntent, s: *Searcher, t: *const RailClampTable) Allocator.Error!void {
    const gpa = r.gpa;
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    try supplyPairsInto(gpa, intent, power_intent, &pairs);
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        const patterns = t.pattern.items[t.pattern_start.items[row]..t.pattern_start.items[row + 1]];
        const refused = scan: for (pairs.items) |pair| {
            const found = for (patterns) |p| {
                if (s.exists(p, graph.none, pair[0], pair[1]) catch |e| switch (e) {
                    error.Bounded => break :scan true,
                    error.OutOfMemory => return error.OutOfMemory,
                }) break true;
            } else false;
            if (!found) try r.netViolations(design, &.{pair[0]}, rule, severity, .count(0), .count(1));
        } else false;
        try finish(r, rule, before, refused, pairs.items.len);
    }
}

fn patternBounds(r: Record, design: Design, s: *Searcher, t: *const PatternBoundsTable) Allocator.Error!void {
    const gpa = r.gpa;
    const lib = s.lib;
    const nl = s.nl;
    // (group, library part, bound) already reported in this row.
    var seen: std.AutoHashMapUnmanaged([3]u32, void) = .empty;
    defer seen.deinit(gpa);
    // The part sets matched in this row, each its sorted groups.
    var sets: std.StringHashMapUnmanaged(void) = .empty;
    defer sets.deinit(gpa);
    var keys: std.heap.ArenaAllocator = .init(gpa);
    defer keys.deinit();
    for (t.head.rule.items, t.head.severity.items, 0..) |rule, severity, row| {
        const before = r.out.len();
        seen.clearRetainingCapacity();
        sets.clearRetainingCapacity();
        _ = keys.reset(.retain_capacity);
        const patterns = t.pattern.items[t.pattern_start.items[row]..t.pattern_start.items[row + 1]];
        const refused = scan: for (patterns) |p| {
            const v_from, const v_to = lib.variantsOf(p);
            for (v_from..v_to) |v| {
                s.matches.clear(gpa);
                const pins = s.pinsFor(p, @intCast(v), graph.none, graph.none, graph.none);
                match.matchesInto(gpa, nl, lib, @intCast(v), pins, s.roles, match.max_matches, &s.matches) catch |e| switch (e) {
                    error.Bounded => break :scan true,
                    error.OutOfMemory => return error.OutOfMemory,
                };
                const p_from, _ = lib.partsOf(@intCast(v));
                for (0..s.matches.len()) |k| {
                    const set = try keys.allocator().dupe(u32, s.matches.groupsOf(@intCast(k)));
                    std.mem.sort(u32, set, {}, std.sort.asc(u32));
                    try sets.put(gpa, std.mem.sliceAsBytes(set), {});
                }
                for (0..s.matches.len()) |k| for (s.matches.groupsOf(@intCast(k)), 0..) |g, i| {
                    const part = p_from + @as(u32, @intCast(i));
                    const b_from, const b_to = lib.boundsOf(part);
                    for (b_from..b_to) |b| {
                        const measured, const limit = measureOf(nl, lib, g, @intCast(b)) orelse break :scan true;
                        const bad = if (lib.bound_sense.items[b] == .at_least) measured.raw < limit.raw else measured.raw > limit.raw;
                        if (!bad) continue;
                        const key: [3]u32 = .{ g, lib.written.items[part], @intCast(b - b_from) };
                        if ((try seen.getOrPut(gpa, key)).found_existing) continue;
                        try r.deviceViolation(design, nl.membersOf(g)[0], rule, severity, measured, limit);
                    }
                };
            }
        } else false;
        try finish(r, rule, before, refused, sets.count());
    }
}

/// Group `g`'s measure for bound `b`, and the bound as a measurement of
/// the same kind; null when the group has no such measure.
fn measureOf(nl: *const Netlist, lib: *const Library, g: u32, b: u32) ?[2]Measurement {
    const value = lib.bound_value.items[b];
    const at_least = lib.bound_sense.items[b] == .at_least;
    return switch (lib.bound_param.items[b]) {
        .w => .{ .length(nl.w.items[g] orelse return null), .length(value) },
        .l => .{ .length((if (at_least) nl.l_min.items[g] else nl.l_max.items[g]) orelse return null), .length(value) },
        .nf => .{ .count(nl.nf.items[g] orelse return null), .count(std.math.cast(u32, value) orelse return null) },
        .area => .{ .area(nl.area.items[g] orelse return null), .area(value) },
    };
}

/// A row's run: refused (its findings dropped) or ran.
fn finish(r: Record, rule: geom.StrId, before: u32, refused: bool, examined: usize) Allocator.Error!void {
    if (refused) {
        r.out.truncate(before);
        return r.run(rule, before, .refused, 0);
    }
    try r.run(rule, before, .ran, examined);
}

/// The supply pairs a clamp must join: the power intent's domains' primary
/// power and ground when it states domains, else every declared power and
/// ground of one voltage domain; ascending, once each.
fn supplyPairsInto(gpa: Allocator, intent: *const IntentMap, power_intent: *const PowerIntent, out: *std.ArrayList([2]u32)) Allocator.Error!void {
    out.clearRetainingCapacity();
    if (power_intent.domain_power.items.len > 0) {
        for (power_intent.domain_power.items, power_intent.domain_ground.items) |p, g| if (p != .none and g != .none) {
            try out.append(gpa, .{ @backingInt(p), @backingInt(g) });
        };
    } else {
        const nets = intent.supply_net.items;
        for (nets, intent.supply_role.items, intent.supply_domain.items) |p, pr, pd| if (pr == .power) {
            for (nets, intent.supply_role.items, intent.supply_domain.items) |g, gr, gd| if (gr == .ground and gd == pd) {
                try out.append(gpa, .{ @backingInt(p), @backingInt(g) });
            };
        };
    }
    std.mem.sort([2]u32, out.items, {}, lessPair);
    var n: usize = 0;
    for (out.items, 0..) |pair, i| if (i == 0 or !std.mem.eql(u32, &pair, &out.items[n - 1])) {
        out.items[n] = pair;
        n += 1;
    };
    out.shrinkRetainingCapacity(n);
}

fn lessPair(_: void, a: [2]u32, b: [2]u32) bool {
    return a[0] < b[0] or (a[0] == b[0] and a[1] < b[1]);
}

// ---- tests ----

test {
    _ = library;
    _ = graph;
    _ = match;
}
