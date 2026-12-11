//! A supply's declared feeds (pads or bumps, catalog ERC-E8) on its
//! layout, and the current each delivers once the grid is solved. In: the
//! intent's feeds, the grid's rails and their conducting shapes; after the
//! solve, the grid and its node voltages and branch currents. Out: each
//! feed's shape (or the refusal naming the feed that lands on none), each
//! rail's verdict (fed by declared feeds, floating, or fed at its default
//! point), and each feed's current. No external source: the placement
//! follows the default feed point's order (highest layer, then largest
//! box, then lowest index), and the current is Kirchhoff's law at the
//! feed's node.
//!
//! Contents:
//! - `pub const Placement = struct`, `deinit`, `pub const Verdict = enum(u8) { default, fed, floating }`
//! - `pub fn placeInto(gpa: Allocator, store: *const GeometryStore, process: Process, intent: *const IntentMap, rail_supply: []const u32, shape: []const PolyId, rail_start: []const u32, out: *Placement, diag: *PowerDiag) (error{NotOnNet} || Allocator.Error)!void`
//! - `pub fn pointOf(feed: Feed, grid: Grid) ?Point`
//! - `pub fn currentsInto(gpa: Allocator, g: *const PowerGrid, voltage: []const Millivolts, branch_current: []const Microamps, out: *std.ArrayList(Microamps)) Allocator.Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Dbu = geom.Dbu;
const Grid = geom.Grid;
const Point = geom.Point;
const PolyId = geom.PolyId;
const GeometryStore = geom.GeometryStore;
const Feed = @import("ingest").intent.Feed;
const report = @import("../../report.zig");
const Millivolts = report.Millivolts;
const Microamps = report.Microamps;
const IntentMap = @import("../facts.zig").IntentMap;
const grid_ = @import("grid.zig");
const PowerGrid = grid_.PowerGrid;
const Process = grid_.Process;
const PowerError = grid_.PowerError;
const PowerDiag = grid_.PowerDiag;
const ua_per_mv_ohm = grid_.ua_per_mv_ohm;
const not_a_node = grid_.not_a_node;

/// Where the intent's feeds land, one row per feed (intent order), and
/// what that makes of each rail.
pub const Placement = struct {
    /// The index into `shape` of the shape the feed taps; `not_a_node`
    /// when the feed's supply has no rail here.
    feed_shape: std.ArrayList(u32) = .empty,
    /// The feed's point on the layout grid (valid where it landed).
    feed_at: std.ArrayList(Point) = .empty,
    /// One per rail.
    rail: std.ArrayList(Verdict) = .empty,

    /// A rail's feeding: its supply declares no feed (one default point),
    /// some declared feed lands on it, or its supply declares feeds and
    /// none lands on it (a floating piece).
    pub const Verdict = enum(u8) { default, fed, floating };

    pub fn deinit(p: *Placement, gpa: Allocator) void {
        p.feed_shape.deinit(gpa);
        p.feed_at.deinit(gpa);
        p.rail.deinit(gpa);
    }
};

/// Places every feed of every rail's supply on the shape that contains
/// its point: of all the rails of that supply (the pieces carrying its
/// label), the highest layer, then the largest box, then the lowest index,
/// as the default feed point is chosen. `rail_supply[k]` is rail `k`'s
/// supply row (`not_a_node` for a net that is no supply) and its shapes
/// are `shape[rail_start[k]..rail_start[k + 1]]`. `out` is refilled.
/// `NotOnNet` (`diag` the feed row) for a feed of a supply this grid holds
/// that lands on none of its shapes. Asserts `rail_start` has one entry
/// more than `rail_supply`.
pub fn placeInto(gpa: Allocator, store: *const GeometryStore, process: Process, intent: *const IntentMap, rail_supply: []const u32, shape: []const PolyId, rail_start: []const u32, out: *Placement, diag: *PowerDiag) (error{NotOnNet} || Allocator.Error)!void {
    assert(rail_start.len == rail_supply.len + 1);
    assert(rail_start[rail_supply.len] == shape.len);
    const feeds = intent.feed;
    out.feed_shape.clearRetainingCapacity();
    out.feed_at.clearRetainingCapacity();
    out.rail.clearRetainingCapacity();
    try out.feed_shape.appendNTimes(gpa, not_a_node, feeds.len);
    try out.feed_at.appendNTimes(gpa, .{ .x = 0, .y = 0 }, feeds.len);
    try out.rail.appendNTimes(gpa, .default, rail_supply.len);
    if (feeds.len == 0) return;

    // Each feed's point, and within each supply's run the feeds sorted by
    // x, so a shape scans only the feeds inside its box's x span.
    const by_x = try gpa.alloc(u32, feeds.len);
    defer gpa.free(by_x);
    const valid = try gpa.alloc(bool, feeds.len);
    defer gpa.free(valid);
    for (feeds, out.feed_at.items, valid, by_x, 0..) |f, *at, *ok, *o, k| {
        const p = pointOf(f, process.grid);
        ok.* = p != null;
        at.* = p orelse .{ .x = 0, .y = 0 };
        o.* = @intCast(k);
    }
    const seen = try gpa.alloc(bool, feeds.len);
    defer gpa.free(seen);
    @memset(seen, false);
    for (rail_supply) |s| if (s != not_a_node) {
        const run = intent.feedsOf(s);
        if (seen[run[0]..run[1]].len == 0 or seen[run[0]]) continue;
        @memset(seen[run[0]..run[1]], true);
        std.mem.sortUnstable(u32, by_x[run[0]..run[1]], out.feed_at.items, struct {
            fn less(at: []const Point, a: u32, b: u32) bool {
                return at[a].x < at[b].x or (at[a].x == at[b].x and a < b);
            }
        }.less);
    };

    // The best shape per feed, over every rail of its supply in shape order:
    // a strictly better shape replaces it, so the lowest index wins a tie.
    const best_h = try gpa.alloc(f64, feeds.len);
    defer gpa.free(best_h);
    const best_a = try gpa.alloc(i128, feeds.len);
    defer gpa.free(best_a);
    const heights = process.stack.height_nm;
    for (rail_supply, 0..) |s, k| if (s != not_a_node) {
        const run = intent.feedsOf(s);
        const sorted = by_x[run[0]..run[1]];
        for (rail_start[k]..rail_start[k + 1]) |i| {
            const poly = shape[i];
            const box = store.polyBbox(poly);
            const l = @backingInt(store.polyLayer(poly));
            const h = if (l < heights.len) heights[l] else 0.0;
            const a = box.area();
            const Span = struct { at: []const Point, xlo: Dbu };
            const first = std.sort.partitionPoint(u32, sorted, Span{ .at = out.feed_at.items, .xlo = box.xlo }, struct {
                fn left(span: Span, f: u32) bool {
                    return span.at[f].x < span.xlo;
                }
            }.left);
            for (sorted[first..]) |f| {
                const p = out.feed_at.items[f];
                if (p.x > box.xhi) break;
                if (!valid[f] or p.y < box.ylo or p.y > box.yhi) continue;
                if (!store.polyContainsPoint(poly, p)) continue;
                const better = out.feed_shape.items[f] == not_a_node or h > best_h[f] or (h == best_h[f] and a > best_a[f]);
                if (!better) continue;
                out.feed_shape.items[f] = @intCast(i);
                best_h[f] = h;
                best_a[f] = a;
            }
        }
    };

    // A feed of a supply on this grid lands somewhere, or the run refuses.
    for (seen, out.feed_shape.items, 0..) |held, s, f| if (held and s == not_a_node) {
        diag.at = @intCast(f);
        return error.NotOnNet;
    };
    for (rail_supply, out.rail.items) |s, *v| if (s != not_a_node) {
        const run = intent.feedsOf(s);
        v.* = if (run[1] > run[0]) .floating else .default;
    };
    for (out.feed_shape.items) |s| if (s != not_a_node) {
        const k = std.sort.upperBound(u32, rail_start, s, orderU32) - 1;
        assert(out.rail.items[k] != .default);
        out.rail.items[k] = .fed;
    };
}

/// A feed's point on the layout grid, to the nearest unit; null when it
/// lies outside the grid's range (it lands on no shape).
pub fn pointOf(feed: Feed, grid: Grid) ?Point {
    const per_um: f64 = @floatFromInt(grid.dbu_per_um);
    const x = @round(feed.x_um * per_um);
    const y = @round(feed.y_um * per_um);
    const limit: f64 = @floatFromInt(geom.max_abs_dbu);
    if (!(@abs(x) <= limit and @abs(y) <= limit)) return null;
    return .{ .x = @intFromFloat(x), .y = @intFromFloat(y) };
}

/// Each feed's current into the grid, `out` refilled: through its tie,
/// `(V_source - V_node) / R`; for an ideal feed, Kirchhoff's law at its
/// node, the load drawn there plus the branch currents leaving it less
/// what ties deliver there. Asserts the columns are the grid's lengths.
pub fn currentsInto(gpa: Allocator, g: *const PowerGrid, voltage: []const Millivolts, branch_current: []const Microamps, out: *std.ArrayList(Microamps)) Allocator.Error!void {
    assert(voltage.len == g.nodeCount());
    assert(branch_current.len == g.edgeCount());
    out.clearRetainingCapacity();
    if (g.feed_node.items.len == 0) return;
    // Each node's net outflow: load, edges out, ties in (negative).
    const leaving = try gpa.alloc(f64, g.nodeCount());
    defer gpa.free(leaving);
    for (leaving, g.node_load.items) |*l, load| l.* = load.raw;
    for (g.edge_from.items, g.edge_to.items, branch_current) |a, b, c| {
        leaving[a] += c.raw;
        leaving[b] -= c.raw;
    }
    for (g.tie_node.items, g.tie_voltage.items, g.tie_resistance.items) |n, v, r| leaving[n] -= tieCurrent(v, voltage[n], r);
    for (g.feed_node.items, g.feed_tie.items) |n, t| {
        const i = if (t == not_a_node) leaving[n] else tieCurrent(g.tie_voltage.items[t], voltage[n], g.tie_resistance.items[t]);
        try out.append(gpa, .{ .raw = i });
    }
    assert(out.items.len == g.feed_node.items.len);
}

// ---- private ----

/// µA from the source through the tie into its node.
fn tieCurrent(source: Millivolts, node: Millivolts, r: report.Ohms) f64 {
    return (source.raw - node.raw) * (ua_per_mv_ohm / r.raw);
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}
