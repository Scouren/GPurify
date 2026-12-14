//! The graph a Kron elimination edits in place, shared by the terminal
//! probe (probe.zig) and the sparse factorisation (ldl.zig): a half-edge
//! pool with linked incidence lists, a min-degree queue whose vertex
//! tie-break fixes the elimination order (and so every rounding), and the
//! elimination step that folds a vertex's conductances into fill between its
//! neighbours. In: conductances between vertices. Out: the graph after each
//! elimination and that vertex's fringe. Ported from
//! crates/check/src/erc/power.rs (`ElimGraph`).
//!
//! Contents:
//! - `pub const QueueEntry = struct { degree: u32, v: u32 }`, `pub fn queueOrder(_: void, a: QueueEntry, b: QueueEntry) std.math.Order`
//! - `pub const ElimGraph = struct`, `deinit`, `reset(e, gpa, vertices: u32)`, `link(e, gpa, a: u32, b: u32, w: f64)`,
//!   `refresh(e, v: u32) u32`, `eliminate(e, gpa, v: u32)`, `pub const Fringe = struct { v: u32, w: f64 }`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const none = @import("grid.zig").not_a_node;

pub const QueueEntry = struct { degree: u32, v: u32 };

/// The graph a Kron elimination edits in place: a half-edge pool (edge `e`
/// is slots `2e`, `2e + 1`, twin `h ^ 1`) with linked incidence lists. A
/// dead half-edge carries zero conductance and is unlinked lazily.
pub const ElimGraph = struct {
    /// Head half-edge of each vertex's list, or `none`.
    head: std.ArrayList(u32) = .empty,
    alive: std.ArrayList(bool) = .empty,
    next: std.ArrayList(u32) = .empty,
    dst: std.ArrayList(u32) = .empty,
    /// Conductance per half-edge; zero is dead.
    g: std.ArrayList(f64) = .empty,
    /// Sparse accumulator: `slot[v]` valid only where `stamp[v] == epoch`.
    slot: std.ArrayList(u32) = .empty,
    stamp: std.ArrayList(u32) = .empty,
    epoch: u32 = 0,
    /// Deduplicated neighbours of the vertex being eliminated.
    fringe: std.ArrayList(Fringe) = .empty,
    /// Min-degree queue keyed `(degree, vertex)`, lazily invalidated; the
    /// vertex tie-break fixes the elimination order and so every rounding.
    queue: std.PriorityQueue(QueueEntry, void, queueOrder) = .empty,

    pub const Fringe = struct { v: u32, w: f64 };

    pub fn deinit(e: *ElimGraph, gpa: Allocator) void {
        inline for (.{ "head", "alive", "next", "dst", "g", "slot", "stamp", "fringe", "queue" }) |f| @field(e, f).deinit(gpa);
    }

    pub fn reset(e: *ElimGraph, gpa: Allocator, vertices: u32) Allocator.Error!void {
        inline for (.{ "head", "alive", "next", "dst", "g", "slot", "stamp", "fringe" }) |f| @field(e, f).clearRetainingCapacity();
        e.queue.clearRetainingCapacity();
        try e.head.appendNTimes(gpa, none, vertices);
        try e.alive.appendNTimes(gpa, true, vertices);
        try e.slot.appendNTimes(gpa, none, vertices);
        try e.stamp.appendNTimes(gpa, 0, vertices);
        e.epoch = 0;
    }

    /// A conductance between two distinct live vertices.
    pub fn link(e: *ElimGraph, gpa: Allocator, a: u32, b: u32, w: f64) Allocator.Error!void {
        assert(e.next.items.len + 2 < none);
        const h: u32 = @intCast(e.next.items.len);
        try e.next.appendSlice(gpa, &.{ e.head.items[a], e.head.items[b] });
        try e.dst.appendSlice(gpa, &.{ b, a });
        try e.g.appendSlice(gpa, &.{ w, w });
        e.head.items[a] = h;
        e.head.items[b] = h + 1;
    }

    /// Unlinks every dead half-edge of `v`; returns its live degree.
    pub fn refresh(e: *ElimGraph, v: u32) u32 {
        var live: u32 = 0;
        var prev = none;
        var h = e.head.items[v];
        while (h != none) {
            const after = e.next.items[h];
            const dead = !(e.g.items[h] > 0.0) or !e.alive.items[e.dst.items[h]] or e.dst.items[h] == v;
            if (dead) {
                if (prev == none) e.head.items[v] = after else e.next.items[prev] = after;
            } else {
                live += 1;
                prev = h;
            }
            h = after;
        }
        return live;
    }

    /// Kron-eliminates `v`: each neighbour pair gains `g_i g_j / d`. The
    /// touched neighbours are left in `fringe`.
    pub fn eliminate(e: *ElimGraph, gpa: Allocator, v: u32) Allocator.Error!void {
        e.epoch += 1;
        var epoch = e.epoch;
        e.fringe.clearRetainingCapacity();
        // Gather, deduplicate and unhook in one walk.
        var h = e.head.items[v];
        while (h != none) : (h = e.next.items[h]) {
            const u = e.dst.items[h];
            const w = e.g.items[h];
            if (w > 0.0 and e.alive.items[u] and u != v) {
                if (e.stamp.items[u] == epoch) {
                    e.fringe.items[e.slot.items[u]].w += w;
                } else {
                    e.stamp.items[u] = epoch;
                    e.slot.items[u] = @intCast(e.fringe.items.len);
                    try e.fringe.append(gpa, .{ .v = u, .w = w });
                }
            }
            e.g.items[h] = 0.0;
            e.g.items[h ^ 1] = 0.0;
        }
        e.alive.items[v] = false;
        e.head.items[v] = none;
        // Left fold in fringe order: the same bits every run.
        var total: f64 = 0.0;
        for (e.fringe.items) |f| total += f.w;
        if (!(total > 0.0 and std.math.isFinite(total))) return;
        for (0..e.fringe.items.len) |i| {
            const a = e.fringe.items[i];
            // Index `a`'s live neighbours so fill adds into an existing edge
            // instead of growing a parallel strand.
            _ = e.refresh(a.v);
            e.epoch += 1;
            epoch = e.epoch;
            var ha = e.head.items[a.v];
            while (ha != none) : (ha = e.next.items[ha]) {
                const u = e.dst.items[ha];
                e.stamp.items[u] = epoch;
                e.slot.items[u] = ha;
            }
            for (e.fringe.items[i + 1 ..]) |b| {
                const delta = a.w * b.w / total;
                if (e.stamp.items[b.v] == epoch) {
                    const slot = e.slot.items[b.v];
                    e.g.items[slot] += delta;
                    e.g.items[slot ^ 1] += delta;
                } else try e.link(gpa, a.v, b.v, delta);
            }
        }
    }
};

pub fn queueOrder(_: void, a: QueueEntry, b: QueueEntry) std.math.Order {
    if (a.degree != b.degree) return std.math.order(a.degree, b.degree);
    return std.math.order(a.v, b.v);
}
