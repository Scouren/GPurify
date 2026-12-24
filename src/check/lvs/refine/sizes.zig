//! What sizes tell apart: devices that look alike from every net fall into
//! groups whose values of one parameter no tolerance bridges, and a match
//! pairs a device only within its group. In: a settled `Partition`. Out: the
//! same, settled, with those groups in classes of their own. It runs before
//! any tie-break, so trial.zig's search is left with devices whose sizes
//! agree.
//!
//! A match, when there is one, maps every group onto a group, so no split
//! here can hide it. Without one the sizes contradict the wiring somewhere.
//! A split is therefore a trial, judged by the pairs it forces to disagree
//! (`Cost`): one that forces none is kept, and where every split left does,
//! the one that forces the fewest. A wrong size is then left in a class with
//! the device it belongs to, and the verdict names the size.
//!
//! Contents:
//! - `pub const max_refused: u32`
//! - `pub fn splitBySize(p: *Partition, gpa: Allocator, sides: Sides, max_rounds: u32, tolerance: f64, pass_no: *u32, uneven: *std.ArrayList(u32)) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const Param = @import("../graph.zig").Param;
const controls = @import("../controls.zig");
const part = @import("partition.zig");
const Partition = part.Partition;
const Sides = part.Sides;
const settle = @import("trial.zig").settle;

/// The most splits taken back in one comparison. Only a mismatch takes any
/// back; past this its remaining classes go to the tie-break as they are.
pub const max_refused: u32 = 4096;

const Error = Allocator.Error || error{RoundLimit};

/// One device of a class and its value of the parameter at hand.
const Sized = struct {
    value: f64,
    node: u32,

    fn less(_: void, a: Sized, b: Sized) bool {
        return if (a.value != b.value) a.value < b.value else a.node < b.node;
    }
};

/// A run of `Splitter.sized` whose values agree one with the next.
const Group = struct { from: u32, len: u32, layout: u32 };

/// What a class, however it is paired, leaves wrong. The parts of a class
/// together leave as much or more.
const Cost = struct {
    /// Nodes one side holds more of.
    unpaired: u32 = 0,
    /// Pairs whose sizes disagree.
    disagree: u32 = 0,

    fn add(a: *Cost, b: Cost) void {
        a.unpaired += b.unpaired;
        a.disagree += b.disagree;
    }
};

/// A split `splitCheapest` may keep: one group of one parameter of a class.
const Choice = struct { cost: u32, class: u32, name: StrId, group: u32 };

const Splitter = struct {
    p: *Partition,
    gpa: Allocator,
    sides: Sides,
    max_rounds: u32,
    tolerance: f64,
    pass_no: *u32,
    /// A class's values, ascending, and its groups; `groupsOf` fills both.
    sized: std.ArrayList(Sized) = .empty,
    groups: std.ArrayList(Group) = .empty,
    /// The groups a split carves, while `sized` stays as it is.
    carved: std.ArrayList(Group) = .empty,
    /// The values `costOf` reads.
    scratch: std.ArrayList(Sized) = .empty,
    /// One entry per class.
    cost: std.ArrayList(Cost) = .empty,
    /// Classes to look at, a class again each time a split changed it.
    todo: std.ArrayList(u32) = .empty,
    /// Classes with a split that was taken back.
    refused: std.ArrayList(u32) = .empty,
    changed: std.ArrayList(u32) = .empty,
    taken_back: u32 = 0,

    fn deinit(s: *Splitter) void {
        inline for (.{ "sized", "groups", "carved", "scratch", "cost", "todo", "refused", "changed" }) |f| @field(s, f).deinit(s.gpa);
    }

    /// Splits until no class splits further, or `max_refused` is spent.
    fn run(s: *Splitter) Error!void {
        for (0..s.p.start.items.len) |c| {
            try s.cost.append(s.gpa, try s.costOf(@intCast(c)));
            try s.todo.append(s.gpa, @intCast(c));
        }
        var at: usize = 0;
        while (s.taken_back < max_refused) {
            while (at < s.todo.items.len and s.taken_back < max_refused) : (at += 1) try s.splitFree(s.todo.items[at]);
            if (!try s.splitCheapest()) return;
        }
    }

    /// Keeps the first split of `class` that forces no pair to disagree:
    /// by one parameter into all its even groups, else one group alone.
    fn splitFree(s: *Splitter, class: u32) Error!void {
        const reference = lowestReference(s.p, s.sides, class) orelse return;
        var refused = false;
        for (s.sides.reference.paramsOf(reference)) |stated| {
            if (!try s.groupsOf(class, reference, stated.name)) continue;
            if (try s.attempt(class, s.carved.items, 0) == 0) return;
            refused = true;
            if (s.carved.items.len == 1) continue;
            for (s.carved.items) |*group| if (try s.attempt(class, group[0..1], 0) == 0) return;
        }
        if (refused) try s.refused.append(s.gpa, class);
    }

    /// Of the splits taken back, keeps the one that forces the fewest pairs
    /// to disagree, the first of equals. False when there is none.
    fn splitCheapest(s: *Splitter) Error!bool {
        var best: ?Choice = null;
        std.mem.sortUnstable(u32, s.refused.items, {}, std.sort.asc(u32));
        for (s.refused.items, 0..) |class, i| {
            if (i > 0 and s.refused.items[i - 1] == class) continue;
            const reference = lowestReference(s.p, s.sides, class) orelse continue;
            for (s.sides.reference.paramsOf(reference)) |stated| {
                if (!try s.groupsOf(class, reference, stated.name)) continue;
                for (s.carved.items, 0..) |*group, g| {
                    if (s.taken_back >= max_refused) break;
                    const cost = try s.attempt(class, group[0..1], null) orelse continue;
                    if (best == null or cost < best.?.cost) best = .{ .cost = cost, .class = class, .name = stated.name, .group = @intCast(g) };
                }
            }
        }
        const b = best orelse return false;
        const has = try s.groupsOf(b.class, lowestReference(s.p, s.sides, b.class).?, b.name);
        assert(has);
        try s.todo.appendSlice(s.gpa, s.refused.items);
        s.refused.clearRetainingCapacity();
        const kept = try s.attempt(b.class, s.carved.items[b.group..][0..1], b.cost);
        assert(kept.? == b.cost);
        return true;
    }

    /// Carves `groups` out of `class` and settles. Returns how many more
    /// pairs then disagree, null when that leaves a node more unpaired.
    /// Kept when that is at most `most`, else taken back.
    fn attempt(s: *Splitter, class: u32, groups: []const Group, most: ?u32) Error!?u32 {
        const p = s.p;
        assert(p.dirty.items.len == 0 and groups.len > 0);
        const fresh = p.start.items.len;
        const deficit = p.deficit;
        p.trial = true;
        p.log.clearRetainingCapacity();
        p.next_dirty.clearRetainingCapacity();
        var end = p.start.items[class] + p.size.items[class];
        for (groups) |g| {
            for (s.sized.items[g.from..][0..g.len]) |it| {
                end -= 1;
                try p.place(s.gpa, it.node, end);
            }
            try p.carve(s.gpa, class, end, g.len, s.sides.split);
        }
        std.mem.swap(std.ArrayList(u32), &p.dirty, &p.next_dirty);
        const ok = try settle(p, s.gpa, s.sides, s.max_rounds, s.pass_no);
        p.trial = false;
        if (!ok) return error.RoundLimit;

        const more = try s.costMore(fresh);
        if (more != null and most != null and more.? <= most.?) {
            for (s.changed.items) |c| {
                if (c < s.cost.items.len) s.cost.items[c] = try s.costOf(c) else try s.cost.append(s.gpa, try s.costOf(c));
            }
            try s.todo.appendSlice(s.gpa, s.changed.items);
            assert(s.cost.items.len == p.start.items.len);
        } else {
            p.undo();
            p.deficit = deficit;
            s.taken_back += 1;
        }
        return more;
    }

    /// How many more pairs disagree in the classes the log changed and those
    /// from `fresh` on than before, null when more nodes are unpaired. Lists
    /// the classes in `changed`, ascending, each once.
    fn costMore(s: *Splitter, fresh: usize) Allocator.Error!?u32 {
        s.changed.clearRetainingCapacity();
        for (s.p.log.items) |change| switch (change) {
            .carve => |parent| if (parent < fresh) try s.changed.append(s.gpa, parent),
            .swap, .start => {},
        };
        std.mem.sortUnstable(u32, s.changed.items, {}, std.sort.asc(u32));
        var kept: usize = 0;
        for (s.changed.items) |c| {
            if (kept > 0 and s.changed.items[kept - 1] == c) continue;
            s.changed.items[kept] = c;
            kept += 1;
        }
        s.changed.shrinkRetainingCapacity(kept);
        var before: Cost = .{};
        for (s.changed.items) |c| before.add(s.cost.items[c]);
        for (fresh..s.p.start.items.len) |c| try s.changed.append(s.gpa, @intCast(c));
        var after: Cost = .{};
        for (s.changed.items) |c| after.add(try s.costOf(c));
        assert(after.unpaired >= before.unpaired);
        if (after.unpaired > before.unpaired) return null;
        return after.disagree - before.disagree;
    }

    /// The pairs that disagree are counted for the parameter that is worst:
    /// those its groups leave over.
    fn costOf(s: *Splitter, class: u32) Allocator.Error!Cost {
        const layout = s.p.layout_size.items[class];
        const other = s.p.size.items[class] - layout;
        const pairs = @min(layout, other);
        var cost: Cost = .{ .unpaired = @max(layout, other) - pairs };
        const reference = lowestReference(s.p, s.sides, class) orelse return cost;
        for (s.sides.reference.paramsOf(reference)) |stated| {
            if (!try valuesInto(s.gpa, s.p, s.sides, class, stated.name, &s.scratch)) continue;
            const within = s.boundOf(reference, stated.name);
            var agree: u32 = 0;
            var from: u32 = 0;
            while (from < s.scratch.items.len) {
                const g = groupAt(s.scratch.items, from, within, s.sides.split);
                agree += @min(g.layout, g.len - g.layout);
                from += g.len;
            }
            cost.disagree = @max(cost.disagree, pairs - agree);
        }
        return cost;
    }

    /// Fills `groups` with those of `class` by `name`, and `carved` with the
    /// even ones, all but the longest when every group is. False when that
    /// leaves nothing to carve.
    fn groupsOf(s: *Splitter, class: u32, reference: u32, name: StrId) Allocator.Error!bool {
        s.groups.clearRetainingCapacity();
        s.carved.clearRetainingCapacity();
        if (!try valuesInto(s.gpa, s.p, s.sides, class, name, &s.sized)) return false;
        const within = s.boundOf(reference, name);
        var from: u32 = 0;
        var longest: ?usize = null;
        while (from < s.sized.items.len) {
            const g = groupAt(s.sized.items, from, within, s.sides.split);
            from += g.len;
            try s.groups.append(s.gpa, g);
            if (2 * g.layout != g.len) continue;
            if (longest == null or g.len > s.carved.items[longest.?].len) longest = s.carved.items.len;
            try s.carved.append(s.gpa, g);
        }
        if (s.carved.items.len == s.groups.items.len) _ = s.carved.orderedRemove(longest.?);
        return s.carved.items.len > 0;
    }

    fn boundOf(s: *const Splitter, reference: u32, name: StrId) controls.Bound {
        const g = s.sides.reference;
        return controls.bound(s.sides.controls, s.sides.names.tolerance(name, s.tolerance), g.device_kind.items[reference], g.device_model.items[reference], name);
    }

    /// The layout devices left in a class with more of one size on one side
    /// than the other, but with a reference device of their own size there.
    fn unevenInto(s: *Splitter, out: *std.ArrayList(u32)) Allocator.Error!void {
        for (s.cost.items, 0..) |cost, class| {
            if (cost.disagree == 0) continue;
            const reference = lowestReference(s.p, s.sides, @intCast(class)).?;
            for (s.sides.reference.paramsOf(reference)) |stated| {
                _ = try s.groupsOf(@intCast(class), reference, stated.name);
                for (s.groups.items) |g| {
                    if (2 * g.layout == g.len or g.layout == g.len) continue;
                    for (s.sized.items[g.from..][0..g.len]) |it| if (it.node < s.sides.split) try out.append(s.gpa, it.node);
                }
            }
        }
        std.mem.sortUnstable(u32, out.items, {}, std.sort.asc(u32));
    }
};

/// Splits every class of devices by each parameter all its members state,
/// where consecutive values disagree by the verdict's own bound, and settles
/// after each. `uneven` gets the layout devices whose size one side holds
/// more of, for the tie-break to pair first. False when a settle runs out of
/// `max_rounds`.
pub fn splitBySize(p: *Partition, gpa: Allocator, sides: Sides, max_rounds: u32, tolerance: f64, pass_no: *u32, uneven: *std.ArrayList(u32)) Allocator.Error!bool {
    assert(p.dirty.items.len == 0 and !p.trial);
    uneven.clearRetainingCapacity();
    if (sides.models_aside) return true;
    var s: Splitter = .{ .p = p, .gpa = gpa, .sides = sides, .max_rounds = max_rounds, .tolerance = tolerance, .pass_no = pass_no };
    defer s.deinit();
    s.run() catch |e| switch (e) {
        error.RoundLimit => return false,
        error.OutOfMemory => return error.OutOfMemory,
    };
    p.assertValid(sides.split);
    try s.unevenInto(uneven);
    return true;
}

// ---- private ----

/// The lowest reference device of a class with devices of both sides,
/// numbered in its own graph. Null for any other class.
fn lowestReference(p: *const Partition, sides: Sides, class: u32) ?u32 {
    const layout = p.layout_size.items[class];
    if (layout == 0 or layout == p.size.items[class]) return null;
    var lowest: u32 = std.math.maxInt(u32);
    for (p.member.items[p.start.items[class]..][0..p.size.items[class]]) |n| {
        if (n >= sides.split) lowest = @min(lowest, n - sides.split);
    }
    return if (lowest < sides.reference.deviceCount()) lowest else null;
}

/// Each member's value of `name`, ascending. False for a diffusion, which
/// reads either way round, and when a member does not state `name` or
/// states it below zero or as `NaN`, which the bound does not order.
fn valuesInto(gpa: Allocator, p: *const Partition, sides: Sides, class: u32, name: StrId, out: *std.ArrayList(Sized)) Allocator.Error!bool {
    out.clearRetainingCapacity();
    if (sides.names.across(name) != name) return false;
    for (p.member.items[p.start.items[class]..][0..p.size.items[class]]) |n| {
        const params = if (n < sides.split) sides.layout.paramsOf(n) else sides.reference.paramsOf(n - sides.split);
        const value = valueOf(params, name) orelse return false;
        if (!(value >= 0.0)) return false;
        try out.append(gpa, .{ .value = value, .node = n });
    }
    std.mem.sortUnstable(Sized, out.items, {}, Sized.less);
    return true;
}

fn valueOf(params: []const Param, name: StrId) ?f64 {
    for (params) |q| if (q.name == name) return q.value;
    return null;
}

/// The group starting at `from`: up to the first value that disagrees with
/// the one before it. Two values that agree have only agreeing neighbours
/// between them, so they are always in one group.
fn groupAt(sized: []const Sized, from: u32, within: controls.Bound, split: u32) Group {
    var end = from + 1;
    while (end < sized.len and within.agree(sized[end - 1].value, sized[end].value)) end += 1;
    var layout: u32 = 0;
    for (sized[from..end]) |it| layout += @intFromBool(it.node < split);
    return .{ .from = from, .len = end - from, .layout = layout };
}
