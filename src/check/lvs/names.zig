//! User names and equivalence points (report id L23). `lvs non_user_name`
//! patterns mark the net names a tool generated (`n#`, `net*`): those
//! names seed no pairing and break no tie. `lvs equivalence_points` makes
//! every user name both sides give a net seed the pairing: the layout net
//! labelled with it and the reference net of that name start in one class,
//! as `lvs same_nets` rows do. A net on no device, an unused port's, has its
//! name alone to pair it by, so it seeds without a statement. In: the two
//! reduced graphs, the deck's patterns and the run's string table. Out:
//! seeds appended after the ports' and `same_nets`'s, and the names
//! refinement reads.
//!
//! A pattern matches the whole name: `*` any run, `?` one byte, `#` a run
//! of ASCII digits, none included (Calibre's `^n[0-9]*$` is `n#`), every
//! other byte itself. GPurify's own syntax: Calibre's is a regular
//! expression, unpublished beyond its manual.
//!
//! Contents:
//! - `pub fn nameMatches(pattern: []const u8, text: []const u8, any_case: bool) bool`
//! - `pub fn isUserName(patterns: []const []const u8, any_case: bool, strings: ?*const StrTable, name: StrId) bool`
//! - `pub fn userNamesInto(gpa: Allocator, g: *Graph, patterns: []const []const u8, any_case: bool, strings: ?*const StrTable, saved: *std.ArrayList(?StrId)) Allocator.Error!void`
//! - `pub fn equivalenceSeedsInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, first: u32, seeds: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn idleSeedsInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, seeds: *std.ArrayList(u32)) Allocator.Error!void`
//! - `pub fn leaveIdleOut(gpa: Allocator, layout: *const Graph, reference: *const Graph, seeds: *std.ArrayList(u32)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const StrId = geom.StrId;
const StrTable = geom.StrTable;
const max_name_pattern = @import("ingest").deck.max_name_pattern;
const graph = @import("graph.zig");
const Graph = graph.Graph;
const no_net = graph.no_net;
const no_part = graph.no_part;
const verdict = @import("verdict.zig");

/// Whether `pattern` matches the whole of `text`, ASCII letters without
/// case under `any_case`: a bit per pattern position, advanced byte by byte, so linear in each and no allocation.
pub fn nameMatches(pattern: []const u8, text: []const u8, any_case: bool) bool {
    assert(pattern.len <= max_name_pattern);
    var live = closure(pattern, 1);
    for (text) |c| {
        var next: u128 = 0;
        for (pattern, 0..) |p, i| {
            if (live & bit(i) == 0) continue;
            switch (p) {
                '*' => next |= bit(i),
                '#' => if (std.ascii.isDigit(c)) {
                    next |= bit(i);
                },
                '?' => next |= bit(i + 1),
                else => if (p == c or (any_case and std.ascii.toLower(p) == std.ascii.toLower(c))) {
                    next |= bit(i + 1);
                },
            }
        }
        live = closure(pattern, next);
        if (live == 0) return false;
    }
    assert(pattern.len < 128);
    return live & bit(pattern.len) != 0;
}

/// Whether `name` is a user's: no pattern matches it. With no patterns
/// every name is; with patterns the string table must be given.
pub fn isUserName(patterns: []const []const u8, any_case: bool, strings: ?*const StrTable, name: StrId) bool {
    assert(patterns.len == 0 or strings != null);
    if (patterns.len == 0) return true;
    const text = strings.?.resolve(name);
    for (patterns) |p| if (nameMatches(p, text, any_case)) return false;
    return true;
}

/// Saves `g`'s net names to `saved` and blanks every one no user gave;
/// `std.mem.swap` of the two puts them back.
pub fn userNamesInto(gpa: Allocator, g: *Graph, patterns: []const []const u8, any_case: bool, strings: ?*const StrTable, saved: *std.ArrayList(?StrId)) Allocator.Error!void {
    assert(patterns.len == 0 or strings != null);
    saved.clearRetainingCapacity();
    try saved.appendSlice(gpa, g.net_name.items);
    for (g.net_name.items) |*name| {
        if (name.*) |n| if (!isUserName(patterns, any_case, strings, n)) {
            name.* = null;
        };
    }
    assert(saved.items.len == g.net_name.items.len);
}

/// Seeds every net whose name the other side gives a net too, the pair
/// sharing rank `first + i` for the `i`-th such name ascending; a net
/// already seeded keeps its seed. `seeds` is sized for the two graphs, as
/// `portSeedsInto` lays it out, when it is empty.
pub fn equivalenceSeedsInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, first: u32, seeds: *std.ArrayList(u32)) Allocator.Error!void {
    const split = layout.deviceCount() + layout.netCount();
    const total = @as(usize, split) + reference.deviceCount() + reference.netCount();
    if (seeds.items.len == 0) try seeds.appendNTimes(gpa, no_net, total);
    assert(seeds.items.len == total);
    var common: std.ArrayList(u32) = .empty;
    defer common.deinit(gpa);
    for (layout.net_name.items) |name| if (name) |n| try common.append(gpa, @backingInt(n));
    std.mem.sortUnstable(u32, common.items, {}, std.sort.asc(u32));
    var theirs: std.ArrayList(u32) = .empty;
    defer theirs.deinit(gpa);
    for (reference.net_name.items) |name| if (name) |n| try theirs.append(gpa, @backingInt(n));
    std.mem.sortUnstable(u32, theirs.items, {}, std.sort.asc(u32));
    // Names on both sides, each once.
    var kept: usize = 0;
    for (common.items) |n| {
        if (kept > 0 and common.items[kept - 1] == n) continue;
        if (std.sort.binarySearch(u32, theirs.items, n, order) == null) continue;
        common.items[kept] = n;
        kept += 1;
    }
    common.shrinkRetainingCapacity(kept);
    const sides = [_]struct { g: *const Graph, base: usize }{
        .{ .g = layout, .base = layout.deviceCount() },
        .{ .g = reference, .base = split + reference.deviceCount() },
    };
    for (sides) |side| for (side.g.net_name.items, 0..) |name, net| {
        const n = name orelse continue;
        const at = std.sort.binarySearch(u32, common.items, @backingInt(n), order) orelse continue;
        const slot = &seeds.items[side.base + net];
        if (slot.* == no_net) slot.* = first + @as(u32, @intCast(at));
    };
}

/// Seeds every net on no device that needs a partner
/// (`verdict.needsPartner`), by its name: one with the other side's idle net
/// of that name, or on its own when there is none, past the ranks `seeds`
/// holds. No other net is told apart from it, neither a floating wire nor
/// a second unused port. `seeds` is sized as `equivalenceSeedsInto` sizes it.
pub fn idleSeedsInto(gpa: Allocator, layout: *const Graph, reference: *const Graph, seeds: *std.ArrayList(u32)) Allocator.Error!void {
    const split = layout.deviceCount() + layout.netCount();
    const total = @as(usize, split) + reference.deviceCount() + reference.netCount();
    const Idle = struct { name: u32, node: u32 };
    var idle: std.ArrayList(Idle) = .empty;
    defer idle.deinit(gpa);
    for ([_]*const Graph{ layout, reference }, [_]verdict.Side{ .layout, .reference }, [_]u32{ layout.deviceCount(), split + reference.deviceCount() }) |g, side, base| {
        for (g.net_name.items, 0..) |name, n| if (name) |id| {
            if (g.terminalsOn(@intCast(n)).devices.len == 0 and verdict.needsPartner(side, g, @intCast(n))) try idle.append(gpa, .{ .name = @backingInt(id), .node = base + @as(u32, @intCast(n)) });
        };
    }
    if (idle.items.len == 0) return;
    if (seeds.items.len == 0) try seeds.appendNTimes(gpa, no_net, total);
    assert(seeds.items.len == total);
    var rank: u32 = 0;
    for (seeds.items) |s| if (s != no_net) {
        rank = @max(rank, s + 1);
    };
    std.mem.sortUnstable(Idle, idle.items, {}, struct {
        fn less(_: void, a: Idle, b: Idle) bool {
            return a.name < b.name or (a.name == b.name and a.node < b.node);
        }
    }.less);
    for (idle.items, 0..) |net, i| {
        if (i > 0 and idle.items[i - 1].name != net.name) rank += 1;
        if (seeds.items[net.node] == no_net) seeds.items[net.node] = rank;
    }
}

/// Leaves out of refinement (`graph.no_part`) every net on no device that
/// needs no partner (`verdict.needsPartner`) and has no seed: any number of
/// them on one side goes with any number on the other, so they may be in no
/// class, whose sizes are compared. After every other seed; the graphs'
/// names are the whole ones, as the report reads them.
pub fn leaveIdleOut(gpa: Allocator, layout: *const Graph, reference: *const Graph, seeds: *std.ArrayList(u32)) Allocator.Error!void {
    const split = layout.deviceCount() + layout.netCount();
    const total = @as(usize, split) + reference.deviceCount() + reference.netCount();
    assert(seeds.items.len == 0 or seeds.items.len == total);
    for ([_]*const Graph{ layout, reference }, [_]verdict.Side{ .layout, .reference }, [_]u32{ layout.deviceCount(), split + reference.deviceCount() }) |g, side, base| {
        for (0..g.netCount()) |n| {
            if (verdict.needsPartner(side, g, @intCast(n))) continue;
            if (seeds.items.len == 0) try seeds.appendNTimes(gpa, no_net, total);
            const seed = &seeds.items[base + n];
            if (seed.* == no_net) seed.* = no_part;
        }
    }
}

// ---- private ----

fn bit(i: usize) u128 {
    assert(i < 128);
    return @as(u128, 1) << @intCast(i);
}

/// `live` with every position a `*` or `#` could skip to, each matching an
/// empty run.
fn closure(pattern: []const u8, live: u128) u128 {
    var out = live;
    for (pattern, 0..) |p, i| {
        if ((p == '*' or p == '#') and out & bit(i) != 0) out |= bit(i + 1);
    }
    assert(out & live == live);
    return out;
}

fn order(want: u32, item: u32) std.math.Order {
    return std.math.order(want, item);
}
