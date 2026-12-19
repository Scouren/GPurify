//! What a walked RLC `dynamic_ir_drop` row leaves for the report (catalog
//! ERC-E11, report E22): each load's worst drop and when, each feed's
//! peak current and steepest di/dt and when, and, on request, the drop at
//! each dynamic net's worst node at every step. In: the grid, the posed
//! circuit and the walk's `Response`. Out: a `DynamicOut` the caller owns
//! and the report writers read (gpurify/export/dynamic.zig).
//!
//! A load is an instance where the grid's loads are simulated terminals
//! (its worst over its terminals' nodes, the first on a tie), else a node
//! drawing current on a net that states `dynamic`, unnamed; a feed is one
//! on such a net (a load's far end held as a sink is none). Drops are
//! magnitudes, mV: a ground net's bounce reads as its drop does. A feed's
//! current is the one it delivers, static plus dynamic, µA; its di/dt is
//! the dynamic current's change over one step, µA/ps. The probes are each
//! dynamic net's worst node, in net order; a wave row is the time, ps,
//! then each probe's drop, mV, signed as the walk's.
//!
//! Contents:
//! - `pub const DynamicOut = struct`, `deinit`, `clone`, `probeCount`
//! - `pub fn fillInto(gpa: Allocator, rule: StrId, grid_: Grid, g: *const PowerGrid, intent: *const IntentMap, posed: *const Posed,
//!   response: *const Response, out: *DynamicOut) Allocator.Error!void`
//! - `pub fn probesInto(gpa: Allocator, g: *const PowerGrid, intent: *const IntentMap, response: *const Response, out: *std.ArrayList(u32)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Grid = geom.Grid;
const Point = geom.Point;
const StrId = geom.StrId;
const IntentMap = @import("../facts.zig").IntentMap;
const PowerGrid = @import("grid.zig").PowerGrid;
const Posed = @import("package.zig").Posed;
const Response = @import("dynamic.zig").Response;

/// The report of the first RLC row a run walked, or nothing (`solved`
/// false). `want_waves` is the caller's request, set before the run.
/// Loads, feeds and probes are SoA; `wave` is rows of `probeCount() + 1`.
pub const DynamicOut = struct {
    want_waves: bool = false,
    solved: bool = false,
    rule: StrId = undefined,
    grid: Grid = undefined,
    /// The load's instance, null for an unnamed node load.
    load_instance: std.ArrayList(?StrId) = .empty,
    load_at: std.ArrayList(Point) = .empty,
    load_mv: std.ArrayList(f64) = .empty,
    load_ps: std.ArrayList(f64) = .empty,
    feed_at: std.ArrayList(Point) = .empty,
    feed_ua: std.ArrayList(f64) = .empty,
    feed_ps: std.ArrayList(f64) = .empty,
    feed_slew: std.ArrayList(f64) = .empty,
    feed_slew_ps: std.ArrayList(f64) = .empty,
    probe_at: std.ArrayList(Point) = .empty,
    wave: std.ArrayList(f64) = .empty,

    const lists = .{ "load_instance", "load_at", "load_mv", "load_ps", "feed_at", "feed_ua", "feed_ps", "feed_slew", "feed_slew_ps", "probe_at", "wave" };

    pub fn deinit(o: *DynamicOut, gpa: Allocator) void {
        inline for (lists) |f| @field(o, f).deinit(gpa);
    }

    pub fn probeCount(o: *const DynamicOut) u32 {
        return @intCast(o.probe_at.items.len);
    }

    /// A copy in `allocator`'s memory, for a caller whose scratch `o` is in.
    pub fn clone(o: *const DynamicOut, allocator: Allocator) Allocator.Error!DynamicOut {
        var c = o.*;
        inline for (lists) |f| @field(c, f) = .empty;
        errdefer c.deinit(allocator);
        inline for (lists) |f| try @field(c, f).appendSlice(allocator, @field(o, f).items);
        return c;
    }
};

/// Copies row `rule`'s loads and feeds (module doc) from `response` into
/// `out`, which it marks solved; the waves are the caller's to append.
/// Asserts the response covers the grid and the posed feeds.
pub fn fillInto(gpa: Allocator, rule: StrId, grid_: Grid, g: *const PowerGrid, intent: *const IntentMap, posed: *const Posed, response: *const Response, out: *DynamicOut) Allocator.Error!void {
    assert(response.node_worst_mv.items.len == g.nodeCount());
    assert(response.feed_peak_ua.items.len == posed.feed_node.items.len);
    const want = out.want_waves;
    out.deinit(gpa);
    out.* = .{ .want_waves = want, .solved = true, .rule = rule, .grid = grid_ };
    errdefer out.deinit(gpa);
    const worst = response.node_worst_mv.items;
    const when = response.node_worst_ps.items;
    if (g.term_node.items.len > 0) {
        var row_of: std.AutoArrayHashMapUnmanaged(StrId, u32) = .empty;
        defer row_of.deinit(gpa);
        for (g.term_node.items, g.term_name.items) |node, load| {
            if (intent.limitsOf(g.node_net.items[node]).dynamic == null) continue;
            const slot = try row_of.getOrPut(gpa, load.instance);
            if (!slot.found_existing) {
                slot.value_ptr.* = @intCast(out.load_mv.items.len);
                try appendLoad(gpa, out, load.instance, g.node_at.items[node], @abs(worst[node]), when[node]);
            } else if (@abs(worst[node]) > out.load_mv.items[slot.value_ptr.*]) {
                const k = slot.value_ptr.*;
                out.load_at.items[k], out.load_mv.items[k], out.load_ps.items[k] = .{ g.node_at.items[node], @abs(worst[node]), when[node] };
            }
        }
    } else for (g.node_net.items, g.node_load.items, 0..) |net, load, node| {
        if (load.raw == 0.0 or intent.limitsOf(net).dynamic == null) continue;
        try appendLoad(gpa, out, null, g.node_at.items[node], @abs(worst[node]), when[node]);
    }
    for (posed.feed_node.items, 0..) |node, f| {
        if (intent.limitsOf(g.node_net.items[node]).dynamic == null) continue;
        try out.feed_at.append(gpa, g.node_at.items[node]);
        try out.feed_ua.append(gpa, response.feed_peak_ua.items[f]);
        try out.feed_ps.append(gpa, response.feed_peak_ps.items[f]);
        try out.feed_slew.append(gpa, response.feed_slew.items[f]);
        try out.feed_slew_ps.append(gpa, response.feed_slew_ps.items[f]);
    }
}

/// Each dynamic net's worst node by `response`, in net order, the first
/// on a tie: the probes a wave table follows.
pub fn probesInto(gpa: Allocator, g: *const PowerGrid, intent: *const IntentMap, response: *const Response, out: *std.ArrayList(u32)) Allocator.Error!void {
    assert(response.node_worst_mv.items.len == g.nodeCount());
    out.clearRetainingCapacity();
    var best: std.AutoArrayHashMapUnmanaged(u32, u32) = .empty;
    defer best.deinit(gpa);
    for (g.node_net.items, response.node_worst_mv.items, 0..) |net, worst, node| {
        if (intent.limitsOf(net).dynamic == null) continue;
        const slot = try best.getOrPut(gpa, @backingInt(net));
        if (!slot.found_existing or @abs(worst) > @abs(response.node_worst_mv.items[slot.value_ptr.*])) slot.value_ptr.* = @intCast(node);
    }
    const nets = try gpa.dupe(u32, best.keys());
    defer gpa.free(nets);
    std.mem.sort(u32, nets, {}, std.sort.asc(u32));
    for (nets) |net| try out.append(gpa, best.get(net).?);
    assert(out.items.len == best.count());
}

// ---- private ----

fn appendLoad(gpa: Allocator, out: *DynamicOut, instance: ?StrId, at: Point, mv: f64, ps: f64) Allocator.Error!void {
    assert(mv >= 0.0 and ps >= 0.0);
    try out.load_instance.append(gpa, instance);
    try out.load_at.append(gpa, at);
    try out.load_mv.append(gpa, mv);
    try out.load_ps.append(gpa, ps);
}
