//! A posed grid walked over its window, and what the dynamic reports keep
//! of the walk (catalog ERC-E11, reports E22 and E23). In: the grid, its
//! static solution, a `Posed` circuit with its pulses, the window and the
//! probe nodes. Out: a `Response`: each node's worst total drop (static,
//! package and dynamic) and when; each feed's peak current (static plus
//! dynamic) and steepest di/dt and when; and each probe node's drop at
//! every step.
//!
//! The step is rlc.zig's rule; with no ramp and no LC pair to resolve it
//! is a 1024th of the window. A walk longer than `rlc.max_steps` is
//! refused, never shortened. Time 0 (the static state) counts as an
//! instant, so a grid that never switches reports its static drop.
//!
//! Contents:
//! - `pub const Error`, `pub const Response = struct`, `deinit`, `waveOf(r, step: u32) []const f64`
//! - `pub fn respondInto(gpa: Allocator, grid: *const PowerGrid, solution: *const PowerSolution, posed: *const Posed, window_ps: f64, probes: []const u32, walk: *Walk, out: *Response) (Error || Allocator.Error)!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const grid_ = @import("grid.zig");
const PowerGrid = grid_.PowerGrid;
const PowerSolution = grid_.PowerSolution;
const rlc = @import("rlc.zig");
const Walk = rlc.Walk;
const package = @import("package.zig");
const Posed = package.Posed;

/// Why a walk could not be made: more steps than `rlc.max_steps`, or a
/// vertex no branch or capacitor ties to the supply.
pub const Error = error{ TooManySteps, Unanchored };

/// What the walk keeps. Per node and per feed (`Posed`'s order); `wave`
/// holds one row per step from 0, the time then the probes' drops, and
/// nothing without probes.
pub const Response = struct {
    step_ps: f64 = 0.0,
    steps: u32 = 0,
    node_worst_mv: std.ArrayList(f64) = .empty,
    node_worst_ps: std.ArrayList(f64) = .empty,
    feed_peak_ua: std.ArrayList(f64) = .empty,
    feed_peak_ps: std.ArrayList(f64) = .empty,
    /// µA/ps, signed; the steepest change of the feed's current.
    feed_slew: std.ArrayList(f64) = .empty,
    feed_slew_ps: std.ArrayList(f64) = .empty,
    probes: u32 = 0,
    wave: std.ArrayList(f64) = .empty,

    pub fn deinit(r: *Response, gpa: Allocator) void {
        inline for (.{ "node_worst_mv", "node_worst_ps", "feed_peak_ua", "feed_peak_ps", "feed_slew", "feed_slew_ps", "wave" }) |f| @field(r, f).deinit(gpa);
    }

    /// Step `step`'s row: its time, then each probe's drop, mV.
    pub fn waveOf(r: *const Response, step: u32) []const f64 {
        assert(step <= r.steps);
        return r.wave.items[step * (r.probes + 1) ..][0 .. r.probes + 1];
    }
};

/// Walks `posed` over `[0, window_ps]` (module doc) into `out`.
pub fn respondInto(gpa: Allocator, grid: *const PowerGrid, solution: *const PowerSolution, posed: *const Posed, window_ps: f64, probes: []const u32, walk: *Walk, out: *Response) (Error || Allocator.Error)!void {
    assert(window_ps >= 0.0 and std.math.isFinite(window_ps));
    assert(posed.feed_pulse_start.items.len == posed.feed_node.items.len + 1);
    const c = &posed.circuit;
    const step = try rlc.stepFor(gpa, c) orelse if (window_ps > 0.0) window_ps / 1024.0 else 1.0;
    const count = @ceil(window_ps / step);
    if (count > @as(f64, @floatFromInt(rlc.max_steps))) return error.TooManySteps;
    if (!try rlc.startInto(gpa, c, step, walk)) return error.Unanchored;
    out.step_ps = step;
    out.steps = @intFromFloat(count);
    out.probes = @intCast(probes.len);
    inline for (.{ "node_worst_mv", "node_worst_ps", "feed_peak_ua", "feed_peak_ps", "feed_slew", "feed_slew_ps", "wave" }) |f| @field(out, f).clearRetainingCapacity();
    const feeds = posed.feed_node.items.len;
    try out.node_worst_ps.appendNTimes(gpa, 0.0, grid.nodeCount());
    for (solution.node_drop.items, posed.package_drop.items) |d, p| try out.node_worst_mv.append(gpa, d.raw + p);
    try out.feed_peak_ua.appendSlice(gpa, posed.feed_static_ua.items);
    try out.feed_peak_ps.appendNTimes(gpa, 0.0, feeds);
    try out.feed_slew.appendNTimes(gpa, 0.0, feeds);
    try out.feed_slew_ps.appendNTimes(gpa, 0.0, feeds);
    const before = try gpa.alloc(f64, feeds);
    defer gpa.free(before);
    @memset(before, 0.0);
    try sample(gpa, posed, solution, probes, walk, out);
    for (0..out.steps) |_| {
        rlc.advance(walk, c);
        const t = walk.time();
        for (out.node_worst_mv.items, out.node_worst_ps.items, solution.node_drop.items, posed.package_drop.items, posed.vertex_of_node.items) |*worst, *when, d, p, v| {
            const total = d.raw + p + walk.drop.items[v];
            if (@abs(total) <= @abs(worst.*)) continue;
            worst.* = total;
            when.* = t;
        }
        for (0..feeds) |f| {
            const i = package.feedCurrent(posed, grid, walk, @intCast(f));
            const total = posed.feed_static_ua.items[f] + i;
            if (@abs(total) > @abs(out.feed_peak_ua.items[f])) {
                out.feed_peak_ua.items[f] = total;
                out.feed_peak_ps.items[f] = t;
            }
            const slew = (i - before[f]) / step;
            if (@abs(slew) > @abs(out.feed_slew.items[f])) {
                out.feed_slew.items[f] = slew;
                out.feed_slew_ps.items[f] = t;
            }
            before[f] = i;
        }
        try sample(gpa, posed, solution, probes, walk, out);
    }
    assert(out.wave.items.len == if (probes.len == 0) 0 else (@as(usize, out.steps) + 1) * (probes.len + 1));
}

// ---- private ----

/// One wave row: the time, then each probe node's total drop; none
/// without probes.
fn sample(gpa: Allocator, posed: *const Posed, solution: *const PowerSolution, probes: []const u32, walk: *const Walk, out: *Response) Allocator.Error!void {
    if (probes.len == 0) return;
    try out.wave.append(gpa, walk.time());
    for (probes) |node| {
        const v = posed.vertex_of_node.items[node];
        try out.wave.append(gpa, solution.node_drop.items[node].raw + posed.package_drop.items[node] + walk.drop.items[v]);
    }
}
