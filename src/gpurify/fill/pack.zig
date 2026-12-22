//! Fill off the lattice: what the line's one lattice (sites.zig) leaves out
//! of a window that is still short. In: a selection every lattice site has
//! been offered to. Out: the same selection, no window lower and some short
//! ones higher.
//!
//! Per short window, in rule and row order, twice. First squares are packed
//! into what is free of it. If it is still short, its own squares are taken
//! out and the window packed from bare; that stays only if some window ends
//! higher and none lower (each counted up to its target), else every square
//! goes back. A packing is from the bottom up: each row starts where the
//! ground, an obstacle or a square below ends, and each square is as far
//! left in it as may be. So on bare ground it is a lattice from the ground's
//! own lower-left corner, where the line's starts from the die's.
//!
//! Two kinds of square are never taken out: one a critical net couples to
//! (a sum of couplings less one of them is not the sum of the rest, to the
//! last bit), and one of a line with `link`, which may tie others.
//!
//! What a pass does depends on the squares placed, not on the order they
//! came in, and every change lifts some window and lowers none. So passes
//! end, and one over the squares the last left changes nothing, which is
//! what a re-fill of an unedited layout asks (eco.zig).
//!
//! Contents:
//! - `pub fn shortInto(s: *Selection, die: Bbox) Allocator.Error!bool`

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const geom = @import("geom");
const Bbox = geom.Bbox;
const Dbu = geom.Dbu;
const near = @import("near.zig");
const Selection = @import("select.zig").Selection;

/// One pass over the short windows of `s`, inside `die`; whether it changed
/// a square. `s.obstacles` holds every obstacle.
pub fn shortInto(s: *Selection, die: Bbox) Allocator.Error!bool {
    var changed = false;
    for (s.rules) |*rule| for (0..rule.covered.len) |k| {
        if (!rule.short(k)) continue;
        const area = rule.windowOf(k).intersection(die) orelse continue;
        if (area.xlo >= area.xhi or area.ylo >= area.yhi) continue;
        if (try packInto(s, area)) changed = true;
        if (rule.short(k) and try repack(s, area)) changed = true;
    };
    return changed;
}

// ---- private ----

/// `area`'s own squares taken out and `area` packed afresh, if that lifts a
/// window and lowers none; whether it did.
fn repack(s: *Selection, area: Bbox) Allocator.Error!bool {
    if (s.ground) |g| if (g.rule.link != null) return false;
    var out: std.ArrayList(u32) = .empty;
    defer out.deinit(s.gpa);
    for (try s.placed.within(s.gpa, area)) |i| {
        if (inside(area, s.placed.boxes.items[i])) try out.append(s.gpa, i);
    }
    var n: usize = 0;
    for (out.items) |i| {
        if ((try s.critical_near.within(s.gpa, s.placed.boxes.items[i])).len > 0) continue;
        out.items[n] = i;
        n += 1;
    }
    out.shrinkRetainingCapacity(n);
    if (n == 0) return false;

    var before: std.ArrayList(f64) = .empty;
    defer before.deinit(s.gpa);
    var after: std.ArrayList(f64) = .empty;
    defer after.deinit(s.gpa);
    for (s.rules) |*r| try r.levelsInto(s.gpa, area, &before);
    const undo = try s.takeOut(out.items);
    _ = try packInto(s, area);
    for (s.rules) |*r| try r.levelsInto(s.gpa, area, &after);
    var higher = false;
    const lower = for (before.items, after.items) |b, a| {
        if (a < b) break true;
        if (a > b) higher = true;
    } else false;
    if (higher and !lower) return true;
    try s.putBack(out.items, undo);
    return false;
}

/// Packs squares into what of `area` is free, the largest size first, each
/// while it is wanted and may be; whether it took one.
fn packInto(s: *Selection, area: Bbox) Allocator.Error!bool {
    var took = false;
    var rows: std.ArrayList(Dbu) = .empty;
    defer rows.deinit(s.gpa);
    var blocked: std.ArrayList([2]Dbu) = .empty;
    defer blocked.deinit(s.gpa);
    const space = s.spec.space;
    for (s.spec.sizes) |size| {
        // Where a row may start: on the ground and on top of what blocks.
        rows.clearRetainingCapacity();
        try rows.append(s.gpa, area.ylo);
        for (try s.obstacles.within(s.gpa, area)) |i| try rows.append(s.gpa, s.obstacles.boxes.items[i].yhi);
        for (try s.placed.within(s.gpa, near.grow(area, space))) |i| try rows.append(s.gpa, s.placed.boxes.items[i].yhi + space);
        std.mem.sort(Dbu, rows.items, {}, std.sort.asc(Dbu));
        var at: usize = 0;
        // Each row adds at most one more, higher by a pitch.
        while (at < rows.items.len) : (at += 1) {
            const y = rows.items[at];
            if (at > 0 and rows.items[at - 1] == y) continue;
            if (y < area.ylo) continue;
            if (y + size > area.yhi) break;
            if (!try packRow(s, area, y, size, &blocked)) continue;
            took = true;
            const next = y + size + space;
            const to = std.sort.upperBound(Dbu, rows.items, next, order);
            try rows.insert(s.gpa, to, next);
        }
    }
    return took;
}

/// One row of `size` squares from `y` up, left to right.
fn packRow(s: *Selection, area: Bbox, y: Dbu, size: Dbu, blocked: *std.ArrayList([2]Dbu)) Allocator.Error!bool {
    const row: Bbox = .{ .xlo = area.xlo, .ylo = y, .xhi = area.xhi, .yhi = y + size };
    const space = s.spec.space;
    blocked.clearRetainingCapacity();
    for (try s.obstacles.within(s.gpa, row)) |i| {
        const b = s.obstacles.boxes.items[i];
        try blocked.append(s.gpa, .{ b.xlo, b.xhi });
    }
    for (try s.placed.within(s.gpa, near.grow(row, space))) |i| {
        const b = s.placed.boxes.items[i];
        try blocked.append(s.gpa, .{ b.xlo - space, b.xhi + space });
    }
    try blocked.append(s.gpa, .{ area.xhi, area.xhi });
    std.mem.sort([2]Dbu, blocked.items, {}, first);
    var took = false;
    var x = area.xlo;
    for (blocked.items) |b| {
        while (x + size <= b[0]) : (x += size + space) {
            const site: Bbox = .{ .xlo = x, .ylo = y, .xhi = x + size, .yhi = y + size };
            assert(inside(area, site));
            if (s.wants(site) and try s.take(site, null, false)) took = true;
        }
        x = @max(x, b[1]);
    }
    return took;
}

fn inside(outer: Bbox, b: Bbox) bool {
    return outer.xlo <= b.xlo and outer.ylo <= b.ylo and b.xhi <= outer.xhi and b.yhi <= outer.yhi;
}

fn first(_: void, a: [2]Dbu, b: [2]Dbu) bool {
    return a[0] < b[0];
}

fn order(a: Dbu, b: Dbu) std.math.Order {
    return std.math.order(a, b);
}
