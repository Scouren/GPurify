//! Where a cell meets what it places: each own shape and label against the
//! elements under it, and each pair of elements whose boxes meet. A meeting
//! of sensitive layers expands the placement one level and starts the cell
//! over; a meeting of related layers brings the child's shape into the
//! cell's extraction (`Hits`). Bounded: each round expands a placement, and
//! a cell's placements run out (`max_rounds` refuses past it).
//!
//! Contents:
//! - `pub const Point = struct { x, y, layer }`, `pub const max_rounds`
//! - `pub fn resolve(arena: Allocator, w: *Work, rules: *const Rules, cell: CellId, labels: []const Point, out: *Hits) Error!u32`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const LayerId = geom.LayerId;
const hier = geom.hier;
const CellId = hier.CellId;
const Work = @import("work.zig").Work;
const layers = @import("layers.zig");
const Rules = layers.Rules;
const query = @import("query.zig");
const Hits = query.Hits;
const Hit = query.Hit;
const Error = query.Error;

/// A label's anchor in the cell's frame, on the conductor it names.
pub const Point = struct { x: Dbu, y: Dbu, layer: LayerId };

/// The most expansion rounds one cell takes before the run compares flat.
pub const max_rounds: u32 = 1 << 12;

/// Fills `out` with the children's shapes `cell`'s extraction needs,
/// expanding in `w` each placement that cannot stay whole first. Returns
/// how many rounds expanded; `Overflow` past `max_rounds` or the domain.
pub fn resolve(arena: Allocator, w: *Work, rules: *const Rules, cell: CellId, labels: []const Point, out: *Hits) Error!u32 {
    var tmp: Hits = .{};
    var other: Hits = .{};
    var rounds: u32 = 0;
    while (rounds < max_rounds) : (rounds += 1) {
        out.clear();
        const c = &w.cells[@backingInt(cell)];
        const expanded = try arena.alloc(bool, c.refs.items.len);
        @memset(expanded, false);
        var any = false;
        for (c.own_ring.items, c.own_place.items) |ring, p| {
            const box = w.ringBox(ring, p) orelse return error.Overflow;
            any = try ownAgainst(arena, w, rules, cell, w.hs.ring_layer.items[ring], box, expanded, &tmp, out) or any;
        }
        for (labels) |l| any = try ownAgainst(arena, w, rules, cell, l.layer, .point(l.x, l.y), expanded, &tmp, out) or any;
        any = try pairs(arena, w, rules, cell, expanded, &tmp, &other, out) or any;
        if (!any) return rounds;
        if (!try w.expand(arena, cell, expanded)) return error.Overflow;
    }
    return error.Overflow;
}

// ---- private ----

/// One own shape on `layer` over `box` against every element under it.
/// Returns whether a placement was flagged.
fn ownAgainst(arena: Allocator, w: *const Work, rules: *const Rules, cell: CellId, layer: LayerId, box: Bbox, expanded: []bool, tmp: *Hits, out: *Hits) Error!bool {
    const a = @backingInt(layer);
    const mask = rules.maskOf(layer);
    const region = grown(box, if (rules.sensitive[a]) rules.halo else 0);
    var flagged = false;
    const c = &w.cells[@backingInt(cell)];
    for (c.refs.items, 0..) |r, k| {
        const child_box = query.subtreeBox(w, r.child, mask) orelse continue;
        const range = query.elementRange(r, .identity, child_box, region) orelse continue;
        for (range[0][0]..range[0][1]) |row| for (range[1][0]..range[1][1]) |col| {
            tmp.clear();
            try query.collect(arena, w, cell, @intCast(k), @intCast(row * r.cols + col), region, mask, tmp);
            for (tmp.hit.items) |h| switch (rules.decide(layer, h.layer, true)) {
                .none => {},
                .expand => {
                    expanded[k] = true;
                    flagged = true;
                },
                .connect => if (h.box.overlaps(box) and !try bring(arena, w, rules, cell, @intCast(k), tmp, h, out)) {
                    expanded[k] = true;
                    flagged = true;
                },
            };
        };
    }
    return flagged;
}

/// Every pair of elements whose boxes come within the halo: their shapes in
/// the shared region, decided pairwise. Never enumerates an array whose
/// elements stand apart unless another placement reaches them: a pair of
/// placements walks the one with fewer elements and finds the other's by
/// lattice range.
fn pairs(arena: Allocator, w: *const Work, rules: *const Rules, cell: CellId, expanded: []bool, a_hits: *Hits, b_hits: *Hits, out: *Hits) Error!bool {
    const mask = rules.any;
    const halo = rules.halo;
    const refs = w.cells[@backingInt(cell)].refs.items;
    var flagged = false;
    for (refs, 0..) |x, k| {
        const x_box = query.subtreeBox(w, x.child, mask) orelse continue;
        for (refs[k..], k..) |y, j| {
            const y_box = query.subtreeBox(w, y.child, mask) orelse continue;
            const same = j == k;
            // A lattice is the same around every element: when the first
            // meets no other, no element does.
            if (same and x.count() > 1) {
                const first = x.element(0).applyBox(x_box) orelse return error.Overflow;
                const near = query.elementRange(x, .identity, x_box, grown(first, halo)).?;
                if (near[0][1] - near[0][0] == 1 and near[1][1] - near[1][0] == 1) continue;
            }
            if (same and x.count() == 1) continue;
            const walk_x = same or x.count() <= y.count();
            const a = if (walk_x) k else j;
            const b = if (walk_x) j else k;
            const ra = refs[a];
            const rb = refs[b];
            const a_box = if (walk_x) x_box else y_box;
            const b_box = if (walk_x) y_box else x_box;
            for (0..ra.count()) |ea| {
                const box = ra.element(@intCast(ea)).applyBox(a_box) orelse return error.Overflow;
                const range = query.elementRange(rb, .identity, b_box, grown(box, halo)) orelse continue;
                for (range[0][0]..range[0][1]) |row| for (range[1][0]..range[1][1]) |col| {
                    const eb: u32 = @intCast(row * rb.cols + col);
                    if (same and eb <= ea) continue;
                    const other = rb.element(eb).applyBox(b_box) orelse return error.Overflow;
                    if (!box.within(other, halo)) continue;
                    flagged = try meet(arena, w, rules, cell, .{ .ref = @intCast(a), .elem = @intCast(ea) }, box, .{ .ref = @intCast(b), .elem = eb }, other, expanded, a_hits, b_hits, out) or flagged;
                };
            }
        }
    }
    return flagged;
}

/// Elements `x` (box `x_box`) and `y` (box `y_box`) of `cell`: their shapes
/// in the shared region, decided pairwise. Returns whether a placement was
/// flagged.
fn meet(arena: Allocator, w: *const Work, rules: *const Rules, cell: CellId, x: query.Step, x_box: Bbox, y: query.Step, y_box: Bbox, expanded: []bool, a_hits: *Hits, b_hits: *Hits, out: *Hits) Error!bool {
    assert(x.ref != y.ref or x.elem != y.elem);
    const halo = rules.halo;
    const mask = rules.any;
    a_hits.clear();
    b_hits.clear();
    try query.collect(arena, w, cell, x.ref, x.elem, grown(y_box, halo), mask, a_hits);
    if (a_hits.hit.items.len == 0) return false;
    try query.collect(arena, w, cell, y.ref, y.elem, grown(x_box, halo), mask, b_hits);
    var flagged = false;
    for (a_hits.hit.items) |ha| for (b_hits.hit.items) |hb| {
        if (!ha.box.within(hb.box, halo)) continue;
        switch (rules.decide(ha.layer, hb.layer, false)) {
            .none => {},
            .expand => {
                expanded[x.ref] = true;
                flagged = true;
            },
            .connect => if (ha.box.overlaps(hb.box)) {
                const both = try bring(arena, w, rules, cell, x.ref, a_hits, ha, out) and
                    try bring(arena, w, rules, cell, y.ref, b_hits, hb, out);
                if (!both) {
                    expanded[x.ref] = true;
                    flagged = true;
                }
            },
        }
    };
    return flagged;
}

/// `h` of `from` (under element `path[0]` of placement `ref`) brought into
/// `out`, and for a via cut the shapes of its element it joins, without
/// which the cut joins nothing. False, bringing nothing more, when the
/// cut's ends cannot come in: the placement must be expanded.
fn bring(arena: Allocator, w: *const Work, rules: *const Rules, cell: CellId, ref: u32, from: *const Hits, h: Hit, out: *Hits) Error!bool {
    const l = @backingInt(h.layer);
    if (!rules.is_cut[l]) {
        try keep(arena, from, h, out);
        return true;
    }
    if (rules.cut_open[l]) return false;
    const first = from.path(h)[0];
    assert(first.ref == ref);
    var ends: Hits = .{};
    try query.collect(arena, w, cell, ref, first.elem, h.box, rules.endsOf(h.layer), &ends);
    try keep(arena, from, h, out);
    for (ends.hit.items) |e| try keep(arena, &ends, e, out);
    return true;
}

/// `h` of `from` appended to `out`, its path copied.
fn keep(arena: Allocator, from: *const Hits, h: Hit, out: *Hits) Allocator.Error!void {
    var copy = h;
    copy.path_start = @intCast(out.step.items.len);
    try out.step.appendSlice(arena, from.path(h));
    try out.hit.append(arena, copy);
    assert(out.path(copy).len == h.path_len);
}

fn grown(b: Bbox, d: Dbu) Bbox {
    assert(d >= 0);
    return .{ .xlo = b.xlo - d, .ylo = b.ylo - d, .xhi = b.xhi + d, .yhi = b.yhi + d };
}
