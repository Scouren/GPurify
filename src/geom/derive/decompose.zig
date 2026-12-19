//! Multi-patterning decomposition as layers (D43, D40): a merged layer split
//! into the masks that print it. LELE: two masks, figures closer than the
//! same-mask space on different masks, and every component two masks cannot
//! split named by an odd cycle of its figures with a repair hint. SADP (the
//! spacer-is-dielectric flow with a trim mask): figures closer than
//! `different` on different sides of the spacer, at least that far but
//! closer than `same` on one side, the side holding each component's first
//! figure the mandrel; the spacer is the mandrel grown by the spacer width,
//! less the mandrel; the trim mask is the other lines, grown by the overlay
//! margin into the spacer. In: a merged `ValidatedLayer`. Out: a merged
//! layer, or the conflicts. Cites: US 2015/0286764 A1 (the colour bands);
//! Xiao et al., ISPD 2012 (the SID flow, lines = (mandrel or trim) not
//! spacer).
//!
//! Contents:
//! - `pub const Near = struct { a: u32, b: u32, gap2: DbuArea }`
//! - `pub fn nearPairsInto(gpa: Allocator, a: *const ValidatedLayer, reach: Dbu, out: *std.ArrayList(Near)) Allocator.Error!void`
//! - `pub const Conflicts = struct`, `Conflicts.deinit`, `Conflicts.count(c: *const Conflicts) u32`,
//!   `Conflicts.cycle(c: *const Conflicts, k: u32) []const u32`, `Conflicts.gaps(c: *const Conflicts, k: u32) []const DbuArea`
//! - `pub fn leleInto(gpa: Allocator, a: *const ValidatedLayer, space: Dbu, out: *Conflicts) Allocator.Error!void`
//! - `pub fn leleMaskInto(gpa: Allocator, a: *const ValidatedLayer, space: Dbu, mask: u8, out: *ValidatedLayer) Allocator.Error!void`
//! - `pub const SadpPart = enum(u8) { mandrel, gap, spacer, trim }`
//! - `pub fn sadpInto(gpa: Allocator, a: *const ValidatedLayer, part: SadpPart, different: Dbu, same: Dbu, spacer: Dbu, overlay: Dbu, out: *ValidatedLayer) Error!void`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const dbu = @import("../dbu.zig");
const Dbu = dbu.Dbu;
const DbuArea = dbu.DbuArea;
const Bbox = @import("../bbox.zig").Bbox;
const ops = @import("../ops.zig");
const view = @import("../view.zig");
const ValidatedLayer = view.ValidatedLayer;
const Polygon = view.Polygon;
const boolean = @import("../boolean/root.zig");
const size = @import("size.zig");
const relate = @import("relate.zig");
const Error = size.Error;

/// Two figures closer than a reach, `a < b`, and their squared distance.
pub const Near = struct { a: u32, b: u32, gap2: DbuArea };

/// A two-mask split of a layer's figures and what stops it. Odd cycle `k`
/// is the figures `cycle(k)` in order, each joined to the next and the last
/// to the first; `gaps(k)[i]` is the squared distance from figure `i` of
/// the cycle to the next. The hint widens edge `hint[k]` of it.
pub const Conflicts = struct {
    /// Per figure, its mask: 0 or 1. Each component's lowest figure takes 0
    /// and every other the opposite of the figure that reached it first;
    /// in a component no split exists for, some joined pair shares a mask.
    mask: std.ArrayList(u8) = .empty,
    /// CSR: cycle `k` is `figure[start[k]..start[k + 1]]`.
    start: std.ArrayList(u32) = .empty,
    figure: std.ArrayList(u32) = .empty,
    gap2: std.ArrayList(DbuArea) = .empty,
    /// Per cycle, the edge whose figures are farthest apart (the least
    /// widening to the same-mask space), the lowest figure pair on a tie.
    hint: std.ArrayList(u32) = .empty,

    /// Frees the five lists.
    pub fn deinit(c: *Conflicts, gpa: Allocator) void {
        c.mask.deinit(gpa);
        c.start.deinit(gpa);
        c.figure.deinit(gpa);
        c.gap2.deinit(gpa);
        c.hint.deinit(gpa);
    }

    /// The number of odd cycles: one per component no split exists for.
    pub fn count(c: *const Conflicts) u32 {
        return @intCast(c.hint.items.len);
    }

    /// Odd cycle `k`'s figures, in order around it.
    pub fn cycle(c: *const Conflicts, k: u32) []const u32 {
        return c.figure.items[c.start.items[k]..c.start.items[k + 1]];
    }

    /// Odd cycle `k`'s squared gaps, edge `i` from figure `i` to the next.
    pub fn gaps(c: *const Conflicts, k: u32) []const DbuArea {
        return c.gap2.items[c.start.items[k]..c.start.items[k + 1]];
    }
};

/// The parts SADP derives from its lines.
pub const SadpPart = enum(u8) { mandrel, gap, spacer, trim };

/// A figure no split has reached yet.
const unset: u8 = std.math.maxInt(u8);

/// Every pair of figures of merged `a` whose boundaries come closer than
/// `reach`, ascending, into `out` (cleared and refilled): exact, edge
/// against edge. Figures that meet at a corner are 0 apart.
pub fn nearPairsInto(gpa: Allocator, a: *const ValidatedLayer, reach: Dbu, out: *std.ArrayList(Near)) Allocator.Error!void {
    assert(reach > 0);
    out.clearRetainingCapacity();
    const boxes = a.bboxes();
    const grown = try gpa.alloc(Bbox, boxes.len);
    defer gpa.free(grown);
    for (grown, boxes) |*g, b| g.* = .{ .xlo = clamped(b.xlo - reach), .ylo = clamped(b.ylo - reach), .xhi = clamped(b.xhi + reach), .yhi = clamped(b.yhi + reach) };
    var pairs: std.ArrayList([2]u32) = .empty;
    defer pairs.deinit(gpa);
    try relate.boxPairs(gpa, grown, boxes, &pairs);
    const reach2 = dbu.mulWide(reach, reach);
    for (pairs.items) |pq| {
        if (pq[0] >= pq[1]) continue;
        const d2 = polyDist2(a.get(pq[0]), a.get(pq[1]), reach2);
        if (d2 < reach2) try out.append(gpa, .{ .a = pq[0], .b = pq[1], .gap2 = d2 });
    }
    std.mem.sortUnstable(Near, out.items, {}, lessNear);
}

/// LELE on merged `a` at same-mask space `space`: two figures closer than
/// it are joined and take different masks. Each component is split from
/// its lowest figure (least box bottom, then left) on mask 0, breadth
/// first, neighbours in ascending order; the
/// first joined pair found on one mask closes an odd cycle (through the two
/// figures' paths to where they meet), which is the component's conflict.
/// A figure's own notch is not read here (a stitch's business, DRC-103).
pub fn leleInto(gpa: Allocator, a: *const ValidatedLayer, space: Dbu, out: *Conflicts) Allocator.Error!void {
    assert(space > 0);
    var near: std.ArrayList(Near) = .empty;
    defer near.deinit(gpa);
    try nearPairsInto(gpa, a, space, &near);
    const odd = try gpa.alloc(bool, near.items.len);
    defer gpa.free(odd);
    @memset(odd, true);
    try split(gpa, a.bboxes(), near.items, odd, out);
}

/// Mask `mask` (0 or 1) of `leleInto`'s split, into `out`: the two masks'
/// union is `a`, conflicts or not.
pub fn leleMaskInto(gpa: Allocator, a: *const ValidatedLayer, space: Dbu, mask: u8, out: *ValidatedLayer) Allocator.Error!void {
    assert(mask < 2);
    var c: Conflicts = .{};
    defer c.deinit(gpa);
    try leleInto(gpa, a, space, &c);
    return select(gpa, a, c.mask.items, mask, out);
}

/// One part of the SADP split of merged `a`. Figures closer than
/// `different` lie on opposite sides of a spacer, figures at least that far
/// but closer than `same` on one side; each component's lowest figure
/// (least box bottom, then left) is mandrel. `mandrel` and `gap` are the two sides' figures; `spacer` is the
/// mandrel grown by `spacer` (square corners, as `sized`) less the mandrel;
/// `trim` is the gap figures plus their growth by `overlay` that lies on
/// the spacer, so `(mandrel or trim) not spacer` prints the layer wherever
/// no gap figure reaches into the spacer. A component the bands cannot
/// split (the `sadp` rule's finding) still splits, from its lowest figure.
pub fn sadpInto(gpa: Allocator, a: *const ValidatedLayer, part: SadpPart, different: Dbu, same: Dbu, spacer: Dbu, overlay: Dbu, out: *ValidatedLayer) Error!void {
    assert(different > 0 and same >= different);
    assert(spacer >= 0 and overlay >= 0 and overlay <= spacer);
    var near: std.ArrayList(Near) = .empty;
    defer near.deinit(gpa);
    try nearPairsInto(gpa, a, same, &near);
    const odd = try gpa.alloc(bool, near.items.len);
    defer gpa.free(odd);
    const different2 = dbu.mulWide(different, different);
    for (odd, near.items) |*o, n| o.* = n.gap2 < different2;
    var c: Conflicts = .{};
    defer c.deinit(gpa);
    try split(gpa, a.bboxes(), near.items, odd, &c);
    switch (part) {
        .mandrel => return select(gpa, a, c.mask.items, 0, out),
        .gap => return select(gpa, a, c.mask.items, 1, out),
        .spacer, .trim => {},
    }
    var mandrel: ValidatedLayer = .empty;
    defer mandrel.deinit(gpa);
    try select(gpa, a, c.mask.items, 0, &mandrel);
    var grown: ValidatedLayer = .empty;
    defer grown.deinit(gpa);
    try size.sizedInto(gpa, &mandrel, spacer, spacer, &grown);
    if (part == .spacer) return boolean.subtractionInto(gpa, &grown, &mandrel, out);
    var walls: ValidatedLayer = .empty;
    defer walls.deinit(gpa);
    try boolean.subtractionInto(gpa, &grown, &mandrel, &walls);
    var gap: ValidatedLayer = .empty;
    defer gap.deinit(gpa);
    try select(gpa, a, c.mask.items, 1, &gap);
    try size.sizedInto(gpa, &gap, overlay, overlay, &grown);
    var reach: ValidatedLayer = .empty;
    defer reach.deinit(gpa);
    try boolean.intersectionInto(gpa, &grown, &walls, &reach);
    try boolean.unionInto(gpa, &gap, &reach, out);
}

// ---- private ----

/// Splits the figures boxed by `boxes` over two masks along `near`'s edges
/// (`odd[i]`: edge `i` joins different masks, else one), into `out`:
/// breadth first from each component's lowest figure (least box bottom,
/// then left, then index) on mask 0, the first edge found contradicting the
/// split closing the component's cycle. Asserts `near` is ascending.
fn split(gpa: Allocator, boxes: []const Bbox, near: []const Near, odd: []const bool, out: *Conflicts) Allocator.Error!void {
    const n: u32 = @intCast(boxes.len);
    for ([_]*std.ArrayList(u32){ &out.start, &out.figure, &out.hint }) |l| l.clearRetainingCapacity();
    out.gap2.clearRetainingCapacity();
    out.mask.clearRetainingCapacity();
    try out.start.append(gpa, 0);
    try out.mask.appendNTimes(gpa, unset, n);
    if (n == 0) return;
    // CSR adjacency, each node's neighbours ascending (`near` is).
    const adj_start = try gpa.alloc(u32, n + 1);
    defer gpa.free(adj_start);
    @memset(adj_start, 0);
    for (near, 0..) |e, i| {
        assert(e.a < e.b and e.b < n);
        if (i > 0) assert(lessNear({}, near[i - 1], e));
        adj_start[e.a + 1] += 1;
        adj_start[e.b + 1] += 1;
    }
    for (1..n + 1) |k| adj_start[k] += adj_start[k - 1];
    const cursor = try gpa.dupe(u32, adj_start[0..n]);
    defer gpa.free(cursor);
    const adj = try gpa.alloc(u32, 2 * near.len);
    defer gpa.free(adj);
    const edge = try gpa.alloc(u32, 2 * near.len);
    defer gpa.free(edge);
    for (near, 0..) |e, i| {
        for ([2][2]u32{ .{ e.a, e.b }, .{ e.b, e.a } }) |end| {
            adj[cursor[end[0]]] = end[1];
            edge[cursor[end[0]]] = @intCast(i);
            cursor[end[0]] += 1;
        }
    }
    const parent = try gpa.alloc(u32, n);
    defer gpa.free(parent);
    const up = try gpa.alloc(u32, n);
    defer gpa.free(up);
    const depth = try gpa.alloc(u32, n);
    defer gpa.free(depth);
    const queue = try gpa.alloc(u32, n);
    defer gpa.free(queue);
    const order = try gpa.alloc(u32, n);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sortUnstable(u32, order, boxes, lowerFigure);
    const mask = out.mask.items;
    var len: u32 = 0;
    var head: u32 = 0;
    for (order) |root| {
        if (mask[root] != unset) continue;
        mask[root] = 0;
        parent[root] = root;
        depth[root] = 0;
        queue[len] = root;
        len += 1;
        var closing: ?u32 = null;
        while (head < len) : (head += 1) {
            const u = queue[head];
            for (adj[adj_start[u]..adj_start[u + 1]], edge[adj_start[u]..adj_start[u + 1]]) |v, e| {
                const want = mask[u] ^ @intFromBool(odd[e]);
                if (mask[v] == unset) {
                    mask[v] = want;
                    parent[v] = u;
                    up[v] = e;
                    depth[v] = depth[u] + 1;
                    queue[len] = v;
                    len += 1;
                } else if (mask[v] != want and closing == null) closing = e;
            }
        }
        if (closing) |e| try appendCycle(gpa, near, parent, up, depth, e, out);
    }
    assert(len == n);
}

/// The cycle edge `closing` makes with the two figures' tree paths, from
/// `closing.a` up to where the paths meet and down to `closing.b`, its
/// gaps and its hint.
fn appendCycle(gpa: Allocator, near: []const Near, parent: []const u32, up: []const u32, depth: []const u32, closing: u32, out: *Conflicts) Allocator.Error!void {
    const first: u32 = @intCast(out.figure.items.len);
    var x = near[closing].a;
    var y = near[closing].b;
    var right: std.ArrayList(u32) = .empty;
    defer right.deinit(gpa);
    // Bounded: each step climbs one level of a tree of at most n levels.
    while (depth[x] > depth[y]) : (x = parent[x]) try out.figure.append(gpa, x);
    while (depth[y] > depth[x]) : (y = parent[y]) try right.append(gpa, y);
    while (x != y) : ({
        x = parent[x];
        y = parent[y];
    }) {
        try out.figure.append(gpa, x);
        try right.append(gpa, y);
    }
    try out.figure.append(gpa, x);
    std.mem.reverse(u32, right.items);
    try out.figure.appendSlice(gpa, right.items);
    const cyc = out.figure.items[first..];
    // Edge `i` joins figure `i` to `i + 1`; the last is `closing` itself.
    var hint: u32 = 0;
    var best_key: [2]u32 = .{ std.math.maxInt(u32), std.math.maxInt(u32) };
    var best: DbuArea = -1;
    for (cyc, 0..) |f, i| {
        const g = cyc[(i + 1) % cyc.len];
        const e = if (i + 1 == cyc.len) closing else if (parent[f] == g and f != g) up[f] else up[g];
        assert(@min(near[e].a, near[e].b) == @min(f, g) and @max(near[e].a, near[e].b) == @max(f, g));
        try out.gap2.append(gpa, near[e].gap2);
        const key: [2]u32 = .{ @min(f, g), @max(f, g) };
        const lower = key[0] < best_key[0] or (key[0] == best_key[0] and key[1] < best_key[1]);
        if (near[e].gap2 > best or (near[e].gap2 == best and lower)) {
            best = near[e].gap2;
            best_key = key;
            hint = @intCast(i);
        }
    }
    try out.start.append(gpa, @intCast(out.figure.items.len));
    try out.hint.append(gpa, hint);
}

/// The figures of `a` on mask `mask`, into `out`.
fn select(gpa: Allocator, a: *const ValidatedLayer, masks: []const u8, mask: u8, out: *ValidatedLayer) Allocator.Error!void {
    const keep = try gpa.alloc(bool, masks.len);
    defer gpa.free(keep);
    for (keep, masks) |*k, m| k.* = m == mask;
    try a.selectInto(gpa, keep, out);
}

/// The least squared distance between two figures' boundaries, edge
/// against edge; stops early at 0, and skips once past `cap`.
fn polyDist2(p: Polygon, q: Polygon, cap: DbuArea) DbuArea {
    var best = cap;
    for (0..p.ringCount()) |i| {
        const r = p.ring(@intCast(i));
        for (0..r.xs.len) |e| {
            const s = ops.ringEdge(r.xs, r.ys, e);
            for (0..q.ringCount()) |j| {
                const t = q.ring(@intCast(j));
                for (0..t.xs.len) |f| {
                    best = @min(best, ops.segSegDist2(s, ops.ringEdge(t.xs, t.ys, f)));
                    if (best == 0) return 0;
                }
            }
        }
    }
    return best;
}

fn lowerFigure(boxes: []const Bbox, i: u32, j: u32) bool {
    const p = boxes[i];
    const q = boxes[j];
    if (p.ylo != q.ylo) return p.ylo < q.ylo;
    if (p.xlo != q.xlo) return p.xlo < q.xlo;
    return i < j;
}

fn lessNear(_: void, p: Near, q: Near) bool {
    return p.a < q.a or (p.a == q.a and p.b < q.b);
}

fn clamped(v: Dbu) Dbu {
    return std.math.clamp(v, -dbu.max_abs_dbu, dbu.max_abs_dbu);
}
