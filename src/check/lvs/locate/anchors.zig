//! The pairs a mismatch leaves beyond doubt: nodes whose surroundings are
//! like no other's on their own side and the same on both. In: two graphs.
//! Out: a label a node, two nodes of one label alike as far as was looked,
//! and the pairs. Labels start from a device's kind, model and sizes and
//! take in the neighbours' labels round by round, as refinement does (C.
//! Ebeling, "GeminiII", ICCAD 1988, doi:10.1109/ICCAD.1988.122520), with two
//! differences that keep an error where it is: a neighbour whose label one
//! side holds more of counts in the sum as a terminal only, and a label left
//! with one node a side is a pair at once and never looked at again.
//!
//! Contents:
//! - `pub const unpaired: u32`, `pub const max_depth: u32`
//! - `pub const Bases = struct { exact, kind: []u64 }`, `pub fn basesInto(gpa: Allocator, sides: Sides, tolerance: f64, out: Bases) Allocator.Error!void`
//! - `pub fn labelsInto(gpa: Allocator, sides: Sides, exact: []const u64, label: []u32, mate: []u32) Allocator.Error!void`
//! - private `SumCtx`: its `visit` is `pub` only because `Sides.forEachNeighbour` looks it up at comptime

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const StrId = @import("geom").StrId;
const TerminalRole = @import("../../topology/device.zig").TerminalRole;
const graph = @import("../graph.zig");
const bound = @import("../controls.zig").bound;
const partition = @import("../refine/partition.zig");
const Sides = partition.Sides;
const mix = partition.mix;

/// A node no pair holds.
pub const unpaired: u32 = std.math.maxInt(u32);

/// How many terminals away a node's surroundings are looked at. Pairs
/// further from every other are left to the growth (root.zig).
pub const max_depth: u32 = 64;

/// What two nodes must share before anything around them is asked: for a
/// device kind, model and the sizes the verdict tells apart, or the kind
/// alone; for a net its seed, both times.
pub const Bases = struct { exact: []u64, kind: []u64 };

/// Rounds without a new pair after which no more are looked for.
const idle_rounds = 8;

/// One device's model, or its value of one parameter.
const Stated = struct {
    /// What the device is without it: only equals are compared.
    of: u64,
    name: StrId,
    value: f64,
    node: u32,

    fn less(_: void, a: Stated, b: Stated) bool {
        if (a.of != b.of) return a.of < b.of;
        if (a.name != b.name) return @backingInt(a.name) < @backingInt(b.name);
        if (a.value != b.value) return a.value < b.value;
        return a.node < b.node;
    }
};

/// An unpaired node, its label and what its neighbours' labels sum to.
const Seen = struct {
    label: u32,
    sum: u64,
    node: u32,

    fn less(_: void, a: Seen, b: Seen) bool {
        if (a.label != b.label) return a.label < b.label;
        if (a.sum != b.sum) return a.sum < b.sum;
        return a.node < b.node;
    }

    fn same(a: Seen, b: Seen) bool {
        return a.label == b.label and a.sum == b.sum;
    }
};

const SumCtx = struct {
    label: []const u32,
    even: []const bool,
    split: u32,
    sum: u64 = 0,
    terminals: u32 = 0,

    pub fn visit(c: *SumCtx, role: TerminalRole, next: u32) void {
        c.terminals += 1;
        const label = c.label[next];
        if (label < c.split or c.even[label - c.split]) c.sum +%= partition.edge(role, label);
    }
};

/// Fills `out`, one row a node. Two devices whose sizes agree share `exact`
/// whatever lies between: consecutive values of one parameter share a group
/// while the verdict's bound joins them, as in refine/sizes.zig. A model or
/// a size that only one side has tells nothing: were every size of the
/// layout wrong, no device would have a partner.
pub fn basesInto(gpa: Allocator, sides: Sides, tolerance: f64, out: Bases) Allocator.Error!void {
    var stated: std.ArrayList(Stated) = .empty;
    defer stated.deinit(gpa);
    const graphs = [_]struct { *const graph.Graph, u32 }{ .{ sides.layout, 0 }, .{ sides.reference, sides.split } };
    for (graphs) |side| {
        const g, const offset = side;
        for (g.device_kind.items, g.device_model.items, out.kind[offset..][0..g.deviceCount()], offset..) |kind, model, *of, node| {
            of.* = mix(1 + graph.kindCode(kind));
            try stated.append(gpa, .{ .of = of.*, .name = model, .value = 0.0, .node = @intCast(node) });
        }
        for (out.kind[offset + g.deviceCount() ..][0..g.netCount()], offset + g.deviceCount()..) |*of, node| {
            const seed: u64 = if (node < sides.seeds.len) sides.seeds[node] else graph.no_net;
            of.* = mix(seed << 32 | 1 << 31);
        }
    }
    @memcpy(out.exact, out.kind);
    if (!sides.models_aside) tell(sides, tolerance, stated.items, out.exact);
    stated.clearRetainingCapacity();
    for (graphs) |side| {
        const g, const offset = side;
        for (out.exact[offset..][0..g.deviceCount()], 0..) |of, d| for (g.paramsOf(@intCast(d))) |p| {
            // A diffusion reads either way round; the bound orders no value
            // below zero and no `NaN`.
            if (sides.names.across(p.name) != p.name or !(p.value >= 0.0)) continue;
            try stated.append(gpa, .{ .of = of, .name = p.name, .value = p.value, .node = offset + @as(u32, @intCast(d)) });
        };
    }
    tell(sides, tolerance, stated.items, out.exact);
}

/// Labels every node and pairs those a label holds one of on each side,
/// `mate` each other's node. A pair's label is its layout node, below
/// `sides.split`; any other's is at or past it. Two nets of different seeds
/// never pair.
pub fn labelsInto(gpa: Allocator, sides: Sides, exact: []const u64, label: []u32, mate: []u32) Allocator.Error!void {
    assert(exact.len == label.len and label.len == mate.len);
    @memset(mate, unpaired);
    const even = try gpa.alloc(bool, label.len);
    defer gpa.free(even);
    var seen: std.ArrayList(Seen) = .empty;
    defer seen.deinit(gpa);
    // The first round tells nets by nothing and devices by their base.
    for (0..label.len) |node| try seen.append(gpa, .{ .label = 0, .sum = if (isNet(sides, @intCast(node))) 0 else exact[node], .node = @intCast(node) });
    var labels: usize = 0;
    var idle: u32 = 0;
    for (0..max_depth) |depth| {
        std.mem.sortUnstable(Seen, seen.items, {}, Seen.less);
        var count: u32 = 0;
        var paired = false;
        var from: usize = 0;
        while (from < seen.items.len) {
            var to = from;
            var layout: usize = 0;
            while (to < seen.items.len and seen.items[to].same(seen.items[from])) : (to += 1) layout += @intFromBool(seen.items[to].node < sides.split);
            const run = seen.items[from..to];
            from = to;
            const other = run.len - layout;
            even[count] = layout > 0 and other > 0 and 8 * @max(layout, other) <= 8 * @min(layout, other) + run.len;
            const told = depth > 0 or !isNet(sides, run[0].node);
            if (told and layout == 1 and other == 1 and exact[run[0].node] == exact[run[1].node]) {
                const a, const b = .{ run[0].node, run[1].node };
                mate[a] = b;
                mate[b] = a;
                label[a] = a;
                label[b] = a;
                paired = true;
                continue;
            }
            for (run) |s| label[s.node] = sides.split + count;
            count += 1;
        }
        idle = if (paired) 0 else idle + 1;
        if (idle > idle_rounds or (!paired and count == labels)) return;
        labels = count;
        seen.clearRetainingCapacity();
        for (label, mate, 0..) |l, m, node| {
            if (m != unpaired) continue;
            var sum: SumCtx = .{ .label = label, .even = even, .split = sides.split };
            sides.forEachNeighbour(@intCast(node), &sum);
            try seen.append(gpa, .{ .label = l, .sum = sum.sum +% mix(sum.terminals), .node = @intCast(node) });
        }
    }
}

// ---- private ----

fn isNet(sides: Sides, node: u32) bool {
    return if (node < sides.split) node >= sides.layout.deviceCount() else node - sides.split >= sides.reference.deviceCount();
}

/// Adds to each device's `base` the run of agreeing values its own is in,
/// for the runs both sides are in.
fn tell(sides: Sides, tolerance: f64, stated: []Stated, base: []u64) void {
    std.mem.sortUnstable(Stated, stated, {}, Stated.less);
    var from: usize = 0;
    while (from < stated.len) {
        var to = from + 1;
        while (to < stated.len and joins(sides, tolerance, stated[to - 1], stated[to])) to += 1;
        const run = stated[from..to];
        var layout: usize = 0;
        for (run) |s| layout += @intFromBool(s.node < sides.split);
        if (layout != 0 and layout != run.len) {
            for (run) |s| base[s.node] +%= mix(@as(u64, @backingInt(s.name)) << 32 ^ from);
        }
        from = to;
    }
}

/// Whether the next value up, `b`, is one the verdict takes for `a`.
fn joins(sides: Sides, tolerance: f64, a: Stated, b: Stated) bool {
    if (a.of != b.of or a.name != b.name) return false;
    const g, const d = if (b.node < sides.split) .{ sides.layout, b.node } else .{ sides.reference, b.node - sides.split };
    return bound(sides.controls, sides.names.tolerance(b.name, tolerance), g.device_kind.items[d], g.device_model.items[d], b.name).agree(a.value, b.value);
}
